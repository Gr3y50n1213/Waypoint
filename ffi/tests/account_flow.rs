//! The account steps the app runs, driven the way the app drives them: the Rust bridge does the
//! secret work, and a plain HTTP carrier (here, the real server router) moves the messages.
//! This is the app's sign-up, login, recovery and password change without the screens.

use axum::body::Body;
use axum::http::{Method, Request, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use tower::ServiceExt;

mod common;
use common::*;

#[tokio::test]
async fn signing_up_then_logging_in_on_a_fresh_start_opens_the_same_account() {
    let _g = lock().await;
    let p = Phone::new("signup");
    p.sign_up("Maria.Runs", "a long password").await;
    let (token, id) = p.log_in("Maria.Runs", "a long password").await.unwrap();
    let text = p.set_recovery(&token, &id).await;
    assert_eq!(text.matches('-').count(), 10, "11 groups");
    assert!(p.core("account_has_master", json!({})).unwrap()["has"]
        .as_bool()
        .unwrap());

    // Signing out forgets the key; logging in again opens the stored bundle, not a new one.
    p.core("account_forget", json!({})).unwrap();
    assert!(!p.core("account_has_master", json!({})).unwrap()["has"]
        .as_bool()
        .unwrap());
    let (_, id2) = p.log_in("maria.runs", "a long password").await.unwrap();
    assert_eq!(id, id2);
    assert!(p.core("account_has_master", json!({})).unwrap()["has"]
        .as_bool()
        .unwrap());
}

#[tokio::test]
async fn a_passkey_secret_seals_the_master_key_and_opens_it_again_after_sign_out() {
    let _g = lock().await;
    let p = Phone::new("passkey");
    p.sign_up("maria", "a long password").await;
    let (_, id) = p.log_in("maria", "a long password").await.unwrap();
    let before = p.core("account_master_export", json!({})).unwrap()["hex"].clone();
    // WebAuthn writes ids and PRF results in base64url without padding.
    let cred = "Y3JlZC0x";
    let prf = "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM";
    let bundle = p
        .core(
            "account_passkey_wrap",
            json!({"account_id": id, "credential_id": cred, "prf": prf}),
        )
        .unwrap()["bundle"]
        .clone();

    p.core("account_forget", json!({})).unwrap();
    assert!(!p.core("account_has_master", json!({})).unwrap()["has"]
        .as_bool()
        .unwrap());
    // With no master key open there is nothing to seal.
    assert_eq!(
        p.core(
            "account_passkey_wrap",
            json!({"account_id": id, "credential_id": cred, "prf": prf})
        )
        .err()
        .as_deref(),
        Some("no_master_key")
    );
    // Another passkey, or a missing secret, does not open it.
    let other = "BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ";
    let wrong = p.core(
        "account_passkey_unlock",
        json!({"account_id": id, "credential_id": cred, "bundle": bundle, "prf": other}),
    );
    assert_eq!(wrong.err().as_deref(), Some("passkey_wrong_key"));
    let short = p.core(
        "account_passkey_unlock",
        json!({"account_id": id, "credential_id": cred, "bundle": bundle, "prf": "AAAA"}),
    );
    assert_eq!(short.err().as_deref(), Some("passkey_no_secret"));
    assert!(!p.core("account_has_master", json!({})).unwrap()["has"]
        .as_bool()
        .unwrap());

    p.core(
        "account_passkey_unlock",
        json!({"account_id": id, "credential_id": cred, "bundle": bundle, "prf": prf}),
    )
    .unwrap();
    assert_eq!(
        p.core("account_master_export", json!({})).unwrap()["hex"],
        before,
        "the same master key"
    );
}

#[tokio::test]
async fn a_private_bio_is_sealed_for_this_account_only_and_needs_the_open_key() {
    let _g = lock().await;
    let p = Phone::new("own");
    p.sign_up("maria", "a long password").await;
    let (_, id) = p.log_in("maria", "a long password").await.unwrap();
    let body = "RWFybHkgcnVucy4="; // "Early runs."
    let sealed = p
        .core(
            "account_own_seal",
            json!({"account_id": id, "purpose": "profile-bio", "body": body}),
        )
        .unwrap()["sealed"]
        .clone();
    let opened = p
        .core(
            "account_own_open",
            json!({"account_id": id, "purpose": "profile-bio", "sealed": sealed}),
        )
        .unwrap();
    assert_eq!(opened["body"], body);
    // Another account id, or another purpose, does not open it.
    assert_eq!(
        p.core(
            "account_own_open",
            json!({"account_id": "someone-else", "purpose": "profile-bio", "sealed": sealed})
        )
        .err()
        .as_deref(),
        Some("own_unreadable")
    );
    assert!(p
        .core(
            "account_own_seal",
            json!({"account_id": id, "purpose": "anything", "body": body})
        )
        .is_err());
    // Signed out (no master key in memory), nothing is sealed or opened.
    p.core("account_forget", json!({})).unwrap();
    assert_eq!(
        p.core(
            "account_own_open",
            json!({"account_id": id, "purpose": "profile-bio", "sealed": sealed})
        )
        .err()
        .as_deref(),
        Some("no_master_key")
    );
}

#[tokio::test]
async fn a_wrong_password_is_found_on_the_phone_with_one_clear_code() {
    let _g = lock().await;
    let p = Phone::new("wrong");
    p.sign_up("nina", "right password").await;
    assert_eq!(
        p.log_in("nina", "wrong password").await.unwrap_err(),
        "login_failed"
    );
    // A name that does not exist gives the same code, so the screen cannot tell the two apart.
    assert_eq!(p.log_in("nobody", "x").await.unwrap_err(), "login_failed");
    assert!(p.log_in("nina", "right password").await.is_ok());
}

#[tokio::test]
async fn bad_names_and_empty_passwords_are_refused_before_anything_is_sent() {
    let _g = lock().await;
    let p = Phone::new("bad");
    let b = p
        .core("account_register_begin", json!({"password": "pw"}))
        .unwrap();
    assert_eq!(
        p.core(
            "account_register_finish",
            json!({"flow": b["flow"], "username": "a!", "message": "AAAA"})
        )
        .unwrap_err(),
        "bad_username"
    );
    assert_eq!(
        p.core("account_register_begin", json!({"password": ""}))
            .unwrap_err(),
        "empty_password"
    );
}

#[tokio::test]
async fn a_forgotten_password_is_recovered_and_the_new_key_replaces_the_old() {
    let _g = lock().await;
    let p = Phone::new("recover");
    p.sign_up("oscar", "old password").await;
    let (token, id) = p.log_in("oscar", "old password").await.unwrap();
    let key = p.set_recovery(&token, &id).await;
    p.core("account_forget", json!({})).unwrap();

    // A typo is caught on the phone, before anything is sent.
    let mut typo = key.clone().into_bytes();
    typo[0] = if typo[0] == b'7' { b'8' } else { b'7' };
    let typo = String::from_utf8(typo).unwrap();
    assert_eq!(
        p.recover("oscar", &typo, "new password").await.unwrap_err(),
        "bad_recovery_text"
    );

    // A well-formed key that belongs to nobody is refused by the server, with no detail.
    let stranger = {
        p.core("account_recovery_new", json!({"account_id": id}))
            .unwrap_err(); // no master key yet
        p.log_in("oscar", "old password").await.unwrap();
        let k = p
            .core("account_recovery_new", json!({"account_id": id}))
            .unwrap();
        p.core("account_forget", json!({})).unwrap();
        k["text"].as_str().unwrap().to_string()
    };
    assert_eq!(
        p.recover("oscar", &stranger, "new password")
            .await
            .unwrap_err(),
        "server 401"
    );

    let new_key = p.recover("oscar", &key, "new password").await.unwrap();
    assert_ne!(new_key, key);
    assert_eq!(
        p.log_in("oscar", "old password").await.unwrap_err(),
        "login_failed"
    );
    p.log_in("oscar", "new password").await.unwrap();
    // The old key stops working; the new one works.
    assert_eq!(
        p.recover("oscar", &key, "third").await.unwrap_err(),
        "server 401"
    );
    p.recover("oscar", &new_key, "third").await.unwrap();
}

#[tokio::test]
async fn the_recovery_key_typed_back_is_compared_ignoring_case_and_dashes() {
    let _g = lock().await;
    let p = Phone::new("confirm");
    p.sign_up("paul", "pw").await;
    let (token, id) = p.log_in("paul", "pw").await.unwrap();
    let key = p.set_recovery(&token, &id).await;
    let loose = key.to_lowercase().replace('-', " ");
    assert!(p
        .core(
            "account_recovery_matches",
            json!({"text": key, "typed": loose})
        )
        .unwrap()["same"]
        .as_bool()
        .unwrap());
    let other = p
        .core("account_recovery_new", json!({"account_id": id}))
        .unwrap()["text"]
        .as_str()
        .unwrap()
        .to_string();
    assert!(!p
        .core(
            "account_recovery_matches",
            json!({"text": key, "typed": other})
        )
        .unwrap()["same"]
        .as_bool()
        .unwrap());
}

#[tokio::test]
async fn changing_the_password_keeps_the_account_and_the_recovery_key() {
    let _g = lock().await;
    let p = Phone::new("change");
    p.sign_up("rosa", "first password").await;
    let (token, id) = p.log_in("rosa", "first password").await.unwrap();
    let key = p.set_recovery(&token, &id).await;
    assert_eq!(
        p.change_password(&token, "rosa", &id, "second password")
            .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        p.log_in("rosa", "first password").await.unwrap_err(),
        "login_failed"
    );
    p.log_in("rosa", "second password").await.unwrap();
    p.core("account_forget", json!({})).unwrap();
    p.recover("rosa", &key, "after recovery").await.unwrap();
}

#[tokio::test]
async fn changing_the_password_needs_the_master_key_in_memory() {
    let _g = lock().await;
    let p = Phone::new("nomaster");
    p.core("account_forget", json!({})).unwrap();
    let b = p
        .core("account_register_begin", json!({"password": "new"}))
        .unwrap();
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/auth/register/start",
            json!({"username": "sam", "message": b["message"]}),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    let err = p
        .core(
            "account_register_finish",
            json!({"flow": b["flow"], "username": "sam", "account_id": "x", "message": r["message"]}),
        )
        .unwrap_err();
    assert_eq!(err, "no_master_key");
}

use waypoint_core::model::Sport;
use waypoint_core::sync::Kind;

#[tokio::test]
async fn another_account_signing_in_on_the_same_phone_never_backs_up_the_first_ones_things() {
    // Full review 2026-11-17: a shared tablet put the first person's runs into the second
    // person's backup.
    let _g = lock().await;
    let (p, a, _) = two_devices("switch").await;
    a.add_activity("Parent's run", 30);
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 1);
    // The parent's follow list is on the tablet too.
    a.store()
        .set_sealed_note("follow_list", b"parent's people")
        .unwrap();
    // The parent signs out; the teenager signs in on the same tablet (the same database).
    p.sign_up("walker", "pw").await;
    let (token, id) = p.log_in("walker", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "walker"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let teen = Device::new(&p, "a", 1, &token, &id);
    assert_eq!(
        teen.sync(&p).await.unwrap().uploaded,
        0,
        "the parent's run and people stay out of this backup"
    );
    assert_eq!(
        teen.store().sealed_note("follow_list").unwrap(),
        None,
        "not merged into the teen's"
    );
    assert_eq!(
        teen.store()
            .sealed_note(&format!("follow_list@{}", a.account_id))
            .unwrap()
            .as_deref(),
        Some(&b"parent's people"[..]),
        "put aside for the parent"
    );
    teen.add_activity("Teen's walk", 20);
    assert_eq!(
        teen.sync(&p).await.unwrap().uploaded,
        1,
        "their own goes up"
    );
    let (_, l) = p
        .http(Method::GET, "/v1/blobs?since=0", Value::Null, Some(&token))
        .await;
    assert_eq!(l["items"].as_array().unwrap().len(), 1);
    assert_eq!(
        teen.names(),
        ["Parent's run", "Teen's walk"],
        "both stay on the tablet"
    );
}

#[tokio::test]
async fn a_second_phone_restores_everything_the_first_recorded() {
    let _g = lock().await;
    let (p, a, b) = two_devices("restore").await;
    a.add_activity("Morning run", 30);
    a.add_activity("Evening run", 45);
    let route = waypoint_core::route::Route {
        name: "River loop".into(),
        sport: Sport::Run,
        source: waypoint_core::route::RouteSource::Drawn,
        points: vec![
            waypoint_core::route::RoutePoint {
                lat: 48.6,
                lon: 2.02,
                ele_m: None,
            },
            waypoint_core::route::RoutePoint {
                lat: 48.61,
                lon: 2.02,
                ele_m: None,
            },
        ],
        created_ms: 5,
    };
    a.store().insert_route(&route).unwrap();

    let first = a.sync(&p).await.unwrap();
    assert_eq!(first.uploaded, 3);
    let second = b.sync(&p).await.unwrap();
    assert_eq!(second.downloaded, 3);
    assert_eq!(b.names(), ["Evening run", "Morning run"]);
    assert_eq!(b.store().load_all_routes().unwrap()[0].1.name, "River loop");
    // Nothing is left to do on either side.
    assert_eq!(a.sync(&p).await.unwrap(), Report::default());
    assert_eq!(b.sync(&p).await.unwrap(), Report::default());
}

#[tokio::test]
async fn what_the_server_holds_is_not_readable_without_the_master_key() {
    let _g = lock().await;
    let (p, a, _b) = two_devices("opaque").await;
    a.add_activity("A very distinctive activity name 4417", 30);
    a.sync(&p).await.unwrap();
    // Read the stored blob straight from the server and look for the name.
    let (_, list) = p
        .http(Method::GET, "/v1/blobs", Value::Null, Some(&a.token))
        .await;
    let id = list["items"][0]["id"].as_str().unwrap();
    let (_, blob) = p
        .http(
            Method::GET,
            &format!("/v1/blobs/{id}"),
            Value::Null,
            Some(&a.token),
        )
        .await;
    let data = B64.decode(blob["data"].as_str().unwrap()).unwrap();
    assert!(!data.windows(8).any(|w| w == b"distinct"));
    // After signing out (the master key is forgotten) the blob cannot be applied.
    p.core("account_forget", json!({})).unwrap();
    let err = p
        .core("sync_apply", a.args(json!({"kind": "activity", "id": id, "seq": 1, "wrapped_key": blob["wrapped_key"], "data": blob["data"]})))
        .unwrap_err();
    assert_eq!(err, "no_master_key");
}

#[tokio::test]
async fn an_edit_on_one_phone_reaches_the_other() {
    let _g = lock().await;
    let (p, a, b) = two_devices("edit").await;
    let id = a.add_activity("Before", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let st = a.store();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.name = "After".into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 1);
    let got = b.sync(&p).await.unwrap();
    assert_eq!(got.downloaded, 1);
    assert_eq!(b.names(), ["After"]);
}

#[tokio::test]
async fn a_deletion_on_one_phone_reaches_the_other() {
    let _g = lock().await;
    let (p, a, b) = two_devices("delete").await;
    let id = a.add_activity("Doomed", 30);
    a.add_activity("Kept", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    a.store()
        .remove_item(
            Kind::Activity,
            &waypoint_core::store::ActivityId::from_hex(&id).unwrap(),
        )
        .unwrap();
    assert_eq!(a.sync(&p).await.unwrap().deleted_remote, 1);
    let got = b.sync(&p).await.unwrap();
    assert_eq!(got.deleted_local, 1);
    assert_eq!(b.names(), ["Kept"]);
    assert_eq!(b.sync(&p).await.unwrap(), Report::default());
}

#[tokio::test]
async fn edits_on_both_phones_to_one_field_keep_the_later_edit() {
    // ADR 0033: merged against the version both last synced; the name changed on both, so the
    // later edit (B's, written second) wins on both phones, whichever syncs first.
    let _g = lock().await;
    let (p, a, b) = two_devices("clash").await;
    let id = a.add_activity("Original", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    for (d, name) in [(&a, "From A"), (&b, "From B")] {
        let st = d.store();
        let (mut act, meta) = st.get_with_meta(&aid).unwrap();
        act.name = name.into();
        st.write_with_meta(&aid, &act, &meta).unwrap();
    }
    a.sync(&p).await.unwrap(); // A is first
    let r = b.sync(&p).await.unwrap(); // B finds the clash: A's version comes down and is merged
    assert_eq!((r.kept_local, r.downloaded, r.uploaded), (0, 1, 1), "{r:?}");
    a.sync(&p).await.unwrap();
    assert_eq!(
        (a.names(), b.names()),
        (vec!["From B".to_string()], vec!["From B".to_string()])
    );
}

#[tokio::test]
async fn an_edit_here_beats_a_deletion_elsewhere() {
    let _g = lock().await;
    let (p, a, b) = two_devices("editdel").await;
    let id = a.add_activity("Contested", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    a.store().remove_item(Kind::Activity, &aid).unwrap();
    a.sync(&p).await.unwrap();
    let st = b.store();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.name = "Edited".into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
    let r = b.sync(&p).await.unwrap();
    assert_eq!((r.kept_local, r.uploaded), (1, 1));
    a.sync(&p).await.unwrap();
    assert_eq!(
        a.names(),
        ["Edited"],
        "the edit came back to the phone that deleted it"
    );
}

#[tokio::test]
async fn a_deletion_here_beats_an_edit_elsewhere() {
    let _g = lock().await;
    let (p, a, b) = two_devices("deledit").await;
    let id = a.add_activity("Contested", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    let st = a.store();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.name = "Edited".into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
    a.sync(&p).await.unwrap();
    b.store().remove_item(Kind::Activity, &aid).unwrap();
    b.sync(&p).await.unwrap();
    a.sync(&p).await.unwrap();
    assert!(a.names().is_empty() && b.names().is_empty());
}

#[tokio::test]
async fn sync_calls_refuse_bad_input() {
    let _g = lock().await;
    let (p, a, _b) = two_devices("bad").await;
    assert!(p
        .core(
            "sync_pack",
            a.args(json!({"kind": "photo", "id": "00112233445566778899aabbccddeeff"}))
        )
        .is_err());
    assert!(p
        .core(
            "sync_pack",
            a.args(json!({"kind": "activity", "id": "nothex"}))
        )
        .is_err());
    assert!(
        p.core(
            "sync_pack",
            a.args(json!({"kind": "activity", "id": "00112233445566778899aabbccddeeff"}))
        )
        .is_err(),
        "no such item"
    );
    assert!(p
        .core("sync_apply", a.args(json!({"kind": "activity", "id": "00112233445566778899aabbccddeeff", "seq": 1, "wrapped_key": "AAAA", "data": "AAAA"})))
        .is_err());
    assert!(a.names().is_empty(), "nothing was stored");
}

// ---------------------------------------------------------------------------------------------
// Adding a phone with a QR code, the way the app does it.
// ---------------------------------------------------------------------------------------------

impl Phone {
    /// The new phone starts: fresh keys, the server's pairing id, and the QR text to show.
    /// Returns (flow, pair id, poll token, QR text).
    async fn pair_start(&self, name: &str) -> (u64, String, String, String) {
        let b = self.core("account_pair_begin", json!({})).unwrap();
        let (s, r) = self
            .http(
                Method::POST,
                "/v1/pair/start",
                json!({"device_name": name, "bundle": b["bundle"]}),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::OK);
        let pair_id = r["pair_id"].as_str().unwrap().to_string();
        let qr = self
            .core(
                "account_pair_qr",
                json!({"pair_id": pair_id, "flow": b["flow"]}),
            )
            .unwrap();
        (
            b["flow"].as_u64().unwrap(),
            pair_id,
            r["poll_token"].as_str().unwrap().into(),
            qr["text"].as_str().unwrap().into(),
        )
    }

    /// The signed-in phone scans the code and approves. Returns the code the app would show, or
    /// the HTTP status that stopped it.
    async fn pair_approve(&self, token: &str, account_id: &str, qr: &str) -> Result<(), String> {
        let parsed = self.core("account_pair_parse", json!({"text": qr}))?;
        let pair_id = parsed["pair_id"].as_str().unwrap();
        let (s, seen) = self
            .http(
                Method::GET,
                &format!("/v1/pair/{pair_id}"),
                Value::Null,
                Some(token),
            )
            .await;
        if s != StatusCode::OK {
            return Err(format!("server {}", s.as_u16()));
        }
        let a = self.core(
            "account_pair_approve",
            json!({"account_id": account_id, "pair_id": pair_id, "commitment": parsed["commitment"], "secret": parsed["secret"], "bundle": seen["bundle"]}),
        )?;
        let (s, _) = self
            .http(
                Method::POST,
                &format!("/v1/pair/{pair_id}/approve"),
                a,
                Some(token),
            )
            .await;
        if s == StatusCode::NO_CONTENT {
            Ok(())
        } else {
            Err(format!("server {}", s.as_u16()))
        }
    }

    /// The new phone collects the answer and opens it. Returns its session token and account id.
    async fn pair_finish(
        &self,
        flow: u64,
        pair_id: &str,
        poll_token: &str,
    ) -> Result<(String, String), String> {
        let req = Request::builder()
            .method(Method::GET)
            .uri(format!("/v1/pair/{pair_id}/result"))
            .header("x-pair-token", poll_token)
            .body(Body::empty())
            .unwrap();
        let resp = self.app.clone().oneshot(req).await.unwrap();
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let r: Value = serde_json::from_slice(&bytes).unwrap();
        if r["status"] != "approved" {
            return Err(r["status"].as_str().unwrap_or("none").to_string());
        }
        self.core(
            "account_pair_finish",
            json!({
                "flow": flow, "account_id": r["account_id"], "pair_id": pair_id,
                "eph_pub": r["eph_pub"], "pq_ct": r["pq_ct"], "sealed": r["sealed"],
            }),
        )?;
        Ok((
            r["session_token"].as_str().unwrap().into(),
            r["account_id"].as_str().unwrap().into(),
        ))
    }

    fn master_hex(&self) -> String {
        self.core("account_master_export", json!({})).unwrap()["hex"]
            .as_str()
            .unwrap()
            .to_string()
    }
}

#[tokio::test]
async fn a_new_phone_is_added_with_a_qr_code_and_gets_the_same_master_key_and_a_session() {
    let _g = lock().await;
    let p = Phone::new("addphone");
    p.sign_up("quinn", "pw").await;
    let (token, id) = p.log_in("quinn", "pw").await.unwrap();
    let original = p.master_hex();

    let (flow, pair_id, poll_token, qr) = p.pair_start("Tab S11+").await;
    assert!(qr.starts_with("waypoint-pair:2:"));
    assert!(
        !qr.contains(&poll_token),
        "the poll token never goes in the code"
    );
    // Stand in for the other phone: it has no master key until the answer arrives.
    p.core("account_master_import", json!({"hex": "11".repeat(32)}))
        .unwrap();
    assert_ne!(p.master_hex(), original);
    // The approver is this phone's earlier self: put its key back for the approval step.
    p.core("account_master_import", json!({"hex": original}))
        .unwrap();
    p.pair_approve(&token, &id, &qr).await.unwrap();
    p.core("account_master_import", json!({"hex": "11".repeat(32)}))
        .unwrap();

    let (new_token, account) = p.pair_finish(flow, &pair_id, &poll_token).await.unwrap();
    assert_eq!(account, id);
    assert_eq!(
        p.master_hex(),
        original,
        "the new phone now holds the account's master key"
    );
    // It can use the account: its session works and an activity backed up before can be opened.
    let (s, _) = p
        .http(Method::GET, "/v1/me", Value::Null, Some(&new_token))
        .await;
    assert_eq!(s, StatusCode::OK);
    let (_, devices) = p
        .http(Method::GET, "/v1/devices", Value::Null, Some(&new_token))
        .await;
    assert!(devices["devices"]
        .as_array()
        .unwrap()
        .iter()
        .any(|d| d["name"] == "Tab S11+" && d["current"] == true));
}

#[tokio::test]
async fn an_answer_the_server_made_up_gives_the_new_phone_nothing() {
    // Review 2026-12-01: the server has the new phone's public keys, so it could answer a
    // pairing itself, with a master key it chose.
    let _g = lock().await;
    let p = Phone::new("madeup");
    p.sign_up("una", "pw").await;
    let (token, id) = p.log_in("una", "pw").await.unwrap();
    p.core("account_forget", json!({})).unwrap();
    let (flow, pair_id, _, _) = p.pair_start("New phone").await;
    let (_, seen) = p
        .http(
            Method::GET,
            &format!("/v1/pair/{pair_id}"),
            Value::Null,
            Some(&token),
        )
        .await;
    let bundle = B64.decode(seen["bundle"].as_str().unwrap()).unwrap();
    let theirs = waypoint_core::crypto::SecretKey::from_bytes([9; 32]);
    let a = waypoint_core::pairing::approve(
        &theirs,
        &id,
        &pair_id,
        &bundle,
        &waypoint_core::pairing::commitment_of(&bundle),
    )
    .unwrap();
    let err = p
        .core(
            "account_pair_finish",
            json!({
                "flow": flow, "account_id": id, "pair_id": pair_id,
                "eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct),
                "sealed": B64.encode(&a.sealed),
            }),
        )
        .unwrap_err();
    assert_eq!(err, "pairing_unreadable");
    assert_eq!(
        p.core("account_has_master", json!({})).unwrap()["has"],
        json!(false)
    );
}

#[tokio::test]
async fn a_code_from_an_older_app_reads_as_one_without_a_secret() {
    let _g = lock().await;
    let p = Phone::new("oldqr");
    let old = format!(
        "waypoint-pair:1:ffeeddccbbaa99887766554433221100:{}",
        "01".repeat(32)
    );
    let parsed = p.core("account_pair_parse", json!({"text": old})).unwrap();
    assert!(parsed["secret"].is_null());
    // A code for a flow that is not a pairing's is never made.
    assert_eq!(
        p.core("account_pair_qr", json!({"pair_id": "x", "flow": 999_999}))
            .unwrap_err(),
        "flow_expired"
    );
}

#[tokio::test]
async fn a_server_that_swaps_the_new_phones_keys_is_caught_before_anything_is_sealed() {
    let _g = lock().await;
    let p = Phone::new("swap");
    p.sign_up("rhea", "pw").await;
    let (token, id) = p.log_in("rhea", "pw").await.unwrap();
    let (_, _, _, qr) = p.pair_start("Honest phone").await;
    // The attacker's own pairing, which the server shows in place of the real one.
    let (_, attacker_id, _, _) = p.pair_start("Attacker").await;
    let parsed = p.core("account_pair_parse", json!({"text": qr})).unwrap();
    let (_, attacker_seen) = p
        .http(
            Method::GET,
            &format!("/v1/pair/{attacker_id}"),
            Value::Null,
            Some(&token),
        )
        .await;
    let err = p
        .core(
            "account_pair_approve",
            json!({"account_id": id, "pair_id": attacker_id, "commitment": parsed["commitment"], "bundle": attacker_seen["bundle"]}),
        )
        .unwrap_err();
    assert_eq!(err, "commitment_mismatch");
}

#[tokio::test]
async fn scanned_text_that_is_not_a_pairing_code_is_refused_on_the_phone() {
    let _g = lock().await;
    let p = Phone::new("badqr");
    for bad in [
        "",
        "hello",
        "https://example.org",
        "waypoint-pair:1:xyz",
        "waypoint-pair:9:ffeeddccbbaa99887766554433221100:00",
    ] {
        assert_eq!(
            p.core("account_pair_parse", json!({"text": bad}))
                .unwrap_err(),
            "bad_pairing",
            "{bad:?}"
        );
    }
}

#[tokio::test]
async fn approving_without_the_master_key_is_refused() {
    let _g = lock().await;
    let p = Phone::new("nokey");
    p.sign_up("sol", "pw").await;
    let (_, _, _, qr) = p.pair_start("Phone").await;
    p.core("account_forget", json!({})).unwrap();
    let parsed = p.core("account_pair_parse", json!({"text": qr})).unwrap();
    let err = p
        .core(
            "account_pair_approve",
            json!({"account_id": "x", "pair_id": parsed["pair_id"], "commitment": parsed["commitment"], "bundle": "AAAA"}),
        )
        .unwrap_err();
    assert_eq!(err, "no_master_key");
}

#[tokio::test]
async fn a_refused_pairing_tells_the_new_phone_and_gives_it_nothing() {
    let _g = lock().await;
    let p = Phone::new("refused");
    p.sign_up("tess", "pw").await;
    let (token, _) = p.log_in("tess", "pw").await.unwrap();
    let (flow, pair_id, poll_token, _) = p.pair_start("Stranger").await;
    let (s, _) = p
        .http(
            Method::POST,
            &format!("/v1/pair/{pair_id}/deny"),
            Value::Null,
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        p.pair_finish(flow, &pair_id, &poll_token)
            .await
            .unwrap_err(),
        "denied"
    );
}

#[tokio::test]
async fn identity_keys_are_made_once_published_and_opened_on_a_second_phone() {
    let _g = lock().await;
    let p = Phone::new("identity");
    p.sign_up("rhea", "pw").await;
    let (token, id) = p.log_in("rhea", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "rhea"}),
        )
        .unwrap();
    assert_eq!(made["fingerprint"].as_str().unwrap().len(), 64);
    assert_eq!(made["words"].as_str().unwrap().split(' ').count(), 8);
    let (s, _) = p
        .http(
            Method::PUT,
            "/v1/me/identity",
            json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]}),
            Some(&token),
        )
        .await;
    assert_eq!(
        s,
        StatusCode::CREATED,
        "the server accepts the claim the bridge signed"
    );

    // Another phone of the same account (same master key, nothing else) opens the same keys.
    p.core("account_forget", json!({})).unwrap();
    assert_eq!(
        p.core("account_identity_open_now", json!({})).unwrap()["open"],
        false
    );
    p.log_in("rhea", "pw").await.unwrap();
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token))
        .await;
    let opened = p
        .core(
            "account_identity_open",
            json!({"account_id": id, "sealed": stored["sealed"], "public": stored["public"]}),
        )
        .unwrap();
    assert_eq!(opened["fingerprint"], made["fingerprint"]);
    assert_eq!(
        p.core("account_identity_open_now", json!({})).unwrap()["open"],
        true
    );

    // Someone else checking the published keys gets the same fingerprint; a wrong name fails.
    let (_, theirs) = p
        .http(
            Method::GET,
            "/v1/people/rhea/identity",
            Value::Null,
            Some(&token),
        )
        .await;
    let checked = p
        .core("account_identity_check", json!({"public": theirs["public"], "claim": theirs["claim"], "account_id": theirs["account_id"], "username": "rhea"}))
        .unwrap();
    assert_eq!(checked["fingerprint"], made["fingerprint"]);
    assert_eq!(
        p.core("account_identity_check", json!({"public": theirs["public"], "claim": theirs["claim"], "account_id": theirs["account_id"], "username": "rhea2"})).err(),
        Some("bad_identity".to_string())
    );

    // A sealed seed that does not match the published keys is refused, and so is the wrong account.
    let other = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "rhea"}),
        )
        .unwrap();
    assert_eq!(
        p.core(
            "account_identity_open",
            json!({"account_id": id, "sealed": other["sealed"], "public": stored["public"]})
        )
        .err(),
        Some("identity_mismatch".to_string())
    );
    assert_eq!(
        p.core("account_identity_open", json!({"account_id": "someone-else", "sealed": stored["sealed"], "public": stored["public"]})).err(),
        Some("identity_unreadable".to_string())
    );
    // Without the master key nothing can be made or opened.
    p.core("account_forget", json!({})).unwrap();
    assert_eq!(
        p.core(
            "account_identity_create",
            json!({"account_id": id, "username": "rhea"})
        )
        .err(),
        Some("no_master_key".to_string())
    );
}

#[tokio::test]
async fn a_follower_key_is_made_sealed_published_and_reopened_after_a_restart() {
    use waypoint_core::envelope::{self, Scope};
    use waypoint_core::identity::Identity;
    let _g = lock().await;
    let p = Phone::new("groupkeys");
    p.sign_up("sol", "pw").await;
    let (token, id) = p.log_in("sol", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "sol"}),
        )
        .unwrap();
    p.http(
        Method::PUT,
        "/v1/me/identity",
        json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]}),
        Some(&token),
    )
    .await;

    // A follower, made directly with the core (the bridge holds one account per process).
    let fan = Identity::generate().unwrap();
    let fan_claim = fan.claim("fan-account", "fan").unwrap();
    let scope = format!("followers/{id}");
    assert_eq!(
        p.core(
            "account_group_seal",
            json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": []})
        )
        .err(),
        Some("no_group_key".to_string())
    );
    p.core("account_group_new", json!({"scope": scope, "epoch": 1}))
        .unwrap();
    let sealed = p
        .core("account_group_seal", json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": [
            {"username": "sol", "account_id": id, "public": made["public"], "claim": made["claim"]},
            {"username": "fan", "account_id": "fan-account", "public": B64.encode(fan.public().as_bytes()), "claim": B64.encode(&fan_claim)},
            {"username": "liar", "account_id": "fan-account", "public": B64.encode(fan.public().as_bytes()), "claim": B64.encode(&fan_claim)},
        ]}))
        .unwrap();
    assert_eq!(
        sealed["refused"],
        json!(["liar"]),
        "a claim for another name is refused"
    );
    let envs = sealed["envelopes"].as_array().unwrap();
    assert_eq!(envs.len(), 2);

    // The follower opens theirs with their own keys and the owner's public keys.
    let owner_public = waypoint_core::identity::PublicIdentity::from_bytes(
        &B64.decode(made["public"].as_str().unwrap()).unwrap(),
    )
    .unwrap();
    let sc = Scope {
        name: &scope,
        epoch: 1,
        sender_account: &id,
        recipient_account: "fan-account",
    };
    let fan_key = envelope::open_from(
        &fan,
        &owner_public,
        &sc,
        &B64.decode(envs[1]["envelope"].as_str().unwrap()).unwrap(),
    )
    .unwrap();

    // Publish the owner's own envelope, restart, and open it again from the server.
    let (s, _) = p
        .http(
            Method::POST,
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": [envs[0]]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);
    p.core("account_forget", json!({})).unwrap();
    let (token, _) = p.log_in("sol", "pw").await.unwrap();
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token))
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": id, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    assert_eq!(
        p.core("account_group_has", json!({"scope": scope, "epoch": 1}))
            .unwrap()["has"],
        false
    );
    let (_, mine) = p
        .http(
            Method::GET,
            "/v1/people/sol/audience-keys",
            Value::Null,
            Some(&token),
        )
        .await;
    p.core("account_group_open", json!({
        "scope": scope, "epoch": 1, "account_id": id,
        "sender_account_id": id, "sender_public": stored["public"], "envelope": mine["keys"][0]["envelope"],
    }))
    .unwrap();
    assert_eq!(
        p.core("account_group_has", json!({"scope": scope, "epoch": 1}))
            .unwrap()["has"],
        true
    );
    // The reopened key seals to the same key the follower holds: seal to a fresh follower and compare.
    let fan2 = Identity::generate().unwrap();
    let c2 = fan2.claim("fan2-account", "fan2").unwrap();
    let again = p
        .core("account_group_seal", json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": [
            {"username": "fan2", "account_id": "fan2-account", "public": B64.encode(fan2.public().as_bytes()), "claim": B64.encode(&c2)}]}))
        .unwrap();
    let sc2 = Scope {
        name: &scope,
        epoch: 1,
        sender_account: &id,
        recipient_account: "fan2-account",
    };
    let k2 = envelope::open_from(
        &fan2,
        &owner_public,
        &sc2,
        &B64.decode(again["envelopes"][0]["envelope"].as_str().unwrap())
            .unwrap(),
    )
    .unwrap();
    assert_eq!(k2.as_bytes(), fan_key.as_bytes());
    // An envelope someone else sealed is refused as not signed by the named sender.
    let forged = envelope::seal_to(
        &fan,
        &waypoint_core::identity::PublicIdentity::from_bytes(
            &B64.decode(stored["public"].as_str().unwrap()).unwrap(),
        )
        .unwrap(),
        &Scope {
            name: &scope,
            epoch: 2,
            sender_account: &id,
            recipient_account: &id,
        },
        &envelope::new_group_key().unwrap(),
    )
    .unwrap();
    assert_eq!(
        p.core("account_group_open", json!({"scope": scope, "epoch": 2, "account_id": id, "sender_account_id": id, "sender_public": stored["public"], "envelope": B64.encode(&forged)})).err(),
        Some("envelope_not_signed".to_string())
    );
    // Review 2026-12-01 (core 1): even when the server names the forger's keys as yours.
    let fan_public = B64.encode(fan.public().as_bytes());
    assert_eq!(
        p.core("account_group_open", json!({"scope": scope, "epoch": 2, "account_id": id, "sender_account_id": id, "sender_public": fan_public, "envelope": B64.encode(&forged)})).err(),
        Some("envelope_not_signed".to_string())
    );
    // And a key sealed to yourself goes to your own keys, whatever keys are listed for you.
    p.core("account_group_new", json!({"scope": scope, "epoch": 3}))
        .unwrap();
    let listed = json!([{"username": "sol", "account_id": id, "public": fan_public, "claim": B64.encode(fan.claim(&id, "sol").unwrap())}]);
    let sealed = p
        .core(
            "account_group_seal",
            json!({"scope": scope, "epoch": 3, "account_id": id, "recipients": listed}),
        )
        .unwrap();
    let env = B64
        .decode(sealed["envelopes"][0]["envelope"].as_str().unwrap())
        .unwrap();
    let third = Scope {
        name: &scope,
        epoch: 3,
        sender_account: &id,
        recipient_account: &id,
    };
    assert!(
        envelope::open_from(&fan, &owner_public, &third, &env).is_err(),
        "not sealed to the listed keys"
    );
    p.core("account_group_open", json!({"scope": scope, "epoch": 3, "account_id": id, "sender_account_id": id, "envelope": B64.encode(&env)}))
        .unwrap();
    let mine = p
        .core(
            "account_identity_mine",
            json!({"account_id": id, "username": "sol"}),
        )
        .unwrap();
    assert_eq!(mine["public"], stored["public"]);
    assert_eq!(
        p.core(
            "account_identity_mine",
            json!({"account_id": "someone-else", "username": "sol"})
        )
        .err(),
        Some("wrong_account".to_string())
    );
}

#[tokio::test]
async fn a_post_is_sealed_signed_accepted_by_the_server_and_opened_by_a_follower() {
    use waypoint_core::envelope::{self, Scope};
    use waypoint_core::identity::{Identity, PublicIdentity};
    use waypoint_core::signed;
    let _g = lock().await;
    let p = Phone::new("posts");
    p.sign_up("ana", "pw").await;
    let (token, id) = p.log_in("ana", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "ana"}),
        )
        .unwrap();
    p.http(
        Method::PUT,
        "/v1/me/identity",
        json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]}),
        Some(&token),
    )
    .await;
    let scope = format!("followers/{id}");
    p.core("account_group_new", json!({"scope": scope, "epoch": 1}))
        .unwrap();
    let fan = Identity::generate().unwrap();
    let fan_claim = fan.claim("fan-account", "fan").unwrap();
    let sealed_keys = p
        .core("account_group_seal", json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": [
            {"username": "ana", "account_id": id, "public": made["public"], "claim": made["claim"]},
            {"username": "fan", "account_id": "fan-account", "public": B64.encode(fan.public().as_bytes()), "claim": B64.encode(&fan_claim)},
        ]}))
        .unwrap();
    let (s, _) = p
        .http(
            Method::POST,
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": [sealed_keys["envelopes"][0]]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);

    // Seal and sign a post on the phone.
    let post_id = "0123456789abcdef0123456789abcdef";
    let plain = br#"{"name":"Ridge loop","distance_m":9800}"#;
    let body = p
        .core(
            "account_content_seal",
            json!({"scope": scope, "epoch": 1, "item": post_id, "body": B64.encode(plain)}),
        )
        .unwrap()["sealed"]
        .as_str()
        .unwrap()
        .to_string();
    let signature = p
        .core("account_sign", json!({"kind": "post", "id": post_id, "post_kind": "activity", "audience": "followers", "epoch": 1, "body": body}))
        .unwrap()["signature"]
        .clone();
    let (s, _) = p
        .http(Method::PUT, &format!("/v1/posts/{post_id}"), json!({"kind": "activity", "audience": "followers", "epoch": 1, "body": body, "signature": signature}), Some(&token))
        .await;
    assert!(
        s.is_success(),
        "the server accepts the phone's signature: {s}"
    );

    // A follower opens it with their key and checks the signature with the owner's keys.
    let owner =
        PublicIdentity::from_bytes(&B64.decode(made["public"].as_str().unwrap()).unwrap()).unwrap();
    let sc = Scope {
        name: &scope,
        epoch: 1,
        sender_account: &id,
        recipient_account: "fan-account",
    };
    let fan_key = envelope::open_from(
        &fan,
        &owner,
        &sc,
        &B64.decode(sealed_keys["envelopes"][1]["envelope"].as_str().unwrap())
            .unwrap(),
    )
    .unwrap();
    let sealed_bytes = B64.decode(&body).unwrap();
    assert_eq!(
        envelope::open_content(&fan_key, &scope, 1, post_id, &sealed_bytes).unwrap(),
        plain
    );
    let sig = B64.decode(signature.as_str().unwrap()).unwrap();
    owner
        .verify(
            signed::POST_LABEL,
            &signed::post(post_id, "activity", "followers", 1, &sealed_bytes),
            &sig,
        )
        .unwrap();

    // The bridge opens it too, and refuses it under another item id.
    let opened = p
        .core(
            "account_content_open",
            json!({"scope": scope, "epoch": 1, "item": post_id, "sealed": body}),
        )
        .unwrap();
    assert_eq!(B64.decode(opened["body"].as_str().unwrap()).unwrap(), plain);
    assert_eq!(
        p.core("account_content_open", json!({"scope": scope, "epoch": 1, "item": "ffffffffffffffffffffffffffffffff", "sealed": body})).err(),
        Some("content_unreadable".to_string())
    );

    // Verification through the bridge: true for the real post, false when anything changed.
    let check = |audience: &str| {
        p.core("account_verify", json!({"kind": "post", "public": made["public"], "id": post_id, "post_kind": "activity", "audience": audience, "epoch": 1, "body": body, "signature": signature}))
            .unwrap()["ok"]
            .as_bool()
            .unwrap()
    };
    assert!(check("followers"));
    assert!(!check("public"));

    // Comments and messages sign with their own labels.
    let c = p
        .core(
            "account_sign",
            json!({"kind": "comment", "id": "c1", "post_id": post_id, "epoch": 1, "body": body}),
        )
        .unwrap()["signature"]
        .clone();
    let c = B64.decode(c.as_str().unwrap()).unwrap();
    owner
        .verify(
            signed::COMMENT_LABEL,
            &signed::comment("c1", post_id, 1, &sealed_bytes),
            &c,
        )
        .unwrap();
    assert!(owner
        .verify(
            signed::POST_LABEL,
            &signed::comment("c1", post_id, 1, &sealed_bytes),
            &c
        )
        .is_err());
    assert_eq!(
        p.core(
            "account_sign",
            json!({"kind": "nonsense", "epoch": 1, "body": body})
        )
        .err(),
        Some("bad_message".to_string())
    );
}

#[tokio::test]
async fn a_club_made_on_the_phone_and_signed_efforts_and_entries_are_accepted_by_the_server() {
    use waypoint_core::identity::PublicIdentity;
    use waypoint_core::signed;
    let _g = lock().await;
    let p = Phone::new("clubs");
    p.sign_up("cleo", "pw").await;
    let (token, id) = p.log_in("cleo", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "cleo"}),
        )
        .unwrap();
    p.http(
        Method::PUT,
        "/v1/me/identity",
        json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]}),
        Some(&token),
    )
    .await;

    // The club's id is the fingerprint of keys made on the phone; the server agrees.
    let club = p.core("account_club_new", json!({})).unwrap();
    let club_id = club["club_id"].as_str().unwrap().to_string();
    assert_eq!(club_id.len(), 64);
    assert_ne!(
        p.core("account_club_new", json!({})).unwrap()["club_id"],
        club["club_id"],
        "each club gets its own keys"
    );
    let (s, out) = p
        .http(Method::POST, "/v1/clubs", json!({"public_key": club["public"], "name": "Dawn Runners", "public": false, "join_policy": "request"}), Some(&token))
        .await;
    assert!(s.is_success(), "{s} {out}");
    assert_eq!(out["id"].as_str(), Some(club_id.as_str()));
    assert_eq!(out["role"].as_str(), Some("owner"));

    // A private club's key: made on the phone, sealed to the founder, accepted as epoch 1.
    let scope = format!("club/{club_id}");
    p.core("account_group_new", json!({"scope": scope, "epoch": 1}))
        .unwrap();
    let sealed = p
        .core("account_group_seal", json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": [
            {"username": "cleo", "account_id": id, "public": made["public"], "claim": made["claim"]},
        ]}))
        .unwrap();
    let (s, _) = p
        .http(
            Method::POST,
            &format!("/v1/clubs/{club_id}/keys"),
            json!({"epoch": 1, "envelopes": sealed["envelopes"]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);

    // A segment time, signed on the phone, is accepted; a changed time is refused.
    let seg = "11111111111111111111111111111111";
    let (s, _) = p
        .http(Method::POST, "/v1/segments", json!({"id": seg, "name": "River climb", "sport": "run", "points": [[48.6059, 2.0167], [48.6159, 2.0167]]}), Some(&token))
        .await;
    assert_eq!(s, StatusCode::CREATED);
    let effort = "22222222222222222222222222222222";
    let sig = p.core("account_sign", json!({"kind": "effort", "id": effort, "segment_id": seg, "elapsed_ms": 401_000, "day": "2026-11-04"})).unwrap()["signature"].clone();
    let owner =
        PublicIdentity::from_bytes(&B64.decode(made["public"].as_str().unwrap()).unwrap()).unwrap();
    owner
        .verify(
            signed::EFFORT_LABEL,
            &signed::effort(effort, seg, 401_000, "2026-11-04"),
            &B64.decode(sig.as_str().unwrap()).unwrap(),
        )
        .unwrap();
    let put = |ms: i64| json!({"elapsed_ms": ms, "day": "2026-11-04", "display_name": "Cleo", "signature": sig});
    let (s, _) = p
        .http(
            Method::PUT,
            &format!("/v1/segments/{seg}/efforts/{effort}"),
            put(401_000),
            Some(&token),
        )
        .await;
    assert!(s.is_success(), "{s}");
    let (s, _) = p
        .http(
            Method::PUT,
            &format!("/v1/segments/{seg}/efforts/{effort}"),
            put(399_000),
            Some(&token),
        )
        .await;
    assert_eq!(
        s,
        StatusCode::BAD_REQUEST,
        "a time the phone did not sign is refused"
    );

    // Challenge progress, signed on the phone, is accepted.
    // The server takes challenges that end within ten years: this one ends a year from now.
    let next_year = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
        + 365 * 86_400_000;
    let ch = "33333333333333333333333333333333";
    let (s, _) = p
        .http(Method::POST, "/v1/challenges", json!({"id": ch, "title": "November 100 km", "kind": "distance", "target": 100_000, "starts_ms": 0, "ends_ms": next_year}), Some(&token))
        .await;
    assert_eq!(s, StatusCode::CREATED);
    let sig = p
        .core(
            "account_sign",
            json!({"kind": "entry", "challenge_id": ch, "value": 62_300, "updated_ms": 1_000}),
        )
        .unwrap()["signature"]
        .clone();
    let (s, _) = p
        .http(
            Method::PUT,
            &format!("/v1/challenges/{ch}/entry"),
            json!({"display_name": "Cleo", "value": 62_300, "updated_ms": 1_000, "signature": sig}),
            Some(&token),
        )
        .await;
    assert!(s.is_success(), "{s}");
    let (_, st) = p
        .http(
            Method::GET,
            &format!("/v1/challenges/{ch}/standings"),
            json!(null),
            Some(&token),
        )
        .await;
    assert_eq!(st["rows"][0]["value"].as_i64(), Some(62_300));
    assert_eq!(st["rows"][0]["mine"].as_bool(), Some(true));
}

/// What the app does after a sign-in once the identity keys are open: reads this account in the
/// ledger and checks it, with what it kept from last time.
async fn ledger_check(
    p: &Phone,
    id: &str,
    last_head: Option<&Value>,
    known: u64,
) -> Result<Value, String> {
    let (_, acc) = p
        .http(
            Method::GET,
            &format!("/v1/ledger/accounts/{id}"),
            Value::Null,
            None,
        )
        .await;
    let mut args =
        json!({"account_id": id, "head": acc["head"], "entries": acc["entries"], "known": known});
    if let Some(last) = last_head {
        let old: waypoint_core::ledger::SignedHead =
            postcard::from_bytes(&B64.decode(last.as_str().unwrap()).unwrap()).unwrap();
        let path = format!(
            "/v1/ledger/consistency?old={}&new={}",
            old.head.size, acc["size"]
        );
        let (_, proof) = p.http(Method::GET, &path, Value::Null, None).await;
        args["last_head"] = last.clone();
        args["consistency"] = proof["proof"].clone();
    }
    p.core("account_ledger_check", args)
}

#[tokio::test]
async fn the_phone_joins_the_ledger_and_a_second_phone_joins_with_the_password() {
    let _g = lock().await;
    let p = Phone::new("ledger");
    p.sign_up("lena", "pw").await;
    let (token, id) = p.log_in("lena", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "lena"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );

    // The first phone: its own key, the node pinned on first use, no entries yet, so the first
    // entry, which the server accepts.
    let dev1 = p
        .core("account_device_new", json!({"account_id": id}))
        .unwrap();
    let (_, h) = p
        .http(Method::GET, "/v1/ledger/head", Value::Null, None)
        .await;
    let pin = p
        .core("account_ledger_node", json!({"node": h["node"]}))
        .unwrap()["fingerprint"]
        .clone();
    let c = ledger_check(&p, &id, None, 0).await.unwrap();
    assert_eq!(c["entries"], 0);
    let (_, name) = p
        .http(Method::GET, "/v1/names/lena", Value::Null, Some(&token))
        .await;
    let first = p
        .core(
            "account_ledger_create",
            json!({"account_id": id, "username": "lena", "name_key": h["name_key"], "proof": name["proof"]}),
        )
        .unwrap();
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/ledger/entries",
            json!({"entry": first["entry"]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{r}");
    let c = ledger_check(&p, &id, Some(&c["head"]), 0).await.unwrap();
    assert_eq!(
        (c["entries"].as_u64(), c["this_device"].as_bool()),
        (Some(1), Some(true))
    );

    // Someone checking lena's published keys finds them in the ledger; other keys, or her keys
    // under another name, do not match.
    let (_, acc) = p
        .http(
            Method::GET,
            &format!("/v1/ledger/accounts/{id}"),
            Value::Null,
            None,
        )
        .await;
    let other = |public: &Value, user: &str, proof: &Value| {
        json!({"account_id": id, "username": user, "public": public, "name_key": h["name_key"],
               "proof": proof, "head": acc["head"], "entries": acc["entries"]})
    };
    let st = |v: Value| p.core("account_ledger_check_other", v).unwrap()["status"].clone();
    assert_eq!(
        st(other(&made["public"], "lena", &name["proof"])),
        "matches"
    );
    let stranger = B64.encode(
        waypoint_core::identity::Identity::generate()
            .unwrap()
            .public()
            .as_bytes(),
    );
    assert_eq!(
        st(other(&json!(stranger), "lena", &name["proof"])),
        "mismatch"
    );
    let (_, ivo) = p
        .http(Method::GET, "/v1/names/ivo", Value::Null, Some(&token))
        .await;
    assert_eq!(st(other(&made["public"], "ivo", &ivo["proof"])), "mismatch");

    // The phone signs in with its key, for the node it pinned.
    let start = json!({"account_id": id, "device": dev1["device"]});
    let (_, o) = p
        .http(Method::POST, "/v1/auth/device/start", start, None)
        .await;
    let sig = p
        .core(
            "account_device_sign",
            json!({"account_id": id, "challenge": o["challenge"]}),
        )
        .unwrap();
    let done = json!({"login_id": o["login_id"], "signature": sig["signature"]});
    assert_eq!(
        p.http(Method::POST, "/v1/auth/device/finish", done, None)
            .await
            .0,
        StatusCode::OK
    );

    // A node showing another key, and entries the phone saw before gone missing: refused.
    let other = json!({"node": h["node"], "pinned": B64.encode([1u8; 32])});
    assert_eq!(
        p.core("account_ledger_node", other).unwrap_err(),
        "ledger_node_changed"
    );
    assert_eq!(
        ledger_check(&p, &id, None, 5).await.unwrap_err(),
        "ledger_rollback"
    );

    // A second phone with only the password: its own key, added with the node's co-signature.
    p.core("account_forget", json!({})).unwrap();
    let (token2, _) = p.log_in("lena", "pw").await.unwrap();
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token2))
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": id, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    p.core("account_device_new", json!({"account_id": id}))
        .unwrap();
    p.core(
        "account_ledger_node",
        json!({"node": h["node"], "pinned": pin}),
    )
    .unwrap();
    let c = ledger_check(&p, &id, Some(&c["head"]), 1).await.unwrap();
    assert_eq!(c["this_device"], false);
    let bare = p
        .core("account_ledger_add_device", json!({"account_id": id}))
        .unwrap();
    let (s, co) = p
        .http(
            Method::POST,
            "/v1/ledger/cosign",
            json!({"entry": bare["entry"]}),
            Some(&token2),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{co}");
    let whole = p
        .core(
            "account_ledger_add_device_finish",
            json!({"account_id": id, "node": co["node"], "signature": co["signature"]}),
        )
        .unwrap();
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/ledger/entries",
            json!({"entry": whole["entry"]}),
            Some(&token2),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{r}");
    let c = ledger_check(&p, &id, Some(&c["head"]), 1).await.unwrap();
    assert_eq!(
        (c["devices"].as_u64(), c["this_device"].as_bool()),
        (Some(2), Some(true))
    );

    // Signing out, the second phone takes itself out; the first, now the last, stays.
    let leave = p
        .core("account_ledger_leave", json!({"account_id": id}))
        .unwrap();
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/ledger/entries",
            json!({"entry": leave["entry"]}),
            Some(&token2),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{r}");
    let c = ledger_check(&p, &id, Some(&c["head"]), 2).await.unwrap();
    assert_eq!(
        (c["devices"].as_u64(), c["this_device"].as_bool()),
        (Some(1), Some(false))
    );
    assert!(p
        .core("account_ledger_leave", json!({"account_id": id}))
        .unwrap()["entry"]
        .is_null());

    // Someone's keys shown with a head older than the newest this phone checked: refused, so
    // keys rotated away since cannot be passed off as current (full review 2026-11-17).
    // (The phone keeps only heads it checked, so the one it kept is taken as it is; here it is
    // one five entries larger than the head now shown.)
    let mut kept: waypoint_core::ledger::SignedHead =
        postcard::from_bytes(&B64.decode(acc["head"].as_str().unwrap()).unwrap()).unwrap();
    kept.head.size += 5;
    let kept = B64.encode(postcard::to_stdvec(&kept).unwrap());
    let old = json!({"account_id": id, "username": "lena", "public": made["public"], "name_key": h["name_key"],
                     "proof": name["proof"], "head": acc["head"], "entries": acc["entries"], "last_head": kept});
    assert_eq!(
        p.core("account_ledger_check_other", old),
        Err("ledger_rollback".to_string())
    );

    // After signing out nothing is left in memory to sign with.
    p.core("account_forget", json!({})).unwrap();
    assert_eq!(
        p.core(
            "account_device_sign",
            json!({"account_id": id, "challenge": o["challenge"]})
        )
        .unwrap_err(),
        "ledger_no_node"
    );
}

#[tokio::test]
async fn linked_devices_lists_the_record_and_takes_out_another_device_after_a_fresh_sign_in() {
    let _g = lock().await;
    let p = Phone::new("ledger-remove");
    p.sign_up("mira", "pw").await;
    let (token, id) = p.log_in("mira", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "mira"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    p.core("account_device_new", json!({"account_id": id}))
        .unwrap();
    let (_, h) = p
        .http(Method::GET, "/v1/ledger/head", Value::Null, None)
        .await;
    let pin = p
        .core("account_ledger_node", json!({"node": h["node"]}))
        .unwrap()["fingerprint"]
        .clone();
    let c = ledger_check(&p, &id, None, 0).await.unwrap();
    let (_, name) = p
        .http(Method::GET, "/v1/names/mira", Value::Null, Some(&token))
        .await;
    let first = p
        .core(
            "account_ledger_create",
            json!({"account_id": id, "username": "mira", "name_key": h["name_key"], "proof": name["proof"]}),
        )
        .unwrap();
    assert_eq!(
        p.http(
            Method::POST,
            "/v1/ledger/entries",
            json!({"entry": first["entry"]}),
            Some(&token)
        )
        .await
        .0,
        StatusCode::OK
    );
    let c = ledger_check(&p, &id, Some(&c["head"]), 0).await.unwrap();
    let one = c["device_list"].as_array().unwrap();
    assert_eq!(one.len(), 1);
    assert_eq!(one[0]["this"], true);
    // The only device cannot take itself out this way, nor anything not in the record.
    let me = one[0]["device"].clone();
    assert_eq!(
        p.core(
            "account_ledger_remove_device",
            json!({"account_id": id, "device": me})
        )
        .unwrap_err(),
        "ledger_remove_self"
    );

    // A second phone joins with the password.
    p.core("account_forget", json!({})).unwrap();
    let (token2, _) = p.log_in("mira", "pw").await.unwrap();
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token2))
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": id, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    let dev2 = p
        .core("account_device_new", json!({"account_id": id}))
        .unwrap();
    p.core(
        "account_ledger_node",
        json!({"node": h["node"], "pinned": pin}),
    )
    .unwrap();
    let c = ledger_check(&p, &id, Some(&c["head"]), 1).await.unwrap();
    let bare = p
        .core("account_ledger_add_device", json!({"account_id": id}))
        .unwrap();
    let (_, co) = p
        .http(
            Method::POST,
            "/v1/ledger/cosign",
            json!({"entry": bare["entry"]}),
            Some(&token2),
        )
        .await;
    let whole = p
        .core(
            "account_ledger_add_device_finish",
            json!({"account_id": id, "node": co["node"], "signature": co["signature"]}),
        )
        .unwrap();
    assert_eq!(
        p.http(
            Method::POST,
            "/v1/ledger/entries",
            json!({"entry": whole["entry"]}),
            Some(&token2)
        )
        .await
        .0,
        StatusCode::OK
    );
    let c = ledger_check(&p, &id, Some(&c["head"]), 1).await.unwrap();

    // The record as Linked devices shows it: both phones, joined today, this one marked, each
    // with a short code; the server's device list names the same keys.
    let today = (std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis()
        / 86_400_000) as u64;
    let list = c["device_list"].as_array().unwrap().clone();
    assert_eq!(list.len(), 2);
    assert!(list
        .iter()
        .all(|d| d["since_day"].as_u64() == Some(today) && d["code"].as_str().unwrap().len() == 4));
    assert_eq!(list.iter().filter(|d| d["this"] == true).count(), 1);
    let other = list.iter().find(|d| d["this"] == false).unwrap()["device"].clone();
    assert_eq!(other, me, "the first phone, as the record names it");
    let (_, devs) = p
        .http(Method::GET, "/v1/devices", Value::Null, Some(&token2))
        .await;
    assert!(
        devs["devices"]
            .as_array()
            .unwrap()
            .iter()
            .any(|d| d["device"] == other),
        "{devs}"
    );
    let stranger = B64.encode([7u8; 32]);
    assert_eq!(
        p.core(
            "account_ledger_remove_device",
            json!({"account_id": id, "device": stranger})
        )
        .unwrap_err(),
        "ledger_no_such_device"
    );

    // Taking the first phone out: a session from the device key alone is refused, the password
    // sign-in of a moment ago is taken.
    let remove = p
        .core(
            "account_ledger_remove_device",
            json!({"account_id": id, "device": other}),
        )
        .unwrap();
    let (_, o) = p
        .http(
            Method::POST,
            "/v1/auth/device/start",
            json!({"account_id": id, "device": dev2["device"]}),
            None,
        )
        .await;
    let sig = p
        .core(
            "account_device_sign",
            json!({"account_id": id, "challenge": o["challenge"]}),
        )
        .unwrap();
    let (s, keyed) = p
        .http(
            Method::POST,
            "/v1/auth/device/finish",
            json!({"login_id": o["login_id"], "signature": sig["signature"]}),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{keyed}");
    let keyed = keyed["session_token"].as_str().unwrap().to_string();
    let entry = json!({"entry": remove["entry"]});
    assert_eq!(
        p.http(
            Method::POST,
            "/v1/ledger/entries",
            entry.clone(),
            Some(&keyed)
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    let (s, r) = p
        .http(Method::POST, "/v1/ledger/entries", entry, Some(&token2))
        .await;
    assert_eq!(s, StatusCode::OK, "{r}");
    let c = ledger_check(&p, &id, Some(&c["head"]), 2).await.unwrap();
    assert_eq!(
        (c["devices"].as_u64(), c["this_device"].as_bool()),
        (Some(1), Some(true))
    );
    assert_eq!(c["device_list"].as_array().unwrap().len(), 1);
    // The first phone's sessions ended with it.
    assert_eq!(
        p.http(Method::GET, "/v1/me", Value::Null, Some(&token))
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
}

/// What a phone does with a change a node could have faked: the bytes as the node gave them.
async fn fetch_blob(p: &Phone, d: &Device, id: &str) -> Value {
    let (s, blob) = p
        .http(
            Method::GET,
            &format!("/v1/blobs/{id}"),
            Value::Null,
            Some(&d.token),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    blob
}

#[tokio::test]
async fn an_older_version_or_a_deleted_item_cannot_be_passed_off_to_a_phone_that_saw_newer() {
    let _g = lock().await;
    let (p, a, b) = two_devices("signed-headers").await;
    let id = a.add_activity("Hill repeats", 40);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let first = fetch_blob(&p, &a, &id).await;
    assert_eq!(first["counter"], 1);

    // A changes it; B gets version 2.
    let store = a.store();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    let (mut act, meta) = store.get_with_meta(&aid).unwrap();
    act.name = "Hill repeats, longer".into();
    store.write_with_meta(&aid, &act, &meta).unwrap();
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), vec!["Hill repeats, longer".to_string()]);

    // A node now offers B version 1 again, as if it were new: refused, and nothing changes.
    let replay = b.args(
        json!({"kind": "activity", "id": id, "seq": 99, "wrapped_key": first["wrapped_key"],
                               "data": first["data"], "account_id": b.account_id}),
    );
    assert_eq!(p.core("sync_apply", replay).unwrap_err(), "blob_refused");
    let listed_old = b.args(
        json!({"kind": "activity", "id": id, "seq": 99, "deleted": false, "counter": 1,
                                   "account_id": b.account_id}),
    );
    // Listed as an older version: the listing is the server's word, so it is checked when the
    // item comes down (refused above), and nothing here changes meanwhile.
    assert_ne!(
        p.core("sync_decide", listed_old).unwrap()["action"],
        "delete_local"
    );
    assert_eq!(b.names(), vec!["Hill repeats, longer".to_string()]);
    // A version made before signatures, offered in its place: refused too.
    // Made with the account's own master key, so only the missing signature gives it away.
    let hex = p.core("account_master_export", json!({})).unwrap()["hex"]
        .as_str()
        .unwrap()
        .to_string();
    let master: [u8; 32] = (0..32)
        .map(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).unwrap())
        .collect::<Vec<_>>()
        .try_into()
        .unwrap();
    let old_style = waypoint_core::sync::pack(
        &waypoint_core::crypto::SecretKey::from_bytes(master),
        waypoint_core::sync::Kind::Activity,
        &id,
        b"x",
    )
    .unwrap();
    let unsigned = b.args(
        json!({"kind": "activity", "id": id, "seq": 99, "account_id": b.account_id,
        "wrapped_key": B64.encode(&old_style.wrapped_key), "data": B64.encode(&old_style.data)}),
    );
    assert_eq!(p.core("sync_apply", unsigned).unwrap_err(), "blob_refused");
    assert_eq!(b.names(), vec!["Hill repeats, longer".to_string()]);

    // An unsigned deletion of it is refused; A's signed deletion goes through to B.
    let fake_delete = b.args(
        json!({"kind": "activity", "id": id, "seq": 99, "deleted": true, "counter": 0,
                                    "account_id": b.account_id}),
    );
    assert_eq!(
        p.core("sync_decide", fake_delete).unwrap()["action"],
        "refused"
    );
    assert_eq!(b.names().len(), 1);
    a.store()
        .remove_item(waypoint_core::sync::Kind::Activity, &aid)
        .unwrap();
    a.sync(&p).await.unwrap();
    let r = b.sync(&p).await.unwrap();
    assert_eq!(r.deleted_local, 1);
    assert!(b.names().is_empty());

    // Once deleted, the old version cannot be brought back to B.
    let again = b.args(
        json!({"kind": "activity", "id": id, "seq": 100, "wrapped_key": first["wrapped_key"],
                              "data": first["data"], "account_id": b.account_id}),
    );
    assert_eq!(p.core("sync_apply", again).unwrap_err(), "blob_refused");
    assert!(b.names().is_empty());
}

#[tokio::test]
async fn what_the_bridge_signs_for_segments_routes_challenges_and_events_the_server_accepts() {
    let _g = lock().await;
    let p = Phone::new("owner-signatures");
    p.sign_up("maya", "pw").await;
    let (token, id) = p.log_in("maya", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "maya"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let sign = |args: Value| p.core("account_sign", args).unwrap()["signature"].clone();
    // Numbers as a phone sends them, with long decimals: both sides must read the same values.
    let line = json!([
        [48.600_012_345_678_9, 2.019_979],
        [48.602_513, 2.019_98],
        [48.605, 2.03]
    ]);

    let seg = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1";
    let sig =
        sign(json!({"kind": "segment", "id": seg, "name": "Hill", "sport": "run", "points": line}));
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/segments",
            json!({"id": seg, "name": "Hill", "sport": "run", "points": line, "signature": sig}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{r}");

    let route = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2";
    let file = B64.encode(b"{\"v\":1}");
    let sig = sign(
        json!({"kind": "route", "id": route, "name": "Loop", "sport": "run", "body": file, "points": line}),
    );
    let (s, r) = p
        .http(
            Method::PUT,
            &format!("/v1/routes/{route}"),
            json!({"name": "Loop", "sport": "run", "body": file, "points": line, "signature": sig}),
            Some(&token),
        )
        .await;
    assert!(s.is_success(), "{s} {r}");

    let ch = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3";
    let fields = json!({"id": ch, "title": "May miles", "challenge_kind": "distance", "sport": "run", "target": 100000,
                        "starts_ms": 1000, "ends_ms": 2_000_000_000_000_i64, "title_sealed": "", "title_epoch": 0, "club_id": ""});
    let mut args = fields.clone();
    args["kind"] = json!("challenge");
    let sig = sign(args);
    let (s, r) = p
        .http(
            Method::POST,
            "/v1/challenges",
            json!({"id": ch, "title": "May miles", "kind": "distance", "sport": "run",
        "target": 100000, "starts_ms": 1000, "ends_ms": 2_000_000_000_000_i64, "signature": sig}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED, "{r}");

    let ev = "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4";
    let plain = B64.encode(b"{\"v\":1,\"title\":\"Track\"}");
    let sig = sign(
        json!({"kind": "event", "id": ev, "audience": "public", "epoch": 0, "starts_ms": 10, "ends_ms": 20, "body": plain}),
    );
    let (s, r) = p
        .http(
            Method::PUT,
            &format!("/v1/events/{ev}"),
            json!({"audience": "public", "epoch": 0, "body": plain,
        "starts_ms": 10, "ends_ms": 20, "signature": sig}),
            Some(&token),
        )
        .await;
    assert!(s.is_success(), "{s} {r}");
}

#[tokio::test]
async fn the_bridges_version_stamps_and_signed_deletions_are_what_the_server_checks() {
    let _g = lock().await;
    let p = Phone::new("versions");
    p.sign_up("noor", "pw").await;
    let (token, id) = p.log_in("noor", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "noor"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let line = json!([[48.600_012_345_678_9, 2.019_979], [48.602_513, 2.019_98]]);
    let route = "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9";
    let file = B64.encode(b"{\"v\":1}");
    let item = json!({"kind": "route", "id": route, "name": "Loop", "sport": "run", "body": file, "points": line});
    let put = |v: u64| {
        let stamp = p
            .core(
                "account_stamp",
                json!({"item": item, "version": v, "parent": ""}),
            )
            .unwrap()["stamp"]
            .clone();
        json!({"name": "Loop", "sport": "run", "body": file, "points": line, "version": v, "stamp": stamp})
    };
    let path = format!("/v1/routes/{route}");
    let (s, r) = p
        .http(Method::PUT, &path, put(1_700_000_000_000), Some(&token))
        .await;
    assert!(s.is_success(), "{s} {r}");
    let (s, _) = p
        .http(Method::PUT, &path, put(1_600_000_000_000), Some(&token))
        .await;
    assert_eq!(s, StatusCode::CONFLICT);
    let del = p
        .core(
            "account_sign_deletion",
            json!({"kind": "route", "id": route, "parent": "", "version": 1_750_000_000_000_u64}),
        )
        .unwrap();
    let (s, r) = p
        .http(
            Method::DELETE,
            &path,
            json!({"version": 1_750_000_000_000_u64, "signature": del["signature"]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{r}");
}

/// Signs up, logs in and publishes identity keys, as the app does. Returns (token, account id).
async fn with_identity(p: &Phone, user: &str) -> (String, String) {
    p.sign_up(user, "pw").await;
    let (token, id) = p.log_in(user, "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": user}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    (token, id)
}

#[tokio::test]
async fn a_follow_request_goes_sealed_through_the_inbox_and_the_follow_list_stays_on_the_phone() {
    let _g = lock().await;
    let p = Phone::new("private-follows");
    // Olive first, so her published keys are on the server; then fern, on the same bridge.
    let (olive_token, olive_id) = with_identity(&p, "olive").await;
    p.core("account_forget", json!({})).unwrap();
    let (_, fern_id) = with_identity(&p, "fern").await;
    let (_, olive_keys) = p
        .http(
            Method::GET,
            "/v1/people/olive/identity",
            Value::Null,
            Some(&olive_token),
        )
        .await;
    let mailbox = p.core("account_note_mailbox", json!({})).unwrap()["mailbox"].clone();
    let sealed = p
        .core(
            "account_note_seal",
            json!({"public": olive_keys["public"], "claim": olive_keys["claim"], "to_account": olive_id, "username": "olive",
                   "kind": "follow_request", "account_id": fern_id, "from_username": "fern", "mailbox": mailbox,
                   "sent_ms": 1_800_000_000_000_i64}),
        )
        .unwrap()["note"]
        .clone();
    let (s, _) = p
        .http(
            Method::POST,
            "/v1/inbox/olive",
            json!({"note": sealed}),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    // Olive's phone opens it and checks fern's keys.
    p.core("account_forget", json!({})).unwrap();
    let (olive_token, _) = p.log_in("olive", "pw").await.unwrap();
    let (_, stored) = p
        .http(
            Method::GET,
            "/v1/me/identity",
            Value::Null,
            Some(&olive_token),
        )
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": olive_id, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    let (_, inbox) = p
        .http(Method::GET, "/v1/inbox", Value::Null, Some(&olive_token))
        .await;
    let note = p
        .core("account_note_open", json!({"account_id": olive_id, "note": inbox["notes"][0]["note"], "now_ms": 1_800_000_000_100_i64}))
        .unwrap();
    assert_eq!(
        (note["kind"].as_str(), note["from_username"].as_str()),
        (Some("follow_request"), Some("fern"))
    );
    let (_, fern_keys) = p
        .http(
            Method::GET,
            "/v1/people/fern/identity",
            Value::Null,
            Some(&olive_token),
        )
        .await;
    let mut check = note.clone();
    check["public"] = fern_keys["public"].clone();
    check["claim"] = fern_keys["claim"].clone();
    assert_eq!(
        p.core("account_note_check", check.clone()).unwrap()["ok"],
        true
    );
    check["mailbox"] = json!("0".repeat(64));
    assert_eq!(
        p.core("account_note_check", check).unwrap()["ok"],
        false,
        "a changed note does not check"
    );

    // Olive approves on her phone: the list is kept there, sealed.
    let d = Device::new(&p, "olive", 7, &olive_token, &olive_id);
    let set = d.args(json!({"direction": "follower", "account_id": fern_id, "username": "fern", "mailbox": mailbox,
                             "state": "accepted", "changed_ms": 10}));
    assert_eq!(p.core("sync_follows_set", set).unwrap()["changed"], true);
    let got = p.core("sync_follows_get", d.args(json!({}))).unwrap();
    assert_eq!(got["entries"][0]["username"], "fern");
    let raw = std::fs::read(&d.db).unwrap();
    assert!(
        !raw.windows(4).any(|w| w == b"fern"),
        "the list is not readable in the phone's file"
    );
    // A copy from her other phone merges in.
    let exported = p.core("sync_follows_export", d.args(json!({}))).unwrap()["list"].clone();
    let other = Device::new(&p, "olive2", 8, &olive_token, &olive_id);
    assert_eq!(
        p.core("sync_follows_merge", other.args(json!({"list": exported})))
            .unwrap()["changed"],
        1
    );

    // Her feed token: the hash she signs is what the server accepts.
    let scope = format!("followers/{olive_id}");
    p.core("account_group_new", json!({"scope": scope, "epoch": 1}))
        .unwrap();
    let t = p
        .core(
            "account_feed_token",
            json!({"scope": scope, "epoch": 1, "owner_account": olive_id}),
        )
        .unwrap();
    let (s, r) = p
        .http(
            Method::PUT,
            "/v1/feed-token",
            json!({"epoch": 1, "hash": t["hash"], "signature": t["signature"]}),
            Some(&olive_token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT, "{r}");
    let (_, published) = p
        .http(
            Method::GET,
            "/v1/people/olive/feed-token",
            Value::Null,
            None,
        )
        .await;
    assert_eq!(published["hash"], t["hash"]);
}

#[tokio::test]
async fn the_follow_list_travels_in_the_backup_and_two_phones_end_up_with_both_changes() {
    let _g = lock().await;
    let (p, a, b) = two_devices("social-backup").await;
    let set = |d: &Device, who: &str, dir: &str, at: i64| {
        p.core(
            "sync_follows_set",
            d.args(
                json!({"direction": dir, "account_id": format!("acc-{who}"), "username": who,
                                             "mailbox": "", "state": "accepted", "changed_ms": at}),
            ),
        )
        .unwrap();
    };
    let names = |d: &Device| {
        let mut n: Vec<String> = p.core("sync_follows_get", d.args(json!({}))).unwrap()["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| {
                format!(
                    "{}:{}",
                    e["direction"].as_str().unwrap(),
                    e["username"].as_str().unwrap()
                )
            })
            .collect();
        n.sort();
        n
    };
    set(&a, "gil", "following", 10);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    assert_eq!(names(&b), ["following:gil"]);
    // Both change it before either syncs: nothing is lost.
    set(&a, "hana", "follower", 20);
    set(&b, "ivo", "following", 21);
    a.sync(&p).await.unwrap();
    // B kept its own version over A's (both changed); A then merges B's in, and B takes the
    // merged list on its next sync.
    assert_eq!(b.sync(&p).await.unwrap().kept_local, 1);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let want = ["follower:hana", "following:gil", "following:ivo"];
    assert_eq!(names(&a), want);
    assert_eq!(names(&b), want);
}

#[tokio::test]
async fn an_item_backed_up_before_signatures_is_sent_again_signed_once() {
    let _g = lock().await;
    let (p, a, b) = two_devices("resign").await;
    let id = a.add_activity("Old run", 30);
    // Backed up the old way: no signed header (made with the account's own keys).
    let plain = a
        .store()
        .plain_of(
            waypoint_core::sync::Kind::Activity,
            &waypoint_core::store::ActivityId::from_hex(&id).unwrap(),
        )
        .unwrap();
    let hex = p.core("account_master_export", json!({})).unwrap()["hex"]
        .as_str()
        .unwrap()
        .to_string();
    let master: [u8; 32] = (0..32)
        .map(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).unwrap())
        .collect::<Vec<_>>()
        .try_into()
        .unwrap();
    let old = waypoint_core::sync::pack(
        &waypoint_core::crypto::SecretKey::from_bytes(master),
        waypoint_core::sync::Kind::Activity,
        &id,
        &plain,
    )
    .unwrap();
    let (s, r) = p
        .http(Method::PUT, &format!("/v1/blobs/{id}"),
              json!({"kind": "activity", "wrapped_key": B64.encode(&old.wrapped_key), "data": B64.encode(&old.data), "base_seq": 0}),
              Some(&a.token))
        .await;
    assert_eq!(s, StatusCode::OK, "{r}");
    assert!(
        fetch_blob(&p, &a, &id)
            .await
            .get("counter")
            .is_none_or(|c| c == 0),
        "unsigned on the server"
    );

    // B takes it in, then sends it back signed; after that it is not sent again.
    b.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let now = fetch_blob(&p, &a, &id).await;
    assert_eq!(now["counter"], 1, "{now}");
    assert_eq!(
        B64.decode(now["data"].as_str().unwrap()).unwrap()[0],
        2,
        "a signed blob"
    );
    assert_eq!(b.sync(&p).await.unwrap().uploaded, 0);
    assert_eq!(b.names(), vec!["Old run".to_string()]);
}

/// Backing up health data is the member's choice (docs/health-data.md).
/// Saying no on one phone empties the server's copy but deletes nothing on any phone; saying yes
/// again sends everything up as new, and the other phone simply catches up.
#[tokio::test]
async fn an_edit_made_while_health_backup_was_off_survives_it_coming_back_on() {
    // Full review 2026-11-17: forgetting the sync records lost what the bytes were, so another
    // phone's older copy replaced an edit made here.
    let _g = lock().await;
    let (p, a, b) = two_devices("health-edit").await;
    let x = a.add_activity("Morning run", 30);
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 1);
    assert_eq!(b.sync(&p).await.unwrap().downloaded, 1);
    let off = p
        .http(
            Method::PUT,
            "/v1/backup/health",
            json!({"on": false}),
            Some(&a.token),
        )
        .await;
    assert_eq!(off.0, StatusCode::OK);
    p.core(
        "sync_forget_health",
        a.args(json!({"account_id": a.account_id})),
    )
    .unwrap();
    // B renames it; its upload is refused while the answer is no, so B forgets too.
    p.core(
        "activity_edit",
        b.args(json!({"id": x, "name": "Lake run"})),
    )
    .unwrap();
    // Refused with "health backup is off": as the app does, it stops and forgets.
    assert_eq!(b.sync(&p).await.unwrap().uploaded, 0);
    p.core(
        "sync_forget_health",
        b.args(json!({"account_id": b.account_id})),
    )
    .unwrap();
    // A says yes again and sends everything as new; then B syncs.
    let on = p
        .http(
            Method::PUT,
            "/v1/backup/health",
            json!({"on": true}),
            Some(&a.token),
        )
        .await;
    assert_eq!(on.0, StatusCode::OK);
    p.core(
        "sync_forget_health",
        a.args(json!({"account_id": a.account_id})),
    )
    .unwrap();
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 1);
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), ["Lake run"], "B keeps its edit");
    a.sync(&p).await.unwrap();
    assert_eq!(a.names(), ["Lake run"], "and it reaches A");
}

#[tokio::test]
async fn saying_no_to_health_backup_keeps_every_phones_copy_and_yes_sends_it_again() {
    let _g = lock().await;
    let (p, a, b) = two_devices("health").await;
    a.add_activity("Morning run", 30);
    a.add_activity("Evening run", 45);
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 2);
    assert_eq!(b.sync(&p).await.unwrap().downloaded, 2);

    let off = p
        .http(
            Method::PUT,
            "/v1/backup/health",
            json!({"on": false}),
            Some(&a.token),
        )
        .await;
    assert_eq!(off.0, StatusCode::OK);
    assert_eq!(
        p.core(
            "sync_forget_health",
            a.args(json!({"account_id": a.account_id}))
        )
        .unwrap()["forgotten"],
        2
    );
    // A saved route stays on the phone too (the consent page names routes; full review
    // 2026-11-17).
    let route = waypoint_core::route::Route {
        name: "River loop".into(),
        sport: Sport::Run,
        source: waypoint_core::route::RouteSource::Drawn,
        points: vec![
            waypoint_core::route::RoutePoint {
                lat: 48.6,
                lon: 2.02,
                ele_m: None,
            },
            waypoint_core::route::RoutePoint {
                lat: 48.61,
                lon: 2.02,
                ele_m: None,
            },
        ],
        created_ms: 5,
    };
    a.store().insert_route(&route).unwrap();
    // Nothing of it is offered for upload while the answer is no, and nothing is deleted.
    let pending = p
        .core("sync_pending", a.args(json!({"health": false})))
        .unwrap();
    assert!(
        pending["uploads"].as_array().unwrap().is_empty(),
        "{pending}"
    );
    assert!(
        pending["deletes"].as_array().unwrap().is_empty(),
        "{pending}"
    );
    assert_eq!(b.sync(&p).await.unwrap(), Report::default());
    assert_eq!(b.names(), ["Evening run", "Morning run"]);
    assert_eq!(a.names(), ["Evening run", "Morning run"]);

    let on = p
        .http(
            Method::PUT,
            "/v1/backup/health",
            json!({"on": true}),
            Some(&a.token),
        )
        .await;
    assert_eq!(on.0, StatusCode::OK);
    p.core(
        "sync_forget_health",
        a.args(json!({"account_id": a.account_id})),
    )
    .unwrap();
    assert_eq!(
        a.sync(&p).await.unwrap().uploaded,
        3,
        "the two runs and the route"
    );
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), ["Evening run", "Morning run"]);
    assert_eq!(
        b.store().load_all_routes().unwrap().len(),
        1,
        "the route comes with a yes"
    );
    assert_eq!(a.sync(&p).await.unwrap(), Report::default());
    assert_eq!(b.sync(&p).await.unwrap(), Report::default());
}

#[tokio::test]
async fn an_edit_made_before_someone_else_signed_in_goes_up_when_its_account_is_back() {
    // Independent review 2026-11-25 (C3): switching accounts wiped the sync records, so the
    // first account's unsent edit was overwritten by its older backup on the way back.
    let _g = lock().await;
    let (p, a, other_phone) = two_devices("switch-back").await;
    let id = a.add_activity("Before", 30);
    assert_eq!(a.sync(&p).await.unwrap().uploaded, 1);
    let st = a.store();
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.name = "Edited offline".into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
    // Someone else signs in on the same phone and syncs.
    p.sign_up("walker", "pw").await;
    let (token, wid) = p.log_in("walker", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": wid, "username": "walker"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let walker = Device::new(&p, "a", 1, &token, &wid);
    assert_eq!(walker.sync(&p).await.unwrap().uploaded, 0);
    // The first account is back: its edit goes up, and its other phone gets it.
    let (token, rid) = p.log_in("runner", "pw").await.unwrap();
    assert_eq!(rid, a.account_id);
    // As the app does at sign-in: its identity keys are opened again from the server's copy.
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token))
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": rid, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    let back = Device::new(&p, "a", 1, &token, &rid);
    let sent = back.sync(&p).await.unwrap();
    assert_eq!(sent.uploaded, 1, "the edit goes up: {sent:?}");
    assert_eq!(
        back.names(),
        ["Edited offline"],
        "not overwritten by the older backup"
    );
    other_phone.sync(&p).await.unwrap();
    assert_eq!(other_phone.names(), ["Edited offline"]);
}

#[tokio::test]
async fn one_place_keeps_one_area_on_every_phone_of_the_account() {
    // ADR 0032: the places list travels in the end-to-end encrypted backup, so a route from
    // the same place on the account's other phone is hidden by the same circle, not a new one.
    let _g = lock().await;
    let (p, a, b) = two_devices("places-two-phones").await;
    let home = json!([48.6059, 2.0167]);
    let circles = |d: &Device, item: &str| {
        p.core(
            "places_circles",
            d.args(json!({"item": item, "start": home, "finish": home})),
        )
        .unwrap()
    };
    a.sync(&p).await.unwrap();
    p.core("places_pulled", a.args(json!({}))).unwrap();
    let on_a = circles(&a, "act-a");
    assert_eq!(on_a["changed"], true, "an area made for it");
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    p.core("places_pulled", b.args(json!({}))).unwrap();
    let on_b = circles(&b, "act-b");
    assert_eq!(on_b["places"], on_a["places"], "the same place");
    assert_eq!(on_b["circles"], on_a["circles"], "the same circle");
    // What the server keeps of it is sealed: no position in its database.
    for f in std::fs::read_dir(&p.dir).unwrap() {
        let path = f.unwrap().path();
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        if name.starts_with("device-") || !path.is_file() {
            continue;
        }
        let raw = std::fs::read(&path).unwrap();
        assert!(!raw.windows(6).any(|w| w == b"48.605"), "{name}");
    }
}

#[tokio::test]
async fn parts_split_from_another_accounts_activity_stay_out_of_this_backup() {
    // Independent review 2026-11-25 (C2): a split or merge made new ids with no owner note,
    // so the parts of the first account's activity went into the second account's backup.
    use waypoint_core::model::{Activity, ActivityMeta, TrackPoint};
    let _g = lock().await;
    let (p, a, _) = two_devices("split-owner").await;
    let act = Activity {
        name: "Their long run".into(),
        sport: Sport::Run,
        points: (0..100)
            .map(|i| {
                TrackPoint::new(
                    1_700_000_000_000 + i * 1000,
                    48.6059 + i as f64 * 1e-4,
                    2.0167,
                )
            })
            .collect(),
    };
    let id = a
        .store()
        .insert_with_meta(&act, &ActivityMeta::default())
        .unwrap()
        .to_string();
    a.sync(&p).await.unwrap();
    // Someone else signs in on the same phone.
    p.sign_up("splitter", "pw").await;
    let (token, sid) = p.log_in("splitter", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": sid, "username": "splitter"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
        .await;
    let other = Device::new(&p, "a", 1, &token, &sid);
    assert_eq!(other.sync(&p).await.unwrap().uploaded, 0);
    p.core(
        "activity_split",
        other.args(json!({"id": id, "at_ms": 1_700_000_050_000i64})),
    )
    .unwrap();
    assert_eq!(
        other.sync(&p).await.unwrap().uploaded,
        0,
        "neither part goes into this account's backup"
    );
}

#[tokio::test]
async fn another_accounts_activity_on_a_shared_phone_gets_no_circles_from_this_list() {
    // Review M8: on a shared tablet the first person's runs stay on it; this account's places
    // list must not pin them (that would tie this person's areas to the other's starts).
    let _g = lock().await;
    let (p, a, _) = two_devices("places-owner").await;
    let parents = a.add_activity("Parent's run", 30);
    a.sync(&p).await.unwrap();
    p.core("sync_begin", a.args(json!({"account_id": "acc-teen"})))
        .unwrap();
    let home = json!([48.6059, 2.0167]);
    let asked = p.core(
        "places_circles",
        a.args(json!({"item": parents, "start": home, "finish": home})),
    );
    assert_eq!(asked.unwrap_err(), "places_other_account");
    // Their own still does.
    let own = a.add_activity("Teen's walk", 20);
    p.core(
        "places_circles",
        a.args(json!({"item": own, "start": home, "finish": home})),
    )
    .unwrap();
}

#[tokio::test]
async fn an_ended_live_share_leaves_no_key_in_memory() {
    let _g = lock().await;
    let p = Phone::new("live-forget");
    let has = |scope: &str, epoch: u64| {
        p.core("account_group_has", json!({"scope": scope, "epoch": epoch}))
            .unwrap()["has"]
            .as_bool()
            .unwrap()
    };
    p.core(
        "account_group_new",
        json!({"scope": "live:abc", "epoch": 1}),
    )
    .unwrap();
    p.core(
        "account_group_new",
        json!({"scope": "followers", "epoch": 1}),
    )
    .unwrap();
    assert!(has("live:abc", 1));
    let r = p
        .core("account_group_forget", json!({"scope": "live:abc"}))
        .unwrap();
    assert_eq!(r["forgotten"], 1);
    assert!(!has("live:abc", 1));
    assert!(has("followers", 1), "other scopes are kept");
}

/// Health backup off on both phones, an activity deleted on one, backup on again; `first` says
/// which phone syncs first afterwards.
async fn delete_while_backup_off(tag: &str, deleter_first: bool) -> (Vec<String>, Vec<String>) {
    let (p, a, b) = two_devices(tag).await;
    let id = a.add_activity("Doomed run", 30);
    a.add_activity("Kept run", 20);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let health = |on: bool| json!({ "on": on });
    assert_eq!(
        p.http(
            Method::PUT,
            "/v1/backup/health",
            health(false),
            Some(&a.token)
        )
        .await
        .0,
        StatusCode::OK
    );
    for d in [&a, &b] {
        p.core(
            "sync_forget_health",
            d.args(json!({"account_id": d.account_id})),
        )
        .unwrap();
    }
    // Deleted on the second phone while nothing is backed up.
    b.store()
        .delete(&waypoint_core::store::ActivityId::from_hex(&id).unwrap())
        .unwrap();
    assert_eq!(
        p.http(
            Method::PUT,
            "/v1/backup/health",
            health(true),
            Some(&a.token)
        )
        .await
        .0,
        StatusCode::OK
    );
    for d in [&a, &b] {
        p.core(
            "sync_forget_health",
            d.args(json!({"account_id": d.account_id})),
        )
        .unwrap();
    }
    let (one, two) = if deleter_first { (&b, &a) } else { (&a, &b) };
    for _ in 0..2 {
        one.sync(&p).await.unwrap();
        two.sync(&p).await.unwrap();
    }
    (a.names(), b.names())
}

#[tokio::test]
async fn a_deletion_made_while_health_backup_was_off_is_kept_when_the_other_phone_syncs_first() {
    // Independent review 2026-11-25 (core L1): the phone that still had the activity sent it up
    // again and the deletion was undone.
    let _g = lock().await;
    let (a, b) = delete_while_backup_off("off-del-a", false).await;
    assert_eq!(a, ["Kept run"], "the other phone");
    assert_eq!(b, ["Kept run"], "the phone that deleted it");
}

#[tokio::test]
async fn a_deletion_made_while_health_backup_was_off_is_kept_when_its_phone_syncs_first() {
    let _g = lock().await;
    let (a, b) = delete_while_backup_off("off-del-b", true).await;
    assert_eq!(a, ["Kept run"], "the other phone");
    assert_eq!(b, ["Kept run"], "the phone that deleted it");
}

#[tokio::test]
async fn a_deletion_is_held_while_health_backup_is_off() {
    // Review of e78a3d9 (5b): nothing about health items leaves while the answer is no.
    let _g = lock().await;
    let (p, a, _b) = two_devices("off-held").await;
    let id = a.add_activity("Doomed run", 30);
    a.sync(&p).await.unwrap();
    p.core(
        "sync_forget_health",
        a.args(json!({"account_id": a.account_id})),
    )
    .unwrap();
    a.store()
        .delete(&waypoint_core::store::ActivityId::from_hex(&id).unwrap())
        .unwrap();
    let off = p
        .core("sync_pending", a.args(json!({"health": false})))
        .unwrap();
    assert_eq!(off["deletes"], json!([]), "{off}");
    let on = p.core("sync_pending", a.args(json!({}))).unwrap();
    assert_eq!(on["deletes"].as_array().unwrap().len(), 1, "{on}");
}

#[tokio::test]
async fn a_deletion_held_for_one_account_never_goes_out_in_another() {
    // Review of e78a3d9 (1): on a shared tablet, a deletion held while the first account's
    // backup was off went out under the second account, was forgotten, and the first account's
    // other phone brought the run back.
    let _g = lock().await;
    let (p, a, b) = two_devices("off-del-shared").await;
    let id = a.add_activity("Doomed run", 30);
    a.add_activity("Kept run", 20);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let health = |on: bool| json!({ "on": on });
    assert_eq!(
        p.http(
            Method::PUT,
            "/v1/backup/health",
            health(false),
            Some(&a.token),
        )
        .await
        .0,
        StatusCode::OK
    );
    for d in [&a, &b] {
        p.core(
            "sync_forget_health",
            d.args(json!({"account_id": d.account_id})),
        )
        .unwrap();
    }
    a.store()
        .delete(&waypoint_core::store::ActivityId::from_hex(&id).unwrap())
        .unwrap();
    // Someone else signs in on the same tablet and syncs, with backup on.
    p.sign_up("walker", "pw").await;
    let (token, wid) = p.log_in("walker", "pw").await.unwrap();
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": wid, "username": "walker"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let walker = Device::new(&p, "a", 1, &token, &wid);
    walker.sync(&p).await.unwrap();
    let pending = p.core("sync_pending", walker.args(json!({}))).unwrap();
    assert_eq!(pending["deletes"], json!([]), "{pending}");
    // The first account is back, with backup on: the deletion goes out and holds.
    let (token, rid) = p.log_in("runner", "pw").await.unwrap();
    let (_, stored) = p
        .http(Method::GET, "/v1/me/identity", Value::Null, Some(&token))
        .await;
    p.core(
        "account_identity_open",
        json!({"account_id": rid, "sealed": stored["sealed"], "public": stored["public"]}),
    )
    .unwrap();
    assert_eq!(
        p.http(Method::PUT, "/v1/backup/health", health(true), Some(&token))
            .await
            .0,
        StatusCode::OK
    );
    let back = Device::new(&p, "a", 1, &token, &rid);
    // While the tablet still syncs for the other account, the step is refused (review of
    // 306d78d, 1): the app switches first.
    assert_eq!(
        p.core("sync_forget_health", back.args(json!({"account_id": rid}))),
        Err("wrong_account".to_string())
    );
    p.core("sync_begin", back.args(json!({"account_id": rid})))
        .unwrap();
    for d in [&back, &b] {
        p.core(
            "sync_forget_health",
            d.args(json!({"account_id": d.account_id})),
        )
        .unwrap();
    }
    for _ in 0..2 {
        b.sync(&p).await.unwrap();
        back.sync(&p).await.unwrap();
    }
    assert_eq!(back.names(), ["Kept run"], "the tablet");
    assert_eq!(b.names(), ["Kept run"], "the other phone");
}

/// Says no or yes for the account, as the app does on the phone where it was chosen: the
/// server first, then that phone forgets what it sent.
async fn choose_health(p: &Phone, d: &Device, on: bool) {
    assert_eq!(
        p.http(
            Method::PUT,
            "/v1/backup/health",
            json!({ "on": on }),
            Some(&d.token)
        )
        .await
        .0,
        StatusCode::OK
    );
    p.core(
        "sync_forget_health",
        d.args(json!({"account_id": d.account_id})),
    )
    .unwrap();
}

fn rename(d: &Device, id: &str, name: &str) {
    let st = d.store();
    let aid = waypoint_core::store::ActivityId::from_hex(id).unwrap();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.name = name.into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
}

#[tokio::test]
async fn a_phone_away_while_backup_went_off_and_on_sends_its_own_runs_again() {
    // Review of 306d78d (3): the away phone's records still pointed at rows the "no" emptied,
    // so a run only it had never went back into the backup, with no message.
    let _g = lock().await;
    let (p, a, b) = two_devices("off-on-away").await;
    a.add_activity("Shared run", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    a.add_activity("Only on the away phone", 20);
    a.sync(&p).await.unwrap();
    // The away phone is offline; the other says no, then yes.
    choose_health(&p, &b, false).await;
    choose_health(&p, &b, true).await;
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), ["Shared run"]);
    // Back online: its own run goes up again, and reaches the other phone.
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), ["Only on the away phone", "Shared run"]);
    assert_eq!(a.names(), ["Only on the away phone", "Shared run"]);
}

#[tokio::test]
async fn a_yes_after_another_phone_said_yes_first_still_sends_later_edits() {
    // Review of 306d78d (4): the second yes forgot records that already pointed at the other
    // phone's new copies, so each upload clashed and no later edit ever reached the backup.
    let _g = lock().await;
    let (p, a, b) = two_devices("yes-twice").await;
    let id = a.add_activity("Before", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    choose_health(&p, &a, false).await;
    choose_health(&p, &b, true).await;
    b.sync(&p).await.unwrap();
    a.sync(&p).await.unwrap();
    // A yes on the first phone too, then an edit there.
    choose_health(&p, &a, true).await;
    rename(&a, &id, "Edited after yes");
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    assert_eq!(b.names(), ["Edited after yes"]);
    assert_eq!(a.names(), ["Edited after yes"]);
}

#[tokio::test]
async fn a_run_whose_newest_version_was_emptied_by_a_no_is_backed_up_again() {
    // Review of fa8cca6 (1): the other phone made a newer version, the "no" emptied it, and
    // that phone was never seen again. The upload clashed with a counter the phone could not
    // learn, every run, so its copy, now the only one, never went back.
    let _g = lock().await;
    let (p, a, b) = two_devices("emptied-newest").await;
    let id = a.add_activity("Before", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    rename(&b, &id, "Renamed on the lost phone");
    assert_eq!(b.sync(&p).await.unwrap().uploaded, 1);
    choose_health(&p, &b, false).await;
    choose_health(&p, &b, true).await;
    // The second phone is gone. The first syncs: its copy goes up past the emptied version.
    a.sync(&p).await.unwrap();
    let (_, l) = p
        .http(Method::GET, "/v1/blobs", Value::Null, Some(&a.token))
        .await;
    let item = l["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == id.as_str())
        .cloned()
        .expect("listed again");
    assert_eq!(item["deleted"], false);
    let fresh = Device::new(&p, "c", 3, &a.token, &a.account_id);
    fresh.sync(&p).await.unwrap();
    assert_eq!(fresh.names(), ["Before"]);
}

#[tokio::test]
async fn the_count_of_no_answers_forgets_only_when_it_rises() {
    // Review of fa8cca6 (2, 3): seen for the first time above 0 it forgets once (a phone away
    // before servers said it); a count that goes back down, or comes again, does nothing.
    let _g = lock().await;
    let (p, a, _b) = two_devices("cycle-rules").await;
    a.add_activity("Run", 30);
    a.sync(&p).await.unwrap();
    let step = |n: i64| {
        p.core(
            "sync_health_cycle",
            a.args(json!({"account_id": a.account_id, "cycle": n})),
        )
        .unwrap()["forgotten"]
            .as_i64()
            .unwrap()
    };
    // The helper's own sync already noted 0; start again as a phone that never saw it.
    a.store()
        .remove_note(&format!("health_cycle@{}", a.account_id))
        .unwrap();
    assert_eq!(step(2), 1, "first sighting above 0");
    assert_eq!(step(2), 0, "the same again");
    assert_eq!(step(1), 0, "gone back down");
    assert_eq!(step(2), 0, "back up to the highest seen");
    assert_eq!(step(3), 1, "a new no");
    assert_eq!(
        p.core(
            "sync_health_cycle",
            a.args(json!({"account_id": "someone-else", "cycle": 9})),
        ),
        Err("wrong_account".to_string())
    );
}

#[tokio::test]
async fn a_places_copy_that_cannot_be_opened_is_replaced_and_no_phone_loses_its_zones() {
    // ADR 0032 follow-up (Privacy zones, "Use this phone's list"): the copy in the backup is
    // damaged (here by changing its stored bytes, as a broken or hostile server could), so the
    // first phone cannot open it and shares nothing. Replacing it sends that phone's list over
    // it; the other phone merges it with its own, so neither loses a zone.
    let _g = lock().await;
    let (p, a, b) = two_devices("places-replace").await;
    let zones = |d: &Device| {
        p.core("places_list", d.args(json!({}))).unwrap()["zones"]
            .as_array()
            .unwrap()
            .len()
    };
    let add = |d: &Device, lat: f64| {
        p.core(
            "places_add_zone",
            d.args(json!({"pin": [lat, 2.0167], "r": 400.0, "name": ""})),
        )
        .unwrap();
    };
    a.sync(&p).await.unwrap();
    add(&a, 48.6059);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    assert_eq!(zones(&b), 1);
    // The second phone adds its own zone and sends the list; then that copy is damaged.
    add(&b, 48.6259);
    b.sync(&p).await.unwrap();
    let places = "51515151515151515151515151515151";
    let db = rusqlite::Connection::open(p.dir.join("waypoint.db")).unwrap();
    let mut body: Vec<u8> = db
        .query_row("SELECT body FROM blobs WHERE blob_id = ?1", [places], |r| {
            r.get(0)
        })
        .unwrap();
    let last = body.len() - 1;
    body[last] ^= 1;
    db.execute(
        "UPDATE blobs SET body = ?1 WHERE blob_id = ?2",
        rusqlite::params![body, places],
    )
    .unwrap();
    // The first phone cannot open it.
    assert_eq!(a.sync(&p).await, Err("blob_unreadable".to_string()));
    // The person chooses this phone's list: the version's number and counter only.
    let (s, held) = p
        .http(
            Method::GET,
            &format!("/v1/blobs/{places}"),
            Value::Null,
            Some(&a.token),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        p.core(
            "sync_places_take_over",
            a.args(json!({"account_id": "someone-else", "seq": held["seq"], "counter": held["counter"]})),
        ),
        Err("wrong_account".to_string())
    );
    p.core(
        "sync_places_take_over",
        a.args(json!({"account_id": a.account_id, "seq": held["seq"], "counter": held["counter"]})),
    )
    .unwrap();
    let sent = a.sync(&p).await.unwrap();
    assert!(sent.uploaded >= 1, "{sent:?}");
    // The second phone takes it and keeps its own zone, which goes back up and reaches the first.
    b.sync(&p).await.unwrap();
    a.sync(&p).await.unwrap();
    assert_eq!(zones(&b), 2, "the second phone kept its zone");
    assert_eq!(zones(&a), 2, "and the first phone got it back");
}

#[tokio::test]
async fn a_phone_that_never_had_the_places_list_cannot_replace_the_copy() {
    // Review of 210441f (1, 2): a phone that never brought the account's list down would share
    // without the zones the other phones hold, so it may not replace the copy it cannot open.
    let _g = lock().await;
    let (p, a, _b) = two_devices("places-replace-fresh").await;
    a.sync(&p).await.unwrap();
    p.core(
        "places_add_zone",
        a.args(json!({"pin": [48.6059, 2.0167], "r": 400.0, "name": ""})),
    )
    .unwrap();
    a.sync(&p).await.unwrap();
    let places = "51515151515151515151515151515151";
    let db = rusqlite::Connection::open(p.dir.join("waypoint.db")).unwrap();
    let mut body: Vec<u8> = db
        .query_row("SELECT body FROM blobs WHERE blob_id = ?1", [places], |r| {
            r.get(0)
        })
        .unwrap();
    let last = body.len() - 1;
    body[last] ^= 1;
    db.execute(
        "UPDATE blobs SET body = ?1 WHERE blob_id = ?2",
        rusqlite::params![body, places],
    )
    .unwrap();
    // A new phone of the same account: its first sync meets the damaged copy.
    let fresh = Device::new(&p, "fresh", 3, &a.token, &a.account_id);
    assert_eq!(fresh.sync(&p).await, Err("blob_unreadable".to_string()));
    let ask = p
        .core(
            "sync_places_can_take_over",
            fresh.args(json!({"account_id": fresh.account_id})),
        )
        .unwrap();
    assert_eq!(ask["ok"], false);
    assert_eq!(
        p.core(
            "sync_places_take_over",
            fresh.args(json!({"account_id": fresh.account_id, "seq": 1, "counter": 1})),
        ),
        Err("places_never_synced".to_string())
    );
    // The phone that made the zone may.
    let ask = p
        .core(
            "sync_places_can_take_over",
            a.args(json!({"account_id": a.account_id})),
        )
        .unwrap();
    assert_eq!(ask["ok"], true);
}

/// The details of activity `id` on device `d`: its name and notes.
fn name_and_notes(d: &Device, id: &str) -> (String, String) {
    let aid = waypoint_core::store::ActivityId::from_hex(id).unwrap();
    let (act, meta) = d.store().get_with_meta(&aid).unwrap();
    (act.name, meta.notes)
}

#[tokio::test]
async fn two_phones_editing_different_details_of_one_activity_keep_both_edits() {
    // ADR 0033 (open question 53): a name changed on one phone and notes added on the other
    // used to end with the later sync's version only; now both survive, on both phones.
    let _g = lock().await;
    let (p, a, b) = two_devices("merge-details").await;
    let id = a.add_activity("Morning run", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    p.core(
        "activity_edit",
        a.args(json!({"id": id, "name": "Lake loop"})),
    )
    .unwrap();
    p.core(
        "activity_edit",
        b.args(json!({"id": id, "notes": "Windy on the bridge"})),
    )
    .unwrap();
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    a.sync(&p).await.unwrap();
    let want = ("Lake loop".to_string(), "Windy on the bridge".to_string());
    assert_eq!(name_and_notes(&a, &id), want, "the first phone");
    assert_eq!(name_and_notes(&b, &id), want, "the second phone");
    // Nothing is left to send on either phone: they agree.
    for d in [&a, &b] {
        let r = d.sync(&p).await.unwrap();
        assert_eq!((r.uploaded, r.downloaded), (0, 0), "{r:?}");
    }
}

#[tokio::test]
async fn two_phones_renaming_one_activity_keep_the_later_name() {
    // ADR 0033: the same field changed on both phones goes to the later edit, whichever syncs
    // first.
    let _g = lock().await;
    let (p, a, b) = two_devices("merge-same").await;
    let id = a.add_activity("Morning run", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    p.core("activity_edit", b.args(json!({"id": id, "name": "From B"})))
        .unwrap();
    std::thread::sleep(std::time::Duration::from_millis(5));
    p.core(
        "activity_edit",
        a.args(json!({"id": id, "name": "From A, later"})),
    )
    .unwrap();
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    a.sync(&p).await.unwrap();
    assert_eq!(name_and_notes(&a, &id).0, "From A, later");
    assert_eq!(name_and_notes(&b, &id).0, "From A, later");
}

/// Trims activity `id` on device `d` to its first `keep` points and names it `name`.
fn trim_and_name(d: &Device, id: &str, keep: usize, name: &str) {
    let st = d.store();
    let aid = waypoint_core::store::ActivityId::from_hex(id).unwrap();
    let (mut act, meta) = st.get_with_meta(&aid).unwrap();
    act.points.truncate(keep);
    act.name = name.into();
    st.write_with_meta(&aid, &act, &meta).unwrap();
}

#[tokio::test]
async fn when_both_phones_change_the_track_the_merge_gives_way_and_no_edit_is_lost_silently() {
    // Review of 8641912 (HIGH): when the merge could not run (both phones changed the track),
    // the other phone's version replaced the edit made here. Now the old rule stands: the
    // phone that syncs second keeps its whole version and sends it over.
    let _g = lock().await;
    let (p, a, b) = two_devices("merge-gives-way").await;
    let id = a.add_activity("Morning run", 30);
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    let points = |d: &Device| {
        let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
        d.store().get_with_meta(&aid).unwrap().0.points.len()
    };
    let full = points(&a);
    trim_and_name(&b, &id, full / 2, "Trimmed on B");
    b.sync(&p).await.unwrap();
    trim_and_name(&a, &id, full / 3, "Trimmed on A");
    a.sync(&p).await.unwrap();
    b.sync(&p).await.unwrap();
    for d in [&a, &b] {
        assert_eq!(name_and_notes(d, &id).0, "Trimmed on A");
        assert_eq!(points(d), full / 3);
    }
}
