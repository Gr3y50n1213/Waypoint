//! The owner's page: only on this computer, only with its token; counts and what the system did,
//! never who reported whom (ADR 0029); invite codes that work at sign-up.

mod common;

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use common::*;
use http_body_util::BodyExt;
use serde_json::json;
use tower::ServiceExt;
use waypoint_core::signed;
use waypoint_server::admin_web;

async fn get(app: &axum::Router, path: &str, host: &str) -> (StatusCode, String) {
    let req = Request::builder()
        .method(Method::GET)
        .uri(path)
        .header(header::HOST, host)
        .body(Body::empty())
        .unwrap();
    let resp = app.clone().oneshot(req).await.unwrap();
    let st = resp.status();
    (
        st,
        String::from_utf8(
            resp.into_body()
                .collect()
                .await
                .unwrap()
                .to_bytes()
                .to_vec(),
        )
        .unwrap(),
    )
}

async fn post_form(app: &axum::Router, form: &str) -> (StatusCode, String) {
    let req = Request::builder()
        .method(Method::POST)
        .uri("/act")
        .header(header::HOST, "127.0.0.1:8788")
        .header(header::CONTENT_TYPE, "application/x-www-form-urlencoded")
        .body(Body::from(form.to_string()))
        .unwrap();
    let resp = app.clone().oneshot(req).await.unwrap();
    let st = resp.status();
    let to = resp
        .headers()
        .get(header::LOCATION)
        .map(|l| l.to_str().unwrap().to_string())
        .unwrap_or_default();
    (st, to)
}

#[tokio::test]
async fn only_this_computer_with_the_token_sees_the_page() {
    let s = Server::new("admin-access");
    let token = admin_web::token(&s.dir).unwrap();
    assert_eq!(
        admin_web::token(&s.dir).unwrap(),
        token,
        "made once, then kept"
    );
    let app = admin_web::router(s.state.clone(), token.clone());
    assert_eq!(
        get(&app, "/", "127.0.0.1:8788").await.0,
        StatusCode::FORBIDDEN,
        "no token"
    );
    assert_eq!(
        get(
            &app,
            "/?t=00000000000000000000000000000000",
            "127.0.0.1:8788"
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        get(&app, &format!("/?t={token}"), "waypoint.example.org")
            .await
            .0,
        StatusCode::FORBIDDEN,
        "not by another name"
    );
    let (st, html) = get(&app, &format!("/?t={token}"), "localhost:8788").await;
    assert_eq!(st, StatusCode::OK);
    assert!(html.contains("No reports."));
    let (st, _) = post_form(&app, "t=wrong&action=invite").await;
    assert_eq!(st, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn the_page_shows_counts_and_actions_never_who_reported_or_what_was_said() {
    let s = Server::new("admin-reports");
    let owner = s.person("troll").await;
    let reporter = s.person("rae").await;
    // A public post, then a report about it with what the reporter saw.
    let id = new_id();
    let body = br#"{"text":"<b>spam</b>"}"#;
    let sig = owner
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&id, "note", "public", 0, body),
        )
        .unwrap();
    let (st, _) = s.put(&owner, &format!("/v1/posts/{id}"), json!({"kind": "note", "audience": "public", "epoch": 0, "body": b64(body), "signature": b64(&sig)})).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, _) = s.post(&reporter, "/v1/reports", json!({"kind": "post", "id": id, "reason": "Spam, says rae", "code": "spam", "revealed": b64(b"<b>spam</b>")})).await;
    assert_eq!(st, StatusCode::CREATED);

    let token = admin_web::token(&s.dir).unwrap();
    let app = admin_web::router(s.state.clone(), token.clone());
    let (_, html) = get(&app, &format!("/?t={token}"), "127.0.0.1:8788").await;
    assert!(html.contains("1 open, 0 settled"), "{html}");
    assert!(html.contains("post · spam"));
    assert!(!html.contains("rae"), "never who reported");
    assert!(!html.contains("troll"), "nor who was reported");
    assert!(
        !html.contains("&lt;b&gt;") && !html.contains("<b>spam</b>") && !html.contains("says"),
        "nor any text"
    );
    assert!(!html.contains(&id), "nor which item");
    assert!(
        !html.contains("name=\"report\""),
        "no buttons to judge a report"
    );

    // The command line suspends (for a legal order); the page lists it and can lift it.
    s.state
        .with_db(|db| waypoint_server::safety::set_suspended(db, "troll", true))
        .unwrap();
    let (_, html) = get(&app, &format!("/?t={token}"), "127.0.0.1:8788").await;
    assert!(html.contains("Suspended accounts (1)"));
    let (_, to) = post_form(&app, &format!("t={token}&action=unsuspend&user=troll")).await;
    assert!(to.contains("no%20longer%20suspended"), "{to}");
    let (_, html) = get(&app, &format!("/?t={token}"), "127.0.0.1:8788").await;
    assert!(html.contains("Suspended accounts (0)"));
    // Judging buttons are gone from the page's actions too.
    let (_, to) = post_form(&app, &format!("t={token}&action=hide&kind=post&id={id}")).await;
    assert!(to.contains("unknown"));
    assert_eq!(
        s.get(&reporter, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn invite_codes_made_on_the_page_let_one_person_join() {
    let s = Server::with("admin-invite", |mut c| {
        c.registration = "invite".into();
        c
    });
    let (_, m) = s.call(Method::GET, "/v1/manifest", None, None).await;
    assert_eq!(
        m["registration"], "invite",
        "the app can tell that a code is needed"
    );
    let token = admin_web::token(&s.dir).unwrap();
    let app = admin_web::router(s.state.clone(), token.clone());
    let (_, to) = post_form(&app, &format!("t={token}&action=invite&count=2&days=7")).await;
    let codes = to
        .split("codes=")
        .nth(1)
        .unwrap()
        .replace("%2C", ",")
        .replace("%2D", "-");
    let first = codes.split(',').next().unwrap().to_string();
    assert_eq!(first.len(), 14);
    let pw = b"pw";
    let c1 = waypoint_core::account::client::register_start(pw).unwrap();
    let (st, _) = s
        .call(
            Method::POST,
            "/v1/auth/register/start",
            Some(json!({"username": "newbie", "message": b64(&c1.message)})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::FORBIDDEN, "no code, no account");
    let (st, _) = s
        .call(
            Method::POST,
            "/v1/auth/register/start",
            Some(json!({"username": "newbie", "message": b64(&c1.message), "invite": first})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::OK);
}
