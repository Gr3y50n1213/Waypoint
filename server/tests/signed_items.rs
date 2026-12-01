//! Owner signatures (plan-d2.md, D2.2): segments, shared routes, challenges and events carry their
//! writer's signature, checked against the identity keys they published and handed out on the
//! item's own page, so anyone can check it. Ones made before signatures still work, unsigned.
mod common;

use axum::http::StatusCode;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::{Person, Server};
use serde_json::{json, Value};
use waypoint_core::identity::Identity;
use waypoint_core::signed;

const LINE: [[f64; 2]; 2] = [[48.600_01, 2.019_98], [48.602_51, 2.019_98]];

fn sign(keys: &Identity, label: &[u8], m: &[u8]) -> String {
    B64.encode(keys.sign(label, m).unwrap())
}

fn checks(p: &Person, label: &[u8], m: &[u8], got: &Value) -> bool {
    let sig = B64.decode(got["signature"].as_str().unwrap()).unwrap();
    p.keys.public().verify(label, m, &sig).is_ok()
}

#[tokio::test]
async fn a_segment_carries_its_owners_signature_and_only_a_good_one() {
    let s = Server::new("signed-segment");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1";
    let m = signed::segment(id, "Hill climb", "run", &LINE);
    let body = |sig: String| json!({"id": id, "name": "Hill climb", "sport": "run", "points": LINE, "signature": sig});
    // Signed by someone else, or over other words: refused.
    assert_eq!(
        s.post(
            &ana,
            "/v1/segments",
            body(sign(&ben.keys, signed::SEGMENT_LABEL, &m))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let other = signed::segment(id, "Hill", "run", &LINE);
    assert_eq!(
        s.post(
            &ana,
            "/v1/segments",
            body(sign(&ana.keys, signed::SEGMENT_LABEL, &other))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (st, r) = s
        .post(
            &ana,
            "/v1/segments",
            body(sign(&ana.keys, signed::SEGMENT_LABEL, &m)),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED, "{r}");
    let (_, got) = s.get(&ben, &format!("/v1/segments/{id}")).await;
    assert!(
        checks(&ana, signed::SEGMENT_LABEL, &m, &got),
        "anyone can check it with ana's keys"
    );

    // One made before signatures: accepted, and its page says nothing is signed.
    let old = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2";
    let (st, _) = s
        .post(
            &ana,
            "/v1/segments",
            json!({"id": old, "name": "Old one", "sport": "run", "points": LINE}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);
    let (_, got) = s.get(&ben, &format!("/v1/segments/{old}")).await;
    assert!(got.get("signature").is_none());
}

#[tokio::test]
async fn a_signed_name_must_be_kept_exactly_as_it_was_signed() {
    let s = Server::new("signed-name");
    let ana = s.person("ana").await;
    let id = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3";
    // Spaces around the name would be trimmed when stored, and then nobody could check it.
    let name = "  Hill climb  ";
    let m = signed::segment(id, name, "run", &LINE);
    let body = json!({"id": id, "name": name, "sport": "run", "points": LINE,
                      "signature": sign(&ana.keys, signed::SEGMENT_LABEL, &m)});
    assert_eq!(
        s.post(&ana, "/v1/segments", body).await.0,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn a_shared_route_a_challenge_and_an_event_carry_their_signatures() {
    let s = Server::new("signed-items");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;

    let rid = "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4";
    let file = b"{\"route\":1}";
    let m = signed::public_route(rid, "River loop", "run", file, &LINE);
    let body = |sig: String| json!({"name": "River loop", "sport": "run", "body": B64.encode(file), "points": LINE, "signature": sig});
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/routes/{rid}"),
            body(sign(&ben.keys, signed::ROUTE_LABEL, &m))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (st, r) = s
        .put(
            &ana,
            &format!("/v1/routes/{rid}"),
            body(sign(&ana.keys, signed::ROUTE_LABEL, &m)),
        )
        .await;
    assert!(st.is_success(), "{st} {r}");
    let (_, got) = s.get(&ben, &format!("/v1/routes/{rid}")).await;
    assert!(checks(&ana, signed::ROUTE_LABEL, &m, &got));

    let cid = "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5";
    let m = signed::challenge(
        cid,
        "May miles",
        b"",
        0,
        "distance",
        "run",
        100_000,
        1_000,
        2_000_000_000_000,
        "",
    );
    let body = |sig: String| {
        json!({"id": cid, "title": "May miles", "kind": "distance", "sport": "run", "target": 100_000,
                                    "starts_ms": 1_000, "ends_ms": 2_000_000_000_000_i64, "signature": sig})
    };
    assert_eq!(
        s.post(
            &ana,
            "/v1/challenges",
            body(sign(&ben.keys, signed::CHALLENGE_LABEL, &m))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (st, r) = s
        .post(
            &ana,
            "/v1/challenges",
            body(sign(&ana.keys, signed::CHALLENGE_LABEL, &m)),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED, "{r}");
    let (_, got) = s.get(&ben, &format!("/v1/challenges/{cid}")).await;
    assert!(checks(&ana, signed::CHALLENGE_LABEL, &m, &got));

    let eid = "f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6";
    let plain = b"{\"v\":1,\"title\":\"Track night\"}";
    let m = signed::event(eid, "public", 0, 10_000, 20_000, plain);
    let body = |sig: String| json!({"audience": "public", "epoch": 0, "body": B64.encode(plain), "starts_ms": 10_000, "ends_ms": 20_000, "signature": sig});
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/events/{eid}"),
            body(sign(&ben.keys, signed::EVENT_LABEL, &m))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (st, r) = s
        .put(
            &ana,
            &format!("/v1/events/{eid}"),
            body(sign(&ana.keys, signed::EVENT_LABEL, &m)),
        )
        .await;
    assert!(st.is_success(), "{st} {r}");
    let (_, got) = s.get(&ben, &format!("/v1/events/{eid}")).await;
    assert!(checks(&ana, signed::EVENT_LABEL, &m, &got));
    assert_eq!(got["signed_by"], "ana");
    // A later unsigned version (an older app) leaves the page with no signature, never a stale one.
    let unsigned = json!({"audience": "public", "epoch": 0, "body": B64.encode(b"{\"v\":1,\"title\":\"Moved\"}"), "starts_ms": 10_000, "ends_ms": 20_000});
    assert!(s
        .put(&ana, &format!("/v1/events/{eid}"), unsigned)
        .await
        .0
        .is_success());
    let (_, got) = s.get(&ben, &format!("/v1/events/{eid}")).await;
    assert!(got.get("signature").is_none() && got.get("signed_by").is_none());
}

#[tokio::test]
async fn a_hide_is_a_verdict_signed_by_the_node_that_anyone_can_check() {
    let s = Server::new("verdicts");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = "a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9";
    let (st, _) = s
        .post(
            &ana,
            "/v1/segments",
            json!({"id": id, "name": "Hill", "sport": "run", "points": LINE}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);
    assert_eq!(
        s.get(&ben, &format!("/v1/verdicts/segment/{id}")).await.0,
        StatusCode::NOT_FOUND
    );

    s.state.set_hidden("segment", id, true).unwrap();
    assert_eq!(
        s.get(&ben, &format!("/v1/segments/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    let (st, v) = s.get(&ben, &format!("/v1/verdicts/segment/{id}")).await;
    assert_eq!(st, StatusCode::OK);
    let node = s.state.server_public();
    let check = |v: &Value| {
        let m = signed::verdict(
            "segment",
            id,
            v["hidden"].as_bool().unwrap(),
            v["version"].as_u64().unwrap(),
        );
        node.verify(
            signed::VERDICT_LABEL,
            &m,
            &B64.decode(v["signature"].as_str().unwrap()).unwrap(),
        )
        .is_ok()
    };
    assert!(check(&v) && v["hidden"] == true);
    assert_eq!(
        B64.decode(v["node"].as_str().unwrap()).unwrap(),
        node.fingerprint().to_vec()
    );
    // A flag flipped by hand would carry no such signature; showing it again is a newer verdict.
    let mut forged = v.clone();
    forged["hidden"] = json!(false);
    assert!(!check(&forged));
    s.state.set_hidden("segment", id, false).unwrap();
    let (_, shown) = s.get(&ben, &format!("/v1/verdicts/segment/{id}")).await;
    assert!(check(&shown) && shown["hidden"] == false);
    assert!(shown["version"].as_i64() > v["version"].as_i64());
    assert_eq!(
        s.get(&ben, &format!("/v1/segments/{id}")).await.0,
        StatusCode::OK
    );
    let _ = ana;
}

#[tokio::test]
async fn a_hidden_item_stays_hidden_when_it_is_deleted_and_made_again() {
    let s = Server::new("verdict-kept");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = "a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8";
    let seg = json!({"id": id, "name": "Hill", "sport": "run", "points": LINE});
    assert_eq!(
        s.post(&ana, "/v1/segments", seg.clone()).await.0,
        StatusCode::CREATED
    );
    s.state.set_hidden("segment", id, true).unwrap();
    assert!(s
        .delete(&ana, &format!("/v1/segments/{id}"))
        .await
        .0
        .is_success());
    assert_eq!(
        s.post(&ana, "/v1/segments", seg).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.get(&ben, &format!("/v1/segments/{id}")).await.0,
        StatusCode::NOT_FOUND,
        "still hidden"
    );
}
