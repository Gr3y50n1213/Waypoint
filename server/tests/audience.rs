//! Follower keys end to end: the owner seals a group key to each approved follower; followers
//! open it; someone who leaves stops getting new keys and the owner is told to rotate.

mod common;

use axum::http::StatusCode;
use common::*;
use serde_json::{json, Value};
use waypoint_core::envelope::{self, Scope};
use waypoint_core::identity::PublicIdentity;

fn envelope_for(
    owner: &Person,
    to: &Person,
    epoch: u64,
    key: &waypoint_core::crypto::SecretKey,
) -> Value {
    let scope_name = format!("followers/{}", owner.id);
    let scope = Scope {
        name: &scope_name,
        epoch,
        sender_account: &owner.id,
        recipient_account: &to.id,
    };
    json!({"username": to.name, "envelope": b64(&envelope::seal_to(&owner.keys, &to.keys.public(), &scope, key).unwrap())})
}

async fn open_mine(s: &Server, me: &Person, owner: &Person) -> Vec<(u64, Vec<u8>)> {
    let (st, r) = s
        .get(me, &format!("/v1/people/{}/audience-keys", owner.name))
        .await;
    assert_eq!(st, StatusCode::OK);
    // The follower checks the owner's keys from the server, then each envelope's signature.
    let (_, id) = s
        .get(me, &format!("/v1/people/{}/identity", owner.name))
        .await;
    let owner_keys = PublicIdentity::from_bytes(&unb64(&id["public"])).unwrap();
    let scope_name = format!("followers/{}", r["owner_account_id"].as_str().unwrap());
    r["keys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|k| {
            let epoch = k["epoch"].as_u64().unwrap();
            let scope = Scope {
                name: &scope_name,
                epoch,
                sender_account: &owner.id,
                recipient_account: &me.id,
            };
            let key =
                envelope::open_from(&me.keys, &owner_keys, &scope, &unb64(&k["envelope"])).unwrap();
            (epoch, key.as_bytes().to_vec())
        })
        .collect()
}

#[tokio::test]
async fn followers_receive_the_group_key_and_a_leaver_triggers_rotation() {
    let s = Server::new("audience");
    let owner = s.person("olive").await;
    let fan = s.person("piers").await;
    let other = s.person("quill").await;
    s.profile(&owner, false).await;
    s.follow(&fan, &owner).await;

    let (_, st) = s.get(&owner, "/v1/audience").await;
    assert_eq!(st["epoch"], 0);
    let mut missing: Vec<&str> = st["missing"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap())
        .collect();
    missing.sort();
    assert_eq!(
        missing,
        ["olive", "piers"],
        "the owner and each follower need a key"
    );

    let k1 = envelope::new_group_key().unwrap();
    let body = json!({"epoch": 1, "envelopes": [envelope_for(&owner, &owner, 1, &k1), envelope_for(&owner, &fan, 1, &k1)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", body.clone()).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", body).await.0,
        StatusCode::CONFLICT,
        "epoch 1 again"
    );
    let (_, st) = s.get(&owner, "/v1/audience").await;
    assert_eq!(
        (
            st["epoch"].as_i64(),
            st["missing"].as_array().unwrap().len()
        ),
        (Some(1), 0)
    );

    // The follower opens the same key; the owner's other devices too.
    assert_eq!(
        open_mine(&s, &fan, &owner).await,
        vec![(1, k1.as_bytes().to_vec())]
    );
    assert_eq!(
        open_mine(&s, &owner, &owner).await,
        vec![(1, k1.as_bytes().to_vec())]
    );
    // Someone who does not follow gets nothing.
    assert_eq!(
        s.get(&other, "/v1/people/olive/audience-keys").await.0,
        StatusCode::NOT_FOUND
    );

    // Envelopes only for followers and the owner.
    let bad = json!({"envelopes": [envelope_for(&owner, &other, 1, &k1)]});
    assert_eq!(
        s.put(&owner, "/v1/audience/epochs/1/keys", bad).await.0,
        StatusCode::BAD_REQUEST
    );
    let junk = json!({"envelopes": [{"username": "piers", "envelope": b64(b"junk")}]});
    assert_eq!(
        s.put(&owner, "/v1/audience/epochs/1/keys", junk).await.0,
        StatusCode::BAD_REQUEST
    );

    // A new follower is added to the current epoch.
    s.follow(&other, &owner).await;
    let (_, st) = s.get(&owner, "/v1/audience").await;
    assert_eq!(st["missing"], json!(["quill"]));
    let add = json!({"envelopes": [envelope_for(&owner, &other, 1, &k1)]});
    assert_eq!(
        s.put(&owner, "/v1/audience/epochs/2/keys", add.clone())
            .await
            .0,
        StatusCode::CONFLICT,
        "not the current epoch"
    );
    assert_eq!(
        s.put(&owner, "/v1/audience/epochs/1/keys", add).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(open_mine(&s, &other, &owner).await.len(), 1);

    // The owner removes a follower: their keys go and a new epoch is needed.
    assert_eq!(
        s.delete(&owner, "/v1/followers/piers").await.0,
        StatusCode::NO_CONTENT
    );
    let (_, st) = s.get(&owner, "/v1/audience").await;
    assert_eq!(st["needs_rotation"], true);
    assert_eq!(
        s.get(&fan, "/v1/people/olive/audience-keys").await.0,
        StatusCode::NOT_FOUND
    );

    // Epoch 2 goes to those who remain; the old follower cannot have it.
    let k2 = envelope::new_group_key().unwrap();
    let body = json!({"epoch": 2, "envelopes": [envelope_for(&owner, &owner, 2, &k2), envelope_for(&owner, &other, 2, &k2)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", body).await.0,
        StatusCode::CREATED
    );
    let (_, st) = s.get(&owner, "/v1/audience").await;
    assert_eq!(st["needs_rotation"], false);
    let keys = open_mine(&s, &other, &owner).await;
    assert_eq!(
        keys.iter().map(|k| k.0).collect::<Vec<_>>(),
        vec![1, 2],
        "remaining followers keep old epochs too"
    );
    let refused = json!({"epoch": 3, "envelopes": [envelope_for(&owner, &owner, 3, &k2), envelope_for(&owner, &fan, 3, &k2)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", refused).await.0,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn an_epoch_must_include_the_owner_and_leaving_or_blocking_rotates() {
    let s = Server::new("audience2");
    let owner = s.person("rosa").await;
    let fan = s.person("sami").await;
    s.profile(&owner, true).await;
    s.follow(&fan, &owner).await;
    let k = envelope::new_group_key().unwrap();
    let without_owner = json!({"epoch": 1, "envelopes": [envelope_for(&owner, &fan, 1, &k)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", without_owner).await.0,
        StatusCode::BAD_REQUEST
    );
    let ok = json!({"epoch": 1, "envelopes": [envelope_for(&owner, &owner, 1, &k), envelope_for(&owner, &fan, 1, &k)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", ok).await.0,
        StatusCode::CREATED
    );

    // The follower leaves on their own.
    assert_eq!(
        s.delete(&fan, "/v1/follow/rosa").await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&owner, "/v1/audience").await.1["needs_rotation"],
        true
    );

    // Blocking does the same.
    let k2 = envelope::new_group_key().unwrap();
    s.follow(&fan, &owner).await;
    let e2 = json!({"epoch": 2, "envelopes": [envelope_for(&owner, &owner, 2, &k2), envelope_for(&owner, &fan, 2, &k2)]});
    assert_eq!(
        s.post(&owner, "/v1/audience/epochs", e2).await.0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.post(&owner, "/v1/blocks/sami", json!({})).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&owner, "/v1/audience").await.1["needs_rotation"],
        true
    );
    assert_eq!(
        s.get(&fan, "/v1/people/rosa/audience-keys").await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn deleting_the_account_removes_its_group_keys() {
    let s = Server::new("audience3");
    let owner = s.person("tess").await;
    let fan = s.person("ugo").await;
    s.profile(&owner, true).await;
    s.follow(&fan, &owner).await;
    let k = envelope::new_group_key().unwrap();
    let ok = json!({"epoch": 1, "envelopes": [envelope_for(&owner, &owner, 1, &k), envelope_for(&owner, &fan, 1, &k)]});
    s.post(&owner, "/v1/audience/epochs", ok).await;
    assert_eq!(s.delete(&owner, "/v1/me").await.0, StatusCode::NO_CONTENT);
    // Nothing of the owner's is left to fetch, and the follower's own row went with the scope.
    assert_eq!(
        s.get(&fan, "/v1/people/tess/audience-keys").await.0,
        StatusCode::NOT_FOUND
    );
}
