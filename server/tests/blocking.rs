//! Stage 3's rule: a blocked person cannot see, cheer, comment on, message or find you, and
//! neither can you them.

mod common;

use axum::http::StatusCode;
use common::*;
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::signed;

fn seal(sender: &Person, to: &Person, scope_name: &str, epoch: u64, key: &SecretKey) -> Value {
    let scope = Scope {
        name: scope_name,
        epoch,
        sender_account: &sender.id,
        recipient_account: &to.id,
    };
    json!({"username": to.name, "envelope": b64(&envelope::seal_to(&sender.keys, &to.keys.public(), &scope, key).unwrap())})
}

#[tokio::test]
async fn a_blocked_person_cannot_see_cheer_comment_message_or_find_you() {
    let s = Server::new("blocking");
    let me = s.person("mira").await;
    let them = s.person("pest").await;
    s.profile(&me, true).await;
    s.profile(&them, true).await;
    s.follow(&them, &me).await;

    // A public post of mine, and a conversation we already had.
    let post = new_id();
    let body = br#"{"text":"Ridge at dawn"}"#;
    let sig = me
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&post, "note", "public", 0, body),
        )
        .unwrap();
    s.put(&me, &format!("/v1/posts/{post}"), json!({"kind": "note", "audience": "public", "epoch": 0, "body": b64(body), "signature": b64(&sig)})).await;
    let conv = new_id();
    let scope = format!("conversation/{conv}");
    let key = envelope::new_group_key().unwrap();
    let (st, _) = s.post(&them, "/v1/conversations", json!({"id": conv, "members": ["mira"], "envelopes": [seal(&them, &them, &scope, 1, &key), seal(&them, &me, &scope, 1, &key)]})).await;
    assert_eq!(st, StatusCode::OK);
    let send = |who: &Person, text: &str| {
        let mid = new_id();
        let body = envelope::seal_content(&key, &scope, 1, &mid, text.as_bytes()).unwrap();
        let sig = who
            .keys
            .sign(
                signed::MESSAGE_LABEL,
                &signed::chat_message(&mid, &conv, 1, &body),
            )
            .unwrap();
        (
            format!("/v1/conversations/{conv}/messages/{mid}"),
            json!({"epoch": 1, "body": b64(&body), "signature": b64(&sig)}),
        )
    };
    let (path, b) = send(&them, "hi");
    assert_eq!(
        s.put(&them, &path, b).await.0,
        StatusCode::OK,
        "before the block they could"
    );

    assert_eq!(
        s.post(&me, "/v1/blocks/pest", json!({})).await.0,
        StatusCode::NO_CONTENT
    );

    // See: the post, my profile, the Feed.
    assert_eq!(
        s.get(&them, &format!("/v1/posts/{post}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&them, "/v1/people/mira").await.0,
        StatusCode::NOT_FOUND
    );
    let (_, feed) = s.get(&them, "/v1/feed").await;
    assert!(feed["posts"]
        .as_array()
        .unwrap()
        .iter()
        .all(|p| p["owner"] != "mira"));
    // Cheer and comment.
    assert!(!s
        .post(&them, &format!("/v1/posts/{post}/cheer"), json!({}))
        .await
        .0
        .is_success());
    let cid = new_id();
    let csig = them
        .keys
        .sign(
            signed::COMMENT_LABEL,
            &signed::comment(&cid, &post, 0, b"rude"),
        )
        .unwrap();
    assert!(!s
        .put(
            &them,
            &format!("/v1/posts/{post}/comments/{cid}"),
            json!({"epoch": 0, "body": b64(b"rude"), "signature": b64(&csig)})
        )
        .await
        .0
        .is_success());
    // Message: not in the old conversation, not in a new one; and not me to them either.
    let (path, b) = send(&them, "still there?");
    assert_eq!(s.put(&them, &path, b).await.0, StatusCode::FORBIDDEN);
    let (path, b) = send(&me, "go away");
    assert_eq!(s.put(&me, &path, b).await.0, StatusCode::FORBIDDEN);
    let conv2 = new_id();
    let scope2 = format!("conversation/{conv2}");
    let key2 = envelope::new_group_key().unwrap();
    let start = json!({"id": conv2, "members": ["mira"], "envelopes": [seal(&them, &them, &scope2, 1, &key2), seal(&them, &me, &scope2, 1, &key2)]});
    assert!(!s
        .post(&them, "/v1/conversations", start)
        .await
        .0
        .is_success());
    // Find.
    let (_, found) = s.get(&them, "/v1/search?q=mira").await;
    assert!(found.to_string().find("\"mira\"").is_none());
}
