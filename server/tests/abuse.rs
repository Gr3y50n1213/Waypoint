//! Limits that keep one person from filling the server: new accounts per address per day, and a
//! cap on what all accounts may keep together.

mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::json;
use waypoint_core::account::client;
use waypoint_core::signed;

#[tokio::test]
async fn one_address_may_make_only_so_many_accounts_a_day() {
    let s = Server::with("signups", |mut c| {
        c.signups_per_day = 2;
        c
    });
    s.person("ana").await;
    s.person("ben").await;
    let c1 = client::register_start(b"pw").unwrap();
    let (st, _) = s
        .call(
            Method::POST,
            "/v1/auth/register/start",
            Some(json!({"username": "cal", "message": B64.encode(&c1.message)})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::TOO_MANY_REQUESTS);
    // Signing in is not affected.
    let (st, _) = s.call(Method::GET, "/v1/manifest", None, None).await;
    assert_eq!(st, StatusCode::OK);
}

#[tokio::test]
async fn the_server_refuses_uploads_once_its_storage_is_full() {
    let s = Server::with("storage-cap", |mut c| {
        c.storage_total_bytes = 1_000;
        c
    });
    let a = s.person("ana").await;
    let blob = |n: usize| json!({"kind": "activity", "wrapped_key": B64.encode(b"key"), "data": B64.encode(vec![7u8; n]), "base_seq": 0});
    assert_eq!(
        s.put(&a, "/v1/blobs/0123456789abcdef0123456789abcdef", blob(600))
            .await
            .0,
        StatusCode::OK
    );
    let (st, _) = s
        .put(&a, "/v1/blobs/fedcba9876543210fedcba9876543210", blob(600))
        .await;
    assert_eq!(st, StatusCode::INSUFFICIENT_STORAGE);
}

#[tokio::test]
async fn one_account_cannot_fill_the_server_with_posts_or_messages() {
    let s = Server::with("written-cap", |mut c| {
        c.written_quota_bytes = 1_000;
        c
    });
    let a = s.person("ana").await;
    let post = |p: &Person, id: &str, n: usize| {
        let body = vec![b'x'; n];
        let sig = p
            .keys
            .sign(
                signed::POST_LABEL,
                &signed::post(id, "note", "public", 0, &body),
            )
            .unwrap();
        json!({"kind": "note", "audience": "public", "epoch": 0, "body": B64.encode(&body), "signature": B64.encode(&sig)})
    };
    let first = new_id();
    assert_eq!(
        s.put(&a, &format!("/v1/posts/{first}"), post(&a, &first, 600))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let second = new_id();
    let (st, _) = s
        .put(&a, &format!("/v1/posts/{second}"), post(&a, &second, 600))
        .await;
    assert_eq!(
        st,
        StatusCode::INSUFFICIENT_STORAGE,
        "the account's share is used up"
    );
    // Someone else still has their own room.
    let b = s.person("ben").await;
    let theirs = new_id();
    assert_eq!(
        s.put(&b, &format!("/v1/posts/{theirs}"), post(&b, &theirs, 600))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn an_oversized_signature_is_refused_before_any_work() {
    let s = Server::new("long-signature");
    let a = s.person("ana").await;
    let id = new_id();
    let req = json!({"kind": "note", "audience": "public", "epoch": 0, "body": B64.encode(b"hi"), "signature": B64.encode(vec![1u8; 200_000])});
    assert_eq!(
        s.put(&a, &format!("/v1/posts/{id}"), req).await.0,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn a_report_names_its_target_in_plain_id_characters_only() {
    let s = Server::new("report-id");
    let a = s.person("ana").await;
    let (st, _) = s
        .post(
            &a,
            "/v1/reports",
            json!({"kind": "post", "id": "abc\u{1b}]52;c;aGk=\u{7}", "reason": "spam"}),
        )
        .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    // The terminal never gets a raw control character from a report.
    assert_eq!(
        waypoint_server::safety::plain("a\u{1b}[31mb\u{202e}c"),
        "a\\u{1b}[31mb\\u{202e}c"
    );
}

#[tokio::test]
async fn names_lose_invisible_and_line_breaking_characters() {
    let s = Server::new("invisible-names");
    let a = s.person("ana").await;
    let (st, _) = s
        .put(
            &a,
            "/v1/profile",
            json!({"display_name": "An\u{2028}a\u{00ad}\u{3164}\u{e0041}", "bio": "", "public": true, "findable": false}),
        )
        .await;
    assert!(st.is_success(), "{st}");
    let (_, p) = s.get(&a, "/v1/profile").await;
    assert_eq!(p["display_name"], "Ana");
}

#[tokio::test]
async fn an_account_is_made_only_with_the_work_done_and_each_answer_makes_one() {
    let s = Server::with("signup-pow", |mut c| {
        c.signup_pow_bits = 10;
        c
    });
    // The usual way (the helper does the work, as the app does).
    s.person("ana").await;
    // The first step of making an account, then the last with `pow`.
    let start = |name: &'static str| {
        let s = &s;
        async move {
            let c1 = client::register_start(b"pw").unwrap();
            let (_, r1) = s
                .call(
                    Method::POST,
                    "/v1/auth/register/start",
                    Some(json!({"username": name, "message": B64.encode(&c1.message)})),
                    None,
                )
                .await;
            let c2 = c1
                .finish(
                    b"pw",
                    name.as_bytes(),
                    &B64.decode(r1["message"].as_str().unwrap()).unwrap(),
                )
                .unwrap();
            (name, B64.encode(&c2.message))
        }
    };
    let end = |(name, message): (&'static str, String), pow: serde_json::Value| {
        let s = &s;
        async move {
            s.call(
                Method::POST,
                "/v1/auth/register/finish",
                Some(json!({"username": name, "message": message, "pow": pow})),
                None,
            )
            .await
            .0
        }
    };
    let finish = |name: &'static str, pow: serde_json::Value| {
        let (start, end) = (&start, &end);
        async move { end(start(name).await, pow).await }
    };
    assert_eq!(
        finish("ben", serde_json::Value::Null).await,
        StatusCode::BAD_REQUEST,
        "no work, no account"
    );
    let (_, c) = s.call(Method::GET, "/v1/auth/pow", None, None).await;
    assert_eq!(c["bits"], 10);
    let challenge = B64.decode(c["challenge"].as_str().unwrap()).unwrap();
    let wrong = (0..)
        .find(|n| !waypoint_core::pow::check(&challenge, 10, *n))
        .unwrap();
    assert_eq!(
        finish("ben", json!({"challenge": c["challenge"], "nonce": wrong})).await,
        StatusCode::BAD_REQUEST
    );
    let good = json!({"challenge": c["challenge"], "nonce": waypoint_core::pow::solve(&challenge, 10).unwrap()});
    // A name taken between the first step and the last makes no account, so the answer stays
    // good for another name.
    let late = start("dan").await;
    s.person("dan").await;
    assert_eq!(end(late, good.clone()).await, StatusCode::CONFLICT);
    assert_eq!(finish("ben", good.clone()).await, StatusCode::CREATED);
    assert_eq!(
        finish("cal", good).await,
        StatusCode::BAD_REQUEST,
        "one answer, one account"
    );
}

#[tokio::test]
async fn a_new_account_posts_and_follows_a_little_less_in_its_first_days() {
    let s = Server::with("new-accounts", |mut c| {
        c.new_account_limits = true;
        c
    });
    let a = s.person("ana").await;
    let post = |p: &Person, id: &str| {
        let body = b"hello".to_vec();
        let sig = p
            .keys
            .sign(
                signed::POST_LABEL,
                &signed::post(id, "note", "public", 0, &body),
            )
            .unwrap();
        json!({"kind": "note", "audience": "public", "epoch": 0, "body": B64.encode(&body), "signature": B64.encode(&sig)})
    };
    let mut first = String::new();
    for i in 0..10 {
        let id = new_id();
        assert_eq!(
            s.put(&a, &format!("/v1/posts/{id}"), post(&a, &id)).await.0,
            StatusCode::NO_CONTENT,
            "post {i}"
        );
        if i == 0 {
            first = id;
        }
    }
    let id = new_id();
    let (st, _) = s.put(&a, &format!("/v1/posts/{id}"), post(&a, &id)).await;
    assert_eq!(
        st,
        StatusCode::TOO_MANY_REQUESTS,
        "the eleventh new post today"
    );
    // Changing a post already made is not a new one.
    assert_eq!(
        s.put(&a, &format!("/v1/posts/{first}"), post(&a, &first))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Someone else has their own day.
    let b = s.person("ben").await;
    let theirs = new_id();
    assert_eq!(
        s.put(&b, &format!("/v1/posts/{theirs}"), post(&b, &theirs))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Following: thirty new people a day. (After the first three days: young.rs tests.)
    let mut people = Vec::new();
    for i in 0..31 {
        people.push(s.person(&format!("runner{i}")).await);
    }
    for p in &people[..30] {
        assert_eq!(
            s.post(&a, &format!("/v1/follow/{}", p.name), json!({}))
                .await
                .0,
            StatusCode::OK
        );
    }
    assert_eq!(
        s.post(&a, &format!("/v1/follow/{}", people[30].name), json!({}))
            .await
            .0,
        StatusCode::TOO_MANY_REQUESTS
    );
    // Following someone already followed again is not a new follow.
    assert_eq!(
        s.post(&a, &format!("/v1/follow/{}", people[0].name), json!({}))
            .await
            .0,
        StatusCode::OK
    );
}

/// An upload that is turned down takes no room: sending refused ones again and again must not
/// make the server call itself full.
#[tokio::test]
async fn a_refused_upload_takes_none_of_the_servers_room() {
    let s = Server::with("storage-refused", |mut c| {
        c.storage_total_bytes = 1_000;
        c
    });
    let a = s.person("ana").await;
    let blob = |n: usize, base: i64| json!({"kind": "activity", "wrapped_key": B64.encode(b"key"), "data": B64.encode(vec![7u8; n]), "base_seq": base});
    for _ in 0..3 {
        // A version that is not there to be replaced: a conflict.
        let (st, _) = s
            .put(
                &a,
                "/v1/blobs/0123456789abcdef0123456789abcdef",
                blob(600, 9),
            )
            .await;
        assert_eq!(st, StatusCode::CONFLICT);
    }
    let (st, _) = s
        .put(
            &a,
            "/v1/blobs/fedcba9876543210fedcba9876543210",
            blob(600, 0),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
}
