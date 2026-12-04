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

/// Without a session nobody can make the server read an upload: the sign-in is asked first, so
/// even a body that cannot be read is answered "not signed in".
#[tokio::test]
async fn upload_routes_ask_for_the_sign_in_before_they_read_anything() {
    use axum::body::Body;
    use axum::http::Request;
    use tower::ServiceExt;
    let s = Server::new("signin-first");
    let id = "0123456789abcdef0123456789abcdef";
    let routes: Vec<(Method, String)> = vec![
        (Method::PUT, "/v1/profile".into()),
        (Method::PUT, "/v1/profile/counts".into()),
        (Method::PUT, "/v1/profile/photo/avatar".into()),
        (Method::PUT, "/v1/profile/locked-bio".into()),
        (Method::PUT, "/v1/profile/medals".into()),
        (Method::PUT, "/v1/profile/locked-medals".into()),
        (Method::PUT, "/v1/profile/badge".into()),
        (Method::PUT, "/v1/me/identity".into()),
        (Method::PUT, "/v1/me/email".into()),
        (Method::POST, "/v1/me/email/verify".into()),
        (Method::PUT, format!("/v1/posts/{id}")),
        (Method::POST, "/v1/segments".into()),
        (Method::PUT, format!("/v1/segments/{id}/efforts/{id}")),
        (Method::PUT, format!("/v1/routes/{id}")),
        (Method::POST, "/v1/challenges".into()),
        (Method::PUT, format!("/v1/challenges/{id}/entry")),
    ];
    for (method, path) in routes {
        let req = Request::builder()
            .method(method.clone())
            .uri(&path)
            .header("content-type", "application/json")
            .body(Body::from("not json"))
            .unwrap();
        let st = s.app.clone().oneshot(req).await.unwrap().status();
        assert_eq!(st, StatusCode::UNAUTHORIZED, "{method} {path}");
    }
}

/// "Download my data" builds the whole file in memory, so each account gets only so many an hour.
#[tokio::test]
async fn the_data_download_is_limited_for_each_account() {
    let s = Server::new("export-limit");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    for _ in 0..10 {
        assert_eq!(s.get(&ana, "/v1/me/export").await.0, StatusCode::OK);
    }
    assert_eq!(
        s.get(&ana, "/v1/me/export").await.0,
        StatusCode::TOO_MANY_REQUESTS
    );
    assert_eq!(
        s.get(&ben, "/v1/me/export").await.0,
        StatusCode::OK,
        "another account has its own"
    );
}

/// Starting a sign-in needs no account and is kept until it is used or runs out, with a ceiling
/// for everyone together: one address may start only so many, so it cannot take all of it.
#[tokio::test]
async fn one_address_may_start_only_so_many_sign_ins_an_hour() {
    let s = Server::with("starts", |mut c| {
        c.public_url = Some("https://waypoint.example.org".into());
        c
    });
    let device = json!({"account_id": "0123456789abcdef", "device": B64.encode([1u8; 32])});
    for (path, body) in [
        ("/v1/auth/device/start", Some(device)),
        ("/v1/passkeys/login/start", None),
    ] {
        for _ in 0..300 {
            let (st, _) = s.call(Method::POST, path, body.clone(), None).await;
            assert_eq!(st, StatusCode::OK, "{path}");
        }
        let (st, _) = s.call(Method::POST, path, body.clone(), None).await;
        assert_eq!(st, StatusCode::TOO_MANY_REQUESTS, "{path}");
    }
}
