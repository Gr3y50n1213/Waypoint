//! Photos and videos in posts: sealed on the phone with their own key (core::media), sent before
//! the post, given out only to people who may see the post, and deleted with it.

mod common;

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use common::*;
use http_body_util::BodyExt;
use serde_json::{json, Value};
use tower::ServiceExt;
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::{media, signed};

async fn raw(
    s: &Server,
    method: Method,
    path: &str,
    body: Vec<u8>,
    token: &str,
) -> (StatusCode, Vec<u8>) {
    let req = Request::builder()
        .method(method)
        .uri(path)
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .body(Body::from(body))
        .unwrap();
    let resp = s.app.clone().oneshot(req).await.unwrap();
    let st = resp.status();
    (
        st,
        resp.into_body()
            .collect()
            .await
            .unwrap()
            .to_bytes()
            .to_vec(),
    )
}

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

fn post_body(p: &Person, id: &str, audience: &str, epoch: u64, body: &[u8]) -> Value {
    let sig = p
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(id, "note", audience, epoch, body),
        )
        .unwrap();
    json!({"kind": "note", "audience": audience, "epoch": epoch, "body": b64(body), "signature": b64(&sig)})
}

#[tokio::test]
async fn media_is_sent_first_given_only_to_the_audience_and_deleted_with_the_post() {
    let s = Server::new("media-audience");
    let owner = s.person("mira").await;
    let fan = s.person("fan").await;
    let stranger = s.person("stranger").await;
    s.profile(&owner, false).await;
    s.follow(&fan, &owner).await;
    let group = first_epoch(&s, &owner, &[&fan]).await;

    // The phone seals the photo with its own key and sends it before the post.
    let post_id = new_id();
    let item = new_id();
    let photo = b"\xFF\xD8 a photo of the ridge \xFF\xD9".to_vec();
    let (key, sealed) = media::seal(&item, &photo).unwrap();
    let (st, _) = raw(
        &s,
        Method::PUT,
        &format!("/v1/media/{item}?post={post_id}"),
        sealed.clone(),
        &owner.token,
    )
    .await;
    assert_eq!(st, StatusCode::NO_CONTENT);

    // Before the post arrives nobody else can fetch it; its owner can.
    let path = format!("/v1/media/{item}");
    assert_eq!(
        raw(&s, Method::GET, &path, vec![], &fan.token).await.0,
        StatusCode::NOT_FOUND
    );
    let (st, got) = raw(&s, Method::GET, &path, vec![], &owner.token).await;
    assert_eq!((st, &got), (StatusCode::OK, &sealed));

    // The post (for followers) carries the key, sealed under the follower key.
    let body = json!({"text": "First frost", "media": [{"id": item, "key": b64(key.as_bytes()), "kind": "photo"}]}).to_string();
    let scope = format!("followers/{}", owner.id);
    let sealed_body = envelope::seal_content(&group, &scope, 1, &post_id, body.as_bytes()).unwrap();
    let (st, _) = s
        .put(
            &owner,
            &format!("/v1/posts/{post_id}"),
            post_body(&owner, &post_id, "followers", 1, &sealed_body),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);

    // A follower fetches the sealed bytes and opens them with the key from the post.
    let (st, got) = raw(&s, Method::GET, &path, vec![], &fan.token).await;
    assert_eq!(st, StatusCode::OK);
    assert_ne!(got, photo, "the server holds only ciphertext");
    assert_eq!(media::open(&item, key.as_bytes(), &got).unwrap(), photo);

    // Someone who may not see the post gets nothing, not even a hint the item exists.
    assert_eq!(
        raw(&s, Method::GET, &path, vec![], &stranger.token).await.0,
        StatusCode::NOT_FOUND
    );
    // Nor can they overwrite or delete it.
    assert_eq!(
        raw(
            &s,
            Method::PUT,
            &format!("/v1/media/{item}?post={}", new_id()),
            vec![1],
            &stranger.token
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        raw(&s, Method::DELETE, &path, vec![], &stranger.token)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    // Or attach media to someone else's post.
    assert_eq!(
        raw(
            &s,
            Method::PUT,
            &format!("/v1/media/{}?post={post_id}", new_id()),
            vec![1],
            &stranger.token
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );

    // A blocked follower loses it too.
    let (st, _) = s
        .post(&owner, &format!("/v1/blocks/{}", fan.name), json!({}))
        .await;
    assert!(st.is_success(), "block: {st}");
    assert_eq!(
        raw(&s, Method::GET, &path, vec![], &fan.token).await.0,
        StatusCode::NOT_FOUND
    );

    // Deleting the post deletes its media.
    let (st, _) = s.delete(&owner, &format!("/v1/posts/{post_id}")).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(
        raw(&s, Method::GET, &path, vec![], &owner.token).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn limits_hold_size_count_and_quota() {
    let s = Server::with("media-limits", |mut c| {
        c.media_quota_bytes = 1000;
        c
    });
    let owner = s.person("lena").await;
    let post_id = new_id();
    let put = |id: String, n: usize| {
        let path = format!("/v1/media/{id}?post={post_id}");
        let tok = owner.token.clone();
        let s = &s;
        async move { raw(s, Method::PUT, &path, vec![7u8; n], &tok).await.0 }
    };
    assert_eq!(put("short".into(), 10).await, StatusCode::BAD_REQUEST);
    assert_eq!(put(new_id(), 0).await, StatusCode::BAD_REQUEST);
    // Quota: 1000 bytes in all.
    let a = new_id();
    assert_eq!(put(a.clone(), 600).await, StatusCode::NO_CONTENT);
    assert_eq!(put(new_id(), 600).await, StatusCode::INSUFFICIENT_STORAGE);
    // Replacing an item counts only its new size.
    assert_eq!(put(a.clone(), 900).await, StatusCode::NO_CONTENT);
    assert_eq!(
        raw(
            &s,
            Method::DELETE,
            &format!("/v1/media/{a}"),
            vec![],
            &owner.token
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    // At most 8 items per post.
    for _ in 0..8 {
        assert_eq!(put(new_id(), 10).await, StatusCode::NO_CONTENT);
    }
    assert_eq!(put(new_id(), 10).await, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn a_public_post_s_media_is_readable_by_anyone_signed_in_but_still_sealed() {
    let s = Server::new("media-public");
    let owner = s.person("pia").await;
    let other = s.person("other").await;
    let post_id = new_id();
    let item = new_id();
    let (key, sealed) = media::seal(&item, b"video bytes").unwrap();
    raw(
        &s,
        Method::PUT,
        &format!("/v1/media/{item}?post={post_id}"),
        sealed,
        &owner.token,
    )
    .await;
    let body = json!({"text": "Track night", "media": [{"id": item, "key": b64(key.as_bytes()), "kind": "video"}]}).to_string();
    let (st, _) = s
        .put(
            &owner,
            &format!("/v1/posts/{post_id}"),
            post_body(&owner, &post_id, "public", 0, body.as_bytes()),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, got) = raw(
        &s,
        Method::GET,
        &format!("/v1/media/{item}"),
        vec![],
        &other.token,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(
        media::open(&item, key.as_bytes(), &got).unwrap(),
        b"video bytes"
    );
}

#[tokio::test]
async fn an_item_cannot_be_swapped_once_its_post_is_out() {
    // Safety review L1: viewers keep their check of an item by its id, and a reported photo must
    // not be swapped for another before anything is held.
    let s = Server::new("media-fixed");
    let owner = s.person("pia").await;
    let post_id = new_id();
    let item = new_id();
    let (key, sealed) = media::seal(&item, b"photo bytes").unwrap();
    let put = |bytes: Vec<u8>, post: String| {
        let path = format!("/v1/media/{item}?post={post}");
        let tok = owner.token.clone();
        let s = &s;
        async move { raw(s, Method::PUT, &path, bytes, &tok).await.0 }
    };
    assert_eq!(
        put(vec![9u8; 20], post_id.clone()).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        put(sealed.clone(), post_id.clone()).await,
        StatusCode::NO_CONTENT,
        "before the post is out it may still change"
    );
    let body = json!({"text": "Track night", "media": [{"id": item, "key": b64(key.as_bytes()), "kind": "photo"}]}).to_string();
    let (st, _) = s
        .put(
            &owner,
            &format!("/v1/posts/{post_id}"),
            post_body(&owner, &post_id, "public", 0, body.as_bytes()),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(
        put(sealed.clone(), post_id.clone()).await,
        StatusCode::NO_CONTENT,
        "the same bytes again (a lost answer) are fine"
    );
    assert_eq!(
        put(vec![8u8; 20], post_id.clone()).await,
        StatusCode::CONFLICT,
        "other bytes are refused"
    );
    assert_eq!(
        put(sealed.clone(), new_id()).await,
        StatusCode::CONFLICT,
        "and it cannot move to another post"
    );
    let (_, got) = raw(
        &s,
        Method::GET,
        &format!("/v1/media/{item}"),
        vec![],
        &owner.token,
    )
    .await;
    assert_eq!(
        media::open(&item, key.as_bytes(), &got).unwrap(),
        b"photo bytes"
    );

    // Removing the item and sending other bytes under its id is refused too (full review
    // 2026-11-17), and so is reusing the ids of a deleted post.
    let (st, _) = raw(
        &s,
        Method::DELETE,
        &format!("/v1/media/{item}"),
        vec![],
        &owner.token,
    )
    .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(
        put(vec![8u8; 20], post_id.clone()).await,
        StatusCode::CONFLICT,
        "a removed item's id stays spent"
    );
    let post2 = new_id();
    let item2 = new_id();
    let (key2, sealed2) = media::seal(&item2, b"second photo").unwrap();
    let path2 = format!("/v1/media/{item2}?post={post2}");
    assert_eq!(
        raw(&s, Method::PUT, &path2, sealed2, &owner.token).await.0,
        StatusCode::NO_CONTENT
    );
    let body2 = json!({"text": "Hills", "media": [{"id": item2, "key": b64(key2.as_bytes()), "kind": "photo"}]}).to_string();
    let (st, _) = s
        .put(
            &owner,
            &format!("/v1/posts/{post2}"),
            post_body(&owner, &post2, "public", 0, body2.as_bytes()),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, _) = s
        .call(
            Method::DELETE,
            &format!("/v1/posts/{post2}"),
            None,
            Some(&owner.token),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(
        raw(&s, Method::PUT, &path2, vec![7u8; 20], &owner.token)
            .await
            .0,
        StatusCode::CONFLICT,
        "a deleted post's ids stay spent"
    );
}
