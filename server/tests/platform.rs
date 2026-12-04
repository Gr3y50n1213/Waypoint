//! Segments, leaderboards, routes and challenges; push; email; reports, invites and suspension;
//! export; and that deleting an account takes everything of it.

mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use waypoint_core::account::client;
use waypoint_core::signed;

fn line() -> Vec<[f64; 2]> {
    // About 1.1 km north from the simulated start point (Paris), never a real place of the
    // user's.
    vec![[48.6059, 2.0167], [48.6109, 2.0167], [48.6159, 2.0167]]
}

fn effort(p: &Person, seg: &str, id: &str, ms: u64, day: &str) -> Value {
    let sig = p
        .keys
        .sign(signed::EFFORT_LABEL, &signed::effort(id, seg, ms, day))
        .unwrap();
    json!({"elapsed_ms": ms, "day": day, "display_name": p.name, "signature": b64(&sig)})
}

#[tokio::test]
async fn segments_efforts_and_leaderboards() {
    let s = Server::new("segments");
    let a = s.person("ada").await;
    let b = s.person("bob").await;
    let c = s.person("cal").await;
    let seg = new_id();
    assert_eq!(
        s.post(
            &a,
            "/v1/segments",
            json!({"id": seg, "name": "River climb", "sport": "run", "points": line()})
        )
        .await
        .0,
        StatusCode::CREATED
    );
    assert_eq!(s.post(&a, "/v1/segments", json!({"id": new_id(), "name": "Tiny", "sport": "run", "points": [[48.6059, 2.0167], [48.6060, 2.0167]]})).await.0, StatusCode::BAD_REQUEST, "too short");
    let (_, found) = s.get(&b, "/v1/segments?bbox=48.60,2.01,48.62,2.03").await;
    assert_eq!(found["segments"][0]["id"], seg);
    assert!((found["segments"][0]["distance_m"].as_f64().unwrap() - 1112.0).abs() < 10.0);
    assert!(
        s.get(&b, "/v1/segments?bbox=40,10,41,11").await.1["segments"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        s.get(&b, "/v1/segments?bbox=0,0,10,10").await.0,
        StatusCode::BAD_REQUEST,
        "area too large"
    );

    let today = "2026-11-03";
    for (p, ms) in [(&a, 300_000u64), (&b, 280_000), (&c, 320_000)] {
        let id = new_id();
        assert_eq!(
            s.put(
                p,
                &format!("/v1/segments/{seg}/efforts/{id}"),
                effort(p, &seg, &id, ms, today)
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
    }
    // A slower second effort does not change a best; a faster one does.
    let slow = new_id();
    s.put(
        &a,
        &format!("/v1/segments/{seg}/efforts/{slow}"),
        effort(&a, &seg, &slow, 400_000, today),
    )
    .await;
    let (_, board) = s.get(&a, &format!("/v1/segments/{seg}/leaderboard")).await;
    let order: Vec<&str> = board["rows"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["display_name"].as_str().unwrap())
        .collect();
    assert_eq!(order, ["bob", "ada", "cal"]);
    assert_eq!(board["rows"][1]["mine"], true);
    // An unbelievable time is refused; so is someone else's signature.
    let fast = new_id();
    assert_eq!(
        s.put(
            &a,
            &format!("/v1/segments/{seg}/efforts/{fast}"),
            effort(&a, &seg, &fast, 60_000, today)
        )
        .await
        .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let forged = new_id();
    assert_eq!(
        s.put(
            &a,
            &format!("/v1/segments/{seg}/efforts/{forged}"),
            effort(&b, &seg, &forged, 290_000, today)
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    // Five brand-new accounts cannot take someone's time off the board: only reports, weighed
    // by how long members have been here (moderation.rs), can. The old unweighed "flag" address
    // is gone.
    let bobs = board["rows"][0]["effort_id"].as_str().unwrap().to_string();
    for i in 0..5 {
        let crowd = s.person(&format!("flag{i}")).await;
        assert_eq!(
            s.post(&crowd, &format!("/v1/efforts/{bobs}/flag"), json!({}))
                .await
                .0,
            StatusCode::NOT_FOUND
        );
        assert_eq!(
            s.post(
                &crowd,
                "/v1/reports",
                json!({"kind": "effort", "id": bobs, "code": "other"})
            )
            .await
            .0,
            StatusCode::CREATED
        );
    }
    let (_, board) = s.get(&a, &format!("/v1/segments/{seg}/leaderboard")).await;
    assert_eq!(
        board["rows"][0]["display_name"], "bob",
        "new accounts alone hide nothing"
    );
    // Its maker cannot delete a segment others have used.
    assert_eq!(
        s.delete(&a, &format!("/v1/segments/{seg}")).await.0,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn nobody_can_delete_or_withdraw_what_another_account_made() {
    let s = Server::new("ownership");
    let a = s.person("ana").await;
    let b = s.person("ben").await;
    // A segment with no efforts: only its maker may delete it.
    let seg = new_id();
    assert_eq!(
        s.post(
            &a,
            "/v1/segments",
            json!({"id": seg, "name": "Hill", "sport": "run", "points": line()})
        )
        .await
        .0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.delete(&b, &format!("/v1/segments/{seg}")).await.0,
        StatusCode::NOT_FOUND,
        "refused without saying it exists"
    );
    assert_eq!(
        s.get(&b, &format!("/v1/segments/{seg}")).await.0,
        StatusCode::OK,
        "still there"
    );
    // An effort: only its owner may withdraw it.
    let eff = new_id();
    assert_eq!(
        s.put(
            &a,
            &format!("/v1/segments/{seg}/efforts/{eff}"),
            effort(&a, &seg, &eff, 300_000, "2026-11-03")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.delete(&b, &format!("/v1/segments/{seg}/efforts/{eff}"))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let (_, board) = s.get(&b, &format!("/v1/segments/{seg}/leaderboard")).await;
    assert_eq!(
        board["rows"].as_array().unwrap().len(),
        1,
        "the effort stays"
    );
    // A public route: only its owner may withdraw it.
    let rid = new_id();
    let route = json!({"name": "Loop", "sport": "run", "body": b64(b"<gpx/>"), "points": line()});
    assert_eq!(
        s.put(&a, &format!("/v1/routes/{rid}"), route).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.delete(&b, &format!("/v1/routes/{rid}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&b, &format!("/v1/routes/{rid}")).await.0,
        StatusCode::OK,
        "still there"
    );
    // A public event of one person: nobody else may change or cancel it.
    let ev = new_id();
    let now = 1_900_000_000_000i64;
    let body = json!({"audience": "public", "body": b64(b"meet up"), "starts_ms": now, "ends_ms": now + 3_600_000});
    assert_eq!(
        s.put(&a, &format!("/v1/events/{ev}"), body.clone()).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(&b, &format!("/v1/events/{ev}"), body).await.0,
        StatusCode::CONFLICT,
        "another account's event cannot be overwritten"
    );
    assert_eq!(
        s.delete(&b, &format!("/v1/events/{ev}")).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.get(&a, &format!("/v1/events/{ev}")).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn public_routes_and_challenges() {
    let s = Server::new("routes");
    let a = s.person("dan").await;
    let b = s.person("eve").await;
    let rid = new_id();
    let route =
        json!({"name": "Bridge loop", "sport": "ride", "body": b64(b"<gpx/>"), "points": line()});
    assert_eq!(
        s.put(&a, &format!("/v1/routes/{rid}"), route.clone())
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(&b, &format!("/v1/routes/{rid}"), route).await.0,
        StatusCode::CONFLICT
    );
    let (_, found) = s.get(&b, "/v1/routes?bbox=48.60,2.01,48.62,2.03").await;
    assert_eq!(found["routes"][0]["name"], "Bridge loop");
    assert!(
        found["routes"][0].get("body").is_none(),
        "listing is light; the route comes on request"
    );
    let bbox = found["routes"][0]["bbox"]
        .as_array()
        .expect("the area comes with the listing");
    assert_eq!(bbox.len(), 4);
    assert!(bbox[0].as_f64() <= bbox[2].as_f64() && bbox[1].as_f64() <= bbox[3].as_f64());
    assert_eq!(
        unb64(&s.get(&b, &format!("/v1/routes/{rid}")).await.1["body"]),
        b"<gpx/>"
    );
    s.post(&a, "/v1/blocks/eve", json!({})).await;
    assert_eq!(
        s.get(&b, &format!("/v1/routes/{rid}")).await.0,
        StatusCode::NOT_FOUND
    );

    let cid = new_id();
    let now = 1_900_000_000_000i64;
    let ch = json!({"id": cid, "title": "100 km in November", "kind": "distance", "sport": "run", "target": 100_000, "starts_ms": now - 1000, "ends_ms": now + 86_400_000 * 30});
    assert_eq!(
        s.post(&a, "/v1/challenges", ch).await.0,
        StatusCode::CREATED
    );
    let entry = |p: &Person, v: u64| {
        let sig = p
            .keys
            .sign(signed::ENTRY_LABEL, &signed::challenge_entry(&cid, v, 5))
            .unwrap();
        json!({"display_name": p.name, "value": v, "updated_ms": 5, "signature": b64(&sig)})
    };
    let c = s.person("fay").await;
    assert_eq!(
        s.put(
            &c,
            &format!("/v1/challenges/{cid}/entry"),
            entry(&c, 120_000)
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(
            &a,
            &format!("/v1/challenges/{cid}/entry"),
            entry(&a, 40_000)
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(
            &a,
            &format!("/v1/challenges/{cid}/entry"),
            entry(&c, 40_000)
        )
        .await
        .0,
        StatusCode::BAD_REQUEST,
        "signed by someone else"
    );
    let (_, st) = s.get(&a, &format!("/v1/challenges/{cid}/standings")).await;
    assert_eq!(st["rows"][0]["display_name"], "fay");
    assert_eq!(st["rows"][0]["done"], true);
    assert_eq!(st["rows"][1]["mine"], true);
    assert_eq!(
        s.get(&a, &format!("/v1/challenges/{cid}")).await.1["entrants"],
        2
    );
}

/// A stand-in push server that counts what it receives.
#[tokio::test]
async fn the_server_knows_every_sport_in_the_table() {
    // Stage 5, WP10: segments, public routes and challenges take the 39 sports by their keys,
    // but only where the sport makes sense: no segment or route for a sport that covers no
    // ground, and nothing for "other" or a made-up key.
    let s = Server::new("sports");
    let a = s.person("fay").await;
    let seg = |sport: &str| json!({"id": new_id(), "name": "Lake stretch", "sport": sport, "points": line()});
    assert_eq!(
        s.post(&a, "/v1/segments", seg("kayak")).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.post(&a, "/v1/segments", seg("wheelchair")).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.post(&a, "/v1/segments", seg("run")).await.0,
        StatusCode::CREATED,
        "the first sports still work"
    );
    assert_eq!(
        s.post(&a, "/v1/segments", seg("strength")).await.0,
        StatusCode::BAD_REQUEST,
        "no ground covered"
    );
    assert_eq!(
        s.post(&a, "/v1/segments", seg("other")).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.post(&a, "/v1/segments", seg("teleport")).await.0,
        StatusCode::BAD_REQUEST
    );

    let route = |sport: &str| json!({"name": "Ridge", "sport": sport, "body": b64(b"<gpx/>"), "points": line()});
    assert_eq!(
        s.put(&a, &format!("/v1/routes/{}", new_id()), route("snowshoe"))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(&a, &format!("/v1/routes/{}", new_id()), route("yoga"))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );

    let now = 1_900_000_000_000i64;
    let ch = |sport: &str| json!({"id": new_id(), "title": "Ten sessions", "kind": "count", "sport": sport, "target": 10, "starts_ms": now - 1000, "ends_ms": now + 86_400_000});
    assert_eq!(
        s.post(&a, "/v1/challenges", ch("rowing")).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.post(&a, "/v1/challenges", ch("strength")).await.0,
        StatusCode::CREATED,
        "a count works for any sport"
    );
    assert_eq!(
        s.post(&a, "/v1/challenges", ch("other")).await.0,
        StatusCode::BAD_REQUEST
    );
}

async fn push_server() -> (String, Arc<AtomicUsize>) {
    let hits = Arc::new(AtomicUsize::new(0));
    let h = hits.clone();
    let app = axum::Router::new().route(
        "/up/{token}",
        axum::routing::post(move |body: String| {
            let h = h.clone();
            async move {
                assert_eq!(body, "ping", "a push carries no content");
                h.fetch_add(1, Ordering::SeqCst);
                "ok"
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (format!("http://{addr}/up/abc"), hits)
}

#[tokio::test]
async fn a_notification_wakes_the_phone_with_an_empty_push_coalesced() {
    let s = Server::new("push");
    waypoint_server::push::start(s.state.clone());
    let owner = s.person("gus").await;
    let fan = s.person("hal").await;
    s.profile(&owner, true).await;
    let (endpoint, hits) = push_server().await;
    assert_eq!(
        s.put(
            &owner,
            "/v1/push",
            json!({"kind": "unifiedpush", "endpoint": endpoint})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(s.get(&owner, "/v1/push").await.1["registered"], true);
    assert_eq!(
        s.put(
            &owner,
            "/v1/push",
            json!({"kind": "relay", "endpoint": "token"})
        )
        .await
        .0,
        StatusCode::SERVICE_UNAVAILABLE,
        "no relay set up"
    );
    assert_eq!(
        s.put(
            &owner,
            "/v1/push",
            json!({"kind": "carrier-pigeon", "endpoint": "x"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );

    // Two things happen at once: one ping.
    s.follow(&fan, &owner).await;
    let id = new_id();
    let sig = owner
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&id, "note", "public", 0, b"x"),
        )
        .unwrap();
    s.put(
        &owner,
        &format!("/v1/posts/{id}"),
        json!({"kind": "note", "audience": "public", "body": b64(b"x"), "signature": b64(&sig)}),
    )
    .await;
    s.post(&fan, &format!("/v1/posts/{id}/cheer"), json!({}))
        .await;
    for _ in 0..40 {
        if hits.load(Ordering::SeqCst) > 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(150)).await;
    }
    tokio::time::sleep(std::time::Duration::from_millis(2500)).await;
    assert_eq!(hits.load(Ordering::SeqCst), 1, "coalesced into one ping");
    // Unregistering stops it.
    assert_eq!(s.delete(&owner, "/v1/push").await.0, StatusCode::NO_CONTENT);
    assert_eq!(s.get(&owner, "/v1/push").await.1["registered"], false);
}

#[tokio::test]
async fn push_addresses_on_private_networks_are_refused_by_a_real_server() {
    let s = Server::with("push2", |c| waypoint_server::Config {
        allow_private_push: false,
        ..c
    });
    let p = s.person("ivy").await;
    for bad in [
        "http://push.example.org/x",
        "https://127.0.0.1/x",
        "https://localhost/x",
        "https://10.0.0.1/x",
    ] {
        assert_eq!(
            s.put(
                &p,
                "/v1/push",
                json!({"kind": "unifiedpush", "endpoint": bad})
            )
            .await
            .0,
            StatusCode::BAD_REQUEST,
            "{bad}"
        );
    }
}

#[tokio::test]
async fn email_is_confirmed_with_a_code_and_off_when_not_set_up() {
    let off = Server::new("mailoff");
    let p = off.person("jon").await;
    assert_eq!(off.get(&p, "/v1/me/email").await.1["available"], false);
    assert_eq!(
        off.put(&p, "/v1/me/email", json!({"email": "jon@example.org"}))
            .await
            .0,
        StatusCode::SERVICE_UNAVAILABLE
    );

    let s = Server::with("mail", |c| waypoint_server::Config {
        smtp_url: Some("test:outbox".into()),
        mail_from: Some("Waypoint <noreply@example.org>".into()),
        ..c
    });
    let p = s.person("kay").await;
    assert_eq!(
        s.put(&p, "/v1/me/email", json!({"email": "not an address"}))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.put(&p, "/v1/me/email", json!({"email": " Kay@Example.org "}))
            .await
            .0,
        StatusCode::ACCEPTED
    );
    let mail = s.state.outbox.lock().unwrap().last().cloned().unwrap();
    assert_eq!(mail.0, "kay@example.org");
    let code: String = mail
        .1
        .split_whitespace()
        .find(|w| {
            w.trim_end_matches('.').len() == 6
                && w.trim_end_matches('.').bytes().all(|b| b.is_ascii_digit())
        })
        .unwrap()
        .trim_end_matches('.')
        .into();
    assert_eq!(s.get(&p, "/v1/me/email").await.1["verified"], false);
    assert_eq!(
        s.post(&p, "/v1/me/email/verify", json!({"code": "000000"}))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.post(&p, "/v1/me/email/verify", json!({"code": code}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (_, st) = s.get(&p, "/v1/me/email").await;
    assert_eq!(
        (st["email"].as_str(), st["verified"].as_bool()),
        (Some("kay@example.org"), Some(true))
    );
    // Codes are limited per hour.
    for _ in 0..4 {
        s.put(&p, "/v1/me/email", json!({"email": "kay@example.org"}))
            .await;
    }
    assert_eq!(
        s.put(&p, "/v1/me/email", json!({"email": "kay@example.org"}))
            .await
            .0,
        StatusCode::TOO_MANY_REQUESTS
    );
    assert_eq!(s.delete(&p, "/v1/me/email").await.0, StatusCode::NO_CONTENT);
}

async fn register_with_invite(s: &Server, name: &str, invite: Option<&str>) -> StatusCode {
    let pw = b"pw";
    let c1 = client::register_start(pw).unwrap();
    let (st, r1) = s
        .call(
            Method::POST,
            "/v1/auth/register/start",
            Some(json!({"username": name, "message": B64.encode(&c1.message), "invite": invite})),
            None,
        )
        .await;
    if st != StatusCode::OK {
        return st;
    }
    let c2 = c1
        .finish(
            pw,
            name.as_bytes(),
            &B64.decode(r1["message"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
    s.call(
        Method::POST,
        "/v1/auth/register/finish",
        Some(json!({"username": name, "message": B64.encode(&c2.message), "invite": invite})),
        None,
    )
    .await
    .0
}

#[tokio::test]
async fn invitation_only_registration() {
    let s = Server::with("invite", |c| waypoint_server::Config {
        registration: "invite".into(),
        ..c
    });
    let codes = s
        .state
        .with_db(|db| waypoint_server::safety::make_invites(db, 2, 7))
        .unwrap();
    assert_eq!(
        register_with_invite(&s, "lyn", None).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        register_with_invite(&s, "lyn", Some("AAAA-BBBB-CCCC")).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        register_with_invite(&s, "lyn", Some(&codes[0].to_lowercase())).await,
        StatusCode::CREATED,
        "case does not matter"
    );
    assert_eq!(
        register_with_invite(&s, "mia", Some(&codes[0])).await,
        StatusCode::FORBIDDEN,
        "each code works once"
    );
    assert_eq!(
        register_with_invite(&s, "mia", Some(&codes[1])).await,
        StatusCode::CREATED
    );
}

#[tokio::test]
async fn reports_hiding_and_suspension() {
    let s = Server::new("safety");
    let a = s.person("nat").await;
    let b = s.person("ozzy").await;
    let id = new_id();
    let sig = b
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&id, "note", "public", 0, b"spam"),
        )
        .unwrap();
    s.put(
        &b,
        &format!("/v1/posts/{id}"),
        json!({"kind": "note", "audience": "public", "body": b64(b"spam"), "signature": b64(&sig)}),
    )
    .await;
    assert_eq!(
        s.post(
            &a,
            "/v1/reports",
            json!({"kind": "post", "id": id, "reason": "Spam"})
        )
        .await
        .0,
        StatusCode::CREATED
    );
    assert_eq!(s.post(&a, "/v1/reports", json!({"kind": "message", "id": "m1", "reason": "Threats", "revealed": b64(b"what they wrote")})).await.0, StatusCode::CREATED);
    assert_eq!(
        s.post(
            &a,
            "/v1/reports",
            json!({"kind": "planet", "id": "x", "reason": "?"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    // What the reporter typed is not kept (safety review M7), and neither is content an older
    // app sends as "revealed": nobody reads reports (ADR 0029), so it would only sit there
    // readable (goals check 2026-11-25). The owner sees only counts.
    let (typed, revealed): (i64, i64) = s
        .state
        .with_db(|db| {
            db.conn().query_row(
                "SELECT SUM(reason != ''), SUM(revealed IS NOT NULL) FROM reports",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
        })
        .unwrap();
    assert_eq!((typed, revealed), (0, 0));
    let counts = s
        .state
        .with_db(waypoint_server::safety::report_counts)
        .unwrap();
    assert_eq!(counts.iter().map(|c| c.2).sum::<i64>(), 2);

    // The host hides the post: nobody but its owner sees it.
    s.state.set_hidden("post", &id, true).unwrap();
    assert_eq!(
        s.get(&a, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&b, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK
    );

    // Suspension ends the sessions. A new sign-in is an appeal-only session (safety review M6).
    s.state
        .with_db(|db| waypoint_server::safety::set_suspended(db, "ozzy", true))
        .unwrap();
    assert_eq!(s.get(&b, "/v1/profile").await.0, StatusCode::UNAUTHORIZED);
    let l1 = client::login_start(b"pw").unwrap();
    let (_, o) = s
        .call(
            Method::POST,
            "/v1/auth/login/start",
            Some(json!({"username": "ozzy", "message": B64.encode(&l1.message)})),
            None,
        )
        .await;
    let done = l1
        .finish(
            b"pw",
            b"ozzy",
            &B64.decode(o["message"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
    let (st, r) = s
        .call(
            Method::POST,
            "/v1/auth/login/finish",
            Some(json!({"login_id": o["login_id"], "message": B64.encode(&done.message)})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(r["suspended"], true, "the app shows the appeal-only screen");
    let token = r["session_token"].as_str().unwrap().to_string();
    let call = |m: Method, path: &'static str| s.call(m, path, None, Some(&token));
    // What it may do: who it is, its standing, notices, its data, its backups, sign out, delete.
    let (st, me) = call(Method::GET, "/v1/me").await;
    assert_eq!(
        (st, me["suspended"].as_bool()),
        (StatusCode::OK, Some(true))
    );
    for path in [
        "/v1/me/standing",
        "/v1/notifications",
        "/v1/me/export",
        "/v1/blobs",
    ] {
        assert_eq!(call(Method::GET, path).await.0, StatusCode::OK, "{path}");
    }
    // Everything else: the same refusal.
    for (m, path) in [
        (Method::GET, "/v1/profile"),
        (Method::GET, "/v1/conversations"),
        (Method::GET, "/v1/devices"),
        (Method::GET, "/v1/following"),
    ] {
        let (st, e) = call(m, path).await;
        assert_eq!(st, StatusCode::FORBIDDEN, "{path}");
        assert_eq!(e["error"], "this account is suspended", "{path}");
    }
    let (st, _) = s.call(Method::PUT, &format!("/v1/posts/{}", new_id()), Some(json!({"kind": "note", "audience": "public", "body": b64(b"x"), "signature": b64(&[0u8; 64])})), Some(&token)).await;
    assert_eq!(st, StatusCode::FORBIDDEN);
    // It may delete the account (a fresh password sign-in).
    assert_eq!(
        call(Method::DELETE, "/v1/me").await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(Method::GET, "/v1/me").await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn the_export_holds_the_account_s_data_and_deletion_removes_all_of_it() {
    let s = Server::new("export");
    let me = s.person("pia").await;
    let friend = s.person("ray").await;
    s.profile(&me, true).await;
    s.profile(&friend, true).await;
    s.follow(&me, &friend).await;
    s.follow(&friend, &me).await;
    let pid = new_id();
    let sig = me
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&pid, "note", "public", 0, b"hello"),
        )
        .unwrap();
    s.put(&me, &format!("/v1/posts/{pid}"), json!({"kind": "note", "audience": "public", "body": b64(b"hello"), "signature": b64(&sig)})).await;
    let fpid = new_id();
    let fsig = friend
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&fpid, "note", "public", 0, b"theirs"),
        )
        .unwrap();
    s.put(&friend, &format!("/v1/posts/{fpid}"), json!({"kind": "note", "audience": "public", "body": b64(b"theirs"), "signature": b64(&fsig)})).await;
    s.post(&me, &format!("/v1/posts/{fpid}/cheer"), json!({}))
        .await;
    let cid = new_id();
    let csig = me
        .keys
        .sign(
            signed::COMMENT_LABEL,
            &signed::comment(&cid, &fpid, 0, b"great"),
        )
        .unwrap();
    s.put(
        &me,
        &format!("/v1/posts/{fpid}/comments/{cid}"),
        json!({"body": b64(b"great"), "signature": b64(&csig)}),
    )
    .await;
    let seg = new_id();
    s.post(
        &me,
        "/v1/segments",
        json!({"id": seg, "name": "Mine", "sport": "run", "points": line()}),
    )
    .await;

    // What moderation did about your things: yours to see, except a child-safety hold still on.
    s.state.with_db(|db| {
        let c = db.conn();
        c.execute(
            "INSERT INTO mod_items (kind, item_id, owner_id, score, state, rule, decided, updated_ms) VALUES ('post', ?1, ?2, 3.5, 'hidden', 'spam', 'reports', 1)",
            [&pid, &me.id],
        )
        .unwrap();
        c.execute("INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('comment', ?1, ?2, 'hidden', 1, 1)", [&cid, &me.id]).unwrap();
        c.execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES (?1, 'post', ?2, 1)", [&me.id, &pid]).unwrap();
        c.execute("INSERT INTO appeals (kind, item_id, account_id, made_ms) VALUES ('post', ?1, ?2, 2)", [&pid, &me.id]).unwrap();
    });

    let (st, ex) = s.get(&me, "/v1/me/export").await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(ex["format"], "waypoint-export-v1");
    assert_eq!(
        ex["items_acted_on"].as_array().unwrap().len(),
        1,
        "the held comment stays out: {}",
        ex["items_acted_on"]
    );
    assert_eq!(
        (
            ex["items_acted_on"][0]["rule"].as_str(),
            ex["items_acted_on"][0]["state"].as_str()
        ),
        (Some("spam"), Some("hidden"))
    );
    assert!(
        ex["items_acted_on"][0].get("score").is_none()
            && ex["items_acted_on"][0].get("child_hold").is_none()
    );
    assert_eq!(ex["strikes"].as_array().unwrap().len(), 1);
    assert_eq!(ex["appeals"][0]["outcome"], "open");
    assert_eq!(ex["account"][0]["username"], "pia");
    assert_eq!(ex["posts"].as_array().unwrap().len(), 1);
    assert_eq!(
        B64.decode(ex["posts"][0]["body"].as_str().unwrap())
            .unwrap(),
        b"hello"
    );
    assert_eq!(ex["comments"].as_array().unwrap().len(), 1);
    assert_eq!(ex["cheers"].as_array().unwrap().len(), 1);
    assert_eq!(ex["following"][0]["username"], "ray");
    assert_eq!(ex["segments"][0]["name"], "Mine");
    assert!(
        ex.to_string().find("theirs").is_none(),
        "other people's content is not in your export"
    );

    // Deleting the account removes its posts, comments, cheers and follows from everyone's view.
    assert_eq!(s.delete(&me, "/v1/me").await.0, StatusCode::NO_CONTENT);
    let (_, p) = s.get(&friend, &format!("/v1/posts/{fpid}")).await;
    assert_eq!(
        (p["cheers"].as_i64(), p["comments"].as_i64()),
        (Some(0), Some(0))
    );
    assert_eq!(
        s.get(&friend, &format!("/v1/posts/{pid}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(s.get(&friend, "/v1/profile").await.1["followers"], 0);
    // A segment it drew stays for others, without its name.
    assert_eq!(
        s.get(&friend, &format!("/v1/segments/{seg}")).await.1["created_by"],
        Value::Null
    );
    // Nothing else still names the account. The one exception is the law's: the comment under a
    // child-safety hold is kept, sealed, in the evidence store (compliance review 2.5).
    let leftover = s
        .state
        .with_db(|db| waypoint_server::ops::rows_mentioning(db, &me.id));
    assert_eq!(
        leftover,
        ["held_evidence.author_id: 1"],
        "nothing but held evidence still names the account"
    );
    let kept: String = s.state.with_db(|db| {
        db.conn()
            .query_row("SELECT item_id FROM held_evidence", [], |r| r.get(0))
            .unwrap()
    });
    assert_eq!(kept, cid);
}

/// The mail password and each code travel on that connection: a setting that would send them
/// unencrypted across a network leaves email off.
#[tokio::test]
async fn email_stays_off_when_the_setting_would_send_the_password_unencrypted() {
    let available = |url: &'static str| async move {
        let s = Server::with("mail-clear", move |c| waypoint_server::Config {
            smtp_url: Some(url.into()),
            mail_from: Some("Waypoint <noreply@example.org>".into()),
            ..c
        });
        let p = s.person("kay").await;
        s.get(&p, "/v1/me/email").await.1["available"] == true
    };
    for url in [
        "smtp://user:pass@mail.example.org:587",
        "smtp://user:pass@mail.example.org:587?tls=opportunistic",
        "smtp://user:pass@localhost.example.org:25",
        "not a setting",
    ] {
        assert!(!available(url).await, "{url}");
    }
    for url in [
        "smtps://user:pass@mail.example.org:465",
        "smtp://user:pass@mail.example.org:587?tls=required",
        "smtp://localhost:25",
        "smtp://127.0.0.1:25",
        "smtp://[::1]:25",
    ] {
        assert!(available(url).await, "{url}");
    }
}
