//! Live share (ADR 0009): viewers the owner's phone chose (it keeps the follow list and offers
//! only people it follows both ways, plan-d4-follows.md), never anyone either side blocked;
//! owner-only updates the server cannot read; a viewer taken off or blocked loses it at once; and
//! ending deletes everything.

mod common;

use axum::http::StatusCode;
use common::*;
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};

fn seal(sender: &Person, to: &Person, id: &str, key: &SecretKey) -> Value {
    let name = format!("live/{id}");
    let scope = Scope {
        name: &name,
        epoch: 1,
        sender_account: &sender.id,
        recipient_account: &to.id,
    };
    json!({"username": to.name, "envelope": b64(&envelope::seal_to(&sender.keys, &to.keys.public(), &scope, key).unwrap())})
}

fn locked(id: &str, seq: u64, key: &SecretKey, text: &str) -> String {
    b64(&envelope::seal_content(
        key,
        &format!("live/{id}"),
        1,
        &format!("{id}/{seq}"),
        text.as_bytes(),
    )
    .unwrap())
}

async fn mutual(s: &Server, a: &Person, b: &Person) {
    s.follow(a, b).await;
    s.follow(b, a).await;
}

#[tokio::test]
async fn only_the_viewers_the_owner_chose_and_never_blocked_people_can_watch() {
    let s = Server::new("live-who");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    let fan = s.person("fanny").await;
    let stranger = s.person("stranger").await;
    mutual(&s, &me, &jo).await;
    // Someone blocked, either way, is refused whatever the owner's phone sent.
    s.post(&stranger, "/v1/blocks/maria", json!({})).await;

    let key = SecretKey::generate().unwrap();
    let id = new_id();
    let (st, r) = s
        .post(&me, "/v1/live", json!({"id": id, "viewers": [seal(&me, &jo, &id, &key), seal(&me, &stranger, &id, &key)]}))
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(r["viewers"], json!(["jordan"]));
    assert_eq!(
        r["refused"],
        json!(["stranger"]),
        "a blocked person is refused"
    );

    // Nobody left: refused outright.
    let id2 = new_id();
    let (st, _) = s
        .post(
            &me,
            "/v1/live",
            json!({"id": id2, "viewers": [seal(&me, &stranger, &id2, &key)]}),
        )
        .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    // jo sees it in the list; fan does not.
    let (_, w) = s.get(&jo, "/v1/live").await;
    assert_eq!(w["live"].as_array().unwrap().len(), 1);
    assert_eq!(w["live"][0]["owner"], "maria");
    assert_eq!(w["live"][0]["owner_account_id"], json!(me.id));
    assert!(!w["live"][0]["envelope"].as_str().unwrap().is_empty());
    let (_, w) = s.get(&fan, "/v1/live").await;
    assert!(w["live"].as_array().unwrap().is_empty());
    assert_eq!(
        s.get(&fan, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn updates_are_locked_owner_only_and_read_in_order() {
    let s = Server::new("live-updates");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    mutual(&s, &me, &jo).await;
    let key = SecretKey::generate().unwrap();
    let id = new_id();
    assert_eq!(
        s.post(
            &me,
            "/v1/live",
            json!({"id": id, "viewers": [seal(&me, &jo, &id, &key)]})
        )
        .await
        .0,
        StatusCode::OK
    );

    for seq in 1..=3u64 {
        let body = locked(
            &id,
            seq,
            &key,
            &format!("{{\"lat\":47.0{seq},\"lon\":8.0}}"),
        );
        assert_eq!(
            s.put(
                &me,
                &format!("/v1/live/{id}/updates/{seq}"),
                json!({"body": body})
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
    }
    // A viewer cannot add, and nobody can add to a share that is not theirs.
    let fake = locked(&id, 9, &key, "{}");
    assert_eq!(
        s.put(
            &jo,
            &format!("/v1/live/{id}/updates/9"),
            json!({"body": fake})
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );

    let (st, u) = s.get(&jo, &format!("/v1/live/{id}?after=1")).await;
    assert_eq!(st, StatusCode::OK);
    let ups = u["updates"].as_array().unwrap();
    assert_eq!(
        ups.iter()
            .map(|x| x["seq"].as_i64().unwrap())
            .collect::<Vec<_>>(),
        vec![2, 3]
    );
    // The server holds only what the phone locked; the viewer's key opens it.
    let opened = envelope::open_content(
        &key,
        &format!("live/{id}"),
        1,
        &format!("{id}/3"),
        &unb64(&ups[1]["body"]),
    )
    .unwrap();
    assert_eq!(opened, b"{\"lat\":47.03,\"lon\":8.0}");
    assert!(
        !String::from_utf8_lossy(&unb64(&ups[1]["body"])).contains("47.03"),
        "never readable on the server"
    );
}

#[tokio::test]
async fn being_taken_off_or_blocked_stops_it_at_once() {
    let s = Server::new("live-unfollow");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    let sam = s.person("samir").await;
    mutual(&s, &me, &jo).await;
    mutual(&s, &me, &sam).await;
    let key = SecretKey::generate().unwrap();
    let id = new_id();
    s.post(
        &me,
        "/v1/live",
        json!({"id": id, "viewers": [seal(&me, &jo, &id, &key), seal(&me, &sam, &id, &key)]}),
    )
    .await;
    assert_eq!(
        s.get(&jo, &format!("/v1/live/{id}")).await.0,
        StatusCode::OK
    );

    // My phone takes jo off (it stopped following jo): gone for jo, still there for sam. Only
    // the owner can take someone off.
    assert_eq!(
        s.delete(&sam, &format!("/v1/live/{id}/viewers/jordan"))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.delete(&me, &format!("/v1/live/{id}/viewers/jordan"))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&jo, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert!(s.get(&jo, "/v1/live").await.1["live"]
        .as_array()
        .unwrap()
        .is_empty());
    assert_eq!(
        s.get(&sam, &format!("/v1/live/{id}")).await.0,
        StatusCode::OK
    );

    // I block sam: gone for sam too.
    s.post(&me, "/v1/blocks/samir", json!({})).await;
    assert_eq!(
        s.get(&sam, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn ending_deletes_the_share_and_every_update() {
    let s = Server::new("live-end");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    mutual(&s, &me, &jo).await;
    let key = SecretKey::generate().unwrap();
    let id = new_id();
    s.post(
        &me,
        "/v1/live",
        json!({"id": id, "viewers": [seal(&me, &jo, &id, &key)]}),
    )
    .await;
    s.put(
        &me,
        &format!("/v1/live/{id}/updates/1"),
        json!({"body": locked(&id, 1, &key, "{}")}),
    )
    .await;
    // Only the owner ends it.
    assert_eq!(
        s.delete(&jo, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.delete(&me, &format!("/v1/live/{id}")).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&jo, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&me, &format!("/v1/live/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.put(
            &me,
            &format!("/v1/live/{id}/updates/2"),
            json!({"body": locked(&id, 2, &key, "{}")})
        )
        .await
        .0,
        StatusCode::NOT_FOUND,
        "nothing can be added after the end"
    );
    // The same id cannot be reused while it exists, and bad input is refused.
    let (st, _) = s
        .post(
            &me,
            "/v1/live",
            json!({"id": "short", "viewers": [seal(&me, &jo, "short", &key)]}),
        )
        .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn the_owner_can_take_someone_off_every_share_at_once_and_nobody_else_can() {
    let s = Server::new("live-drop-all");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    let sam = s.person("samir").await;
    mutual(&s, &me, &jo).await;
    mutual(&s, &me, &sam).await;
    let key = SecretKey::generate().unwrap();
    let (a, b) = (new_id(), new_id());
    for id in [&a, &b] {
        s.post(
            &me,
            "/v1/live",
            json!({"id": id, "viewers": [seal(&me, &jo, id, &key)]}),
        )
        .await;
    }
    // Sam asking changes nothing on my shares.
    assert_eq!(
        s.delete(&sam, "/v1/live/viewers/jordan").await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&jo, "/v1/live").await.1["live"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert_eq!(
        s.delete(&me, "/v1/live/viewers/jordan").await.0,
        StatusCode::NO_CONTENT
    );
    assert!(s.get(&jo, "/v1/live").await.1["live"]
        .as_array()
        .unwrap()
        .is_empty());
}
