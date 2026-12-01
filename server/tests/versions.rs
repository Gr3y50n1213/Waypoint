//! Versions and signed deletions (plan-d2.md, D2.3): a version must go past the stored one,
//! deletions included; a versioned item stays versioned; an item comes back only with a version
//! past its deletion; and items made before versions work as before.
mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::{Person, Server};
use serde_json::{json, Value};
use waypoint_core::signed;

const LINE: [[f64; 2]; 2] = [[48.600_01, 2.019_98], [48.602_51, 2.019_98]];
const FILE: &[u8] = b"{\"route\":1}";

fn stamp(p: &Person, kind: &str, id: &str, parent: &str, version: u64, item: &[u8]) -> String {
    B64.encode(
        p.keys
            .sign(
                signed::VERSION_LABEL,
                &signed::version_stamp(kind, id, parent, version, item),
            )
            .unwrap(),
    )
}

fn deletion(p: &Person, kind: &str, id: &str, parent: &str, version: u64) -> Value {
    let sig = p
        .keys
        .sign(
            signed::DELETE_LABEL,
            &signed::deletion(kind, id, parent, version),
        )
        .unwrap();
    json!({"version": version, "signature": B64.encode(sig)})
}

fn route(p: &Person, id: &str, version: Option<u64>) -> Value {
    let item = signed::public_route(id, "Loop", "run", FILE, &LINE);
    let mut b = json!({"name": "Loop", "sport": "run", "body": B64.encode(FILE), "points": LINE});
    if let Some(v) = version {
        b["version"] = json!(v);
        b["stamp"] = json!(stamp(p, "route", id, "", v, &item));
    }
    b
}

async fn delete(s: &Server, p: &Person, path: &str, body: Option<Value>) -> StatusCode {
    s.call(Method::DELETE, path, body, Some(&p.token)).await.0
}

#[tokio::test]
async fn a_shared_route_goes_forward_only_and_comes_back_only_past_its_deletion() {
    let s = Server::new("versions-route");
    let ana = s.person("ana").await;
    let id = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1";
    let path = format!("/v1/routes/{id}");
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(1000)))
        .await
        .0
        .is_success());
    // The same version again, or an older one: a replay.
    assert_eq!(
        s.put(&ana, &path, route(&ana, id, Some(1000))).await.0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&ana, &path, route(&ana, id, Some(900))).await.0,
        StatusCode::CONFLICT
    );
    // An older app's unversioned write over it: refused, with a reason it can show.
    let (st, r) = s.put(&ana, &path, route(&ana, id, None)).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    assert!(
        r["error"].as_str().unwrap().contains("update the app"),
        "{r}"
    );
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(2000)))
        .await
        .0
        .is_success());

    // Deleting: unsigned refused, an older version refused, a newer one kept after it goes.
    assert_eq!(delete(&s, &ana, &path, None).await, StatusCode::BAD_REQUEST);
    assert_eq!(
        delete(&s, &ana, &path, Some(deletion(&ana, "route", id, "", 1500))).await,
        StatusCode::CONFLICT
    );
    assert_eq!(
        delete(&s, &ana, &path, Some(deletion(&ana, "route", id, "", 3000))).await,
        StatusCode::NO_CONTENT
    );
    let (_, v) = s.get(&ana, &format!("/v1/versions/route/{id}")).await;
    assert_eq!(
        (v["version"].as_i64(), v["deleted"].as_bool()),
        (Some(3000), Some(true))
    );
    let sig = B64.decode(v["deletion"].as_str().unwrap()).unwrap();
    assert!(ana
        .keys
        .public()
        .verify(
            signed::DELETE_LABEL,
            &signed::deletion("route", id, "", 3000),
            &sig
        )
        .is_ok());

    // The old version cannot come back; sharing it again, past the deletion, works.
    assert_eq!(
        s.put(&ana, &path, route(&ana, id, Some(2500))).await.0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&ana, &path, route(&ana, id, None)).await.0,
        StatusCode::BAD_REQUEST
    );
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(4000)))
        .await
        .0
        .is_success());
}

#[tokio::test]
async fn stamps_and_deletions_must_be_the_writers_own() {
    let s = Server::new("versions-keys");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2";
    let path = format!("/v1/routes/{id}");
    // Ben's stamp on ana's write, a stamp for another item, and a version with no stamp.
    assert_eq!(
        s.put(&ana, &path, route(&ben, id, Some(1000))).await.0,
        StatusCode::BAD_REQUEST
    );
    let mut other = route(&ana, id, Some(1000));
    other["stamp"] = json!(stamp(
        &ana,
        "route",
        "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3",
        "",
        1000,
        &signed::public_route(id, "Loop", "run", FILE, &LINE)
    ));
    assert_eq!(s.put(&ana, &path, other).await.0, StatusCode::BAD_REQUEST);
    let mut bare = route(&ana, id, Some(1000));
    bare.as_object_mut().unwrap().remove("stamp");
    assert_eq!(s.put(&ana, &path, bare).await.0, StatusCode::BAD_REQUEST);
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(1000)))
        .await
        .0
        .is_success());
    assert_eq!(
        delete(&s, &ana, &path, Some(deletion(&ben, "route", id, "", 2000))).await,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn posts_and_comments_carry_versions_and_a_post_owner_can_delete_a_comment_signed() {
    let s = Server::new("versions-posts");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let pid = "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4";
    let body = b"a public post";
    let item = signed::post(pid, "note", "public", 0, body);
    let post = |v: u64| {
        json!({"kind": "note", "audience": "public", "epoch": 0, "body": B64.encode(body),
               "signature": B64.encode(ana.keys.sign(signed::POST_LABEL, &item).unwrap()),
               "version": v, "stamp": stamp(&ana, "post", pid, "", v, &item)})
    };
    let (st, r) = s.put(&ana, &format!("/v1/posts/{pid}"), post(10)).await;
    assert!(st.is_success(), "{st} {r}");
    assert_eq!(
        s.put(&ana, &format!("/v1/posts/{pid}"), post(10)).await.0,
        StatusCode::CONFLICT
    );

    let cid = "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5";
    let text = b"nice";
    let citem = signed::comment(cid, pid, 0, text);
    let comment = json!({"epoch": 0, "body": B64.encode(text),
                         "signature": B64.encode(ben.keys.sign(signed::COMMENT_LABEL, &citem).unwrap()),
                         "version": 5, "stamp": stamp(&ben, "comment", cid, pid, 5, &citem)});
    let (st, r) = s
        .put(
            &ben,
            &format!("/v1/posts/{pid}/comments/{cid}"),
            comment.clone(),
        )
        .await;
    assert!(st.is_success(), "{st} {r}");
    // Ana removes ben's comment from her post, signing the deletion herself.
    let cpath = format!("/v1/posts/{pid}/comments/{cid}");
    assert_eq!(
        delete(&s, &ana, &cpath, None).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        delete(
            &s,
            &ana,
            &cpath,
            Some(deletion(&ana, "comment", cid, pid, 6))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    // Ben's old comment cannot be put back under its id.
    assert_eq!(s.put(&ben, &cpath, comment).await.0, StatusCode::CONFLICT);

    assert_eq!(
        delete(
            &s,
            &ana,
            &format!("/v1/posts/{pid}"),
            Some(deletion(&ana, "post", pid, "", 11))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(&ana, &format!("/v1/posts/{pid}"), post(10)).await.0,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn items_made_before_versions_work_as_before() {
    let s = Server::new("versions-old");
    let ana = s.person("ana").await;
    let id = "f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6";
    let path = format!("/v1/routes/{id}");
    assert!(s
        .put(&ana, &path, route(&ana, id, None))
        .await
        .0
        .is_success());
    assert!(s
        .put(&ana, &path, route(&ana, id, None))
        .await
        .0
        .is_success());
    assert_eq!(delete(&s, &ana, &path, None).await, StatusCode::NO_CONTENT);
    assert!(s
        .put(&ana, &path, route(&ana, id, None))
        .await
        .0
        .is_success());
    let (_, v) = s.get(&ana, &format!("/v1/versions/route/{id}")).await;
    assert_eq!(v["version"], 0);
}

#[tokio::test]
async fn an_effort_keeps_its_version_and_a_withdrawn_one_cannot_be_put_back() {
    let s = Server::new("versions-effort");
    let ana = s.person("ana").await;
    let seg = "a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7";
    let (st, _) = s
        .post(
            &ana,
            "/v1/segments",
            json!({"id": seg, "name": "Hill", "sport": "run", "points": LINE}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);
    let eid = "b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8";
    let item = signed::effort(eid, seg, 120_000, "2026-11-13");
    let effort = |v: u64| {
        json!({"elapsed_ms": 120_000, "day": "2026-11-13", "display_name": "Ana",
        "signature": B64.encode(ana.keys.sign(signed::EFFORT_LABEL, &item).unwrap()),
        "version": v, "stamp": stamp(&ana, "effort", eid, seg, v, &item)})
    };
    let path = format!("/v1/segments/{seg}/efforts/{eid}");
    let (st, r) = s.put(&ana, &path, effort(10)).await;
    assert!(st.is_success(), "{st} {r}");
    assert_eq!(s.put(&ana, &path, effort(10)).await.0, StatusCode::CONFLICT);
    assert_eq!(
        delete(
            &s,
            &ana,
            &path,
            Some(deletion(&ana, "effort", eid, seg, 11))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(s.put(&ana, &path, effort(10)).await.0, StatusCode::CONFLICT);
}

#[tokio::test]
async fn a_version_far_ahead_of_the_clock_is_refused_so_nobody_can_lock_an_item() {
    let s = Server::new("versions-ahead");
    let ana = s.person("ana").await;
    let id = "a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3";
    let path = format!("/v1/routes/{id}");
    let far = i64::MAX as u64;
    assert_eq!(
        s.put(&ana, &path, route(&ana, id, Some(far))).await.0,
        StatusCode::BAD_REQUEST
    );
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64;
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(now)))
        .await
        .0
        .is_success());
    assert_eq!(
        delete(&s, &ana, &path, Some(deletion(&ana, "route", id, "", far))).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        delete(
            &s,
            &ana,
            &path,
            Some(deletion(&ana, "route", id, "", now + 1))
        )
        .await,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn only_someone_who_may_change_an_item_learns_its_version() {
    let s = Server::new("versions-visible");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = "a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4";
    let path = format!("/v1/routes/{id}");
    assert!(s
        .put(&ana, &path, route(&ana, id, Some(1000)))
        .await
        .0
        .is_success());
    let (st, v) = s.get(&ana, &format!("/v1/versions/route/{id}")).await;
    assert_eq!((st, v["version"].as_i64()), (StatusCode::OK, Some(1000)));
    // Versions are times: someone else does not learn when it was edited.
    assert_eq!(
        s.get(&ben, &format!("/v1/versions/route/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    // An item with no version yet says so to anyone (nothing to learn).
    let (st, none) = s
        .get(&ben, "/v1/versions/route/b4b4b4b4b4b4b4b4b4b4b4b4b4b4b4b4")
        .await;
    assert_eq!((st, none["version"].as_i64()), (StatusCode::OK, Some(0)));
}
