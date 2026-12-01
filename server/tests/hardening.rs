//! Findings of the whole-system review (2026-11-16): a taken session cannot be turned into a
//! fresh one, and one account cannot flood another with notifications.

mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::json;
use waypoint_core::signed;

fn recovery() -> serde_json::Value {
    json!({"bundle": B64.encode([7u8; 64]), "check": B64.encode([9u8; 32])})
}

#[tokio::test]
async fn a_stale_session_cannot_replace_the_recovery_key_bundle_or_passkeys() {
    // Every session counts as stale here, as a taken token would be after five minutes.
    let s = Server::with("stale", |mut c| {
        c.fresh_login_ms = 0;
        c
    });
    let ana = s.person("ana").await;
    // A new account's first recovery key, saved after it was written down, is allowed.
    assert_eq!(
        s.put(&ana, "/v1/me/recovery", recovery()).await.0,
        StatusCode::NO_CONTENT
    );
    // Replacing it is not: that would let a taken session reset the password later.
    assert_eq!(
        s.put(&ana, "/v1/me/recovery", recovery()).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.put(
            &ana,
            "/v1/me/key-bundle",
            json!({"bundle": B64.encode([1u8; 64])})
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    // Nor can it add or remove a passkey (which would sign in as fresh later).
    assert_eq!(
        s.post(&ana, "/v1/passkeys/options", json!({})).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.call(Method::DELETE, "/v1/passkeys/abc", None, Some(&ana.token))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn cheering_on_and_off_tells_the_poster_once() {
    let s = Server::new("toggle");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = new_id();
    let body = b"morning run".to_vec();
    let sig = ana
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&id, "note", "public", 0, &body),
        )
        .unwrap();
    let post = json!({"kind": "note", "audience": "public", "epoch": 0, "body": B64.encode(&body), "signature": B64.encode(&sig)});
    assert_eq!(
        s.put(&ana, &format!("/v1/posts/{id}"), post).await.0,
        StatusCode::NO_CONTENT
    );
    for _ in 0..5 {
        s.post(&ben, &format!("/v1/posts/{id}/cheer"), json!({}))
            .await;
        s.call(
            Method::DELETE,
            &format!("/v1/posts/{id}/cheer"),
            None,
            Some(&ben.token),
        )
        .await;
    }
    let (_, notes) = s.get(&ana, "/v1/notifications").await;
    let cheers = notes.to_string().matches("\"cheer\"").count();
    assert_eq!(cheers, 1, "{notes}");
}
