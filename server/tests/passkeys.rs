//! Passkeys (ADR 0012): a real P-256 passkey made here with ring goes through registration and
//! sign-in, and every check the server makes is tried with a bad answer.

mod common;

use axum::http::{Method, StatusCode};
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64URL;
use base64::Engine;
use common::*;
use ring::rand::SystemRandom;
use ring::signature::{EcdsaKeyPair, KeyPair, ECDSA_P256_SHA256_ASN1_SIGNING};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const RP: &str = "waypoint.test";
const ORIGIN: &str = "https://waypoint.test";
const UP_UV_AT: u8 = 0x45;
const UP_UV: u8 = 0x05;

fn server(tag: &str) -> Server {
    Server::with(tag, |c| waypoint_server::Config {
        public_url: Some(ORIGIN.into()),
        ..c
    })
}

// ---- just enough CBOR to build what a phone sends ----

fn head(major: u8, n: usize) -> Vec<u8> {
    let m = major << 5;
    match n {
        0..=23 => vec![m | n as u8],
        24..=255 => vec![m | 24, n as u8],
        _ => vec![m | 25, (n >> 8) as u8, n as u8],
    }
}
fn int(i: i64) -> Vec<u8> {
    if i >= 0 {
        head(0, i as usize)
    } else {
        head(1, (-1 - i) as usize)
    }
}
fn bytes(b: &[u8]) -> Vec<u8> {
    [head(2, b.len()), b.to_vec()].concat()
}
fn text(s: &str) -> Vec<u8> {
    [head(3, s.len()), s.as_bytes().to_vec()].concat()
}
fn map(entries: &[(Vec<u8>, Vec<u8>)]) -> Vec<u8> {
    let mut out = head(5, entries.len());
    for (k, v) in entries {
        out.extend_from_slice(k);
        out.extend_from_slice(v);
    }
    out
}

/// A passkey as a phone holds it: a key pair, a credential id and a signature counter.
struct Passkey {
    key: EcdsaKeyPair,
    id: Vec<u8>,
    counter: u32,
}

impl Passkey {
    fn new() -> Self {
        let rng = SystemRandom::new();
        let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &rng).unwrap();
        let key = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, pkcs8.as_ref(), &rng)
            .unwrap();
        let mut id = vec![0u8; 16];
        getrandom::fill(&mut id).unwrap();
        Passkey {
            key,
            id,
            counter: 0,
        }
    }

    fn cose(&self) -> Vec<u8> {
        let p = self.key.public_key().as_ref();
        map(&[
            (int(1), int(2)),
            (int(3), int(-7)),
            (int(-1), int(1)),
            (int(-2), bytes(&p[1..33])),
            (int(-3), bytes(&p[33..65])),
        ])
    }

    fn auth_data(&self, rp: &str, flags: u8, with_key: bool) -> Vec<u8> {
        let mut d = Sha256::digest(rp.as_bytes()).to_vec();
        d.push(flags);
        d.extend_from_slice(&self.counter.to_be_bytes());
        if with_key {
            d.extend_from_slice(&[0u8; 16]);
            d.extend_from_slice(&(self.id.len() as u16).to_be_bytes());
            d.extend_from_slice(&self.id);
            d.extend_from_slice(&self.cose());
        }
        d
    }

    /// The answer to "make a passkey" for [options].
    fn create(&self, options: &Value, origin: &str, rp: &str, flags: u8) -> Value {
        let client =
            json!({"type": "webauthn.create", "challenge": options["challenge"], "origin": origin})
                .to_string();
        let att = map(&[
            (text("fmt"), text("none")),
            (text("attStmt"), map(&[])),
            (text("authData"), bytes(&self.auth_data(rp, flags, true))),
        ]);
        json!({
            "id": B64URL.encode(&self.id),
            "rawId": B64URL.encode(&self.id),
            "type": "public-key",
            "response": {"clientDataJSON": B64URL.encode(client), "attestationObject": B64URL.encode(att)},
        })
    }

    /// The answer to "sign in" for [options].
    fn get(&self, options: &Value, origin: &str, rp: &str, flags: u8, account_id: &str) -> Value {
        let client =
            json!({"type": "webauthn.get", "challenge": options["challenge"], "origin": origin})
                .to_string();
        let auth = self.auth_data(rp, flags, false);
        let mut message = auth.clone();
        message.extend_from_slice(&Sha256::digest(client.as_bytes()));
        let sig = self.key.sign(&SystemRandom::new(), &message).unwrap();
        json!({
            "id": B64URL.encode(&self.id),
            "rawId": B64URL.encode(&self.id),
            "type": "public-key",
            "response": {
                "clientDataJSON": B64URL.encode(client),
                "authenticatorData": B64URL.encode(auth),
                "signature": B64URL.encode(sig.as_ref()),
                "userHandle": B64URL.encode(account_id.as_bytes()),
            },
        })
    }
}

async fn options(s: &Server, p: &Person) -> Value {
    let (st, o) = s.post(p, "/v1/passkeys/options", json!({})).await;
    assert_eq!(st, StatusCode::OK, "{o}");
    o
}

async fn add(s: &Server, p: &Person, pk: &Passkey, bundle: &[u8]) -> (StatusCode, Value) {
    let o = options(s, p).await;
    s.post(p, "/v1/passkeys", json!({"credential": pk.create(&o, ORIGIN, RP, UP_UV_AT), "bundle": b64(bundle), "name": "Pixel"}))
        .await
}

async fn login_options(s: &Server) -> Value {
    s.call(
        Method::POST,
        "/v1/passkeys/login/start",
        Some(json!({})),
        None,
    )
    .await
    .1
}

async fn finish(s: &Server, credential: Value) -> (StatusCode, Value) {
    s.call(
        Method::POST,
        "/v1/passkeys/login/finish",
        Some(json!({"credential": credential, "device_name": "Tablet"})),
        None,
    )
    .await
}

async fn sign_in(s: &Server, pk: &Passkey, account_id: &str) -> (StatusCode, Value) {
    let o = login_options(s).await;
    finish(s, pk.get(&o, ORIGIN, RP, UP_UV, account_id)).await
}

#[tokio::test]
async fn a_passkey_signs_in_and_returns_the_sealed_master_key() {
    let s = server("pk-flow");
    let me = s.person("maria").await;
    let pk = Passkey::new();

    let o = options(&s, &me).await;
    assert_eq!(o["rp"]["id"], RP);
    assert_eq!(o["user"]["name"], "maria");
    assert_eq!(o["authenticatorSelection"]["userVerification"], "required");
    let prf = B64URL
        .decode(o["extensions"]["prf"]["eval"]["first"].as_str().unwrap())
        .unwrap();
    assert_eq!(prf, waypoint_core::passkey::PRF_INPUT);

    let body = json!({"credential": pk.create(&o, ORIGIN, RP, UP_UV_AT), "bundle": b64(b"sealed-master"), "name": "Pixel"});
    let (st, r) = s.post(&me, "/v1/passkeys", body).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(r["name"], "Pixel");
    let (_, list) = s.get(&me, "/v1/passkeys").await;
    assert_eq!(list["passkeys"].as_array().unwrap().len(), 1);
    // The next options leave out the passkey already added.
    let o = options(&s, &me).await;
    assert_eq!(o["excludeCredentials"][0]["id"], B64URL.encode(&pk.id));

    let (st, r) = sign_in(&s, &pk, &me.id).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    assert_eq!(r["account_id"], me.id);
    assert_eq!(r["username"], "maria");
    assert_eq!(unb64(&r["bundle"]), b"sealed-master");
    assert_eq!(r["credential_id"], B64URL.encode(&pk.id));
    // The new session works.
    let (st, _) = s
        .call(
            Method::GET,
            "/v1/passkeys",
            None,
            r["session_token"].as_str(),
        )
        .await;
    assert_eq!(st, StatusCode::OK);
    let (_, list) = s.get(&me, "/v1/passkeys").await;
    assert!(list["passkeys"][0]["last_used_ms"].as_i64().unwrap() > 0);

    // The same passkey cannot be added twice.
    assert_eq!(add(&s, &me, &pk, b"again").await.0, StatusCode::CONFLICT);
}

#[tokio::test]
async fn bad_registrations_are_refused() {
    let s = server("pk-badreg");
    let me = s.person("maria").await;
    let pk = Passkey::new();
    let try_add = |cred: Value| {
        let s = &s;
        let me = &me;
        async move {
            s.post(
                me,
                "/v1/passkeys",
                json!({"credential": cred, "bundle": b64(b"x")}),
            )
            .await
            .0
        }
    };

    let o = options(&s, &me).await;
    assert_eq!(
        try_add(pk.create(&o, "https://evil.test", RP, UP_UV_AT)).await,
        StatusCode::UNAUTHORIZED,
        "wrong origin"
    );
    let o = options(&s, &me).await;
    assert_eq!(
        try_add(pk.create(&o, ORIGIN, "evil.test", UP_UV_AT)).await,
        StatusCode::UNAUTHORIZED,
        "wrong site"
    );
    let o = options(&s, &me).await;
    assert_eq!(
        try_add(pk.create(&o, ORIGIN, RP, 0x41)).await,
        StatusCode::UNAUTHORIZED,
        "present but not verified"
    );
    let o = options(&s, &me).await;
    assert_eq!(
        try_add(pk.create(&o, ORIGIN, RP, UP_UV_AT)).await,
        StatusCode::OK
    );
    assert_eq!(
        try_add(Passkey::new().create(&o, ORIGIN, RP, UP_UV_AT)).await,
        StatusCode::UNAUTHORIZED,
        "a challenge works once"
    );
    let made_up = json!({"challenge": B64URL.encode([5u8; 32])});
    assert_eq!(
        try_add(Passkey::new().create(&made_up, ORIGIN, RP, UP_UV_AT)).await,
        StatusCode::UNAUTHORIZED
    );

    // Another account cannot use my registration challenge.
    let jo = s.person("jordan").await;
    let o = options(&s, &me).await;
    let body =
        json!({"credential": Passkey::new().create(&o, ORIGIN, RP, UP_UV_AT), "bundle": b64(b"x")});
    assert_eq!(
        s.post(&jo, "/v1/passkeys", body).await.0,
        StatusCode::UNAUTHORIZED
    );

    // Not signed in: no options and no adding.
    let (st, _) = s
        .call(Method::POST, "/v1/passkeys/options", Some(json!({})), None)
        .await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn bad_sign_ins_are_refused() {
    let s = server("pk-badlogin");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    let pk = Passkey::new();
    assert_eq!(add(&s, &me, &pk, b"m").await.0, StatusCode::OK);

    // A registration challenge is not a sign-in challenge.
    let reg = options(&s, &me).await;
    assert_eq!(
        finish(&s, pk.get(&reg, ORIGIN, RP, UP_UV, &me.id)).await.0,
        StatusCode::UNAUTHORIZED
    );
    // A signature made with another key.
    let o = login_options(&s).await;
    let mut forged = pk.get(&o, ORIGIN, RP, UP_UV, &me.id);
    let other = Passkey::new()
        .key
        .sign(&SystemRandom::new(), b"other")
        .unwrap();
    forged["response"]["signature"] = json!(B64URL.encode(other.as_ref()));
    assert_eq!(finish(&s, forged).await.0, StatusCode::UNAUTHORIZED);
    // The passkey says it belongs to someone else.
    assert_eq!(sign_in(&s, &pk, &jo.id).await.0, StatusCode::UNAUTHORIZED);
    // A passkey the server has never seen.
    assert_eq!(
        sign_in(&s, &Passkey::new(), &me.id).await.0,
        StatusCode::UNAUTHORIZED
    );
    // Present but not verified, wrong origin, wrong site.
    let o = login_options(&s).await;
    assert_eq!(
        finish(&s, pk.get(&o, ORIGIN, RP, 0x01, &me.id)).await.0,
        StatusCode::UNAUTHORIZED
    );
    let o = login_options(&s).await;
    assert_eq!(
        finish(&s, pk.get(&o, "https://evil.test", RP, UP_UV, &me.id))
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    let o = login_options(&s).await;
    assert_eq!(
        finish(&s, pk.get(&o, ORIGIN, "evil.test", UP_UV, &me.id))
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    // The same answer twice.
    let o = login_options(&s).await;
    let good = pk.get(&o, ORIGIN, RP, UP_UV, &me.id);
    assert_eq!(finish(&s, good.clone()).await.0, StatusCode::OK);
    assert_eq!(finish(&s, good).await.0, StatusCode::UNAUTHORIZED);

    // Garbage of every kind is a plain refusal, never a crash.
    for junk in [
        json!({}),
        json!({"rawId": "!!", "response": {}}),
        json!({"rawId": "AA", "response": {"clientDataJSON": "AA", "authenticatorData": "AA", "signature": "AA"}}),
    ] {
        let st = finish(&s, junk).await.0;
        assert!(st.is_client_error(), "{st}");
    }
}

#[tokio::test]
async fn a_counter_that_goes_backwards_is_refused() {
    let s = server("pk-count");
    let me = s.person("maria").await;
    let mut pk = Passkey::new();
    pk.counter = 5;
    assert_eq!(add(&s, &me, &pk, b"m").await.0, StatusCode::OK);
    pk.counter = 6;
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::OK);
    // A copy of the passkey still at 6 (or lower) is caught.
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::UNAUTHORIZED);
    pk.counter = 3;
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::UNAUTHORIZED);
    pk.counter = 7;
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::OK);

    // Synced passkeys keep the counter at zero, and that is fine every time.
    let zero = Passkey::new();
    assert_eq!(add(&s, &me, &zero, b"m").await.0, StatusCode::OK);
    assert_eq!(sign_in(&s, &zero, &me.id).await.0, StatusCode::OK);
    assert_eq!(sign_in(&s, &zero, &me.id).await.0, StatusCode::OK);
}

#[tokio::test]
async fn a_removed_passkey_no_longer_signs_in_and_others_cannot_remove_mine() {
    let s = server("pk-remove");
    let me = s.person("maria").await;
    let jo = s.person("jordan").await;
    let pk = Passkey::new();
    assert_eq!(add(&s, &me, &pk, b"m").await.0, StatusCode::OK);
    let path = format!("/v1/passkeys/{}", B64URL.encode(&pk.id));
    assert_eq!(s.delete(&jo, &path).await.0, StatusCode::NOT_FOUND);
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::OK);
    assert_eq!(s.delete(&me, &path).await.0, StatusCode::NO_CONTENT);
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::UNAUTHORIZED);
    let (_, list) = s.get(&me, "/v1/passkeys").await;
    assert!(list["passkeys"].as_array().unwrap().is_empty());
}

#[tokio::test]
async fn the_app_origin_works_and_assetlinks_names_the_app() {
    let extra = "AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99";
    let s = Server::with("pk-app", |c| waypoint_server::Config {
        public_url: Some(ORIGIN.into()),
        android_app_certs: vec![extra.into()],
        ..c
    });
    let (st, links) = s
        .call(Method::GET, "/.well-known/assetlinks.json", None, None)
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(
        links[0]["target"]["package_name"],
        waypoint_server::passkeys::APP_PACKAGE
    );
    let certs = links[0]["target"]["sha256_cert_fingerprints"]
        .as_array()
        .unwrap();
    // Every official certificate is listed, beside the ones the host adds.
    for official in waypoint_server::passkeys::OFFICIAL_APP_CERTS {
        assert!(certs.iter().any(|c| c == official), "{official} missing");
    }
    assert!(certs.iter().any(|c| c == extra));
    let relations = links[0]["relation"].as_array().unwrap();
    assert!(relations
        .iter()
        .any(|r| r == "delegate_permission/common.get_login_creds"));

    // Android sends the app's signing certificate as the origin.
    let cert: Vec<u8> = waypoint_server::passkeys::OFFICIAL_APP_CERTS[0]
        .split(':')
        .map(|h| u8::from_str_radix(h, 16).unwrap())
        .collect();
    let app_origin = format!("android:apk-key-hash:{}", B64URL.encode(cert));
    let me = s.person("maria").await;
    let pk = Passkey::new();
    let o = options(&s, &me).await;
    let (st, r) = s
        .post(
            &me,
            "/v1/passkeys",
            json!({"credential": pk.create(&o, &app_origin, RP, UP_UV_AT), "bundle": b64(b"m")}),
        )
        .await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let o = login_options(&s).await;
    assert_eq!(
        finish(&s, pk.get(&o, &app_origin, RP, UP_UV, &me.id))
            .await
            .0,
        StatusCode::OK
    );
    // An app signed with another key is not the Waypoint app.
    let o = options(&s, &me).await;
    let other = format!("android:apk-key-hash:{}", B64URL.encode([9u8; 32]));
    let body =
        json!({"credential": Passkey::new().create(&o, &other, RP, UP_UV_AT), "bundle": b64(b"m")});
    assert_eq!(
        s.post(&me, "/v1/passkeys", body).await.0,
        StatusCode::UNAUTHORIZED
    );
}

/// A debug key is not secret: an app signed with one is trusted only where the host lists it.
#[tokio::test]
async fn a_debug_signed_app_is_trusted_only_where_the_host_lists_its_certificate() {
    // The first two bytes of the debug certificate that used to be built in.
    assert!(
        waypoint_server::passkeys::OFFICIAL_APP_CERTS
            .iter()
            .all(|c| !c.starts_with("2E:95:")),
        "no debug certificate is built in"
    );
    let debug = "11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00";
    let cert: Vec<u8> = debug
        .split(':')
        .map(|h| u8::from_str_radix(h, 16).unwrap())
        .collect();
    let origin = format!("android:apk-key-hash:{}", B64URL.encode(cert));
    for (listed, expected) in [
        (vec![], StatusCode::UNAUTHORIZED),
        (vec![debug.to_string()], StatusCode::OK),
    ] {
        let s = Server::with("pk-debug", |c| waypoint_server::Config {
            public_url: Some(ORIGIN.into()),
            android_app_certs: listed,
            ..c
        });
        let me = s.person("maria").await;
        let o = options(&s, &me).await;
        let body = json!({"credential": Passkey::new().create(&o, &origin, RP, UP_UV_AT), "bundle": b64(b"m")});
        assert_eq!(s.post(&me, "/v1/passkeys", body).await.0, expected);
    }
}

#[tokio::test]
async fn passkeys_are_off_without_a_public_address() {
    let s = Server::new("pk-off");
    assert_eq!(
        s.call(Method::GET, "/v1/manifest", None, None).await.1["passkeys"],
        false
    );
    assert_eq!(
        server("pk-on")
            .call(Method::GET, "/v1/manifest", None, None)
            .await
            .1["passkeys"],
        true
    );
    let me = s.person("maria").await;
    assert_eq!(
        s.post(&me, "/v1/passkeys/options", json!({})).await.0,
        StatusCode::NOT_FOUND
    );
    let (st, _) = s
        .call(
            Method::POST,
            "/v1/passkeys/login/start",
            Some(json!({})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn deleting_the_account_deletes_its_passkeys() {
    let s = server("pk-gone");
    let me = s.person("maria").await;
    let pk = Passkey::new();
    assert_eq!(add(&s, &me, &pk, b"m").await.0, StatusCode::OK);
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::OK);
    assert_eq!(
        s.call(Method::DELETE, "/v1/me", None, Some(&me.token))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::UNAUTHORIZED);
}

/// A new password ends the passkeys, so whoever added one while holding the old password is shut
/// out too (audit 2026-12-01). The session that made the change stays.
#[tokio::test]
async fn a_new_password_removes_every_passkey() {
    let s = server("pk-password");
    let me = s.person("maria").await;
    let pk = Passkey::new();
    assert_eq!(add(&s, &me, &pk, b"sealed").await.0, StatusCode::OK);

    let new = b"new password";
    let first = waypoint_core::account::client::register_start(new).unwrap();
    let start = json!({"message": b64(&first.message)});
    let (st, r) = s.post(&me, "/v1/me/password/start", start).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let done = first
        .finish(new, me.name.as_bytes(), &unb64(&r["message"]))
        .unwrap();
    let finish = json!({"message": b64(&done.message), "key_bundle": b64(b"rewrapped")});
    let (st, r) = s.post(&me, "/v1/me/password/finish", finish).await;
    assert!(st.is_success(), "{st} {r}");

    assert_eq!(sign_in(&s, &pk, &me.id).await.0, StatusCode::UNAUTHORIZED);
    let (st, list) = s.get(&me, "/v1/passkeys").await;
    assert_eq!(st, StatusCode::OK, "still signed in");
    assert_eq!(list["passkeys"], json!([]));
}
