//! Signed backup headers (plan-d2.md, D2.1): the server checks each version's header against the
//! identity keys the account published, never lets a counter go back, and keeps a signed item
//! signed, deletions included. Items made before signatures keep working as before.
mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::{Person, Server};
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::identity::Identity;
use waypoint_core::sync::{self, Kind};

const ID: &str = "00112233445566778899aabbccddeeff";

fn master() -> SecretKey {
    SecretKey::from_bytes([5; 32])
}

/// A version of activity `id` signed by `keys`, as the PUT body.
fn signed(keys: &Identity, account_id: &str, id: &str, counter: u64, base_seq: i64) -> Value {
    let p = sync::pack_signed(
        &master(),
        keys,
        account_id,
        Kind::Activity,
        id,
        counter,
        b"a run",
    )
    .unwrap();
    json!({"kind": "activity", "wrapped_key": B64.encode(&p.wrapped_key), "data": B64.encode(&p.data), "base_seq": base_seq})
}

/// A version made before signatures.
fn unsigned(base_seq: i64) -> Value {
    let p = sync::pack(&master(), Kind::Activity, ID, b"an old run").unwrap();
    json!({"kind": "activity", "wrapped_key": B64.encode(&p.wrapped_key), "data": B64.encode(&p.data), "base_seq": base_seq})
}

fn deletion(keys: &Identity, account_id: &str, counter: u64) -> Value {
    let t = sync::tombstone(keys, account_id, Kind::Activity, ID, counter).unwrap();
    json!({"kind": "activity", "tombstone": B64.encode(t)})
}

async fn put(s: &Server, p: &Person, body: Value) -> (StatusCode, Value) {
    s.put(p, &format!("/v1/blobs/{ID}"), body).await
}

async fn delete(s: &Server, p: &Person, body: Option<Value>) -> StatusCode {
    s.call(
        Method::DELETE,
        &format!("/v1/blobs/{ID}"),
        body,
        Some(&p.token),
    )
    .await
    .0
}

async fn listed(s: &Server, p: &Person) -> Value {
    let (_, l) = s.get(p, "/v1/blobs").await;
    l["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == ID)
        .cloned()
        .unwrap()
}

#[tokio::test]
async fn a_signed_version_is_accepted_only_with_the_accounts_own_keys_and_for_this_item() {
    let s = Server::new("signed-blobs");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    // Someone else's keys, a header for another account, and one for another item: refused.
    assert_eq!(
        put(&s, &ana, signed(&ben.keys, &ana.id, ID, 1, 0)).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ben.id, ID, 1, 0)).await.0,
        StatusCode::BAD_REQUEST
    );
    let other = "ffeeddccbbaa99887766554433221100";
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, other, 1, 0))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );

    let (st, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 1, 0)).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(listed(&s, &ana).await["counter"], 1);
    let (_, got) = s.get(&ana, &format!("/v1/blobs/{ID}")).await;
    assert_eq!(got["counter"], 1);
}

#[tokio::test]
async fn the_counter_only_goes_up_and_a_signed_item_stays_signed() {
    let s = Server::new("signed-blobs-counter");
    let ana = s.person("ana").await;
    let (_, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 5, 0)).await;
    let seq = r["seq"].as_i64().unwrap();
    // The same counter or a lower one: another phone wrote first, or a replay.
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 5, seq))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 2, seq))
            .await
            .0,
        StatusCode::CONFLICT
    );
    // An older app's unsigned version over it is refused, with a reason it can show.
    let (st, r) = put(&s, &ana, unsigned(seq)).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    assert!(
        r["error"]
            .as_str()
            .unwrap_or_default()
            .contains("update the app"),
        "{r}"
    );
    let (st, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 6, seq)).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(listed(&s, &ana).await["counter"], 6);
}

#[tokio::test]
async fn a_signed_item_is_deleted_only_by_a_signed_newer_deletion_that_others_can_check() {
    let s = Server::new("signed-blobs-delete");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    put(&s, &ana, signed(&ana.keys, &ana.id, ID, 3, 0)).await;
    assert_eq!(delete(&s, &ana, None).await, StatusCode::BAD_REQUEST);
    assert_eq!(
        delete(&s, &ana, Some(deletion(&ben.keys, &ana.id, 4))).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        delete(&s, &ana, Some(deletion(&ana.keys, &ana.id, 3))).await,
        StatusCode::CONFLICT
    );
    assert_eq!(
        delete(&s, &ana, Some(deletion(&ana.keys, &ana.id, 4))).await,
        StatusCode::OK
    );

    // The listing carries the signed deletion, and it checks with ana's keys.
    let item = listed(&s, &ana).await;
    assert_eq!(
        (item["deleted"].as_bool(), item["counter"].as_i64()),
        (Some(true), Some(4))
    );
    let t = B64.decode(item["tombstone"].as_str().unwrap()).unwrap();
    assert_eq!(
        sync::check_tombstone(&ana.keys.public(), &ana.id, Kind::Activity, ID, &t).unwrap(),
        4
    );

    // Bringing it back needs a version newer than the deletion.
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 4, 0)).await.0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 5, 0)).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn items_made_before_signatures_work_as_before_and_can_become_signed() {
    let s = Server::new("signed-blobs-old");
    let ana = s.person("ana").await;
    let (st, r) = put(&s, &ana, unsigned(0)).await;
    assert_eq!(st, StatusCode::OK);
    let seq = r["seq"].as_i64().unwrap();
    assert_eq!(listed(&s, &ana).await["counter"], 0);
    let (st, r) = put(&s, &ana, unsigned(seq)).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let seq = r["seq"].as_i64().unwrap();
    // An older app's plain deletion still works for it.
    assert_eq!(delete(&s, &ana, None).await, StatusCode::OK);
    assert!(listed(&s, &ana).await.get("tombstone").is_none());
    // A new phone writes it signed from then on.
    let (st, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 1, 0)).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let _ = seq;
    assert_eq!(
        put(&s, &ana, unsigned(r["seq"].as_i64().unwrap())).await.0,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn storage_shows_your_own_use_against_each_allowance_and_no_one_elses() {
    let s = Server::new("storage-use");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let (st, empty) = s.get(&ana, "/v1/storage").await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(empty["backups"]["used"], 0);
    assert!(empty["backups"]["limit"].as_u64().unwrap() > 0);
    assert!(empty["media"]["limit"].as_u64().unwrap() > 0);
    assert!(empty["written"]["limit"].as_u64().unwrap() > 0);
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 1, 0)).await.0,
        StatusCode::OK
    );
    let used = s.get(&ana, "/v1/storage").await.1["backups"]["used"]
        .as_u64()
        .unwrap();
    assert!(used > 0, "the backup counts");
    assert_eq!(
        s.get(&ben, "/v1/storage").await.1["backups"]["used"],
        0,
        "only your own"
    );
    assert_eq!(
        s.call(Method::GET, "/v1/storage", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}

/// Backing up health data is the member's choice (GDPR article 9; docs/health-data.md). Saying
/// no empties what is stored without telling any phone to delete its copy, refuses
/// new health items, and keeps the counters so an old version cannot be sent again after a yes.
#[tokio::test]
async fn saying_no_to_health_backup_empties_it_quietly_and_a_yes_starts_again_without_replays() {
    let s = Server::new("health-backup");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let (st, _) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 3, 0)).await;
    assert_eq!(st, StatusCode::OK);
    // A saved route follows the same answer (it often starts at home; the consent page names
    // it, full review 2026-11-17); the follow list is not health data and stays.
    let route = "aabbccddeeff00112233445566778899";
    let p = sync::pack_signed(
        &master(),
        &ana.keys,
        &ana.id,
        Kind::Route,
        route,
        1,
        b"a loop",
    )
    .unwrap();
    let route_body = json!({"kind": "route", "wrapped_key": B64.encode(&p.wrapped_key), "data": B64.encode(&p.data)});
    let (st, _) = s
        .put(&ana, &format!("/v1/blobs/{route}"), route_body.clone())
        .await;
    assert_eq!(st, StatusCode::OK);
    let follows = "ffeeddccbbaa99887766554433221100";
    let p = sync::pack_signed(
        &master(),
        &ana.keys,
        &ana.id,
        Kind::Social,
        follows,
        1,
        b"follows",
    )
    .unwrap();
    let (st, _) = s
        .put(&ana, &format!("/v1/blobs/{follows}"), json!({"kind": "social", "wrapped_key": B64.encode(&p.wrapped_key), "data": B64.encode(&p.data)}))
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(s.get(&ana, "/v1/backup/health").await.1["on"], true);
    let before = s.get(&ana, "/v1/storage").await.1["backups"]["used"]
        .as_u64()
        .unwrap();

    let (st, r) = s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    // Gone from the listing (so no phone deletes its own copy), unreadable, and not counted.
    let (_, l) = s.get(&ana, "/v1/blobs").await;
    let ids: Vec<&str> = l["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, vec![follows]);
    assert_eq!(
        s.get(&ana, &format!("/v1/blobs/{ID}")).await.0,
        StatusCode::GONE
    );
    let after = s.get(&ana, "/v1/storage").await.1["backups"]["used"]
        .as_u64()
        .unwrap();
    assert!(after < before, "{before} -> {after}");
    // New health items, routes among them, are refused, with a reason the app recognises.
    let (st, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 4, 0)).await;
    assert_eq!(st, StatusCode::FORBIDDEN);
    assert_eq!(r["error"], "health backup is off");
    let (st, r) = s.put(&ana, &format!("/v1/blobs/{route}"), route_body).await;
    assert_eq!(
        (st, r["error"].as_str()),
        (StatusCode::FORBIDDEN, Some("health backup is off"))
    );
    assert_eq!(s.get(&ana, "/v1/backup/health").await.1["on"], false);
    // Someone else's choice is their own.
    assert_eq!(s.get(&ben, "/v1/backup/health").await.1["on"], true);

    // Yes again: the phone sends its items as new. The old version (counter 3) is refused as a
    // replay; a newer one is stored and listed.
    s.put(&ana, "/v1/backup/health", json!({"on": true})).await;
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 3, 0)).await.0,
        StatusCode::CONFLICT
    );
    let (st, r) = put(&s, &ana, signed(&ana.keys, &ana.id, ID, 4, 0)).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let item = listed(&s, &ana).await;
    assert_eq!(item["deleted"], false);
    assert_eq!(item["counter"], 4);
}

#[tokio::test]
async fn health_backup_needs_a_sign_in() {
    let s = Server::new("health-backup-auth");
    let (st, _) = s
        .call(
            Method::PUT,
            "/v1/backup/health",
            Some(json!({"on": false})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);
}

/// The places list (ADR 0032) holds the privacy zones and where routes start: location data, so
/// it follows the health backup choice like routes.
#[tokio::test]
async fn the_places_list_follows_the_health_backup_choice() {
    let s = Server::new("health-backup-places");
    let ana = s.person("ana").await;
    let places = "51515151515151515151515151515151";
    let body = |counter: u64| {
        let p = sync::pack_signed(
            &master(),
            &ana.keys,
            &ana.id,
            Kind::Places,
            places,
            counter,
            b"{\"places\":{},\"pins\":{}}",
        )
        .unwrap();
        json!({"kind": "places", "wrapped_key": B64.encode(&p.wrapped_key), "data": B64.encode(&p.data)})
    };
    let (st, _) = s.put(&ana, &format!("/v1/blobs/{places}"), body(1)).await;
    assert_eq!(st, StatusCode::OK);
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    assert_eq!(
        s.get(&ana, &format!("/v1/blobs/{places}")).await.0,
        StatusCode::GONE,
        "emptied"
    );
    let (st, r) = s.put(&ana, &format!("/v1/blobs/{places}"), body(2)).await;
    assert_eq!(
        (st, r["error"].as_str()),
        (StatusCode::FORBIDDEN, Some("health backup is off"))
    );
}

#[tokio::test]
async fn a_no_from_before_routes_counted_as_health_data_is_applied_at_start() {
    let s = Server::new("health-catch-up");
    let ana = s.person("ana").await;
    assert_eq!(
        put(&s, &ana, signed(&ana.keys, &ana.id, ID, 1, 0)).await.0,
        StatusCode::OK
    );
    // A "no" recorded by an older server, which left the item stored.
    let db = s.dir.join("waypoint.db");
    let conn = rusqlite::Connection::open(&db).unwrap();
    conn.execute(
        "INSERT INTO health_backup_off (account_id, since_ms) VALUES (?1, 1)",
        [&ana.id],
    )
    .unwrap();
    // The next start withdraws it.
    drop(
        waypoint_server::AppState::open(waypoint_server::Config::for_tests(s.dir.clone())).unwrap(),
    );
    let (deleted, size): (i64, i64) = conn
        .query_row(
            "SELECT deleted, size FROM blobs WHERE blob_id = ?1",
            [ID],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!((deleted, size), (1, 0));
}

/// While health backup is off, a signed deletion is listed so the account's other phones learn
/// of it; a plain one is not, so a token alone never deletes what the phones hold (review of
/// e78a3d9, 2). One made before deletions were listed is listed at the next start (3).
#[tokio::test]
async fn a_deletion_while_health_backup_is_off_is_listed_only_when_signed() {
    let s = Server::new("health-off-deletions");
    let ana = s.person("ana").await;
    let ids = |l: &Value| -> Vec<String> {
        l["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|i| i["id"].as_str().unwrap().to_string())
            .collect()
    };
    // An item from before signatures, withdrawn by a "no", then deleted without a signature.
    assert_eq!(put(&s, &ana, unsigned(0)).await.0, StatusCode::OK);
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    assert_eq!(delete(&s, &ana, None).await, StatusCode::OK);
    assert!(
        ids(&s.get(&ana, "/v1/blobs").await.1).is_empty(),
        "not listed"
    );

    // A signed item, withdrawn, then deleted with a signature: listed as deleted.
    s.put(&ana, "/v1/backup/health", json!({"on": true})).await;
    let other = "0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f";
    let (st, _) = s
        .put(
            &ana,
            &format!("/v1/blobs/{other}"),
            signed(&ana.keys, &ana.id, other, 2, 0),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    let t = sync::tombstone(&ana.keys, &ana.id, Kind::Activity, other, 3).unwrap();
    let (st, _) = s
        .call(
            Method::DELETE,
            &format!("/v1/blobs/{other}"),
            Some(json!({"kind": "activity", "tombstone": B64.encode(t)})),
            Some(&ana.token),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    let (_, l) = s.get(&ana, "/v1/blobs").await;
    assert_eq!(ids(&l), vec![other.to_string()]);
    assert_eq!(l["items"][0]["deleted"], true);

    // As an older server left it: deleted with a signature but not listed. The next start lists
    // it, under a number above any a phone has already read.
    let db = s.dir.join("waypoint.db");
    let conn = rusqlite::Connection::open(&db).unwrap();
    let before: i64 = conn
        .query_row(
            "SELECT MAX(seq) FROM blobs WHERE account_id = ?1",
            [&ana.id],
            |r| r.get(0),
        )
        .unwrap();
    conn.execute("UPDATE blobs SET withdrawn = 1 WHERE blob_id = ?1", [other])
        .unwrap();
    drop(
        waypoint_server::AppState::open(waypoint_server::Config::for_tests(s.dir.clone())).unwrap(),
    );
    let (withdrawn, seq): (i64, i64) = conn
        .query_row(
            "SELECT withdrawn, seq FROM blobs WHERE blob_id = ?1",
            [other],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(withdrawn, 0);
    assert!(seq > before, "{seq} > {before}");
    // The plain deletion stays out.
    let plain: i64 = conn
        .query_row(
            "SELECT withdrawn FROM blobs WHERE blob_id = ?1",
            [ID],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(plain, 1);
}

/// The listing says how many times the member said no (review of 306d78d, 3): a repeated no
/// does not count, a yes does not, and each account sees only its own.
#[tokio::test]
async fn the_listing_counts_each_new_no_to_health_backup() {
    let s = Server::new("health-cycles");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cycle = |l: Value| l["health_cycle"].as_i64().unwrap();
    assert_eq!(cycle(s.get(&ana, "/v1/blobs").await.1), 0);
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    assert_eq!(cycle(s.get(&ana, "/v1/blobs").await.1), 1, "a repeated no");
    s.put(&ana, "/v1/backup/health", json!({"on": true})).await;
    assert_eq!(cycle(s.get(&ana, "/v1/blobs").await.1), 1, "a yes");
    s.put(&ana, "/v1/backup/health", json!({"on": false})).await;
    assert_eq!(cycle(s.get(&ana, "/v1/blobs").await.1), 2);
    assert_eq!(cycle(s.get(&ben, "/v1/blobs").await.1), 0, "someone else's");
}
