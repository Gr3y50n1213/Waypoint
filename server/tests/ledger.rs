//! The ledger on the server (plan-to-launch phase D1): entries are checked and appended, a name
//! label can only be your own username's, one account holds a label, and what the server hands
//! out (heads, inclusion proofs, label proofs) checks out on the phone's side.
mod common;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::{Person, Server};
use serde_json::{json, Value};
use waypoint_core::account_log::{sign, Action, Entry, Signatures, SignedEntry};
use waypoint_core::device_login;
use waypoint_core::identity::{Identity, PublicIdentity};
use waypoint_core::ledger::{leaf_hash, verify_inclusion, SignedHead, HEAD_LABEL};
use waypoint_core::names::verify_label;
use waypoint_server::{AppState, Config};

fn today() -> u32 {
    let ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64;
    (ms / (24 * 60 * 60 * 1000)) as u32
}

fn bytes(v: &Value) -> Vec<u8> {
    B64.decode(v.as_str().unwrap()).unwrap()
}

fn create(p: &Person, device: &Identity, label: [u8; 32]) -> SignedEntry {
    let entry = Entry {
        account_id: p.id.clone(),
        seq: 0,
        prev: [0; 32],
        day: today(),
        action: Action::Create {
            identity: p.keys.public().as_bytes().to_vec(),
            device: device.public().as_bytes().to_vec(),
            label,
        },
    };
    let sigs = Signatures {
        new_identity: Some(sign::new_identity(&p.keys, &entry).unwrap()),
        new_device: Some(sign::new_device(device, &entry).unwrap()),
        ..Default::default()
    };
    SignedEntry { entry, sigs }
}

async fn post_entry(s: &Server, p: &Person, e: &SignedEntry) -> (StatusCode, Value) {
    s.post(
        p,
        "/v1/ledger/entries",
        json!({ "entry": B64.encode(e.encode().unwrap()) }),
    )
    .await
}

#[tokio::test]
async fn an_account_claims_its_own_name_and_the_phone_can_check_everything_the_server_says() {
    let s = Server::new("ledger");
    let alice = s.person("alice").await;
    let bob = s.person("bob").await;

    let (st, name) = s.get(&alice, "/v1/names/alice").await;
    assert_eq!(st, StatusCode::OK);
    assert!(name["account_id"].is_null());
    let label: [u8; 32] = bytes(&name["label"]).try_into().unwrap();
    let proof: [u8; 80] = bytes(&name["proof"]).try_into().unwrap();

    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);

    // Someone else cannot write alice's entries, nor claim alice's name for themselves.
    let (st, _) = post_entry(&s, &bob, &first).await;
    assert_eq!(st, StatusCode::FORBIDDEN);
    let bob_phone = Identity::generate().unwrap();
    let (st, r) = post_entry(&s, &bob, &create(&bob, &bob_phone, label)).await;
    assert_eq!(st, StatusCode::BAD_REQUEST, "{r}");

    let (st, r) = post_entry(&s, &alice, &first).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(r["index"], 0);
    // The same entry again is not the next one.
    let (st, _) = post_entry(&s, &alice, &first).await;
    assert_eq!(st, StatusCode::CONFLICT);

    let (_, name) = s.get(&alice, "/v1/names/alice").await;
    assert_eq!(name["account_id"], alice.id.as_str());

    // The head is signed by the server, and the label proof checks with its name key.
    let (st, h) = s.get(&alice, "/v1/ledger/head").await;
    assert_eq!(st, StatusCode::OK);
    let head: SignedHead = postcard::from_bytes(&bytes(&h["head"])).unwrap();
    assert_eq!(head.head.size, 1);
    let server_key = PublicIdentity::from_bytes(s.state.server_public().as_bytes()).unwrap();
    server_key
        .verify(HEAD_LABEL, &head.head.message(), &head.sequencer_sig)
        .unwrap();
    let name_key: [u8; 32] = bytes(&h["name_key"]).try_into().unwrap();
    assert_eq!(verify_label(&name_key, "alice", &proof).unwrap(), label);

    // Alice's entries come with a proof that they are in the head the phone holds.
    let (st, a) = s
        .get(&alice, &format!("/v1/ledger/accounts/{}", alice.id))
        .await;
    assert_eq!(st, StatusCode::OK);
    let e = &a["entries"][0];
    let entry = bytes(&e["entry"]);
    let path: Vec<[u8; 32]> = e["proof"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| bytes(p).try_into().unwrap())
        .collect();
    verify_inclusion(
        &leaf_hash(&entry),
        0,
        head.head.size,
        &path,
        &head.head.root,
    )
    .unwrap();
    assert_eq!(SignedEntry::decode(&entry).unwrap(), first);

    // The next entry: adding a tablet, signed by the identity, the phone and the tablet.
    let tablet = Identity::generate().unwrap();
    let next = Entry {
        account_id: alice.id.clone(),
        seq: 1,
        prev: first.hash().unwrap(),
        day: today(),
        action: Action::AddDevice {
            device: tablet.public().as_bytes().to_vec(),
        },
    };
    let add = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &next).unwrap()),
            device: Some(sign::device(&phone, &next).unwrap()),
            new_device: Some(sign::new_device(&tablet, &next).unwrap()),
            ..Default::default()
        },
        entry: next,
    };
    let (st, r) = post_entry(&s, &alice, &add).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(r["index"], 1);

    // Not signed in: no names.
    let (st, _) = s
        .call(axum::http::Method::GET, "/v1/names/alice", None, None)
        .await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn an_entry_dated_another_day_is_refused() {
    let s = Server::new("ledger-day");
    let alice = s.person("alice").await;
    let (_, name) = s.get(&alice, "/v1/names/alice").await;
    let label: [u8; 32] = bytes(&name["label"]).try_into().unwrap();
    let phone = Identity::generate().unwrap();
    let mut e = create(&alice, &phone, label);
    e.entry.day -= 1;
    e.sigs.new_identity = Some(sign::new_identity(&alice.keys, &e.entry).unwrap());
    e.sigs.new_device = Some(sign::new_device(&phone, &e.entry).unwrap());
    let (st, r) = post_entry(&s, &alice, &e).await;
    assert_eq!(st, StatusCode::BAD_REQUEST, "{r}");
}

// ---- Device keys: signing in, a new phone by password, removal, reset and deletion ----

fn node_of(s: &Server) -> [u8; 32] {
    s.state.server_public().fingerprint()
}

async fn label_of(s: &Server, p: &Person) -> [u8; 32] {
    let (_, name) = s.get(p, &format!("/v1/names/{}", p.name)).await;
    bytes(&name["label"]).try_into().unwrap()
}

/// Whether a session still works.
async fn me(s: &Server, token: &str) -> StatusCode {
    s.call(Method::GET, "/v1/me", None, Some(token)).await.0
}

async fn post_entry_as(s: &Server, token: &str, e: &SignedEntry) -> (StatusCode, Value) {
    let body = json!({ "entry": B64.encode(e.encode().unwrap()) });
    s.call(Method::POST, "/v1/ledger/entries", Some(body), Some(token))
        .await
}

/// Asks the node to co-sign an entry. Its signature, ready for `Signatures::node`, if it agrees.
async fn cosign(s: &Server, token: &str, e: &Entry) -> (StatusCode, Option<([u8; 32], Vec<u8>)>) {
    let body = json!({ "entry": B64.encode(postcard::to_stdvec(e).unwrap()) });
    let (st, r) = s
        .call(Method::POST, "/v1/ledger/cosign", Some(body), Some(token))
        .await;
    let sig = (st == StatusCode::OK).then(|| {
        (
            bytes(&r["node"]).try_into().unwrap(),
            bytes(&r["signature"]),
        )
    });
    (st, sig)
}

/// Signs in with a device key, as the app does. `node` is the node the phone means to reach.
async fn device_sign_in(
    s: &Server,
    account_id: &str,
    device: &Identity,
    node: &[u8; 32],
) -> (StatusCode, String) {
    let start =
        json!({ "account_id": account_id, "device": B64.encode(device.public().fingerprint()) });
    let (st, o) = s
        .call(Method::POST, "/v1/auth/device/start", Some(start), None)
        .await;
    assert_eq!(st, StatusCode::OK, "{o}");
    let challenge: [u8; 32] = bytes(&o["challenge"]).try_into().unwrap();
    let sig = device_login::sign(device, node, account_id, &challenge).unwrap();
    let done = json!({ "login_id": o["login_id"], "signature": B64.encode(sig), "device_name": "Test phone" });
    let (st, r) = s
        .call(Method::POST, "/v1/auth/device/finish", Some(done), None)
        .await;
    (
        st,
        r["session_token"].as_str().unwrap_or_default().to_string(),
    )
}

/// The entry that follows `after` in the account's chain.
fn next(account_id: &str, after: &SignedEntry, action: Action) -> Entry {
    Entry {
        account_id: account_id.into(),
        seq: after.entry.seq + 1,
        prev: after.hash().unwrap(),
        day: today(),
        action,
    }
}

fn publish(k: &Identity, account_id: &str, name: &str) -> Value {
    json!({
        "public": B64.encode(k.public().as_bytes()),
        "claim": B64.encode(k.claim(account_id, name).unwrap()),
        "sealed": B64.encode(vec![1u8; 73]),
    })
}

#[tokio::test]
async fn the_first_entry_must_name_the_identity_keys_the_account_published() {
    let s = Server::new("ledger-identity");
    let alice = s.person("alice").await;
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let other = Identity::generate().unwrap();
    let entry = Entry {
        account_id: alice.id.clone(),
        seq: 0,
        prev: [0; 32],
        day: today(),
        action: Action::Create {
            identity: other.public().as_bytes().to_vec(),
            device: phone.public().as_bytes().to_vec(),
            label,
        },
    };
    let e = SignedEntry {
        sigs: Signatures {
            new_identity: Some(sign::new_identity(&other, &entry).unwrap()),
            new_device: Some(sign::new_device(&phone, &entry).unwrap()),
            ..Default::default()
        },
        entry,
    };
    let (st, r) = post_entry(&s, &alice, &e).await;
    assert_eq!(st, StatusCode::BAD_REQUEST, "{r}");
    let (st, r) = post_entry(&s, &alice, &create(&alice, &phone, label)).await;
    assert_eq!(st, StatusCode::OK, "{r}");

    // From then on the ledger says which keys are the account's: no others can be published.
    let (st, _) = s
        .put(
            &alice,
            "/v1/me/identity",
            publish(&other, &alice.id, "alice"),
        )
        .await;
    assert_eq!(st, StatusCode::CONFLICT);
    let (st, _) = s
        .put(
            &alice,
            "/v1/me/identity",
            publish(&alice.keys, &alice.id, "alice"),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
}

#[tokio::test]
async fn a_phone_signs_in_with_its_device_key_until_it_is_removed() {
    let s = Server::new("ledger-device");
    let alice = s.person("alice").await;
    let bob = s.person("bob").await;
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);
    let node = node_of(&s);

    let (st, phone_session) = device_sign_in(&s, &alice.id, &phone, &node).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(me(&s, &phone_session).await, StatusCode::OK);

    // A signature made for another node, a key that is not one of the account's devices, an
    // account that does not exist, and the phone under someone else's account: all the same no.
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &[9u8; 32]).await.0,
        StatusCode::UNAUTHORIZED
    );
    let stranger = Identity::generate().unwrap();
    assert_eq!(
        device_sign_in(&s, &alice.id, &stranger, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, "00000000000000000000000000000000", &phone, &node)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, &bob.id, &phone, &node).await.0,
        StatusCode::UNAUTHORIZED
    );

    // One challenge gives one session: the same answer a second time is refused.
    let start =
        json!({ "account_id": alice.id, "device": B64.encode(phone.public().fingerprint()) });
    let (_, o) = s
        .call(Method::POST, "/v1/auth/device/start", Some(start), None)
        .await;
    let challenge: [u8; 32] = bytes(&o["challenge"]).try_into().unwrap();
    let sig = device_login::sign(&phone, &node, &alice.id, &challenge).unwrap();
    let done = json!({ "login_id": o["login_id"], "signature": B64.encode(sig) });
    assert_eq!(
        s.call(
            Method::POST,
            "/v1/auth/device/finish",
            Some(done.clone()),
            None
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        s.call(Method::POST, "/v1/auth/device/finish", Some(done), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );

    // A device key proves the phone, not the person: such a session gets no co-signature and
    // cannot delete the account, however new it is.
    let tablet = Identity::generate().unwrap();
    let add_tablet = next(
        &alice.id,
        &first,
        Action::AddDevice {
            device: tablet.public().as_bytes().to_vec(),
        },
    );
    assert_eq!(
        cosign(&s, &phone_session, &add_tablet).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.call(Method::DELETE, "/v1/me", None, Some(&phone_session))
            .await
            .0,
        StatusCode::FORBIDDEN
    );

    // A tablet with only the password: the node co-signs in place of an older device. Only for
    // the caller's own account, and not for other kinds of change.
    let (tablet_pw, _) = s.login("alice").await;
    let bobs = Entry {
        account_id: bob.id.clone(),
        ..add_tablet.clone()
    };
    assert_eq!(cosign(&s, &tablet_pw, &bobs).await.0, StatusCode::FORBIDDEN);
    let remove_phone = next(
        &alice.id,
        &first,
        Action::RemoveDevice {
            device: phone.public().fingerprint(),
        },
    );
    assert_eq!(
        cosign(&s, &tablet_pw, &remove_phone).await.0,
        StatusCode::BAD_REQUEST
    );
    let (st, node_sig) = cosign(&s, &tablet_pw, &add_tablet).await;
    assert_eq!(st, StatusCode::OK);
    let add = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &add_tablet).unwrap()),
            new_device: Some(sign::new_device(&tablet, &add_tablet).unwrap()),
            node: node_sig,
            ..Default::default()
        },
        entry: add_tablet,
    };
    let mut bare = add.clone();
    bare.sigs.node = None;
    assert_eq!(
        post_entry_as(&s, &tablet_pw, &bare).await.0,
        StatusCode::BAD_REQUEST
    );
    let (st, r) = post_entry_as(&s, &tablet_pw, &add).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let (st, tablet_session) = device_sign_in(&s, &alice.id, &tablet, &node).await;
    assert_eq!(st, StatusCode::OK);
    // And a sign-in that never brought an entry, so no device is known for it.
    let (loose, _) = s.login("alice").await;

    // The device list names each session's device key, so the phone can find it in the ledger.
    // Signing the tablet's key session out stops its key signing in again: signed out means the
    // password, not just the key it still holds.
    let (_, list) = s
        .call(Method::GET, "/v1/devices", None, Some(&alice.token))
        .await;
    let tablet_fp = B64.encode(tablet.public().fingerprint());
    let keyed: Vec<&Value> = list["devices"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|d| d["device"] == tablet_fp.as_str())
        .collect();
    assert_eq!(
        keyed.len(),
        2,
        "the password session that brought the entry and the key session: {list}"
    );
    assert!(
        list["devices"]
            .as_array()
            .unwrap()
            .iter()
            .any(|d| d.get("device").is_none()),
        "a session with no key has none"
    );
    let key_session = keyed.iter().find(|d| d["name"] == "Test phone").unwrap();
    let path = format!("/v1/devices/{}", key_session["id"].as_str().unwrap());
    assert_eq!(
        s.call(Method::DELETE, &path, None, Some(&alice.token))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(me(&s, &tablet_session).await, StatusCode::UNAUTHORIZED);
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &node).await.0,
        StatusCode::OK,
        "the phone is untouched"
    );

    // Alice removes the tablet from her phone. Every session of the tablet ends, and so does
    // the one nobody can place; the phone carries on.
    let remove = next(
        &alice.id,
        &add,
        Action::RemoveDevice {
            device: tablet.public().fingerprint(),
        },
    );
    let remove = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &remove).unwrap()),
            device: Some(sign::device(&phone, &remove).unwrap()),
            ..Default::default()
        },
        entry: remove,
    };
    let (st, r) = post_entry(&s, &alice, &remove).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    for gone in [&tablet_pw, &tablet_session, &loose] {
        assert_eq!(me(&s, gone).await, StatusCode::UNAUTHORIZED);
    }
    assert_eq!(me(&s, &alice.token).await, StatusCode::OK);
    assert_eq!(me(&s, &phone_session).await, StatusCode::OK);
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &node).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn a_reset_with_the_password_puts_out_the_old_keys_and_every_other_session() {
    let s = Server::new("ledger-reset");
    let alice = s.person("alice").await;
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);
    let node = node_of(&s);
    let (st, thief_session) = device_sign_in(&s, &alice.id, &phone, &node).await;
    assert_eq!(st, StatusCode::OK);

    // The phone is stolen. Alice signs in on a new one with her password and resets the account.
    let (fresh_pw, _) = s.login("alice").await;
    let (new_keys, new_phone) = (Identity::generate().unwrap(), Identity::generate().unwrap());
    let reset = |generation: u64| {
        next(
            &alice.id,
            &first,
            Action::Reset {
                identity: new_keys.public().as_bytes().to_vec(),
                device: new_phone.public().as_bytes().to_vec(),
                generation,
            },
        )
    };
    assert_eq!(
        cosign(&s, &fresh_pw, &reset(5)).await.0,
        StatusCode::CONFLICT
    );
    // The thief holds the phone, not the password: no co-signature for a reset of their own.
    assert_eq!(
        cosign(&s, &thief_session, &reset(1)).await.0,
        StatusCode::FORBIDDEN
    );
    let entry = reset(1);
    let (st, node_sig) = cosign(&s, &fresh_pw, &entry).await;
    assert_eq!(st, StatusCode::OK);
    let e = SignedEntry {
        sigs: Signatures {
            new_identity: Some(sign::new_identity(&new_keys, &entry).unwrap()),
            new_device: Some(sign::new_device(&new_phone, &entry).unwrap()),
            node: node_sig,
            ..Default::default()
        },
        entry,
    };
    let (st, r) = post_entry_as(&s, &fresh_pw, &e).await;
    assert_eq!(st, StatusCode::OK, "{r}");

    assert_eq!(me(&s, &alice.token).await, StatusCode::UNAUTHORIZED);
    assert_eq!(me(&s, &thief_session).await, StatusCode::UNAUTHORIZED);
    assert_eq!(me(&s, &fresh_pw).await, StatusCode::OK);
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &new_phone, &node).await.0,
        StatusCode::OK
    );

    // The new identity keys replace the old ones for followers; the old ones are refused.
    let (st, _) = s
        .call(
            Method::PUT,
            "/v1/me/identity",
            Some(publish(&alice.keys, &alice.id, "alice")),
            Some(&fresh_pw),
        )
        .await;
    assert_eq!(st, StatusCode::CONFLICT);
    let (st, _) = s
        .call(
            Method::PUT,
            "/v1/me/identity",
            Some(publish(&new_keys, &alice.id, "alice")),
            Some(&fresh_pw),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    let (_, mine) = s
        .call(Method::GET, "/v1/me/identity", None, Some(&fresh_pw))
        .await;
    assert_eq!(bytes(&mine["public"]), new_keys.public().as_bytes());
}

#[tokio::test]
async fn deleting_the_account_closes_its_chain_and_frees_the_name() {
    let s = Server::new("ledger-delete");
    let alice = s.person("alice").await;
    let bob = s.person("bob").await;
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);

    // A Delete entry sent by the phone is not how an account ends: that takes a fresh login.
    let del = next(&alice.id, &first, Action::Delete);
    let del = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &del).unwrap()),
            device: Some(sign::device(&phone, &del).unwrap()),
            ..Default::default()
        },
        entry: del,
    };
    assert_eq!(
        post_entry(&s, &alice, &del).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(s.delete(&alice, "/v1/me").await.0, StatusCode::NO_CONTENT);

    // The node closed the chain itself, and the name is free.
    let (_, name) = s.get(&bob, "/v1/names/alice").await;
    assert!(name["account_id"].is_null());
    let (_, a) = s
        .get(&bob, &format!("/v1/ledger/accounts/{}", alice.id))
        .await;
    let entries = a["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 2);
    let last = SignedEntry::decode(&bytes(&entries[1]["entry"])).unwrap();
    assert_eq!(last.entry.action, Action::Delete);
    assert_eq!(
        last.sigs.node.as_ref().map(|(fp, _)| *fp),
        Some(node_of(&s))
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &node_of(&s)).await.0,
        StatusCode::UNAUTHORIZED
    );

    // Someone new takes the name, with their own keys.
    let again = s.person("alice").await;
    assert_ne!(again.id, alice.id);
    let (st, r) = post_entry(
        &s,
        &again,
        &create(&again, &Identity::generate().unwrap(), label),
    )
    .await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let (_, name) = s.get(&bob, "/v1/names/alice").await;
    assert_eq!(name["account_id"], again.id.as_str());
}

/// Changes the password the way the app does, to the same "pw" (so `login` keeps working).
async fn change_password(s: &Server, token: &str, name: &str) -> StatusCode {
    use waypoint_core::account::client;
    let c1 = client::register_start(b"pw").unwrap();
    let body = json!({ "message": B64.encode(&c1.message) });
    let (st, r) = s
        .call(
            Method::POST,
            "/v1/me/password/start",
            Some(body),
            Some(token),
        )
        .await;
    if st != StatusCode::OK {
        return st;
    }
    let c2 = c1
        .finish(b"pw", name.as_bytes(), &bytes(&r["message"]))
        .unwrap();
    let body = json!({ "message": B64.encode(&c2.message), "key_bundle": B64.encode([7u8; 64]) });
    s.call(
        Method::POST,
        "/v1/me/password/finish",
        Some(body),
        Some(token),
    )
    .await
    .0
}

/// A phone signed in with the password proves its device key, so it may use it again.
async fn trust(
    s: &Server,
    token: &str,
    account_id: &str,
    device: &Identity,
    node: &[u8; 32],
) -> StatusCode {
    let start =
        json!({ "account_id": account_id, "device": B64.encode(device.public().fingerprint()) });
    let (_, o) = s
        .call(Method::POST, "/v1/auth/device/start", Some(start), None)
        .await;
    let challenge: [u8; 32] = bytes(&o["challenge"]).try_into().unwrap();
    let sig = device_login::sign(device, node, account_id, &challenge).unwrap();
    let body = json!({ "login_id": o["login_id"], "signature": B64.encode(sig) });
    s.call(
        Method::POST,
        "/v1/auth/device/trust",
        Some(body),
        Some(token),
    )
    .await
    .0
}

#[tokio::test]
async fn a_password_change_stops_other_phones_signing_in_with_their_keys_until_they_use_it() {
    let s = Server::new("ledger-trust");
    let alice = s.person("alice").await;
    let node = node_of(&s);
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);

    // A tablet joins with the password (the node co-signs).
    let tablet = Identity::generate().unwrap();
    let (tablet_pw, _) = s.login("alice").await;
    let add_tablet = next(
        &alice.id,
        &first,
        Action::AddDevice {
            device: tablet.public().as_bytes().to_vec(),
        },
    );
    let (_, node_sig) = cosign(&s, &tablet_pw, &add_tablet).await;
    let add = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &add_tablet).unwrap()),
            new_device: Some(sign::new_device(&tablet, &add_tablet).unwrap()),
            node: node_sig,
            ..Default::default()
        },
        entry: add_tablet,
    };
    assert_eq!(post_entry_as(&s, &tablet_pw, &add).await.0, StatusCode::OK);
    let (st, phone_session) = device_sign_in(&s, &alice.id, &phone, &node).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::OK
    );

    // A stolen, unlocked phone signs in with its key. It cannot add its thief's phone, nor take
    // out the owner's tablet, nor win trust back for anything: those need the password.
    let thief = Identity::generate().unwrap();
    let add_thief = next(
        &alice.id,
        &add,
        Action::AddDevice {
            device: thief.public().as_bytes().to_vec(),
        },
    );
    let add_thief = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &add_thief).unwrap()),
            device: Some(sign::device(&phone, &add_thief).unwrap()),
            new_device: Some(sign::new_device(&thief, &add_thief).unwrap()),
            ..Default::default()
        },
        entry: add_thief,
    };
    assert_eq!(
        post_entry_as(&s, &phone_session, &add_thief).await.0,
        StatusCode::FORBIDDEN
    );
    let drop_tablet = next(
        &alice.id,
        &add,
        Action::RemoveDevice {
            device: tablet.public().fingerprint(),
        },
    );
    let drop_tablet = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &drop_tablet).unwrap()),
            device: Some(sign::device(&phone, &drop_tablet).unwrap()),
            ..Default::default()
        },
        entry: drop_tablet,
    };
    assert_eq!(
        post_entry_as(&s, &phone_session, &drop_tablet).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        trust(&s, &phone_session, &alice.id, &phone, &node).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        change_password(&s, &phone_session, "alice").await,
        StatusCode::FORBIDDEN
    );

    // Alice changes the password on the phone (its first session belongs to the phone). The
    // tablet is signed out, and its key no longer signs it in; the phone's still does.
    assert_eq!(
        change_password(&s, &alice.token, "alice").await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(me(&s, &tablet_pw).await, StatusCode::UNAUTHORIZED);
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (st, phone_again) = device_sign_in(&s, &alice.id, &phone, &node).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(me(&s, &phone_session).await, StatusCode::UNAUTHORIZED);

    // The tablet signs in with the new password and proves its key: it may use it again. A
    // proof for another account's sign-in is refused.
    let (tablet_again, _) = s.login("alice").await;
    let bob = s.person("bob").await;
    assert_eq!(
        trust(&s, &bob.token, &alice.id, &tablet, &node).await,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        trust(&s, &tablet_again, &alice.id, &tablet, &node).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::OK
    );

    // Signing out, a phone may take itself out of the ledger with its own session.
    let leave = next(
        &alice.id,
        &add,
        Action::RemoveDevice {
            device: phone.public().fingerprint(),
        },
    );
    let leave = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &leave).unwrap()),
            device: Some(sign::device(&phone, &leave).unwrap()),
            ..Default::default()
        },
        entry: leave,
    };
    let (st, r) = post_entry_as(&s, &phone_again, &leave).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(
        device_sign_in(&s, &alice.id, &phone, &node).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node).await.0,
        StatusCode::OK
    );
}

/// A new phone added by QR code from a signed-in phone: its session token (made "pairing").
async fn pair_new_phone(s: &Server, approver_token: &str, account_id: &str) -> String {
    use tower::ServiceExt;
    use waypoint_core::pairing::{self, Joiner};
    let j = Joiner::generate().unwrap();
    let start = json!({"device_name": "New phone", "bundle": B64.encode(j.public())});
    let (st, r) = s
        .call(Method::POST, "/v1/pair/start", Some(start), None)
        .await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let pair_id = r["pair_id"].as_str().unwrap().to_string();
    let poll_token = r["poll_token"].as_str().unwrap().to_string();
    let (_, seen) = s
        .call(
            Method::GET,
            &format!("/v1/pair/{pair_id}"),
            None,
            Some(approver_token),
        )
        .await;
    // The server never sees the master key; any key will do for the test.
    let master = waypoint_core::crypto::SecretKey::from_bytes([3u8; 32]);
    let a = pairing::approve(
        &master,
        account_id,
        &pair_id,
        &bytes(&seen["bundle"]),
        &j.commitment(),
    )
    .unwrap();
    let body = json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct), "sealed": B64.encode(&a.sealed)});
    let (st, _) = s
        .call(
            Method::POST,
            &format!("/v1/pair/{pair_id}/approve"),
            Some(body),
            Some(approver_token),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let req = axum::http::Request::builder()
        .method(Method::GET)
        .uri(format!("/v1/pair/{pair_id}/result"))
        .header("x-pair-token", poll_token)
        .body(axum::body::Body::empty())
        .unwrap();
    let resp = s.app.clone().oneshot(req).await.unwrap();
    let raw = http_body_util::BodyExt::collect(resp.into_body())
        .await
        .unwrap()
        .to_bytes();
    let done: Value = serde_json::from_slice(&raw).unwrap();
    assert_eq!(done["status"], "approved");
    done["session_token"].as_str().unwrap().to_string()
}

#[tokio::test]
async fn a_phone_added_by_qr_code_joins_with_the_node_co_signature_but_cannot_reset() {
    let s = Server::new("ledger-pairing");
    let alice = s.person("alice").await;
    let label = label_of(&s, &alice).await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);

    // The new phone has the master key (so the identity keys) and a fresh "pairing" session.
    let paired = pair_new_phone(&s, &alice.token, &alice.id).await;
    let tablet = Identity::generate().unwrap();
    let add_tablet = next(
        &alice.id,
        &first,
        Action::AddDevice {
            device: tablet.public().as_bytes().to_vec(),
        },
    );
    let (st, node_sig) = cosign(&s, &paired, &add_tablet).await;
    assert_eq!(st, StatusCode::OK);
    let add = SignedEntry {
        sigs: Signatures {
            identity: Some(sign::identity(&alice.keys, &add_tablet).unwrap()),
            new_device: Some(sign::new_device(&tablet, &add_tablet).unwrap()),
            node: node_sig,
            ..Default::default()
        },
        entry: add_tablet,
    };
    let (st, r) = post_entry_as(&s, &paired, &add).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(
        device_sign_in(&s, &alice.id, &tablet, &node_of(&s)).await.0,
        StatusCode::OK
    );

    // A reset puts out every device: another device's approval is not enough for it.
    let new_keys = Identity::generate().unwrap();
    let reset = next(
        &alice.id,
        &add,
        Action::Reset {
            identity: new_keys.public().as_bytes().to_vec(),
            device: Identity::generate().unwrap().public().as_bytes().to_vec(),
            generation: 1,
        },
    );
    assert_eq!(cosign(&s, &paired, &reset).await.0, StatusCode::FORBIDDEN);
}

/// The host's `admin delete` is a program of its own, run beside the server: the account goes
/// with everything of it, the deletion is noted for restores, and the running server's ledger
/// carries on after it.
#[tokio::test]
async fn the_host_can_delete_an_account_while_the_server_runs() {
    let s = Server::new("ledger-host-delete");
    let alice = s.person("alice").await;
    let bob = s.person("bob").await;
    for p in [&alice, &bob] {
        let phone = Identity::generate().unwrap();
        let first = create(p, &phone, label_of(&s, p).await);
        assert_eq!(post_entry(&s, p, &first).await.0, StatusCode::OK);
    }
    let host = AppState::open(Config::for_tests(s.dir.clone())).unwrap();
    assert!(host.delete_account("nobody").is_err());
    host.delete_account("alice").unwrap();
    drop(host);

    assert_eq!(me(&s, &alice.token).await, StatusCode::UNAUTHORIZED);
    assert_eq!(me(&s, &bob.token).await, StatusCode::OK);
    let (_, name) = s.get(&bob, "/v1/names/alice").await;
    assert!(name["account_id"].is_null(), "the name is free");
    let noted = std::fs::read_to_string(s.dir.join("deleted-accounts")).unwrap();
    assert!(noted.contains(&alice.id), "a restore deletes it again");

    // The server writes its next entry after the host's.
    assert_eq!(s.delete(&bob, "/v1/me").await.0, StatusCode::NO_CONTENT);
}

/// Two programs write the same database and log: the server and the host's `admin delete`. An
/// entry must be made from what is there once the other program's write has finished, never from
/// what was read before it: or one account could get two entries with the same number, in a log
/// nobody can mend.
#[tokio::test]
async fn an_entry_is_made_after_another_programs_write_not_from_before_it() {
    let s = Server::new("ledger-other-writer");
    let alice = s.person("alice").await;
    let phone = Identity::generate().unwrap();
    let first = create(&alice, &phone, label_of(&s, &alice).await);
    assert_eq!(post_entry(&s, &alice, &first).await.0, StatusCode::OK);
    let host = AppState::open(Config::for_tests(s.dir.clone())).unwrap();

    // The other program is in the middle of closing the account's history: it holds the lock.
    let other = rusqlite::Connection::open(s.dir.join("waypoint.db")).unwrap();
    other.execute_batch("BEGIN IMMEDIATE").unwrap();
    let gone = other
        .execute(
            "DELETE FROM ledger_state WHERE account_id = ?1",
            [&alice.id],
        )
        .unwrap();
    assert_eq!(gone, 1);
    let finish = std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(700));
        other.execute_batch("COMMIT").unwrap();
    });

    host.delete_account("alice").unwrap();
    finish.join().unwrap();
    let count: i64 = rusqlite::Connection::open(s.dir.join("waypoint.db"))
        .unwrap()
        .query_row("SELECT COUNT(*) FROM ledger_entries", [], |r| r.get(0))
        .unwrap();
    assert_eq!(count, 1, "an entry was made from what was read before");
}
