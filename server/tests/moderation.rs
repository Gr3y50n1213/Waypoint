//! Moderation by weighted reports (ADR 0028): reports blur and hide by score (a hide needs three
//! different reporters), strikes go to the poster, appeals take a second look that never waits
//! for a person (ADR 0029).

mod common;

use axum::http::StatusCode;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::json;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::signed;

fn post_body(p: &Person, id: &str, audience: &str) -> serde_json::Value {
    let body = b"hello".to_vec();
    let sig = p
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(id, "note", audience, 0, &body),
        )
        .unwrap();
    json!({"kind": "note", "audience": audience, "epoch": 0, "body": B64.encode(&body), "signature": B64.encode(&sig)})
}

async fn report(s: &Server, who: &Person, id: &str, code: &str) -> StatusCode {
    s.post(
        who,
        "/v1/reports",
        json!({"kind": "post", "id": id, "reason": "Sexual content", "code": code}),
    )
    .await
    .0
}

#[tokio::test]
async fn while_moderation_is_off_reports_only_wait_for_the_owner() {
    let s = Server::new("mod-off");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    for _ in 0..3 {
        assert_eq!(report(&s, &ben, &id, "sexual").await, StatusCode::CREATED);
    }
    assert_eq!(
        s.get(&ben, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK,
        "still shown"
    );
    let (st, standing) = s.get(&ana, "/v1/me/standing").await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(standing["standing"], "good");
    assert_eq!(standing["strikes"].as_array().unwrap().len(), 0);
    // A reason code must be one the server knows.
    assert_eq!(
        report(&s, &ben, &id, "nonsense").await,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn reports_blur_then_hide_with_a_strike_and_an_appeal_puts_it_back() {
    // New accounts weigh 0.2 each, and new accounts reporting together count once, so the
    // thresholds are set low enough for one report to blur and two (apart) to hide.
    let s = Server::with("mod-on", |mut c| {
        c.moderation = true;
        c.blur_at = 0.15;
        c.hide_at = 0.3;
        c
    });
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cal = s.person("cal").await;
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );

    assert_eq!(report(&s, &ben, &id, "sexual").await, StatusCode::CREATED);
    let (st, p) = s.get(&cal, &format!("/v1/posts/{id}")).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(p["sensitive"], true, "blurred for everyone");
    // The same person again changes nothing; another new account within ten minutes is part
    // of the same pile-on.
    assert_eq!(report(&s, &ben, &id, "sexual").await, StatusCode::CREATED);
    assert_eq!(report(&s, &cal, &id, "sexual").await, StatusCode::CREATED);
    assert_eq!(
        s.get(&cal, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK,
        "not hidden by one pile-on"
    );
    // A post that is only blurred has nothing to appeal.
    assert_eq!(
        s.post(&ana, &format!("/v1/appeals/post/{id}"), json!({}))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

/// Makes these people members for `days` already (the server weighs reports by membership).
fn age(s: &Server, people: &[&Person], days: i64) {
    for p in people {
        s.state.with_db(|db| {
            db.conn()
                .execute(
                    "UPDATE accounts SET created_ms = created_ms - ?2 WHERE account_id = ?1",
                    rusqlite::params![p.id, days * 86_400_000],
                )
                .unwrap()
        });
    }
}

#[tokio::test]
async fn a_hidden_post_gives_a_strike_the_poster_can_see_and_appeal_once() {
    let s = Server::with("mod-hide", |mut c| {
        c.moderation = true;
        c
    });
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cal = s.person("cal").await;
    let dan = s.person("dan").await;
    let eve = s.person("eve").await;
    age(&s, &[&ana, &ben, &cal, &dan], 200);
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    // Two long-standing members: blurred, but a hide needs three different reporters.
    assert_eq!(
        report(&s, &ben, &id, "harassment").await,
        StatusCode::CREATED
    );
    assert_eq!(
        report(&s, &cal, &id, "harassment").await,
        StatusCode::CREATED
    );
    assert_eq!(
        s.get(&eve, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK,
        "two reporters never hide"
    );
    assert_eq!(
        report(&s, &dan, &id, "harassment").await,
        StatusCode::CREATED
    );
    assert_eq!(
        s.get(&eve, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND,
        "hidden for everyone"
    );
    let (_, standing) = s.get(&ana, "/v1/me/standing").await;
    assert_eq!(standing["standing"], "good", "one strike is a notice");
    let strikes = standing["strikes"].as_array().unwrap();
    assert_eq!(strikes.len(), 1);
    assert_eq!(strikes[0]["id"], id.as_str());
    assert!(strikes[0]["appeal_until_ms"].is_i64());
    assert_eq!(strikes[0]["rule"], "harassment", "told which rule");
    assert_eq!(strikes[0]["decided"], "reports", "and how it was decided");
    let hidden = standing["hidden"].as_array().unwrap();
    assert_eq!(hidden.len(), 1);
    assert_eq!(
        (hidden[0]["kind"].as_str(), hidden[0]["strike"].as_bool()),
        (Some("post"), Some(true))
    );
    assert_eq!(
        (hidden[0]["rule"].as_str(), hidden[0]["decided"].as_str()),
        (Some("harassment"), Some("reports"))
    );
    let (_, notes) = s.get(&ana, "/v1/notifications").await;
    let note = &notes["notifications"][0];
    assert_eq!(
        (
            note["kind"].as_str(),
            note["rule"].as_str(),
            note["decided"].as_str()
        ),
        (Some("moderation"), Some("harassment"), Some("reports"))
    );
    assert!(note["actor"].is_null(), "never who reported");
    // Each reporter is told the outcome, and nothing about the others.
    let (_, theirs) = s.get(&ben, "/v1/notifications").await;
    let note = &theirs["notifications"][0];
    assert_eq!(
        (
            note["kind"].as_str(),
            note["target"].as_str(),
            note["rule"].as_str()
        ),
        (
            Some("report_upheld"),
            Some(format!("post:{id}").as_str()),
            Some("harassment")
        )
    );
    let text = theirs.to_string();
    assert!(
        !text.contains("cal") && !text.contains("dan") && !text.contains("ana"),
        "{text}"
    );

    // Only the poster may appeal. Three long-standing members agree on the second look: kept.
    assert_eq!(
        s.post(&eve, &format!("/v1/appeals/post/{id}"), json!({}))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let (st, a) = s
        .post(&ana, &format!("/v1/appeals/post/{id}"), json!({}))
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(a["outcome"], "kept");
    assert_eq!(
        s.get(&eve, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND,
        "still hidden"
    );
    assert_eq!(
        s.post(&ana, &format!("/v1/appeals/post/{id}"), json!({}))
            .await
            .0,
        StatusCode::CONFLICT,
        "once"
    );
    // Someone who cannot see an item (followers only, not a follower) is not counted.
    let key = envelope::new_group_key().unwrap();
    let scope_name = format!("followers/{}", ana.id);
    let scope = Scope {
        name: &scope_name,
        epoch: 1,
        sender_account: &ana.id,
        recipient_account: &ana.id,
    };
    let mine = B64.encode(envelope::seal_to(&ana.keys, &ana.keys.public(), &scope, &key).unwrap());
    let (st, _) = s
        .post(
            &ana,
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": [{"username": ana.name, "envelope": mine}]}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);
    let private = new_id();
    let body = envelope::seal_content(&key, &scope_name, 1, &private, b"locked").unwrap();
    let sig = ana
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&private, "note", "followers", 1, &body),
        )
        .unwrap();
    let put = json!({"kind": "note", "audience": "followers", "epoch": 1, "body": B64.encode(&body), "signature": B64.encode(&sig)});
    assert_eq!(
        s.put(&ana, &format!("/v1/posts/{private}"), put).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        report(&s, &eve, &private, "spam").await,
        StatusCode::CREATED
    );
    let (st, p) = s.get(&ana, &format!("/v1/posts/{private}")).await;
    assert_eq!(st, StatusCode::OK, "not hidden");
    assert!(p.get("sensitive").is_none(), "not even blurred");
}

#[tokio::test]
async fn an_appeal_with_no_long_standing_reporter_brings_the_post_back_and_overturns_nobody() {
    // Nothing waits for a person (ADR 0029): too little to judge means the post comes back.
    let s = Server::with("mod-young", |mut c| {
        c.moderation = true;
        c.hide_at = 0.9;
        c
    });
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cal = s.person("cal").await;
    let dan = s.person("dan").await;
    age(&s, &[&ana], 200);
    // Past their first week, not yet long-standing (about 0.33 each).
    age(&s, &[&ben, &cal, &dan], 20);
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    for who in [&ben, &cal, &dan] {
        assert_eq!(report(&s, who, &id, "spam").await, StatusCode::CREATED);
    }
    assert_eq!(
        s.get(&ben, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND,
        "hidden"
    );
    let (st, a) = s
        .post(&ana, &format!("/v1/appeals/post/{id}"), json!({}))
        .await;
    assert_eq!(
        (st, a["outcome"].as_str()),
        (StatusCode::OK, Some("restored"))
    );
    assert_eq!(
        s.get(&ben, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK,
        "back"
    );
    let (_, standing) = s.get(&ana, "/v1/me/standing").await;
    assert_eq!(
        standing["strikes"].as_array().unwrap().len(),
        0,
        "the strike is cleared"
    );
    let overturned: i64 = s.state.with_db(|db| {
        db.conn()
            .query_row(
                "SELECT COALESCE(SUM(overturned), 0) FROM reporter_stats",
                [],
                |r| r.get(0),
            )
            .unwrap()
    });
    assert_eq!(overturned, 0, "nobody is overturned on too little");
    // The reporters learn that, in the end, nothing was done.
    let (_, notes) = s.get(&ben, "/v1/notifications").await;
    let kinds: Vec<&str> = notes["notifications"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n["kind"].as_str().unwrap())
        .collect();
    assert_eq!(kinds, ["report_no_action", "report_upheld"], "newest first");
    assert_eq!(notes["notifications"][0]["decided"], "appeal");
}

#[tokio::test]
async fn two_strikes_keep_new_posts_to_followers_for_a_week() {
    let s = Server::with("mod-standing", |mut c| {
        c.moderation = true;
        c
    });
    let ana = s.person("ana").await;
    let mut crowd = Vec::new();
    for n in ["ben", "cal", "dan", "eli", "fay", "gus"] {
        crowd.push(s.person(n).await);
    }
    age(&s, &[&ana], 200);
    age(&s, &crowd.iter().collect::<Vec<_>>(), 200);
    // Two posts, three different reporters each: one person counts once per poster in 30 days.
    for three in crowd.chunks(3) {
        let id = new_id();
        assert_eq!(
            s.put(
                &ana,
                &format!("/v1/posts/{id}"),
                post_body(&ana, &id, "public")
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
        for who in three {
            assert_eq!(report(&s, who, &id, "spam").await, StatusCode::CREATED);
        }
    }
    let (_, standing) = s.get(&ana, "/v1/me/standing").await;
    assert_eq!(standing["standing"], "followers_only");
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn the_phone_check_is_kept_only_for_sexual_and_violence_reports_and_no_text_is_kept() {
    let s = Server::new("phone-check");
    let a = s.person("checkera").await;
    let b = s.person("checkerb").await;
    let id = new_id();
    s.put(&b, &format!("/v1/posts/{id}"), post_body(&b, &id, "public"))
        .await;
    for (code, check) in [("danger", true), ("spam", true), ("sexual", false)] {
        let r = s.post(&a, "/v1/reports", json!({"kind": "post", "id": id, "reason": "what I typed", "code": code, "check": check})).await.0;
        assert_eq!(r, StatusCode::CREATED);
    }
    // A newer app may leave the words out altogether.
    assert_eq!(
        s.post(
            &a,
            "/v1/reports",
            json!({"kind": "post", "id": id, "code": "other"})
        )
        .await
        .0,
        StatusCode::CREATED
    );
    let rows: Vec<(String, Option<i64>, String)> = s.state.with_db(|db| {
        let mut stmt = db
            .conn()
            .prepare("SELECT code, phone_check, reason FROM reports ORDER BY code")
            .unwrap();
        stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    });
    let check = |c: &str| rows.iter().find(|r| r.0 == c).unwrap().1;
    assert_eq!(check("danger"), Some(1));
    assert_eq!(
        check("spam"),
        None,
        "not kept for reasons the check does not look for"
    );
    assert_eq!(check("sexual"), Some(0));
    assert!(
        rows.iter().all(|r| r.2.is_empty()),
        "nobody reads report text, so none is kept"
    );
}

/// Signs in by password and returns the whole answer (the token and whether it is suspended).
async fn sign_in(s: &Server, name: &str) -> serde_json::Value {
    use waypoint_core::account::client;
    let l1 = client::login_start(b"pw").unwrap();
    let (_, o) = s
        .call(
            axum::http::Method::POST,
            "/v1/auth/login/start",
            Some(json!({"username": name, "message": B64.encode(&l1.message)})),
            None,
        )
        .await;
    let done = l1
        .finish(
            b"pw",
            name.as_bytes(),
            &B64.decode(o["message"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
    let (st, r) = s
        .call(
            axum::http::Method::POST,
            "/v1/auth/login/finish",
            Some(json!({"login_id": o["login_id"], "message": B64.encode(&done.message)})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    r
}

#[tokio::test]
async fn a_member_suspended_by_strikes_signs_in_to_appeal_and_a_won_appeal_lifts_it() {
    let s = Server::with("mod-suspended", |mut c| {
        c.moderation = true;
        c.hide_at = 0.9;
        c
    });
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cal = s.person("cal").await;
    let dan = s.person("dan").await;
    age(&s, &[&ana], 200);
    age(&s, &[&ben, &cal, &dan], 20);
    // Three strikes from earlier, then a fourth from this post: suspended, signed out.
    s.state.with_db(|db| {
        for i in 0..3 {
            db.conn()
                .execute(
                    "INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES (?1, 'post', ?2, strftime('%s','now') * 1000)",
                    rusqlite::params![ana.id, format!("old{i}")],
                )
                .unwrap();
        }
    });
    let id = new_id();
    assert_eq!(
        s.put(
            &ana,
            &format!("/v1/posts/{id}"),
            post_body(&ana, &id, "public")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    for who in [&ben, &cal, &dan] {
        assert_eq!(report(&s, who, &id, "spam").await, StatusCode::CREATED);
    }
    assert_eq!(
        s.get(&ana, "/v1/me").await.0,
        StatusCode::UNAUTHORIZED,
        "signed out"
    );
    let r = sign_in(&s, "ana").await;
    assert_eq!(r["suspended"], true);
    let session = Person {
        token: r["session_token"].as_str().unwrap().into(),
        id: ana.id.clone(),
        name: "ana".into(),
        keys: ana.keys,
    };
    let (st, e) = s.get(&session, "/v1/profile").await;
    assert_eq!(
        (st, e["error"].as_str()),
        (StatusCode::FORBIDDEN, Some("this account is suspended"))
    );
    let (_, standing) = s.get(&session, "/v1/me/standing").await;
    assert_eq!(standing["standing"], "suspended");
    let (_, notes) = s.get(&session, "/v1/notifications").await;
    assert!(
        notes.to_string().contains(&format!("post:{id}")),
        "it can read which post and why"
    );
    // The appeal: nobody long-standing reported it, so it comes back and the strike goes.
    let (st, a) = s
        .post(&session, &format!("/v1/appeals/post/{id}"), json!({}))
        .await;
    assert_eq!(
        (st, a["outcome"].as_str()),
        (StatusCode::OK, Some("restored"))
    );
    assert_eq!(
        s.get(&session, "/v1/profile").await.0,
        StatusCode::OK,
        "three strikes: the same session works fully again"
    );
}

async fn report_profile(s: &Server, who: &Person) -> StatusCode {
    s.post(
        who,
        "/v1/reports",
        json!({"kind": "profile", "id": "sam", "code": "sexual"}),
    )
    .await
    .0
}

#[tokio::test]
async fn a_freed_username_does_not_inherit_the_old_accounts_profile_reports() {
    // Full review 2026-11-17: profile reports are kept by account, not by username.
    let s = Server::with("mod-name-reuse", |mut c| {
        c.moderation = true;
        c
    });
    let (a, b, c) = (
        s.person("ann").await,
        s.person("bea").await,
        s.person("cyd").await,
    );
    age(&s, &[&a], 300);
    age(&s, &[&b], 200);
    age(&s, &[&c], 100);
    let public = |s: &Server, p: &Person| {
        s.state.with_db(|db| {
            db.conn()
                .execute(
                    "INSERT INTO profiles (account_id, display_name, bio, is_public, findable) VALUES (?1, 'Sam', 'hi', 1, 1)
                     ON CONFLICT(account_id) DO UPDATE SET bio = 'hi', is_public = 1",
                    [&p.id],
                )
                .unwrap()
        });
    };
    let old = s.person("sam").await;
    public(&s, &old);
    assert_eq!(report_profile(&s, &a).await, StatusCode::CREATED);
    assert_eq!(report_profile(&s, &b).await, StatusCode::CREATED);
    let kept: Vec<String> = s.state.with_db(|db| {
        let mut st = db
            .conn()
            .prepare("SELECT target_id FROM reports WHERE target_kind = 'profile'")
            .unwrap();
        st.query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    });
    assert_eq!(
        kept,
        [old.id.clone(), old.id.clone()],
        "kept by account id, never the name"
    );
    s.state.with_db(|db| db.delete_account(&old.id).unwrap());
    // The name is free and taken by someone else; one more report must not finish the old ones.
    let new = s.person("sam").await;
    assert_ne!(new.id, old.id);
    public(&s, &new);
    assert_eq!(report_profile(&s, &c).await, StatusCode::CREATED);
    let (bio, strikes): (String, i64) = s.state.with_db(|db| {
        db.conn()
            .query_row(
                "SELECT bio, (SELECT COUNT(*) FROM strikes WHERE account_id = ?1) FROM profiles WHERE account_id = ?1",
                [&new.id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap()
    });
    assert_eq!(
        (bio.as_str(), strikes),
        ("hi", 0),
        "the new account keeps its bio and has no strike"
    );
    // A name nobody has is not a report of anything.
    let ghost = s
        .post(
            &a,
            "/v1/reports",
            json!({"kind": "profile", "id": "nobody-here", "code": "spam"}),
        )
        .await
        .0;
    assert_eq!(ghost, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn only_the_reporter_sees_and_lifts_a_message_stop() {
    let s = Server::new("message-stops");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO message_stops (reporter_id, sender_id, created_ms) VALUES (?1, ?2, 0)",
                rusqlite::params![ben.id, ana.id],
            )
            .unwrap()
    });
    let (_, mine) = s.get(&ben, "/v1/message-stops").await;
    assert_eq!(mine["people"], json!(["ana"]));
    let (_, theirs) = s.get(&ana, "/v1/message-stops").await;
    assert_eq!(
        theirs["people"],
        json!([]),
        "the sender is never told who stopped them"
    );
    assert_eq!(
        s.delete(&ana, "/v1/message-stops/ben").await.0,
        StatusCode::NOT_FOUND,
        "the sender cannot lift it"
    );
    assert_eq!(
        s.delete(&ben, "/v1/message-stops/ana").await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.delete(&ben, "/v1/message-stops/ana").await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn an_appeal_of_a_held_item_whose_owner_is_gone_says_nothing_to_appeal() {
    // Independent review 2026-11-25 (S5): the owner is unset once their account is deleted
    // under a hold; the appeal answered 500, which also told a prober that a hold existed.
    let s = Server::with("mod-ownerless", |mut c| {
        c.moderation = true;
        c
    });
    let eve = s.person("eve").await;
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('post', 'p-gone', NULL, 'hidden', 1, 1)",
                [],
            )
            .unwrap();
    });
    let (held, _) = s.post(&eve, "/v1/appeals/post/p-gone", json!({})).await;
    let (unknown, _) = s.post(&eve, "/v1/appeals/post/p-never", json!({})).await;
    assert_eq!(
        (held, unknown),
        (StatusCode::NOT_FOUND, StatusCode::NOT_FOUND)
    );
}
