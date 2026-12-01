//! Posts, the Feed, cheers, comments and notifications, end to end with real keys: a post
//! sealed under the follower key is readable by a follower who opens their envelope, and the
//! server holds only ciphertext.

mod common;

use axum::http::StatusCode;
use common::*;
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::signed;

async fn first_epoch(s: &Server, owner: &Person, fans: &[&Person]) -> SecretKey {
    let key = envelope::new_group_key().unwrap();
    let scope_name = format!("followers/{}", owner.id);
    let mut list = Vec::new();
    for to in std::iter::once(owner).chain(fans.iter().copied()) {
        let scope = Scope {
            name: &scope_name,
            epoch: 1,
            sender_account: &owner.id,
            recipient_account: &to.id,
        };
        list.push(json!({"username": to.name, "envelope": b64(&envelope::seal_to(&owner.keys, &to.keys.public(), &scope, &key).unwrap())}));
    }
    let (st, _) = s
        .post(
            owner,
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": list}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);
    key
}

fn post_body(p: &Person, id: &str, kind: &str, audience: &str, epoch: u64, body: &[u8]) -> Value {
    let sig = p
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(id, kind, audience, epoch, body),
        )
        .unwrap();
    json!({"kind": kind, "audience": audience, "epoch": epoch, "body": b64(body), "signature": b64(&sig)})
}

fn sealed_post(owner: &Person, key: &SecretKey, id: &str, text: &str) -> Value {
    let scope = format!("followers/{}", owner.id);
    let body = envelope::seal_content(key, &scope, 1, id, text.as_bytes()).unwrap();
    post_body(owner, id, "activity", "followers", 1, &body)
}

fn ids(v: &Value) -> Vec<String> {
    v["posts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["id"].as_str().unwrap().to_string())
        .collect()
}

#[tokio::test]
async fn a_followers_post_is_readable_by_followers_only_and_the_server_holds_ciphertext() {
    let s = Server::new("posts");
    let owner = s.person("ana").await;
    let fan = s.person("ben").await;
    let stranger = s.person("cyd").await;
    s.profile(&owner, false).await;
    s.follow(&fan, &owner).await;
    let key = first_epoch(&s, &owner, &[&fan]).await;

    let id = new_id();
    assert_eq!(
        s.put(
            &owner,
            &format!("/v1/posts/{id}"),
            sealed_post(&owner, &key, &id, "Morning run, 5.2 km")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );

    // The follower fetches it and opens it with the key from their envelope.
    let (st, p) = s.get(&fan, &format!("/v1/posts/{id}")).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(p["owner"], "ana");
    let (_, keys) = s.get(&fan, "/v1/people/ana/audience-keys").await;
    let owner_keys = waypoint_core::identity::PublicIdentity::from_bytes(&unb64(
        &s.get(&fan, "/v1/people/ana/identity").await.1["public"],
    ))
    .unwrap();
    let scope_name = format!("followers/{}", owner.id);
    let scope = Scope {
        name: &scope_name,
        epoch: 1,
        sender_account: &owner.id,
        recipient_account: &fan.id,
    };
    let opened_key = envelope::open_from(
        &fan.keys,
        &owner_keys,
        &scope,
        &unb64(&keys["keys"][0]["envelope"]),
    )
    .unwrap();
    let text =
        envelope::open_content(&opened_key, &scope_name, 1, &id, &unb64(&p["body"])).unwrap();
    assert_eq!(text, b"Morning run, 5.2 km");
    // The signature checks out too.
    assert!(owner_keys
        .verify(
            signed::POST_LABEL,
            &signed::post(&id, "activity", "followers", 1, &unb64(&p["body"])),
            &unb64(&p["signature"])
        )
        .is_ok());

    // A stranger gets the same answer as for a post that does not exist.
    assert_eq!(
        s.get(&stranger, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert!(ids(&s.get(&stranger, "/v1/people/ana/posts").await.1).is_empty());
    // The words are nowhere in the server's files.
    let found = std::fs::read_dir(&s.dir).unwrap().any(|e| {
        let b = std::fs::read(e.unwrap().path()).unwrap_or_default();
        b.windows(11).any(|w| w == b"Morning run")
    });
    assert!(!found, "the server never sees the text");
}

#[tokio::test]
async fn posts_must_be_signed_by_their_owner_and_fit_their_audience() {
    let s = Server::new("posts2");
    let owner = s.person("dee").await;
    let other = s.person("eli").await;
    let id = new_id();
    // No follower key yet: a followers post is refused.
    let key = envelope::new_group_key().unwrap();
    assert_eq!(
        s.put(
            &owner,
            &format!("/v1/posts/{id}"),
            sealed_post(&owner, &key, &id, "x")
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    // A public post signed by someone else is refused.
    let forged = post_body(&other, &id, "note", "public", 0, b"hello");
    assert_eq!(
        s.put(&owner, &format!("/v1/posts/{id}"), forged).await.0,
        StatusCode::BAD_REQUEST
    );
    // Changing any field after signing breaks it.
    let mut body = post_body(&owner, &id, "note", "public", 0, b"hello");
    body["kind"] = json!("route");
    assert_eq!(
        s.put(&owner, &format!("/v1/posts/{id}"), body).await.0,
        StatusCode::BAD_REQUEST
    );
    for bad in [
        json!({"kind": "photo", "audience": "public", "body": b64(b"x"), "signature": b64(b"x")}),
        json!({"kind": "note", "audience": "everyone", "body": b64(b"x"), "signature": b64(b"x")}),
        json!({"kind": "note", "audience": "club:nope", "body": b64(b"x"), "signature": b64(b"x")}),
    ] {
        assert!(s
            .put(&owner, &format!("/v1/posts/{id}"), bad)
            .await
            .0
            .is_client_error());
    }
    assert_eq!(
        s.put(
            &owner,
            "/v1/posts/not-an-id",
            post_body(&owner, "not-an-id", "note", "public", 0, b"x")
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    // A good public post works; someone else cannot overwrite or delete it.
    assert_eq!(
        s.put(
            &owner,
            &format!("/v1/posts/{id}"),
            post_body(&owner, &id, "note", "public", 0, b"hello")
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(
            &other,
            &format!("/v1/posts/{id}"),
            post_body(&other, &id, "note", "public", 0, b"mine")
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.delete(&other, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&other, &format!("/v1/posts/{id}")).await.0,
        StatusCode::OK,
        "public posts are for anyone"
    );
    assert_eq!(
        s.delete(&owner, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&other, &format!("/v1/posts/{id}")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn the_feed_shows_your_posts_and_those_you_follow_newest_first_without_blocked() {
    let s = Server::new("feed");
    let me = s.person("fran").await;
    let a = s.person("gail").await;
    let b = s.person("hugh").await;
    let not_followed = s.person("iris").await;
    for p in [&a, &b, &not_followed] {
        s.profile(p, true).await;
    }
    s.follow(&me, &a).await;
    s.follow(&me, &b).await;
    let mut made = Vec::new();
    for (p, text) in [
        (&me, "mine"),
        (&a, "a1"),
        (&b, "b1"),
        (&not_followed, "x"),
        (&a, "a2"),
    ] {
        let id = new_id();
        assert_eq!(
            s.put(
                p,
                &format!("/v1/posts/{id}"),
                post_body(p, &id, "note", "public", 0, text.as_bytes())
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
        made.push(id);
        tokio::time::sleep(std::time::Duration::from_millis(3)).await;
    }
    let (_, f) = s.get(&me, "/v1/feed").await;
    assert_eq!(
        ids(&f),
        vec![
            made[4].clone(),
            made[2].clone(),
            made[1].clone(),
            made[0].clone()
        ],
        "newest first, not the unfollowed one"
    );
    // Paging.
    let (_, page1) = s.get(&me, "/v1/feed?limit=2").await;
    assert_eq!(ids(&page1).len(), 2);
    let next = page1["next"].as_i64().unwrap();
    let (_, page2) = s.get(&me, &format!("/v1/feed?limit=2&before={next}")).await;
    assert_eq!(ids(&page2), vec![made[1].clone(), made[0].clone()]);
    // Blocking hides someone's posts. (Muting is the phone's own, plan-d4.md D4.1: the server
    // has no mute list, and asking for one finds nothing.)
    assert_eq!(
        s.post(&me, "/v1/mutes/hugh", json!({})).await.0,
        StatusCode::NOT_FOUND
    );
    assert!(ids(&s.get(&me, "/v1/feed").await.1).contains(&made[2]));
    s.post(&b, "/v1/blocks/fran", json!({})).await;
    assert!(!ids(&s.get(&me, "/v1/feed").await.1).contains(&made[2]));
}

#[tokio::test]
async fn cheers_and_comments_reach_the_owner_as_notifications() {
    let s = Server::new("interact");
    let owner = s.person("jan").await;
    let fan = s.person("kim").await;
    let stranger = s.person("lou").await;
    s.profile(&owner, true).await;
    s.follow(&fan, &owner).await;
    let id = new_id();
    s.put(
        &owner,
        &format!("/v1/posts/{id}"),
        post_body(&owner, &id, "activity", "public", 0, b"ride"),
    )
    .await;

    // A follow made a notification already.
    let (_, inbox) = s.get(&owner, "/v1/notifications").await;
    assert_eq!(inbox["notifications"][0]["kind"], "follow");
    assert_eq!(inbox["notifications"][0]["actor"], "kim");

    assert_eq!(
        s.post(&fan, &format!("/v1/posts/{id}/cheer"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.post(&fan, &format!("/v1/posts/{id}/cheer"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT,
        "twice is once"
    );
    let (_, p) = s.get(&fan, &format!("/v1/posts/{id}")).await;
    assert_eq!(
        (p["cheers"].as_i64(), p["cheered"].as_bool()),
        (Some(1), Some(true))
    );
    assert_eq!(
        s.get(&owner, &format!("/v1/posts/{id}/cheers")).await.1["people"],
        json!(["kim"])
    );

    // A comment, signed by its author.
    let cid = new_id();
    let sig = fan
        .keys
        .sign(
            signed::COMMENT_LABEL,
            &signed::comment(&cid, &id, 0, b"Nice one"),
        )
        .unwrap();
    let comment = json!({"epoch": 0, "body": b64(b"Nice one"), "signature": b64(&sig)});
    assert_eq!(
        s.put(
            &fan,
            &format!("/v1/posts/{id}/comments/{cid}"),
            comment.clone()
        )
        .await
        .0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.put(&fan, &format!("/v1/posts/{id}/comments/{cid}"), comment)
            .await
            .0,
        StatusCode::CONFLICT
    );
    let bad_sig = json!({"epoch": 0, "body": b64(b"edited"), "signature": b64(&sig)});
    assert_eq!(
        s.put(
            &fan,
            &format!("/v1/posts/{id}/comments/{}", new_id()),
            bad_sig
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (_, cs) = s.get(&stranger, &format!("/v1/posts/{id}/comments")).await;
    assert_eq!(unb64(&cs["comments"][0]["body"]), b"Nice one");

    let (_, inbox) = s.get(&owner, "/v1/notifications").await;
    let kinds: Vec<&str> = inbox["notifications"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n["kind"].as_str().unwrap())
        .collect();
    assert_eq!(kinds, ["comment", "cheer", "follow"]);
    assert_eq!(inbox["unread"], 3);
    let top = inbox["notifications"][0]["id"].as_i64().unwrap();
    s.post(&owner, "/v1/notifications/read", json!({"up_to": top}))
        .await;
    assert_eq!(s.get(&owner, "/v1/notifications").await.1["unread"], 0);
    assert!(s
        .get(&owner, &format!("/v1/notifications?after={top}"))
        .await
        .1["notifications"]
        .as_array()
        .unwrap()
        .is_empty());

    // Held after a child-safety report, a stranger is told only "no such comment", the same as
    // for anything they cannot touch: nothing says a hold exists (review 2026-11-25, server #10).
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('comment', ?1, NULL, 'hidden', 1, 1)",
                [&cid],
            )
            .unwrap();
    });
    assert_eq!(
        s.delete(&stranger, &format!("/v1/posts/{id}/comments/{cid}"))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    s.state.with_db(|db| {
        db.conn()
            .execute("DELETE FROM mod_items WHERE item_id = ?1", [&cid])
            .unwrap();
    });
    // The stranger cannot delete the comment; the post's owner can.
    assert_eq!(
        s.delete(&stranger, &format!("/v1/posts/{id}/comments/{cid}"))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.delete(&owner, &format!("/v1/posts/{id}/comments/{cid}"))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Blocking the fan stops their actions reaching the inbox.
    s.post(&owner, "/v1/blocks/kim", json!({})).await;
    s.delete(&fan, &format!("/v1/posts/{id}/cheer")).await;
    s.post(&fan, &format!("/v1/posts/{id}/cheer"), json!({}))
        .await;
    assert_eq!(s.get(&owner, "/v1/notifications").await.1["unread"], 0);
}

#[tokio::test]
async fn a_private_profile_s_request_and_approval_are_notified() {
    let s = Server::new("notify");
    let owner = s.person("max").await;
    let fan = s.person("ned").await;
    s.profile(&owner, false).await;
    s.post(&fan, "/v1/follow/max", json!({})).await;
    assert_eq!(
        s.get(&owner, "/v1/notifications").await.1["notifications"][0]["kind"],
        "follow_request"
    );
    s.post(&fan, "/v1/follow/max", json!({})).await;
    assert_eq!(
        s.get(&owner, "/v1/notifications").await.1["notifications"]
            .as_array()
            .unwrap()
            .len(),
        1,
        "asking twice notifies once"
    );
    s.post(&owner, "/v1/requests/ned/approve", json!({})).await;
    assert_eq!(
        s.get(&fan, "/v1/notifications").await.1["notifications"][0]["kind"],
        "follow_approved"
    );
}

/// PLAN.md, phase 3: the feed works with 1,000 simulated people. Walked page by page to the end,
/// it shows every post of everyone followed exactly once, newest first, and none of a
/// stranger's, a blocked person's or a hidden one, though many posts share a millisecond.
#[tokio::test]
async fn the_feed_works_with_a_thousand_people_and_skips_no_post_at_a_page_edge() {
    let s = Server::new("feed-1000");
    let me = s.person("fran").await;
    let base = 1_790_000_000_000i64;
    let mut expected = std::collections::HashSet::new();
    {
        let mut conn = rusqlite::Connection::open(s.dir.join("waypoint.db")).unwrap();
        let tx = conn.transaction().unwrap();
        for i in 0..1_200i64 {
            let id = format!("{i:032x}");
            tx.execute(
                "INSERT INTO accounts (account_id, username, password_file, kdf_version, created_ms)
                 VALUES (?1, ?2, x'00', 1, 1)",
                rusqlite::params![id, format!("person{i}")],
            )
            .unwrap();
            // The first 1,000 are followed; 200 are strangers; 10 of the followed blocked me.
            let (followed, blocked) = (i < 1_000, i < 10);
            if followed {
                tx.execute(
                    "INSERT INTO follows (follower_id, followee_id, accepted, created_ms) VALUES (?1, ?2, 1, 1)",
                    rusqlite::params![me.id, id],
                )
                .unwrap();
            }
            if blocked {
                tx.execute(
                    "INSERT INTO blocks (blocker_id, blocked_id, created_ms) VALUES (?1, ?2, 1)",
                    rusqlite::params![id, me.id],
                )
                .unwrap();
            }
            for j in 0..3i64 {
                let post = format!("{:032x}", 1_000_000 + i * 3 + j);
                let hidden = j == 2 && i % 50 == 0;
                tx.execute(
                    "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms, hidden)
                     VALUES (?1, ?2, 'note', 'public', 0, x'00', x'00', ?3, ?3, ?4)",
                    // Seven posts share each millisecond, so page edges fall inside a group.
                    rusqlite::params![post, id, base + (i * 3 + j) / 7, hidden],
                )
                .unwrap();
                if followed && !blocked && !hidden {
                    expected.insert(post);
                }
            }
        }
        tx.commit().unwrap();
    }
    let (mut seen, mut last, mut before, mut pages) = (Vec::new(), i64::MAX, None::<i64>, 0);
    let started = std::time::Instant::now();
    loop {
        let path = match before {
            Some(b) => format!("/v1/feed?before={b}"),
            None => "/v1/feed".to_string(),
        };
        let (st, f) = s.get(&me, &path).await;
        assert_eq!(st, StatusCode::OK, "{f}");
        for p in f["posts"].as_array().unwrap() {
            let at = p["created_ms"].as_i64().unwrap();
            assert!(at <= last, "newest first");
            last = at;
        }
        seen.extend(ids(&f));
        pages += 1;
        assert!(pages < 500, "the feed ends");
        match f["next"].as_i64() {
            Some(n) => before = Some(n),
            None => break,
        }
    }
    let each = started.elapsed() / pages;
    println!("{} posts in {pages} pages, {each:?} a page", seen.len());
    let unique: std::collections::HashSet<String> = seen.iter().cloned().collect();
    assert_eq!(unique.len(), seen.len(), "no post twice");
    assert_eq!(unique, expected, "every post once, and nobody else's");
    // Far above what it takes; a page that grows with the whole server would pass it.
    assert!(each < std::time::Duration::from_secs(3), "{each:?} a page");
}
