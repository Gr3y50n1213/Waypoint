//! Follows the server cannot see (plan-d4-follows.md, D4.4b): sealed notes left without sign-in,
//! follower keys under mailbox IDs, and followers-only posts read by feed token without sign-in.
mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::{Person, Server};
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::notes::{self, Kind, Note};
use waypoint_core::signed;

fn b64(b: &[u8]) -> String {
    B64.encode(b)
}

/// Starts the owner's follower key epoch 1 with no followers (an envelope for the owner only).
async fn start_epoch(s: &Server, owner: &Person) -> SecretKey {
    let key = envelope::new_group_key().unwrap();
    let scope_name = format!("followers/{}", owner.id);
    let scope = Scope {
        name: &scope_name,
        epoch: 1,
        sender_account: &owner.id,
        recipient_account: &owner.id,
    };
    let env = envelope::seal_to(&owner.keys, &owner.keys.public(), &scope, &key).unwrap();
    let body = json!({"epoch": 1, "envelopes": [{"username": owner.name, "envelope": b64(&env)}]});
    assert_eq!(
        s.post(owner, "/v1/audience/epochs", body).await.0,
        StatusCode::CREATED
    );
    key
}

async fn anon(s: &Server, method: Method, path: &str, body: Option<Value>) -> (StatusCode, Value) {
    s.call(method, path, body, None).await
}

#[tokio::test]
async fn a_follow_request_is_left_without_sign_in_and_only_the_recipient_reads_who_sent_it() {
    let s = Server::new("inbox");
    let fern = s.person("fern").await;
    let olive = s.person("olive").await;
    let note = Note {
        kind: Kind::FollowRequest,
        from_account: fern.id.clone(),
        from_username: "fern".into(),
        to_account: olive.id.clone(),
        mailbox: notes::new_mailbox().unwrap(),
        sent_ms: 1_800_000_000_000,
    };
    let sealed = notes::seal(&fern.keys, &olive.keys.public(), &note).unwrap();
    let (st, _) = anon(
        &s,
        Method::POST,
        "/v1/inbox/olive",
        Some(json!({"note": b64(&sealed)})),
    )
    .await;
    assert_eq!(st, StatusCode::NO_CONTENT);

    // Olive reads it; nobody else can list her inbox.
    let (st, inbox) = s.get(&olive, "/v1/inbox").await;
    assert_eq!(st, StatusCode::OK);
    let got = B64
        .decode(inbox["notes"][0]["note"].as_str().unwrap())
        .unwrap();
    let (opened, sig) = notes::open(&olive.keys, &olive.id, &got, 1_800_000_000_500).unwrap();
    assert_eq!(opened, note);
    assert!(notes::check(&fern.keys.public(), &opened, &sig).is_ok());
    let (_, fern_inbox) = s.get(&fern, "/v1/inbox").await;
    assert!(fern_inbox["notes"].as_array().unwrap().is_empty());
    assert_eq!(
        anon(&s, Method::GET, "/v1/inbox", None).await.0,
        StatusCode::UNAUTHORIZED
    );

    // Read and cleared.
    let id = inbox["notes"][0]["id"].as_i64().unwrap();
    assert_eq!(
        s.post(&olive, "/v1/inbox/clear", json!({"up_to": id}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert!(s.get(&olive, "/v1/inbox").await.1["notes"]
        .as_array()
        .unwrap()
        .is_empty());

    // Junk and unknown recipients are refused; one address cannot flood.
    assert_eq!(
        anon(
            &s,
            Method::POST,
            "/v1/inbox/olive",
            Some(json!({"note": ""}))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        anon(
            &s,
            Method::POST,
            "/v1/inbox/nobody",
            Some(json!({"note": b64(&sealed)}))
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    let mut limited = false;
    for _ in 0..130 {
        if anon(
            &s,
            Method::POST,
            "/v1/inbox/olive",
            Some(json!({"note": b64(&sealed)})),
        )
        .await
        .0 == StatusCode::TOO_MANY_REQUESTS
        {
            limited = true;
            break;
        }
    }
    assert!(limited, "one address is limited");
}

#[tokio::test]
async fn a_follower_key_waits_under_a_mailbox_id_and_is_collected_without_sign_in() {
    let s = Server::new("mailboxes");
    let olive = s.person("olive").await;
    let pat = s.person("pat").await;
    start_epoch(&s, &olive).await;
    let mailbox = notes::new_mailbox().unwrap();
    let key = envelope::new_group_key().unwrap();
    let scope_name = format!("followers/{}", olive.id);
    let scope = Scope {
        name: &scope_name,
        epoch: 1,
        sender_account: &olive.id,
        recipient_account: "",
    };
    let env = envelope::seal_to(&olive.keys, &pat.keys.public(), &scope, &key).unwrap();
    let path = format!("/v1/mailboxes/{mailbox}");
    // Only for an epoch the owner has, and only well-formed envelopes.
    assert_eq!(
        s.put(&olive, &path, json!({"epoch": 2, "envelope": b64(&env)}))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.put(&olive, &path, json!({"epoch": 1, "envelope": b64(b"junk")}))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.put(&olive, &path, json!({"epoch": 1, "envelope": b64(&env)}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Someone else cannot take the same mailbox.
    start_epoch(&s, &pat).await;
    assert_eq!(
        s.put(&pat, &path, json!({"epoch": 1, "envelope": b64(&env)}))
            .await
            .0,
        StatusCode::CONFLICT
    );

    let (st, got) = anon(&s, Method::GET, &path, None).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(got["envelopes"][0]["epoch"], 1);
    let opened = envelope::open_from(
        &pat.keys,
        &olive.keys.public(),
        &scope,
        &B64.decode(got["envelopes"][0]["envelope"].as_str().unwrap())
            .unwrap(),
    )
    .unwrap();
    assert_eq!(opened.as_bytes(), key.as_bytes());
    // An unknown mailbox looks the same as an empty one.
    let (st, none) = anon(
        &s,
        Method::GET,
        &format!("/v1/mailboxes/{}", notes::new_mailbox().unwrap()),
        None,
    )
    .await;
    assert_eq!(
        (st, none["envelopes"].as_array().unwrap().len()),
        (StatusCode::OK, 0)
    );
    // The owner sees which of its mailboxes have which epoch, and can empty one.
    let (_, mine) = s.get(&olive, "/v1/mailboxes").await;
    assert_eq!(mine["mailboxes"][0]["epoch"], 1);
    assert_eq!(
        s.delete(&pat, &path).await.0,
        StatusCode::NO_CONTENT,
        "not pat's: nothing happens"
    );
    assert_eq!(
        anon(&s, Method::GET, &path, None).await.1["envelopes"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(s.delete(&olive, &path).await.0, StatusCode::NO_CONTENT);
    assert!(anon(&s, Method::GET, &path, None).await.1["envelopes"]
        .as_array()
        .unwrap()
        .is_empty());
    // Emptied is closed for good: another of olive's phones cannot hand that follower a key again.
    assert_eq!(
        s.put(&olive, &path, json!({"epoch": 1, "envelope": b64(&env)}))
            .await
            .0,
        StatusCode::GONE
    );
}

#[tokio::test]
async fn followers_only_posts_open_to_the_feed_token_without_sign_in_and_not_otherwise() {
    let s = Server::new("feed-token");
    let olive = s.person("olive").await;
    let quin = s.person("quin").await;
    s.profile(&olive, false).await;
    let key = start_epoch(&s, &olive).await;
    let token = notes::feed_token(&key);
    let hash = notes::token_hash(&token);
    let sig = olive
        .keys
        .sign(
            notes::TOKEN_LABEL,
            &notes::token_message(&olive.id, 1, &hash),
        )
        .unwrap();
    // A hash signed by someone else is refused.
    let wrong = quin
        .keys
        .sign(
            notes::TOKEN_LABEL,
            &notes::token_message(&olive.id, 1, &hash),
        )
        .unwrap();
    assert_eq!(
        s.put(
            &olive,
            "/v1/feed-token",
            json!({"epoch": 1, "hash": b64(&hash), "signature": b64(&wrong)})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.put(
            &olive,
            "/v1/feed-token",
            json!({"epoch": 1, "hash": b64(&hash), "signature": b64(&sig)})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let (_, published) = anon(&s, Method::GET, "/v1/people/olive/feed-token", None).await;
    assert_eq!(published["hash"], b64(&hash));

    let pid = "c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0";
    let scope = format!("followers/{}", olive.id);
    let body = envelope::seal_content(&key, &scope, 1, pid, b"sealed run").unwrap();
    let psig = olive
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(pid, "note", "followers", 1, &body),
        )
        .unwrap();
    let post = json!({"kind": "note", "audience": "followers", "epoch": 1, "body": b64(&body), "signature": b64(&psig)});
    assert_eq!(
        s.put(&olive, &format!("/v1/posts/{pid}"), post).await.0,
        StatusCode::NO_CONTENT
    );

    let read = |t: Option<String>| {
        let s = &s;
        async move {
            let mut req = axum::http::Request::builder()
                .method(Method::GET)
                .uri("/v1/people/olive/posts");
            if let Some(t) = t {
                req = req.header("x-feed-token", t);
            }
            use tower::ServiceExt;
            let resp = s
                .app
                .clone()
                .oneshot(req.body(axum::body::Body::empty()).unwrap())
                .await
                .unwrap();
            let st = resp.status();
            let raw = http_body_util::BodyExt::collect(resp.into_body())
                .await
                .unwrap()
                .to_bytes();
            (
                st,
                serde_json::from_slice::<Value>(&raw).unwrap_or(Value::Null),
            )
        }
    };
    // With the token, without sign-in: the post is there. A wrong token: nothing. Neither: 401.
    let (st, with) = read(Some(b64(&token))).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(with["posts"][0]["id"], pid);
    let (st, wrong) = read(Some(b64(&[9u8; 32]))).await;
    assert_eq!(
        (st, wrong["posts"].as_array().unwrap().len()),
        (StatusCode::OK, 0)
    );
    // Without a token: public posts only (there are none here), still without sign-in.
    let (st, none) = read(None).await;
    assert_eq!(
        (st, none["posts"].as_array().unwrap().len()),
        (StatusCode::OK, 0)
    );

    // Quin, who is not on any follow list, can cheer it by showing the token, and not without.
    assert_eq!(
        s.post(&quin, &format!("/v1/posts/{pid}/cheer"), json!({}))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let cheer = s
        .call_with(
            Method::POST,
            &format!("/v1/posts/{pid}/cheer"),
            Some(json!({})),
            Some(&quin.token),
            &[("x-feed-token", &b64(&token))],
        )
        .await;
    assert!(cheer.0.is_success(), "{cheer:?}");

    // And fetch its photo the same way (full review 2026-11-17: media ignored the token).
    let item = "d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1";
    let media = |method: Method, token: &str, feed: Option<String>, body: Vec<u8>| {
        let s = &s;
        let token = token.to_string();
        async move {
            let uri = if method == Method::PUT {
                format!("/v1/media/{item}?post={pid}")
            } else {
                format!("/v1/media/{item}")
            };
            let mut req = axum::http::Request::builder()
                .method(method)
                .uri(uri)
                .header("authorization", format!("Bearer {token}"));
            if let Some(f) = feed {
                req = req.header("x-feed-token", f);
            }
            use tower::ServiceExt;
            s.app
                .clone()
                .oneshot(req.body(axum::body::Body::from(body)).unwrap())
                .await
                .unwrap()
                .status()
        }
    };
    assert_eq!(
        media(Method::PUT, &olive.token, None, vec![5u8; 40]).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        media(Method::GET, &quin.token, None, vec![]).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        media(Method::GET, &quin.token, Some(b64(&[9u8; 32])), vec![]).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        media(Method::GET, &quin.token, Some(b64(&token)), vec![]).await,
        StatusCode::OK
    );
}

#[tokio::test]
async fn a_profile_shows_the_counts_its_owner_reports() {
    let s = Server::new("counts");
    let olive = s.person("olive").await;
    let pat = s.person("pat").await;
    s.profile(&olive, true).await;
    assert_eq!(s.get(&pat, "/v1/people/olive").await.1["followers"], 0);
    assert_eq!(
        s.put(
            &olive,
            "/v1/profile/counts",
            json!({"followers": 12, "following": 3, "requests": 1})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let (_, view) = s.get(&pat, "/v1/people/olive").await;
    assert_eq!(
        (view["followers"].as_i64(), view["following"].as_i64()),
        (Some(12), Some(3))
    );
    assert_eq!(
        s.put(
            &olive,
            "/v1/profile/counts",
            json!({"followers": -1, "following": 0, "requests": 0})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    // Someone without a profile yet is asked to save one first.
    assert_eq!(
        s.put(
            &pat,
            "/v1/profile/counts",
            json!({"followers": 0, "following": 0, "requests": 0})
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn keys_and_profiles_are_looked_up_without_sign_in_and_blocks_still_apply_when_signed_in() {
    let s = Server::new("anon-lookups");
    let olive = s.person("olive").await;
    let pat = s.person("pat").await;
    s.profile(&olive, true).await;
    let (st, id) = anon(&s, Method::GET, "/v1/people/olive/identity", None).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(id["account_id"], olive.id.as_str());
    let (st, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert_eq!(
        (st, view["relation"].as_str()),
        (StatusCode::OK, Some("none"))
    );
    // A sign-in that does not check is still refused.
    let bad = s
        .call_with(Method::GET, "/v1/people/olive", None, Some("nonsense"), &[])
        .await;
    assert_eq!(bad.0, StatusCode::UNAUTHORIZED);
    // Blocked: hidden from the one blocked when signed in.
    assert!(s
        .post(&olive, "/v1/blocks/pat", json!({}))
        .await
        .0
        .is_success());
    assert_eq!(
        s.get(&pat, "/v1/people/olive").await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn a_private_profile_keeps_its_photo_and_bio_locked_for_followers_only() {
    let s = Server::new("locked-photo");
    let olive = s.person("olive").await;
    s.profile(&olive, false).await;
    let key = start_epoch(&s, &olive).await;
    let scope = format!("followers/{}", olive.id);
    let jpeg = b"not checked: the server cannot look inside".to_vec();
    let sealed = envelope::seal_content(&key, &scope, 1, "profile/avatar", &jpeg).unwrap();
    // Only with the newest follower key, and only sealed.
    let put = |epoch: i64, data: Vec<u8>| json!({"data": b64(&data), "epoch": epoch});
    assert_eq!(
        s.put(&olive, "/v1/profile/photo/avatar", put(2, sealed.clone()))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&olive, "/v1/profile/photo/avatar", put(0, sealed.clone()))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(
            &olive,
            "/v1/profile/photo/avatar",
            put(1, b"plain".to_vec())
        )
        .await
        .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let (st, mine) = s
        .put(&olive, "/v1/profile/photo/avatar", put(1, sealed.clone()))
        .await;
    assert_eq!(
        (st, mine["avatar_epoch"].as_i64()),
        (StatusCode::OK, Some(1))
    );
    // The bio too.
    let bio = envelope::seal_content(&key, &scope, 1, "profile/bio", b"Trail runner").unwrap();
    assert_eq!(
        s.put(
            &olive,
            "/v1/profile/locked-bio",
            json!({"data": b64(&bio), "epoch": 1})
        )
        .await
        .0,
        StatusCode::OK
    );

    // Anyone sees that it is locked, and fetches it; only the follower key opens it.
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert_eq!(view["has_avatar"], false);
    assert_eq!(view["locked"]["avatar_epoch"], 1);
    let got_bio = B64.decode(view["locked"]["bio"].as_str().unwrap()).unwrap();
    assert_eq!(
        envelope::open_content(&key, &scope, 1, "profile/bio", &got_bio).unwrap(),
        b"Trail runner"
    );
    let (st, photo) = anon(&s, Method::GET, "/v1/people/olive/photo/avatar", None).await;
    assert_eq!((st, photo["epoch"].as_i64()), (StatusCode::OK, Some(1)));
    let got = B64.decode(photo["data"].as_str().unwrap()).unwrap();
    assert_eq!(
        envelope::open_content(&key, &scope, 1, "profile/avatar", &got).unwrap(),
        jpeg
    );

    // Going public drops the locked copies (the phone sends plain ones).
    s.profile(&olive, true).await;
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert!(view.get("locked").is_none());
    assert_eq!(view["has_avatar"], false);
    assert_eq!(
        anon(&s, Method::GET, "/v1/people/olive/photo/avatar", None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn medals_show_only_when_chosen_in_the_clear_when_public_and_locked_when_private() {
    let s = Server::new("medals-shown");
    let olive = s.person("olive").await;
    s.profile(&olive, true).await;
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert!(view.get("medals").is_none(), "nothing shown unless chosen");
    let shown = json!({"shown": [{"key": "first:run:10000", "earned_ms": 1793620800000i64}]});
    assert_eq!(
        s.put(&olive, "/v1/profile/medals", shown).await.0,
        StatusCode::OK
    );
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert_eq!(view["medals"][0]["key"], "first:run:10000");
    for bad in [
        json!({"shown": [{"key": "<b>", "earned_ms": 1}]}),
        json!({"shown": [{"key": "", "earned_ms": 1}]}),
    ] {
        assert_eq!(
            s.put(&olive, "/v1/profile/medals", bad).await.0,
            StatusCode::BAD_REQUEST
        );
    }
    // Private: the plain list goes, and only a locked one is taken.
    s.profile(&olive, false).await;
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert!(view.get("medals").is_none());
    let again = json!({"shown": [{"key": "first:run:10000", "earned_ms": 1}]});
    assert_eq!(
        s.put(&olive, "/v1/profile/medals", again).await.0,
        StatusCode::CONFLICT
    );
    let key = start_epoch(&s, &olive).await;
    let scope = format!("followers/{}", olive.id);
    let sealed = envelope::seal_content(&key, &scope, 1, "profile/medals", b"[]").unwrap();
    assert_eq!(
        s.put(
            &olive,
            "/v1/profile/locked-medals",
            json!({"data": b64(&sealed), "epoch": 1})
        )
        .await
        .0,
        StatusCode::OK
    );
    let (_, view) = anon(&s, Method::GET, "/v1/people/olive", None).await;
    assert_eq!(view["locked"]["medals_epoch"], 1);
    assert!(view["locked"]["medals"].is_string());
}

#[tokio::test]
async fn one_sender_cannot_fill_up_someones_inbox_for_everyone() {
    let s = Server::with("inbox-flood", |mut c| {
        c.trust_cloudflare = true;
        c
    });
    s.person("olive").await;
    let leave = |from: &'static str| {
        let s = &s;
        async move {
            s.call_with(
                Method::POST,
                "/v1/inbox/olive",
                Some(json!({"note": b64(&[7u8; 64])})),
                None,
                &[("cf-connecting-ip", from)],
            )
            .await
            .0
        }
    };
    // The inbox takes unsigned notes, and what one account may receive is shared by everyone who
    // writes to it: without a share for each sender, three senders could shut all others out.
    for n in 0..30 {
        assert_eq!(leave("192.0.2.1").await, StatusCode::NO_CONTENT, "note {n}");
    }
    assert_eq!(leave("192.0.2.1").await, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(leave("192.0.2.2").await, StatusCode::NO_CONTENT);
}
