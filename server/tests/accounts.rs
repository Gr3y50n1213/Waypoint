//! End-to-end tests of the account API with a real client (the same code the app uses) against
//! the real router and a real database file. They check the things PLAN.md promises: the
//! password never reaches the server, the server cannot unlock the key bundle, and guessing is
//! slowed down.

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;
use tower::ServiceExt;
use waypoint_core::account::{client, normalize_username};
use waypoint_core::keys;
use waypoint_core::pairing::{self, Joiner};
use waypoint_core::recovery::RecoveryKey;
use waypoint_server::{router, AppState, Config};

static COUNTER: AtomicU32 = AtomicU32::new(0);

struct Harness {
    app: axum::Router,
    dir: PathBuf,
    /// Every request body the client sent, to check the password is not in any of them.
    sent: Mutex<Vec<Vec<u8>>>,
}

impl Harness {
    fn new() -> Self {
        Self::with(true)
    }

    fn with(registration_open: bool) -> Self {
        Self::with_config(registration_open, 5 * 60_000)
    }

    fn with_config(registration_open: bool, fresh_login_ms: u64) -> Self {
        Self::with_quota(registration_open, fresh_login_ms, 1 << 30)
    }

    fn with_quota(registration_open: bool, fresh_login_ms: u64, quota_bytes: u64) -> Self {
        Self::with_all(registration_open, fresh_login_ms, quota_bytes, 5 * 60_000)
    }

    fn with_all(
        registration_open: bool,
        fresh_login_ms: u64,
        quota_bytes: u64,
        pairing_ms: u64,
    ) -> Self {
        let dir = std::env::temp_dir().join(format!(
            "waypoint-server-test-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::SeqCst)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let state = AppState::open(Config {
            registration_open,
            fresh_login_ms,
            quota_bytes,
            pairing_ms,
            ..Config::for_tests(dir.clone())
        })
        .expect("open");
        Harness {
            app: router(state),
            dir,
            sent: Mutex::new(Vec::new()),
        }
    }

    async fn call(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
        bearer: Option<&str>,
    ) -> (StatusCode, Value) {
        let bytes = body
            .map(|b| serde_json::to_vec(&b).unwrap())
            .unwrap_or_default();
        self.sent.lock().unwrap().push(bytes.clone());
        let mut req = Request::builder().method(method).uri(path);
        if !bytes.is_empty() {
            req = req.header(header::CONTENT_TYPE, "application/json");
        }
        if let Some(t) = bearer {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        let resp = self
            .app
            .clone()
            .oneshot(req.body(Body::from(bytes)).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        let body = resp.into_body().collect().await.unwrap().to_bytes();
        let json = serde_json::from_slice(&body).unwrap_or(Value::Null);
        (status, json)
    }

    async fn post(&self, path: &str, body: Value) -> (StatusCode, Value) {
        self.call(Method::POST, path, Some(body), None).await
    }

    /// Creates an account the way the app does. Returns its id.
    async fn register(&self, user: &str, pw: &str) -> Result<String, StatusCode> {
        // The app normalises the name once and uses the result everywhere, as the server does.
        let typed = user;
        let user = normalize_username(typed).unwrap_or_else(|| typed.to_string());
        let user = user.as_str();
        let c1 = client::register_start(pw.as_bytes()).unwrap();
        let (st, r1) = self
            .post(
                "/v1/auth/register/start",
                json!({"username": user, "message": B64.encode(&c1.message)}),
            )
            .await;
        if st != StatusCode::OK {
            return Err(st);
        }
        let server_msg = B64.decode(r1["message"].as_str().unwrap()).unwrap();
        let c2 = c1
            .finish(pw.as_bytes(), user.as_bytes(), &server_msg)
            .unwrap();
        let (st, r2) = self
            .post(
                "/v1/auth/register/finish",
                json!({"username": user, "message": B64.encode(&c2.message)}),
            )
            .await;
        if st != StatusCode::CREATED {
            return Err(st);
        }
        Ok(r2["account_id"].as_str().unwrap().to_string())
    }

    /// Starts a login and returns what the server offered.
    async fn login_offer(
        &self,
        user: &str,
        pw: &str,
    ) -> Result<(client::LoginStart, String, Vec<u8>), (StatusCode, Value)> {
        let c1 = client::login_start(pw.as_bytes()).unwrap();
        let (st, r1) = self
            .post(
                "/v1/auth/login/start",
                json!({"username": user, "message": B64.encode(&c1.message)}),
            )
            .await;
        if st != StatusCode::OK {
            return Err((st, r1));
        }
        let id = r1["login_id"].as_str().unwrap().to_string();
        let msg = B64.decode(r1["message"].as_str().unwrap()).unwrap();
        Ok((c1, id, msg))
    }

    /// A full login. `Err` carries what went wrong. On success: session token, account id and the
    /// export key that unlocks the key bundle.
    async fn login(&self, user: &str, pw: &str) -> Result<(String, String, Vec<u8>), String> {
        self.login_as(user, pw, "").await
    }

    /// A login that names the device, as the app does.
    async fn login_as(
        &self,
        user: &str,
        pw: &str,
        device: &str,
    ) -> Result<(String, String, Vec<u8>), String> {
        let (c1, id, msg) = self
            .login_offer(user, pw)
            .await
            .map_err(|(s, _)| format!("start {s}"))?;
        let identity = normalize_username(user).unwrap_or_else(|| user.to_string());
        let done = c1
            .finish(pw.as_bytes(), identity.as_bytes(), &msg)
            .map_err(|_| "client rejected the answer".to_string())?;
        let (st, r) = self
            .post(
                "/v1/auth/login/finish",
                json!({"login_id": id, "message": B64.encode(&done.message), "device_name": device}),
            )
            .await;
        if st != StatusCode::OK {
            return Err(format!("finish {st}"));
        }
        Ok((
            r["session_token"].as_str().unwrap().to_string(),
            r["account_id"].as_str().unwrap().to_string(),
            done.export_key.to_vec(),
        ))
    }

    fn files_contain(&self, needle: &[u8]) -> bool {
        std::fs::read_dir(&self.dir).unwrap().any(|e| {
            let b = std::fs::read(e.unwrap().path()).unwrap_or_default();
            b.windows(needle.len()).any(|w| w == needle)
        })
    }
}

impl Drop for Harness {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

// ---- recovery and password change ----

/// Signs up, uploads the key bundle and a recovery key, as the app will on first run.
/// Returns (session, account id, master key, recovery key).
async fn set_up(
    h: &Harness,
    user: &str,
    pw: &str,
) -> (
    String,
    String,
    waypoint_core::crypto::SecretKey,
    RecoveryKey,
) {
    h.register(user, pw).await.unwrap();
    let (token, id, export) = h.login(user, pw).await.unwrap();
    let (bundle, master) = keys::create(&export, &id).unwrap();
    h.call(
        Method::PUT,
        "/v1/me/key-bundle",
        Some(json!({"bundle": B64.encode(&bundle)})),
        Some(&token),
    )
    .await;
    let rk = RecoveryKey::generate().unwrap();
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/recovery",
            Some(json!({
                "bundle": B64.encode(rk.wrap(&master, &id).unwrap()),
                "check": B64.encode(rk.check_value()),
            })),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    (token, id, master, rk)
}

/// Does what the app does when the password is forgotten. Returns the new recovery key, or the
/// status that stopped it.
async fn recover(
    h: &Harness,
    user: &str,
    recovery_text: &str,
    new_pw: &str,
) -> Result<RecoveryKey, StatusCode> {
    let rk = RecoveryKey::from_text(recovery_text).map_err(|_| StatusCode::BAD_REQUEST)?;
    let name = normalize_username(user).unwrap();
    let c1 = client::register_start(new_pw.as_bytes()).unwrap();
    let (s, offer) = h
        .post(
            "/v1/auth/recover/start",
            json!({
                "username": user,
                "auth": B64.encode(&rk.auth_token()[..]),
                "message": B64.encode(&c1.message),
            }),
        )
        .await;
    if s != StatusCode::OK {
        return Err(s);
    }
    let id = offer["account_id"].as_str().unwrap();
    let old_bundle = B64.decode(offer["bundle"].as_str().unwrap()).unwrap();
    let master = rk
        .unlock(id, &old_bundle)
        .map_err(|_| StatusCode::CONFLICT)?;
    let reg = B64.decode(offer["message"].as_str().unwrap()).unwrap();
    let c2 = c1.finish(new_pw.as_bytes(), name.as_bytes(), &reg).unwrap();
    let new_rk = RecoveryKey::generate().unwrap();
    let (s, _) = h
        .post(
            "/v1/auth/recover/finish",
            json!({
                "recovery_id": offer["recovery_id"],
                "message": B64.encode(&c2.message),
                "key_bundle": B64.encode(keys::wrap(&master, &c2.export_key, id).unwrap()),
                "recovery_bundle": B64.encode(new_rk.wrap(&master, id).unwrap()),
                "recovery_check": B64.encode(new_rk.check_value()),
            }),
        )
        .await;
    if s != StatusCode::NO_CONTENT {
        return Err(s);
    }
    Ok(new_rk)
}

/// Opens the stored key bundle with a password and checks it holds `master`.
async fn bundle_opens_to(
    h: &Harness,
    user: &str,
    pw: &str,
    master: &waypoint_core::crypto::SecretKey,
) {
    let (token, id, export) = h.login(user, pw).await.unwrap();
    let (_, got) = h
        .call(Method::GET, "/v1/me/key-bundle", None, Some(&token))
        .await;
    let stored = B64.decode(got["bundle"].as_str().unwrap()).unwrap();
    let opened = keys::unlock(&export, &id, &stored).unwrap();
    let sealed = waypoint_core::crypto::seal(master, b"t", b"same key").unwrap();
    assert_eq!(
        waypoint_core::crypto::open(&opened, b"t", &sealed).unwrap(),
        b"same key"
    );
}

#[tokio::test]
async fn a_forgotten_password_is_recovered_with_the_recovery_key_and_no_data_is_lost() {
    let h = Harness::new();
    let (old_token, _, master, rk) = set_up(&h, "maria", "forgotten pw").await;
    let text = rk.to_text();
    let new_rk = recover(&h, "Maria", &text, "brand new pw").await.unwrap();

    // The new password works and opens the same master key, so every activity stays readable.
    bundle_opens_to(&h, "maria", "brand new pw", &master).await;
    // The old password no longer works.
    assert!(h.login("maria", "forgotten pw").await.is_err());
    // Sessions from before the recovery are signed out.
    let (s, _) = h.call(Method::GET, "/v1/me", None, Some(&old_token)).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    // The old recovery key was replaced; the new one works.
    assert_eq!(
        recover(&h, "maria", &text, "x").await.err(),
        Some(StatusCode::UNAUTHORIZED)
    );
    recover(&h, "maria", &new_rk.to_text(), "third pw")
        .await
        .unwrap();
    bundle_opens_to(&h, "maria", "third pw", &master).await;
}

#[tokio::test]
async fn a_wrong_recovery_key_or_no_recovery_set_up_is_refused_the_same_way() {
    let h = Harness::new();
    set_up(&h, "nina", "pw").await;
    let other = RecoveryKey::generate().unwrap().to_text();
    assert_eq!(
        recover(&h, "nina", &other, "x").await.err(),
        Some(StatusCode::UNAUTHORIZED)
    );
    h.register("oscar", "pw").await.unwrap();
    assert_eq!(
        recover(&h, "oscar", &other, "x").await.err(),
        Some(StatusCode::UNAUTHORIZED)
    );
    assert_eq!(
        recover(&h, "nobody", &other, "x").await.err(),
        Some(StatusCode::UNAUTHORIZED)
    );
    // The account still works with its password.
    assert!(h.login("nina", "pw").await.is_ok());
}

#[tokio::test]
async fn recovery_attempts_are_limited() {
    let h = Harness::new();
    set_up(&h, "paul", "pw").await;
    let wrong = RecoveryKey::generate().unwrap().to_text();
    for _ in 0..5 {
        assert_eq!(
            recover(&h, "paul", &wrong, "x").await.err(),
            Some(StatusCode::UNAUTHORIZED)
        );
    }
    assert_eq!(
        recover(&h, "paul", &wrong, "x").await.err(),
        Some(StatusCode::TOO_MANY_REQUESTS)
    );
}

#[tokio::test]
async fn the_server_never_sees_the_recovery_key() {
    let h = Harness::new();
    let (_, _, _, rk) = set_up(&h, "quinn", "pw").await;
    let text = rk.to_text();
    let new_rk = recover(&h, "quinn", &text, "new pw").await.unwrap();
    let has = |hay: &[u8], needle: &[u8]| hay.windows(needle.len()).any(|w| w == needle);
    for key in [&rk, &new_rk] {
        let raw = RecoveryKey::from_text(&key.to_text()).unwrap();
        let t = key.to_text();
        for body in h.sent.lock().unwrap().iter() {
            assert!(!has(body, t.as_bytes()), "recovery key text in a request");
            assert!(!has(body, t.replace('-', "").as_bytes()));
            assert!(!has(body, B64.encode(raw.to_text()).as_bytes()));
        }
        assert!(
            !h.files_contain(t.as_bytes()),
            "recovery key on the server's disk"
        );
    }
    // The auth token from the old key was sent once (expected) but is not stored: only its hash.
    assert!(!h.files_contain(&rk.auth_token()[..]));
    assert!(
        !h.files_contain(&new_rk.auth_token()[..]),
        "the new key was never used"
    );
}

/// Changes the password the way the app does. Returns the status of the last step.
async fn change_password(
    h: &Harness,
    token: &str,
    user: &str,
    master: &waypoint_core::crypto::SecretKey,
    account_id: &str,
    new_pw: &str,
) -> StatusCode {
    let c1 = client::register_start(new_pw.as_bytes()).unwrap();
    let (s, r) = h
        .call(
            Method::POST,
            "/v1/me/password/start",
            Some(json!({"message": B64.encode(&c1.message)})),
            Some(token),
        )
        .await;
    if s != StatusCode::OK {
        return s;
    }
    let reg = B64.decode(r["message"].as_str().unwrap()).unwrap();
    let name = normalize_username(user).unwrap();
    let c2 = c1.finish(new_pw.as_bytes(), name.as_bytes(), &reg).unwrap();
    h.call(
        Method::POST,
        "/v1/me/password/finish",
        Some(json!({
            "message": B64.encode(&c2.message),
            "key_bundle": B64.encode(keys::wrap(master, &c2.export_key, account_id).unwrap()),
        })),
        Some(token),
    )
    .await
    .0
}

#[tokio::test]
async fn changing_the_password_keeps_the_data_and_signs_out_other_devices() {
    let h = Harness::new();
    let (token, id, master, rk) = set_up(&h, "rosa", "old pw").await;
    let (other_device, _, _) = h.login("rosa", "old pw").await.unwrap();
    assert_eq!(
        change_password(&h, &token, "rosa", &master, &id, "new pw").await,
        StatusCode::NO_CONTENT
    );
    bundle_opens_to(&h, "rosa", "new pw", &master).await;
    assert!(h.login("rosa", "old pw").await.is_err());
    // This device stays signed in; the other one is signed out.
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&token)).await.0,
        StatusCode::OK
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&other_device))
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    // The recovery key still works after a password change.
    recover(&h, "rosa", &rk.to_text(), "after change")
        .await
        .unwrap();
    bundle_opens_to(&h, "rosa", "after change", &master).await;
}

#[tokio::test]
async fn a_stale_session_cannot_change_the_password() {
    // A window of zero makes every session "too old", as a stolen session would be.
    let h = Harness::with_config(true, 0);
    let (token, id, master, _) = set_up(&h, "sam", "pw").await;
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert_eq!(
        change_password(&h, &token, "sam", &master, &id, "taken over").await,
        StatusCode::FORBIDDEN
    );
    assert!(
        h.login("sam", "pw").await.is_ok(),
        "the password did not change"
    );
}

#[tokio::test]
async fn recovery_values_are_checked() {
    let h = Harness::new();
    let (token, _, _, _) = set_up(&h, "tina", "pw").await;
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/recovery",
            Some(json!({"bundle": "AAAA", "check": B64.encode([0u8; 5])})),
            Some(&token),
        )
        .await;
    assert_eq!(
        s,
        StatusCode::BAD_REQUEST,
        "the check must be a 32-byte hash"
    );
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/recovery",
            Some(json!({"bundle": "AAAA", "check": B64.encode([0u8; 32])})),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = h
        .post("/v1/auth/recover/finish", json!({"recovery_id": "x", "message": "", "key_bundle": "", "recovery_bundle": "", "recovery_check": ""}))
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED, "no recovery was started");
}

// ---- encrypted blob storage ----

const ID_A: &str = "00112233445566778899aabbccddeeff";
const ID_B: &str = "ffeeddccbbaa99887766554433221100";

fn blob(kind: &str, data: &[u8], base_seq: i64) -> Value {
    json!({
        "kind": kind,
        "wrapped_key": B64.encode(b"a wrapped key"),
        "data": B64.encode(data),
        "base_seq": base_seq,
    })
}

async fn put(h: &Harness, token: &str, id: &str, body: Value) -> (StatusCode, Value) {
    h.call(
        Method::PUT,
        &format!("/v1/blobs/{id}"),
        Some(body),
        Some(token),
    )
    .await
}

async fn signed_in(h: &Harness, user: &str) -> String {
    h.register(user, "pw").await.unwrap();
    h.login(user, "pw").await.unwrap().0
}

#[tokio::test]
async fn a_blob_round_trips_and_the_server_holds_only_what_it_was_given() {
    let h = Harness::new();
    let t = signed_in(&h, "wes").await;
    let ciphertext = b"these bytes stand for ciphertext 5c1d";
    let (s, r) = put(&h, &t, ID_A, blob("activity", ciphertext, 0)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(r["seq"], 1);

    let (s, got) = h
        .call(Method::GET, &format!("/v1/blobs/{ID_A}"), None, Some(&t))
        .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(got["kind"], "activity");
    assert_eq!(
        B64.decode(got["data"].as_str().unwrap()).unwrap(),
        ciphertext
    );
    assert_eq!(
        B64.decode(got["wrapped_key"].as_str().unwrap()).unwrap(),
        b"a wrapped key"
    );

    let (s, list) = h.call(Method::GET, "/v1/blobs", None, Some(&t)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(list["items"][0]["id"], ID_A);
    assert_eq!(list["items"][0]["size"], ciphertext.len());
    assert_eq!(list["next"], 1);
    assert_eq!(list["more"], false);
}

#[tokio::test]
async fn replacing_a_blob_needs_the_version_it_replaces() {
    let h = Harness::new();
    let t = signed_in(&h, "xena").await;
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", b"v1", 0)).await.1["seq"],
        1
    );
    // A new blob under an id that exists is refused: it must name the version it replaces.
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", b"v2", 0)).await.0,
        StatusCode::CONFLICT
    );
    // A stale version is refused too.
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", b"v2", 7)).await.0,
        StatusCode::CONFLICT
    );
    let (s, r) = put(&h, &t, ID_A, blob("activity", b"v2", 1)).await;
    assert_eq!((s, r["seq"].clone()), (StatusCode::OK, json!(2)));
    // The refused uploads changed nothing.
    let (_, got) = h
        .call(Method::GET, &format!("/v1/blobs/{ID_A}"), None, Some(&t))
        .await;
    assert_eq!(B64.decode(got["data"].as_str().unwrap()).unwrap(), b"v2");
}

#[tokio::test]
async fn the_listing_continues_from_a_version() {
    let h = Harness::new();
    let t = signed_in(&h, "yan").await;
    put(&h, &t, ID_A, blob("activity", b"one", 0)).await;
    put(&h, &t, ID_B, blob("route", b"two", 0)).await;
    put(&h, &t, ID_A, blob("activity", b"one again", 1)).await;
    // Version numbers count changes: A changed again, so it now follows B.
    let (_, all) = h.call(Method::GET, "/v1/blobs", None, Some(&t)).await;
    let ids: Vec<_> = all["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["id"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(ids, [ID_B, ID_A]);
    assert_eq!(all["next"], 3);
    let (_, after) = h
        .call(Method::GET, "/v1/blobs?since=2", None, Some(&t))
        .await;
    assert_eq!(after["items"].as_array().unwrap().len(), 1);
    assert_eq!(after["items"][0]["id"], ID_A);
    let (_, none) = h
        .call(Method::GET, "/v1/blobs?since=3", None, Some(&t))
        .await;
    assert!(none["items"].as_array().unwrap().is_empty());
    assert_eq!(
        none["next"], 3,
        "asking again from the same point stays put"
    );
}

#[tokio::test]
async fn deleting_leaves_a_marker_other_devices_can_see() {
    let h = Harness::new();
    let t = signed_in(&h, "zed").await;
    put(&h, &t, ID_A, blob("activity", b"secret bytes", 0)).await;
    let (s, r) = h
        .call(Method::DELETE, &format!("/v1/blobs/{ID_A}"), None, Some(&t))
        .await;
    assert_eq!((s, r["seq"].clone()), (StatusCode::OK, json!(2)));
    let (_, list) = h
        .call(Method::GET, "/v1/blobs?since=1", None, Some(&t))
        .await;
    assert_eq!(list["items"][0]["deleted"], true);
    assert_eq!(list["items"][0]["size"], 0);
    let (s, _) = h
        .call(Method::GET, &format!("/v1/blobs/{ID_A}"), None, Some(&t))
        .await;
    assert_eq!(s, StatusCode::GONE);
    // Deleting what is not there is a 404, and a deleted id can be used again as a new blob.
    assert_eq!(
        h.call(Method::DELETE, &format!("/v1/blobs/{ID_B}"), None, Some(&t))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let (s, r) = put(&h, &t, ID_A, blob("activity", b"again", 0)).await;
    assert_eq!((s, r["seq"].clone()), (StatusCode::OK, json!(3)));
}

#[tokio::test]
async fn one_account_cannot_see_or_touch_anothers_blobs() {
    let h = Harness::new();
    let a = signed_in(&h, "alma").await;
    let b = signed_in(&h, "boris").await;
    put(&h, &a, ID_A, blob("activity", b"alma's", 0)).await;
    assert_eq!(
        h.call(Method::GET, &format!("/v1/blobs/{ID_A}"), None, Some(&b))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        h.call(Method::DELETE, &format!("/v1/blobs/{ID_A}"), None, Some(&b))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let (_, list) = h.call(Method::GET, "/v1/blobs", None, Some(&b)).await;
    assert!(list["items"].as_array().unwrap().is_empty());
    // The same id under another account is a different blob.
    assert_eq!(
        put(&h, &b, ID_A, blob("activity", b"boris's", 0)).await.0,
        StatusCode::OK
    );
    let (_, mine) = h
        .call(Method::GET, &format!("/v1/blobs/{ID_A}"), None, Some(&a))
        .await;
    assert_eq!(
        B64.decode(mine["data"].as_str().unwrap()).unwrap(),
        b"alma's"
    );
}

#[tokio::test]
async fn blobs_need_a_session() {
    let h = Harness::new();
    for (m, p) in [
        (Method::GET, "/v1/blobs".to_string()),
        (Method::GET, format!("/v1/blobs/{ID_A}")),
        (Method::DELETE, format!("/v1/blobs/{ID_A}")),
    ] {
        assert_eq!(h.call(m, &p, None, None).await.0, StatusCode::UNAUTHORIZED);
    }
    assert_eq!(
        h.call(
            Method::PUT,
            &format!("/v1/blobs/{ID_A}"),
            Some(blob("activity", b"x", 0)),
            None
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn the_storage_limit_counts_replacements_by_what_they_add() {
    let h = Harness::with_quota(true, 5 * 60_000, 100);
    let t = signed_in(&h, "quincy").await;
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", &[1u8; 60], 0)).await.0,
        StatusCode::OK
    );
    assert_eq!(
        put(&h, &t, ID_B, blob("activity", &[4u8; 60], 0)).await.0,
        StatusCode::PAYLOAD_TOO_LARGE
    );
    // Replacing A with something of the same size fits; the old copy does not count twice.
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", &[3u8; 60], 1)).await.0,
        StatusCode::OK
    );
    // Deleting frees the space.
    h.call(Method::DELETE, &format!("/v1/blobs/{ID_A}"), None, Some(&t))
        .await;
    assert_eq!(
        put(&h, &t, ID_B, blob("activity", &[4u8; 60], 0)).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn bad_ids_kinds_and_sizes_are_refused() {
    let h = Harness::new();
    let t = signed_in(&h, "ursula").await;
    for bad in [
        "short",
        "00112233445566778899AABBCCDDEEFF",
        "zz112233445566778899aabbccddeeff",
    ] {
        assert_eq!(
            put(&h, &t, bad, blob("activity", b"x", 0)).await.0,
            StatusCode::BAD_REQUEST,
            "{bad}"
        );
    }
    for kind in [
        "",
        "Activity",
        "a b",
        "a-very-long-kind-name-that-is-too-long",
    ] {
        assert_eq!(
            put(&h, &t, ID_A, blob(kind, b"x", 0)).await.0,
            StatusCode::BAD_REQUEST,
            "{kind:?}"
        );
    }
    // A path that is not one id never reaches the handler.
    assert_eq!(
        put(&h, &t, "../../etc/passwd", blob("activity", b"x", 0))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let empty =
        json!({"kind": "activity", "wrapped_key": B64.encode(b"k"), "data": "", "base_seq": 0});
    assert_eq!(put(&h, &t, ID_A, empty).await.0, StatusCode::BAD_REQUEST);
    let no_key =
        json!({"kind": "activity", "wrapped_key": "", "data": B64.encode(b"x"), "base_seq": 0});
    assert_eq!(put(&h, &t, ID_A, no_key).await.0, StatusCode::BAD_REQUEST);
    let big = vec![0u8; 16 * 1024 * 1024 + 1];
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", &big, 0)).await.0,
        StatusCode::PAYLOAD_TOO_LARGE
    );
}

#[tokio::test]
async fn a_blob_just_under_the_limit_is_accepted() {
    let h = Harness::new();
    let t = signed_in(&h, "vlad").await;
    let big = vec![9u8; 16 * 1024 * 1024];
    assert_eq!(
        put(&h, &t, ID_A, blob("activity", &big, 0)).await.0,
        StatusCode::OK
    );
}

// ---- devices and pairing ----

async fn device_list(h: &Harness, token: &str) -> Vec<Value> {
    let (s, v) = h.call(Method::GET, "/v1/devices", None, Some(token)).await;
    assert_eq!(s, StatusCode::OK);
    v["devices"].as_array().unwrap().clone()
}

/// The new device starts a pairing. Returns (joiner secrets, pair id, poll token).
async fn start_pairing(h: &Harness, name: &str) -> (Joiner, String, String) {
    let j = Joiner::generate().unwrap();
    let (s, r) = h
        .post(
            "/v1/pair/start",
            json!({"device_name": name, "bundle": B64.encode(j.public())}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    (
        j,
        r["pair_id"].as_str().unwrap().into(),
        r["poll_token"].as_str().unwrap().into(),
    )
}

/// What the new device sends to collect the answer.
async fn poll(h: &Harness, pair_id: &str, poll_token: &str) -> (StatusCode, Value) {
    let req = Request::builder()
        .method(Method::GET)
        .uri(format!("/v1/pair/{pair_id}/result"))
        .header("x-pair-token", poll_token)
        .body(Body::empty())
        .unwrap();
    let resp = h.app.clone().oneshot(req).await.unwrap();
    let status = resp.status();
    let body = resp.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&body).unwrap_or(Value::Null))
}

/// The signed-in device scans the QR code and approves. Returns the status of the approval.
async fn approve_pairing(
    h: &Harness,
    token: &str,
    account_id: &str,
    master: &waypoint_core::crypto::SecretKey,
    pair_id: &str,
    joiner: &Joiner,
) -> StatusCode {
    let (s, seen) = h
        .call(
            Method::GET,
            &format!("/v1/pair/{pair_id}"),
            None,
            Some(token),
        )
        .await;
    if s != StatusCode::OK {
        return s;
    }
    let bundle = B64.decode(seen["bundle"].as_str().unwrap()).unwrap();
    // What the camera reads: the commitment and the secret the server never sees.
    let code = pairing::parse_qr(&joiner.qr_text(pair_id)).unwrap();
    let a = pairing::approve_with_secret(
        master,
        account_id,
        pair_id,
        &bundle,
        &code.commitment,
        &code.secret.unwrap(),
    )
    .unwrap();
    h.call(
        Method::POST,
        &format!("/v1/pair/{pair_id}/approve"),
        Some(json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct), "sealed": B64.encode(&a.sealed)})),
        Some(token),
    )
    .await
    .0
}

#[tokio::test]
async fn a_new_device_is_added_with_a_qr_code_and_ends_up_with_the_master_key_and_a_session() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "dana", "pw").await;
    let (joiner, pair_id, poll_token) = start_pairing(&h, "Tab S11+").await;
    // Waiting.
    assert_eq!(poll(&h, &pair_id, &poll_token).await.1["status"], "pending");
    assert_eq!(
        approve_pairing(&h, &token, &id, &master, &pair_id, &joiner).await,
        StatusCode::NO_CONTENT
    );

    let (s, done) = poll(&h, &pair_id, &poll_token).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(done["status"], "approved");
    assert_eq!(done["account_id"], id.as_str());
    assert_eq!(done["username"], "dana");
    // The new device opens the master key with its own secrets.
    let approval = pairing::Approval {
        eph_pub: B64
            .decode(done["eph_pub"].as_str().unwrap())
            .unwrap()
            .try_into()
            .unwrap(),
        pq_ct: B64.decode(done["pq_ct"].as_str().unwrap()).unwrap(),
        sealed: B64.decode(done["sealed"].as_str().unwrap()).unwrap(),
    };
    let got = joiner.accept(&id, &pair_id, &approval).unwrap();
    assert_eq!(got.as_bytes(), master.as_bytes());
    // Its session works, and it shows in the device list under the name it chose.
    let new_token = done["session_token"].as_str().unwrap();
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(new_token)).await.0,
        StatusCode::OK
    );
    let names: Vec<String> = device_list(&h, new_token)
        .await
        .iter()
        .map(|d| d["name"].as_str().unwrap().to_string())
        .collect();
    assert!(names.contains(&"Tab S11+".to_string()), "{names:?}");
}

#[tokio::test]
async fn a_phone_approved_by_qr_code_cannot_change_the_account() {
    // One mistaken approval must not lock the owner out (security check 2026-11-17, M1).
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "dana2", "pw").await;
    let (joiner, pair_id, poll_token) = start_pairing(&h, "Phone").await;
    approve_pairing(&h, &token, &id, &master, &pair_id, &joiner).await;
    let (_, done) = poll(&h, &pair_id, &poll_token).await;
    let new_token = done["session_token"].as_str().unwrap();
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(new_token)).await.0,
        StatusCode::OK,
        "it signs in"
    );
    assert_eq!(
        h.call(Method::POST, "/v1/passkeys/options", None, Some(new_token))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        h.call(Method::DELETE, "/v1/me", None, Some(new_token))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    // The phone that signed in with the password still can.
    assert_ne!(
        h.call(Method::POST, "/v1/passkeys/options", None, Some(&token))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn the_server_never_sees_the_master_key_while_pairing() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "eddy", "pw").await;
    let (joiner, pair_id, poll_token) = start_pairing(&h, "Phone").await;
    approve_pairing(&h, &token, &id, &master, &pair_id, &joiner).await;
    poll(&h, &pair_id, &poll_token).await;
    let needle = master.as_bytes().to_vec();
    let b64 = B64.encode(&needle);
    for body in h.sent.lock().unwrap().iter() {
        assert!(!body.windows(32).any(|w| w == needle.as_slice()));
        assert!(!body.windows(b64.len()).any(|w| w == b64.as_bytes()));
    }
    assert!(!h.files_contain(&needle) && !h.files_contain(b64.as_bytes()));
}

#[tokio::test]
async fn only_the_new_device_can_collect_the_answer_and_only_once() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "fay", "pw").await;
    let (joiner, pair_id, poll_token) = start_pairing(&h, "Phone").await;
    approve_pairing(&h, &token, &id, &master, &pair_id, &joiner).await;
    // The QR code holds the pair id but never the poll token, so someone who photographed it gets nothing.
    assert_eq!(
        poll(&h, &pair_id, "not the token").await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(poll(&h, &pair_id, "").await.0, StatusCode::NOT_FOUND);
    assert_eq!(
        poll(&h, "00000000000000000000000000000000", &poll_token)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        poll(&h, &pair_id, &poll_token).await.1["status"],
        "approved"
    );
    assert_eq!(
        poll(&h, &pair_id, &poll_token).await.0,
        StatusCode::NOT_FOUND,
        "handed over once"
    );
}

#[tokio::test]
async fn approving_needs_a_session_and_a_recent_login() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "gus", "pw").await;
    let (joiner, pair_id, _) = start_pairing(&h, "Phone").await;
    let a = pairing::approve(
        &master,
        &id,
        &pair_id,
        &joiner.public(),
        &joiner.commitment(),
    )
    .unwrap();
    let body = json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct), "sealed": B64.encode(&a.sealed)});
    assert_eq!(
        h.call(
            Method::POST,
            &format!("/v1/pair/{pair_id}/approve"),
            Some(body.clone()),
            None
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        h.call(Method::GET, &format!("/v1/pair/{pair_id}"), None, None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    // A session older than the window cannot add a device.
    let stale = Harness::with_config(true, 0);
    let (t2, id2, m2, _) = set_up(&stale, "gus2", "pw").await;
    let (j2, p2, _) = start_pairing(&stale, "Phone").await;
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert_eq!(
        approve_pairing(&stale, &t2, &id2, &m2, &p2, &j2).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        h.call(
            Method::POST,
            &format!("/v1/pair/{pair_id}/approve"),
            Some(body),
            Some(&token)
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn a_pairing_can_be_approved_only_once_and_can_be_refused() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "hal", "pw").await;
    let (j, pair_id, poll_token) = start_pairing(&h, "Phone").await;
    assert_eq!(
        approve_pairing(&h, &token, &id, &master, &pair_id, &j).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        approve_pairing(&h, &token, &id, &master, &pair_id, &j).await,
        StatusCode::NOT_FOUND,
        "already answered"
    );
    assert_eq!(
        poll(&h, &pair_id, &poll_token).await.1["status"],
        "approved"
    );

    let (_, p2, t2) = start_pairing(&h, "Stranger").await;
    let (s, _) = h
        .call(
            Method::POST,
            &format!("/v1/pair/{p2}/deny"),
            None,
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(poll(&h, &p2, &t2).await.1["status"], "denied");
    assert_eq!(poll(&h, &p2, &t2).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn an_old_pairing_expires() {
    let h = Harness::with_all(true, 5 * 60_000, 1 << 30, 0);
    let (token, id, master, _) = set_up(&h, "ivy", "pw").await;
    let (j, pair_id, poll_token) = start_pairing(&h, "Phone").await;
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert_eq!(
        approve_pairing(&h, &token, &id, &master, &pair_id, &j).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        poll(&h, &pair_id, &poll_token).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn bad_pairing_input_is_refused() {
    let h = Harness::new();
    let (token, id, master, _) = set_up(&h, "jon", "pw").await;
    // Keys of the wrong size.
    assert_eq!(
        h.post(
            "/v1/pair/start",
            json!({"device_name": "x", "bundle": B64.encode([0u8; 10])})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        h.post(
            "/v1/pair/start",
            json!({"device_name": "x", "bundle": "***"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (j, pair_id, _) = start_pairing(&h, "x").await;
    let a = pairing::approve(&master, &id, &pair_id, &j.public(), &j.commitment()).unwrap();
    for body in [
        json!({"eph_pub": B64.encode([0u8; 5]), "pq_ct": B64.encode(&a.pq_ct), "sealed": B64.encode(&a.sealed)}),
        json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode([0u8; 5]), "sealed": B64.encode(&a.sealed)}),
        json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct), "sealed": ""}),
        json!({"eph_pub": B64.encode(a.eph_pub), "pq_ct": B64.encode(&a.pq_ct), "sealed": B64.encode([0u8; 1000])}),
    ] {
        assert_eq!(
            h.call(
                Method::POST,
                &format!("/v1/pair/{pair_id}/approve"),
                Some(body),
                Some(&token)
            )
            .await
            .0,
            StatusCode::BAD_REQUEST
        );
    }
    // Ids that are not ids.
    assert_eq!(
        h.call(Method::GET, "/v1/pair/short", None, Some(&token))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn device_names_are_tidied() {
    assert_eq!(waypoint_server::clean_device_name("  Pixel 8\n"), "Pixel 8");
    assert_eq!(waypoint_server::clean_device_name(""), "Unnamed device");
    assert_eq!(
        waypoint_server::clean_device_name(&"x".repeat(100)).len(),
        40
    );
}

#[tokio::test]
async fn the_device_list_shows_names_and_which_one_is_this() {
    let h = Harness::new();
    h.register("kit", "pw").await.unwrap();
    let (phone, _, _) = h.login_as("kit", "pw", "Galaxy A13").await.unwrap();
    let (tablet, _, _) = h.login_as("kit", "pw", "Tab S11+").await.unwrap();
    let from_phone = device_list(&h, &phone).await;
    assert_eq!(from_phone.len(), 2);
    let current: Vec<_> = from_phone.iter().filter(|d| d["current"] == true).collect();
    assert_eq!(current.len(), 1);
    assert_eq!(current[0]["name"], "Galaxy A13");
    let from_tablet = device_list(&h, &tablet).await;
    assert_eq!(
        from_tablet.iter().find(|d| d["current"] == true).unwrap()["name"],
        "Tab S11+"
    );
    // The id is not the token.
    for d in &from_phone {
        assert!(
            !phone.contains(d["id"].as_str().unwrap())
                && !tablet.contains(d["id"].as_str().unwrap())
        );
        assert_eq!(d["id"].as_str().unwrap().len(), 32);
    }
}

#[tokio::test]
async fn signing_a_device_out_ends_its_session_and_only_its_own_account_can() {
    let h = Harness::new();
    h.register("lee", "pw").await.unwrap();
    h.register("moe", "pw").await.unwrap();
    let (phone, _, _) = h.login_as("lee", "pw", "Phone").await.unwrap();
    let (tablet, _, _) = h.login_as("lee", "pw", "Tablet").await.unwrap();
    let (other, _, _) = h.login("moe", "pw").await.unwrap();
    let tablet_id = device_list(&h, &phone)
        .await
        .iter()
        .find(|d| d["name"] == "Tablet")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();
    // Someone else's account cannot touch it.
    assert_eq!(
        h.call(
            Method::DELETE,
            &format!("/v1/devices/{tablet_id}"),
            None,
            Some(&other)
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&tablet)).await.0,
        StatusCode::OK
    );
    assert_eq!(
        h.call(
            Method::DELETE,
            &format!("/v1/devices/{tablet_id}"),
            None,
            Some(&phone)
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&tablet)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&phone)).await.0,
        StatusCode::OK
    );
    assert_eq!(
        h.call(
            Method::DELETE,
            &format!("/v1/devices/{tablet_id}"),
            None,
            Some(&phone)
        )
        .await
        .0,
        StatusCode::NOT_FOUND,
        "already gone"
    );
    assert_eq!(
        h.call(Method::DELETE, "/v1/devices/nope", None, Some(&phone))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        h.call(Method::GET, "/v1/devices", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}

// ---- deleting the account ----

#[tokio::test]
async fn deleting_an_account_removes_everything_and_touches_no_one_else() {
    let h = Harness::new();
    let (token, _, _, _) = set_up(&h, "nia", "pw").await;
    let (keep_token, _, _, _) = set_up(&h, "omar", "pw").await;
    put(&h, &token, ID_A, blob("activity", b"nia's", 0)).await;
    put(&h, &keep_token, ID_A, blob("activity", b"omar's", 0)).await;
    assert_eq!(
        h.call(Method::DELETE, "/v1/me", None, Some(&token)).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&token)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert!(h.login("nia", "pw").await.is_err(), "the account is gone");
    // The name can be registered again, with nothing left from before.
    h.register("nia", "pw2").await.unwrap();
    let (t2, _, _) = h.login("nia", "pw2").await.unwrap();
    assert!(
        h.call(Method::GET, "/v1/blobs", None, Some(&t2)).await.1["items"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    // The other account is untouched.
    let (_, got) = h
        .call(
            Method::GET,
            &format!("/v1/blobs/{ID_A}"),
            None,
            Some(&keep_token),
        )
        .await;
    assert_eq!(
        B64.decode(got["data"].as_str().unwrap()).unwrap(),
        b"omar's"
    );
}

#[tokio::test]
async fn deleting_an_account_needs_a_recent_login() {
    let h = Harness::with_config(true, 0);
    let (token, _, _, _) = set_up(&h, "pia", "pw").await;
    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    assert_eq!(
        h.call(Method::DELETE, "/v1/me", None, Some(&token)).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        h.call(Method::DELETE, "/v1/me", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert!(h.login("pia", "pw").await.is_ok(), "nothing was deleted");
}

#[tokio::test]
async fn health_and_manifest_answer() {
    let h = Harness::new();
    let (s, _) = h.call(Method::GET, "/v1/health", None, None).await;
    assert_eq!(s, StatusCode::OK);
    let (s, m) = h.call(Method::GET, "/v1/manifest", None, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(m["software"], "waypoint-server");
    assert_eq!(m["registration"], "open");
    assert_eq!(m["signed"], true);
    // The signature checks out against the server's published keys, over the exact signed text,
    // and the signed text says the same as the fields shown.
    let keys = waypoint_core::identity::PublicIdentity::from_bytes(
        &B64.decode(m["server_key"].as_str().unwrap()).unwrap(),
    )
    .unwrap();
    let body = m["signed_body"].as_str().unwrap();
    let sig = B64.decode(m["signature"].as_str().unwrap()).unwrap();
    assert!(keys
        .verify(b"waypoint server manifest v1", body.as_bytes(), &sig)
        .is_ok());
    assert!(keys
        .verify(
            b"waypoint server manifest v1",
            body.replace("open", "shut").as_bytes(),
            &sig
        )
        .is_err());
    let signed: Value = serde_json::from_str(body).unwrap();
    assert_eq!(signed["registration"], m["registration"]);
    assert_eq!(signed["server_fingerprint"], m["server_fingerprint"]);
    assert_eq!(
        m["server_fingerprint"].as_str().unwrap(),
        waypoint_core::identity::fingerprint_hex(&keys.fingerprint())
    );
}

#[tokio::test]
async fn the_server_key_survives_a_restart() {
    let h = Harness::new();
    let (_, first) = h.call(Method::GET, "/v1/manifest", None, None).await;
    let again = AppState::open(Config::for_tests(h.dir.clone())).unwrap();
    let h2 = router(again);
    let resp = h2
        .oneshot(
            Request::builder()
                .uri("/v1/manifest")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    let second: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(first["server_fingerprint"], second["server_fingerprint"]);
}

#[tokio::test]
async fn behind_its_own_proxy_a_node_reads_the_address_the_proxy_sets_and_nothing_else() {
    // A node on a rented server sits behind its own HTTPS proxy (Caddy), which sets X-Real-IP.
    // A Cloudflare header the client sends must then mean nothing, or anyone could dodge the limit.
    let dir = std::env::temp_dir().join(format!("waypoint-proxy-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let app = router(
        AppState::open(Config {
            requests_per_minute: 2,
            trust_cloudflare: true,
            client_ip_header: waypoint_server::client_ip_header(Some(" X-Real-IP ".into())),
            ..Config::for_tests(dir)
        })
        .unwrap(),
    );
    let get = |ip: &str, spoof: &str| {
        Request::builder()
            .uri("/v1/health")
            .header("x-real-ip", ip)
            .header("cf-connecting-ip", spoof)
            .body(Body::empty())
            .unwrap()
    };
    for spoof in ["192.0.2.1", "192.0.2.2"] {
        let r = app
            .clone()
            .oneshot(get("203.0.113.9", spoof))
            .await
            .unwrap();
        assert_eq!(r.status(), StatusCode::OK);
    }
    let r = app
        .clone()
        .oneshot(get("203.0.113.9", "192.0.2.3"))
        .await
        .unwrap();
    assert_eq!(
        r.status(),
        StatusCode::TOO_MANY_REQUESTS,
        "a made-up Cloudflare header does not reset the count"
    );
    let r = app
        .clone()
        .oneshot(get("198.51.100.4", "192.0.2.3"))
        .await
        .unwrap();
    assert_eq!(r.status(), StatusCode::OK, "another real address is fine");
    // Only a plain header name is taken.
    assert_eq!(
        waypoint_server::client_ip_header(Some(
            "x-real-ip
x"
            .into()
        )),
        None
    );
    assert_eq!(waypoint_server::client_ip_header(Some("  ".into())), None);
}

#[tokio::test]
async fn too_many_requests_from_one_address_are_slowed_down() {
    let dir = std::env::temp_dir().join(format!("waypoint-rate-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let app = router(
        AppState::open(Config {
            requests_per_minute: 3,
            trust_cloudflare: true,
            ..Config::for_tests(dir)
        })
        .unwrap(),
    );
    let get = |ip: &str| {
        Request::builder()
            .uri("/v1/health")
            .header("cf-connecting-ip", ip)
            .body(Body::empty())
            .unwrap()
    };
    for _ in 0..3 {
        assert_eq!(
            app.clone()
                .oneshot(get("203.0.113.5"))
                .await
                .unwrap()
                .status(),
            StatusCode::OK
        );
    }
    let slowed = app.clone().oneshot(get("203.0.113.5")).await.unwrap();
    assert_eq!(slowed.status(), StatusCode::TOO_MANY_REQUESTS);
    assert!(slowed.headers().get("retry-after").is_some());
    assert_eq!(
        app.clone()
            .oneshot(get("198.51.100.7"))
            .await
            .unwrap()
            .status(),
        StatusCode::OK,
        "another address is fine"
    );
}

#[tokio::test]
async fn register_login_and_use_the_session() {
    let h = Harness::new();
    let id = h
        .register("Alice", "correct horse battery staple")
        .await
        .unwrap();
    assert_eq!(id.len(), 32, "a random 128-bit id, not a counter");
    // Names are case-insensitive.
    let (token, id2, _) = h
        .login("alice", "correct horse battery staple")
        .await
        .unwrap();
    assert_eq!(id, id2);
    let (s, me) = h.call(Method::GET, "/v1/me", None, Some(&token)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(me["username"], "alice");
    assert_eq!(me["account_id"], id);
    assert_eq!(me["recovery_set"], false, "nothing set up yet");
}

#[tokio::test]
async fn logging_out_ends_only_that_session() {
    let h = Harness::new();
    h.register("vera", "pw").await.unwrap();
    let (first, _, _) = h.login("vera", "pw").await.unwrap();
    let (second, _, _) = h.login("vera", "pw").await.unwrap();
    let (s, _) = h
        .call(Method::POST, "/v1/auth/logout", None, Some(&first))
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&first)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        h.call(Method::GET, "/v1/me", None, Some(&second)).await.0,
        StatusCode::OK
    );
    // Without a session there is nothing to end.
    assert_eq!(
        h.call(Method::POST, "/v1/auth/logout", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn me_reports_whether_a_recovery_key_is_set_up() {
    let h = Harness::new();
    let (token, _, _, _) = set_up(&h, "uma", "pw").await;
    let (s, me) = h.call(Method::GET, "/v1/me", None, Some(&token)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(me["recovery_set"], true);
}

#[tokio::test]
async fn the_password_never_reaches_the_server() {
    let h = Harness::new();
    let pw = "a very distinctive password 7f3a9c";
    h.register("bob", pw).await.unwrap();
    let (token, account_id, export) = h.login("bob", pw).await.unwrap();
    let (bundle, _master) = keys::create(&export, &account_id).unwrap();
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/key-bundle",
            Some(json!({"bundle": B64.encode(&bundle)})),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::NO_CONTENT);

    let has = |hay: &[u8], needle: &[u8]| hay.windows(needle.len()).any(|w| w == needle);
    for body in h.sent.lock().unwrap().iter() {
        assert!(!has(body, pw.as_bytes()), "password in a request body");
        assert!(!has(body, &export), "export key in a request body");
        let raw: Vec<u8> = body.clone();
        // The password may not appear in base64 form either, for the same reason.
        assert!(!has(&raw, B64.encode(pw).as_bytes()));
    }
    assert!(
        !h.files_contain(pw.as_bytes()),
        "password on the server's disk"
    );
    assert!(!h.files_contain(&export), "export key on the server's disk");
}

#[tokio::test]
async fn the_key_bundle_round_trips_and_only_the_password_opens_it() {
    let h = Harness::new();
    h.register("carol", "pw one").await.unwrap();
    let (token, account_id, export) = h.login("carol", "pw one").await.unwrap();
    let (s, _) = h
        .call(Method::GET, "/v1/me/key-bundle", None, Some(&token))
        .await;
    assert_eq!(
        s,
        StatusCode::NOT_FOUND,
        "no bundle until the app uploads one"
    );
    let (bundle, master) = keys::create(&export, &account_id).unwrap();
    h.call(
        Method::PUT,
        "/v1/me/key-bundle",
        Some(json!({"bundle": B64.encode(&bundle)})),
        Some(&token),
    )
    .await;

    // A second device logs in later and unlocks the same master key from the password alone.
    let (token2, id2, export2) = h.login("carol", "pw one").await.unwrap();
    // It can never replace the stored bundle with one of its own, even fresh: a phone that took a
    // busy server's answer for "no bundle yet" would otherwise make a new master key and lock the
    // account out of everything sealed before (full review 2026-11-17).
    let (other, _) = keys::create(&export2, &id2).unwrap();
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/key-bundle",
            Some(json!({"bundle": B64.encode(&other)})),
            Some(&token2),
        )
        .await;
    assert_eq!(s, StatusCode::CONFLICT);
    let (s, got) = h
        .call(Method::GET, "/v1/me/key-bundle", None, Some(&token2))
        .await;
    assert_eq!(s, StatusCode::OK);
    let stored = B64.decode(got["bundle"].as_str().unwrap()).unwrap();
    let opened = keys::unlock(&export2, &id2, &stored).unwrap();
    // Same key: seal with one, open with the other.
    let sealed = waypoint_core::crypto::seal(&master, b"t", b"hello").unwrap();
    assert_eq!(
        waypoint_core::crypto::open(&opened, b"t", &sealed).unwrap(),
        b"hello"
    );
    // The server holds only the encrypted bundle.
    assert_eq!(stored, bundle);
    // A different key cannot open it.
    assert!(keys::unlock(&[1u8; 64], &id2, &stored).is_err());
}

#[tokio::test]
async fn a_wrong_password_gets_no_session() {
    let h = Harness::new();
    h.register("dave", "right").await.unwrap();
    let r = h.login("dave", "wrong").await;
    assert_eq!(r.err().unwrap(), "client rejected the answer");
    // No session exists for any token.
    let (s, _) = h.call(Method::GET, "/v1/me", None, Some("deadbeef")).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn guessing_is_slowed_down_whether_or_not_the_name_exists() {
    let h = Harness::new();
    h.register("erin", "right").await.unwrap();
    // Attempts that are never completed are what a guess looks like to the server.
    for user in ["erin", "nobody-here"] {
        for i in 0..5 {
            let r = h.login_offer(user, &format!("guess {i}")).await;
            assert!(r.is_ok(), "{user} attempt {i}");
        }
        let (st, body) = h.login_offer(user, "guess 6").await.err().unwrap();
        assert_eq!(st, StatusCode::TOO_MANY_REQUESTS, "{user}");
        assert!(body["retry_after_s"].as_u64().unwrap() >= 1);
    }
    // Even the right password waits out the lock.
    let r = h.login("erin", "right").await;
    assert!(r.err().unwrap().contains("429"));
}

#[tokio::test]
async fn a_completed_login_clears_the_count() {
    let h = Harness::new();
    h.register("frank", "right").await.unwrap();
    for _ in 0..3 {
        h.login_offer("frank", "typo").await.unwrap();
    }
    h.login("frank", "right").await.unwrap();
    for _ in 0..3 {
        assert!(h.login_offer("frank", "typo").await.is_ok());
    }
}

#[tokio::test]
async fn an_unknown_name_looks_the_same_as_a_wrong_password() {
    let h = Harness::new();
    h.register("gina", "right").await.unwrap();
    let (_, _, known) = h.login_offer("gina", "x").await.unwrap();
    let (_, _, unknown) = h.login_offer("not-a-user", "x").await.unwrap();
    assert_eq!(
        known.len(),
        unknown.len(),
        "same shape: no probing for names"
    );
    let r = h.login("not-a-user", "x").await;
    assert!(r.is_err());
}

#[tokio::test]
async fn names_are_checked_and_cannot_be_taken_twice() {
    let h = Harness::new();
    h.register("henry", "pw").await.unwrap();
    assert_eq!(
        h.register("HENRY", "other").await.err(),
        Some(StatusCode::CONFLICT)
    );
    for bad in ["ab", "has space", "semi;colon", "", &"x".repeat(33)] {
        assert_eq!(
            h.register(bad, "pw").await.err(),
            Some(StatusCode::BAD_REQUEST),
            "{bad:?}"
        );
    }
}

#[tokio::test]
async fn registration_can_be_closed() {
    let h = Harness::with(false);
    assert_eq!(
        h.register("ivy", "pw").await.err(),
        Some(StatusCode::FORBIDDEN)
    );
    let (_, m) = h.call(Method::GET, "/v1/manifest", None, None).await;
    assert_eq!(m["registration"], "closed");
}

#[tokio::test]
async fn every_answer_carries_the_security_headers() {
    let h = Harness::new();
    for path in ["/v1/health", "/v1/me", "/v1/nothing-here"] {
        let req = axum::http::Request::builder()
            .uri(path)
            .body(axum::body::Body::empty())
            .unwrap();
        let resp = h.app.clone().oneshot(req).await.unwrap();
        let get = |n: &str| {
            resp.headers()
                .get(n)
                .and_then(|v| v.to_str().ok())
                .map(str::to_string)
        };
        assert_eq!(
            get("x-content-type-options").as_deref(),
            Some("nosniff"),
            "{path}"
        );
        assert_eq!(
            get("strict-transport-security").as_deref(),
            Some("max-age=31536000"),
            "{path}"
        );
        assert_eq!(get("x-frame-options").as_deref(), Some("DENY"), "{path}");
        assert_eq!(
            get("referrer-policy").as_deref(),
            Some("no-referrer"),
            "{path}"
        );
    }
}

#[tokio::test]
async fn signed_in_endpoints_refuse_missing_or_wrong_tokens() {
    let h = Harness::new();
    for (m, p) in [(Method::GET, "/v1/me"), (Method::GET, "/v1/me/key-bundle")] {
        assert_eq!(
            h.call(m.clone(), p, None, None).await.0,
            StatusCode::UNAUTHORIZED
        );
        assert_eq!(
            h.call(m, p, None, Some("nope")).await.0,
            StatusCode::UNAUTHORIZED
        );
    }
    let (s, _) = h
        .call(
            Method::PUT,
            "/v1/me/key-bundle",
            Some(json!({"bundle": "AAAA"})),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn bad_input_is_refused_not_trusted() {
    let h = Harness::new();
    h.register("jack", "pw").await.unwrap();
    // Garbage messages.
    let (s, _) = h
        .post(
            "/v1/auth/login/start",
            json!({"username": "jack", "message": "!!!not base64"}),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = h
        .post(
            "/v1/auth/register/start",
            json!({"username": "kate", "message": "AAAA"}),
        )
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    // A finish for a login that was never started.
    let (s, _) = h
        .post(
            "/v1/auth/login/finish",
            json!({"login_id": "0".repeat(32), "message": "AAAA"}),
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    // Oversized body.
    let big = "A".repeat(100 * 1024);
    let (s, _) = h
        .post(
            "/v1/auth/login/start",
            json!({"username": "jack", "message": big}),
        )
        .await;
    assert_eq!(s, StatusCode::PAYLOAD_TOO_LARGE);
    // A login can be finished only once.
    let (c1, id, msg) = h.login_offer("jack", "pw").await.unwrap();
    let done = c1.finish(b"pw", b"jack", &msg).unwrap();
    let body = json!({"login_id": id, "message": B64.encode(&done.message)});
    assert_eq!(
        h.post("/v1/auth/login/finish", body.clone()).await.0,
        StatusCode::OK
    );
    assert_eq!(
        h.post("/v1/auth/login/finish", body).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn the_server_secret_is_kept_across_restarts() {
    let h = Harness::new();
    h.register("lena", "pw").await.unwrap();
    // Open the same data directory again, as a restarted server would.
    let again = AppState::open(Config::for_tests(h.dir.clone())).unwrap();
    let h2 = Harness {
        app: router(again),
        dir: h.dir.clone(),
        sent: Mutex::new(Vec::new()),
    };
    h2.login("lena", "pw")
        .await
        .expect("accounts survive a restart");
    // h2 shares the directory; do not delete it twice.
    std::mem::forget(h2);
}

// ---- profiles, following, blocking, photos ----

async fn user(h: &Harness, name: &str) -> String {
    h.register(name, "pw").await.unwrap();
    h.login(name, "pw").await.unwrap().0
}

async fn api(
    h: &Harness,
    method: Method,
    path: &str,
    body: Option<Value>,
    token: &str,
) -> (StatusCode, Value) {
    h.call(method, path, body, Some(token)).await
}

async fn set_profile(h: &Harness, token: &str, name: &str, public: bool, findable: bool) -> Value {
    let (s, v) = api(
        h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": name, "bio": format!("bio of {name}"), "public": public, "findable": findable})),
        token,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    v
}

/// A small JPEG made of plain picture segments only, the way the phone writes it.
fn plain_jpeg(w: u16, h: u16) -> Vec<u8> {
    let mut v = vec![0xFF, 0xD8, 0xFF, 0xE0, 0, 16];
    v.extend(b"JFIF\0");
    v.extend([1, 1, 0, 0, 1, 0, 1, 0, 0]);
    v.extend([0xFF, 0xDB, 0, 4, 0, 1, 0xFF, 0xC0, 0, 11, 8]);
    v.extend(h.to_be_bytes());
    v.extend(w.to_be_bytes());
    v.extend([
        1, 1, 0x11, 0, 0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0, 0x12, 0x34, 0xFF, 0xD9,
    ]);
    v
}

fn photo_body(bytes: Vec<u8>) -> Value {
    json!({"data": B64.encode(bytes)})
}

fn names(v: &Value) -> Vec<&str> {
    v["people"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["username"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn a_new_profile_is_private_and_not_findable() {
    let h = Harness::new();
    let t = user(&h, "rosa").await;
    let (s, p) = api(&h, Method::GET, "/v1/profile", None, &t).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(p["username"], "rosa");
    assert_eq!(p["public"], false);
    assert_eq!(p["findable"], false);
    assert_eq!(p["followers"], 0);
    assert_eq!(
        h.call(Method::GET, "/v1/profile", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn profile_text_is_cleaned_and_limited() {
    let h = Harness::new();
    let t = user(&h, "sven").await;
    let long = "x".repeat(300);
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": format!("  Sven\u{0}\u{7}  {long}"), "bio": "line one\nline two\u{202e}", "public": true, "findable": false})),
        &t,
    )
    .await;
    let name = p["display_name"].as_str().unwrap();
    assert_eq!(name.chars().count(), 40);
    assert!(
        name.starts_with("Sven"),
        "control characters removed: {name:?}"
    );
    assert!(!name.contains('\u{0}') && !name.contains('\u{7}'));
    assert_eq!(p["bio"], "line one line two");
}

#[tokio::test]
async fn a_stranger_sees_a_private_profile_as_a_name_only() {
    let h = Harness::new();
    let priv_t = user(&h, "tara").await;
    let pub_t = user(&h, "ugo").await;
    let me = user(&h, "vik").await;
    set_profile(&h, &priv_t, "Tara T", false, false).await;
    set_profile(&h, &pub_t, "Ugo U", true, false).await;
    let (s, p) = api(&h, Method::GET, "/v1/people/tara", None, &me).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(p["display_name"], "Tara T");
    assert_eq!(p["public"], false);
    assert_eq!(p["relation"], "none");
    for hidden in ["bio", "followers", "following"] {
        assert!(
            p.get(hidden).is_none(),
            "{hidden} stays hidden on a private profile"
        );
    }
    let (_, q) = api(&h, Method::GET, "/v1/people/ugo", None, &me).await;
    assert_eq!(q["bio"], "bio of Ugo U");
    assert_eq!(q["followers"], 0);
    // Your own profile is shown in full, and the name is not case sensitive.
    let (_, own) = api(&h, Method::GET, "/v1/people/TARA", None, &priv_t).await;
    assert_eq!(own["relation"], "self");
    assert_eq!(
        own["bio"], "",
        "a private profile's bio is never kept readable"
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/nobody", None, &me).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/a%2Fb", None, &me).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn following_a_public_profile_is_immediate_and_a_private_one_needs_approval() {
    let h = Harness::new();
    let pub_t = user(&h, "wren").await;
    let priv_t = user(&h, "xena").await;
    let me = user(&h, "yuri").await;
    set_profile(&h, &pub_t, "Wren", true, false).await;
    set_profile(&h, &priv_t, "Xena", false, false).await;

    let (s, r) = api(&h, Method::POST, "/v1/follow/wren", None, &me).await;
    assert_eq!(
        (s, r["state"].as_str()),
        (StatusCode::OK, Some("following"))
    );
    let (_, r) = api(&h, Method::POST, "/v1/follow/wren", None, &me).await;
    assert_eq!(r["state"], "following", "doing it again changes nothing");
    let (s, r) = api(&h, Method::POST, "/v1/follow/xena", None, &me).await;
    assert_eq!(
        (s, r["state"].as_str()),
        (StatusCode::OK, Some("requested"))
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/follow/yuri", None, &me).await.0,
        StatusCode::BAD_REQUEST
    );

    let (_, mine) = api(&h, Method::GET, "/v1/profile", None, &priv_t).await;
    assert_eq!(mine["requests"], 1);
    assert_eq!(mine["followers"], 0, "a waiting request is not a follower");
    let (_, list) = api(&h, Method::GET, "/v1/requests", None, &priv_t).await;
    assert_eq!(names(&list), ["yuri"]);
    let (_, view) = api(&h, Method::GET, "/v1/people/xena", None, &me).await;
    assert_eq!(view["relation"], "requested");

    // Cancelling and asking again.
    assert_eq!(
        api(&h, Method::DELETE, "/v1/follow/xena", None, &me)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert!(names(&api(&h, Method::GET, "/v1/requests", None, &priv_t).await.1).is_empty());
    api(&h, Method::POST, "/v1/follow/xena", None, &me).await;

    // Only the owner can approve; the follower cannot approve themselves.
    assert_eq!(
        api(&h, Method::POST, "/v1/requests/xena/approve", None, &me)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/requests/yuri/approve", None, &priv_t)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/requests/yuri/approve", None, &priv_t)
            .await
            .0,
        StatusCode::NOT_FOUND,
        "nothing left to approve"
    );
    let (_, view) = api(&h, Method::GET, "/v1/people/xena", None, &me).await;
    assert_eq!(view["relation"], "following");
    assert!(
        view.get("bio").is_none(),
        "followers see a name only until follower keys exist"
    );
    let (_, mine) = api(&h, Method::GET, "/v1/profile", None, &me).await;
    assert_eq!(mine["following"], 2);
    assert_eq!(
        names(&api(&h, Method::GET, "/v1/followers", None, &priv_t).await.1),
        ["yuri"]
    );
    assert_eq!(
        names(&api(&h, Method::GET, "/v1/following", None, &me).await.1).len(),
        2
    );

    // The owner can remove a follower, and the follower is no longer following.
    assert_eq!(
        api(&h, Method::DELETE, "/v1/followers/yuri", None, &priv_t)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/xena", None, &me).await.1["relation"],
        "none"
    );
    // Declining a request.
    api(&h, Method::POST, "/v1/follow/xena", None, &me).await;
    assert_eq!(
        api(&h, Method::POST, "/v1/requests/yuri/decline", None, &priv_t)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/xena", None, &me).await.1["relation"],
        "none"
    );
    // Someone who does not exist cannot be followed.
    assert_eq!(
        api(&h, Method::POST, "/v1/follow/ghost1", None, &me)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/follow/ab", None, &me).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn going_public_accepts_the_waiting_requests() {
    let h = Harness::new();
    let owner = user(&h, "zane").await;
    let fan = user(&h, "abel").await;
    set_profile(&h, &owner, "Zane", false, false).await;
    api(&h, Method::POST, "/v1/follow/zane", None, &fan).await;
    assert_eq!(
        api(&h, Method::GET, "/v1/people/zane", None, &fan).await.1["relation"],
        "requested"
    );
    set_profile(&h, &owner, "Zane", true, false).await;
    assert_eq!(
        api(&h, Method::GET, "/v1/people/zane", None, &fan).await.1["relation"],
        "following"
    );
}

#[tokio::test]
async fn search_finds_only_findable_people_by_the_start_of_the_name() {
    let h = Harness::new();
    let me = user(&h, "bianca").await;
    let a = user(&h, "carl_one").await;
    let b = user(&h, "carlxone").await;
    let hidden = user(&h, "carlos").await;
    set_profile(&h, &a, "Carl One", true, true).await;
    set_profile(&h, &b, "Carl X", false, true).await;
    set_profile(&h, &hidden, "Carlos", true, false).await;

    let (s, r) = api(&h, Method::GET, "/v1/search?q=carl", None, &me).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        names(&r),
        ["carl_one", "carlxone"],
        "not findable means not listed"
    );
    assert_eq!(r["people"][0]["public"], true);
    assert_eq!(r["people"][1]["public"], false);
    // An underscore is a letter here, not a wildcard; the percent sign matches nothing.
    let (_, r) = api(&h, Method::GET, "/v1/search?q=carl_", None, &me).await;
    assert_eq!(names(&r), ["carl_one"]);
    assert!(names(
        &api(&h, Method::GET, "/v1/search?q=%25%25%25", None, &me)
            .await
            .1
    )
    .is_empty());
    // Too short, or no query.
    assert_eq!(
        api(&h, Method::GET, "/v1/search?q=ca", None, &me).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/search", None, &me).await.0,
        StatusCode::BAD_REQUEST
    );
    // You do not find yourself.
    set_profile(&h, &me, "Bianca", true, true).await;
    assert!(names(
        &api(&h, Method::GET, "/v1/search?q=bianca", None, &me)
            .await
            .1
    )
    .is_empty());
    assert_eq!(
        h.call(Method::GET, "/v1/search?q=carl", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn searches_are_rate_limited_per_account() {
    let h = Harness::new();
    let me = user(&h, "dora").await;
    let other = user(&h, "edda").await;
    for _ in 0..30 {
        assert_eq!(
            api(&h, Method::GET, "/v1/search?q=abc", None, &me).await.0,
            StatusCode::OK
        );
    }
    let (s, e) = api(&h, Method::GET, "/v1/search?q=abc", None, &me).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
    assert!(e["retry_after_s"].as_u64().unwrap() > 0);
    assert_eq!(
        api(&h, Method::GET, "/v1/search?q=abc", None, &other)
            .await
            .0,
        StatusCode::OK,
        "another account is unaffected"
    );
}

#[tokio::test]
async fn blocking_removes_both_follows_and_hides_each_from_the_other() {
    let h = Harness::new();
    let a = user(&h, "fay").await;
    let b = user(&h, "gus").await;
    set_profile(&h, &a, "Fay", true, true).await;
    set_profile(&h, &b, "Gus", true, true).await;
    api(&h, Method::POST, "/v1/follow/gus", None, &a).await;
    api(&h, Method::POST, "/v1/follow/fay", None, &b).await;
    assert_eq!(
        api(&h, Method::POST, "/v1/blocks/gus", None, &a).await.0,
        StatusCode::NO_CONTENT
    );
    // Both directions are gone, and neither can see or follow the other, or find them.
    assert_eq!(
        api(&h, Method::GET, "/v1/people/gus", None, &a).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/fay", None, &b).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/follow/fay", None, &b).await.0,
        StatusCode::NOT_FOUND
    );
    assert!(names(&api(&h, Method::GET, "/v1/search?q=gus", None, &a).await.1).is_empty());
    assert!(names(&api(&h, Method::GET, "/v1/search?q=fay", None, &b).await.1).is_empty());
    assert_eq!(
        api(&h, Method::GET, "/v1/profile", None, &a).await.1["followers"],
        0
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/profile", None, &b).await.1["followers"],
        0
    );
    // The blocked person gets the same answer as for a name that does not exist.
    let (_, blocked) = api(&h, Method::GET, "/v1/people/fay", None, &b).await;
    let (_, missing) = api(&h, Method::GET, "/v1/people/nobody1", None, &b).await;
    assert_eq!(blocked, missing);
    assert_eq!(
        names(&api(&h, Method::GET, "/v1/blocks", None, &a).await.1),
        ["gus"]
    );
    assert_eq!(
        api(&h, Method::POST, "/v1/blocks/fay", None, &a).await.0,
        StatusCode::BAD_REQUEST
    );
    // Unblocking brings the profiles back but not the follows.
    assert_eq!(
        api(&h, Method::DELETE, "/v1/blocks/gus", None, &a).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/gus", None, &a).await.1["relation"],
        "none"
    );
}

#[tokio::test]
async fn photos_live_on_public_profiles_only_and_must_be_plain() {
    let h = Harness::new();
    let owner = user(&h, "hana").await;
    let viewer = user(&h, "ivan").await;
    let good = plain_jpeg(400, 400);
    let avatar = "/v1/profile/photo/avatar";

    // A private profile keeps no photo on the server.
    assert_eq!(
        api(
            &h,
            Method::PUT,
            avatar,
            Some(photo_body(good.clone())),
            &owner
        )
        .await
        .0,
        StatusCode::CONFLICT
    );

    set_profile(&h, &owner, "Hana", true, false).await;
    let (s, p) = api(
        &h,
        Method::PUT,
        avatar,
        Some(photo_body(good.clone())),
        &owner,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(p["has_avatar"], true);
    let rev = p["photo_rev"].as_i64().unwrap();
    let cover = api(
        &h,
        Method::PUT,
        "/v1/profile/photo/cover",
        Some(photo_body(plain_jpeg(1080, 360))),
        &owner,
    )
    .await;
    assert_eq!(cover.0, StatusCode::OK);

    // Anyone signed in can fetch a public profile's photo, byte for byte.
    let (s, got) = api(
        &h,
        Method::GET,
        "/v1/people/hana/photo/avatar",
        None,
        &viewer,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(B64.decode(got["data"].as_str().unwrap()).unwrap(), good);
    assert_eq!(
        api(&h, Method::GET, "/v1/people/hana", None, &viewer)
            .await
            .1["has_cover"],
        true
    );
    // Without sign-in too: it is public, and lists then do not tell the server who is on them.
    assert_eq!(
        h.call(Method::GET, "/v1/people/hana/photo/avatar", None, None)
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        api(
            &h,
            Method::GET,
            "/v1/people/hana/photo/banner",
            None,
            &viewer
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    // Lists say who has a photo and which version, so they can show it.
    api(&h, Method::POST, "/v1/follow/hana", None, &viewer).await;
    let (_, list) = api(&h, Method::GET, "/v1/following", None, &viewer).await;
    assert_eq!(list["people"][0]["username"], "hana");
    assert_eq!(list["people"][0]["has_avatar"], true);
    assert_eq!(list["people"][0]["photo_rev"].as_i64(), Some(rev + 1));
    let (_, theirs) = api(&h, Method::GET, "/v1/followers", None, &owner).await;
    assert_eq!(
        theirs["people"][0]["has_avatar"], false,
        "ivan has no photo"
    );

    // Anything but a plain JPEG is refused: metadata, wrong size, wrong type.
    let mut with_exif = plain_jpeg(400, 400);
    with_exif.splice(2..2, [0xFF, 0xE1, 0, 8, b'E', b'x', b'i', b'f', 0, 0]);
    assert_eq!(
        api(&h, Method::PUT, avatar, Some(photo_body(with_exif)), &owner)
            .await
            .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        api(
            &h,
            Method::PUT,
            avatar,
            Some(photo_body(plain_jpeg(2000, 2000))),
            &owner
        )
        .await
        .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        api(
            &h,
            Method::PUT,
            avatar,
            Some(photo_body(b"GIF89a not a jpeg".to_vec())),
            &owner
        )
        .await
        .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let mut big = plain_jpeg(400, 400);
    big.splice(2..2, std::iter::repeat_n(0u8, 120 * 1024));
    assert_eq!(
        api(&h, Method::PUT, avatar, Some(photo_body(big)), &owner)
            .await
            .0,
        StatusCode::PAYLOAD_TOO_LARGE
    );
    // The good photo is still there after the refusals (two uploads so far: avatar, cover).
    let (_, p) = api(&h, Method::GET, "/v1/profile", None, &owner).await;
    assert_eq!(p["photo_rev"].as_i64().unwrap(), rev + 1);
    assert_eq!(p["has_avatar"], true);

    // Going private removes the photos from the server and hides them.
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": "Hana", "public": false})),
        &owner,
    )
    .await;
    assert_eq!(p["has_avatar"], false);
    assert_eq!(p["has_cover"], false);
    assert_eq!(
        api(
            &h,
            Method::GET,
            "/v1/people/hana/photo/avatar",
            None,
            &viewer
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        h.call(Method::GET, "/v1/people/hana/photo/avatar", None, None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    // Photos can be removed one at a time as well.
    set_profile(&h, &owner, "Hana", true, false).await;
    api(&h, Method::PUT, avatar, Some(photo_body(good)), &owner).await;
    assert_eq!(
        api(&h, Method::DELETE, avatar, None, &owner).await.1["has_avatar"],
        false
    );
}

#[tokio::test]
async fn a_private_profile_keeps_no_readable_bio_and_only_the_owner_gets_the_sealed_one() {
    let h = Harness::new();
    let owner = user(&h, "pia").await;
    let viewer = user(&h, "quin").await;
    // An older app sends a plain bio with a private profile: the server does not keep it.
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": "Pia", "bio": "lives by the park", "public": false})),
        &owner,
    )
    .await;
    assert_eq!(p["bio"], "");
    // A current app sends it sealed: only the owner gets it back.
    let sealed = B64.encode(b"\x01 sealed on the phone");
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": "Pia", "bio": "", "bio_sealed": sealed, "public": false})),
        &owner,
    )
    .await;
    assert_eq!(p["bio_sealed"], sealed);
    let (_, own) = api(&h, Method::GET, "/v1/people/pia", None, &owner).await;
    assert_eq!(own["bio_sealed"], sealed);
    api(&h, Method::POST, "/v1/follow/pia", None, &viewer).await;
    api(&h, Method::POST, "/v1/requests/quin/approve", None, &owner).await;
    let (_, seen) = api(&h, Method::GET, "/v1/people/pia", None, &viewer).await;
    assert_eq!(seen["relation"], "following");
    assert!(
        seen.get("bio").is_none() && seen.get("bio_sealed").is_none(),
        "a follower gets neither"
    );
    // Saving without the sealed bio (an older app) keeps it; "" removes it.
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": "Pia", "bio": "again", "public": false})),
        &owner,
    )
    .await;
    assert_eq!(
        (p["bio"].as_str(), p["bio_sealed"].as_str()),
        (Some(""), Some(sealed.as_str()))
    );
    // Going public: a plain bio, and the sealed copy is dropped.
    let (_, p) = api(
        &h,
        Method::PUT,
        "/v1/profile",
        Some(json!({"display_name": "Pia", "bio": "Runner", "public": true})),
        &owner,
    )
    .await;
    assert_eq!(p["bio"], "Runner");
    assert!(p.get("bio_sealed").is_none());
    // Too big is refused.
    let big = B64.encode(vec![1u8; 10_000]);
    assert_eq!(
        api(
            &h,
            Method::PUT,
            "/v1/profile",
            Some(json!({"display_name": "Pia", "bio_sealed": big, "public": false})),
            &owner
        )
        .await
        .0,
        StatusCode::PAYLOAD_TOO_LARGE
    );
}

#[tokio::test]
async fn a_blocked_person_cannot_fetch_photos_either() {
    let h = Harness::new();
    let owner = user(&h, "jade").await;
    let pest = user(&h, "kirk").await;
    set_profile(&h, &owner, "Jade", true, false).await;
    api(
        &h,
        Method::PUT,
        "/v1/profile/photo/avatar",
        Some(photo_body(plain_jpeg(400, 400))),
        &owner,
    )
    .await;
    api(&h, Method::POST, "/v1/blocks/kirk", None, &owner).await;
    assert_eq!(
        api(&h, Method::GET, "/v1/people/jade/photo/avatar", None, &pest)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn deleting_an_account_removes_its_profile_follows_requests_and_blocks() {
    let h = Harness::new();
    let leaver = user(&h, "lena").await;
    let friend = user(&h, "milo").await;
    let fan = user(&h, "nora").await;
    set_profile(&h, &leaver, "Lena", true, true).await;
    set_profile(&h, &friend, "Milo", false, true).await;
    api(&h, Method::POST, "/v1/follow/lena", None, &fan).await; // a follower of lena
    api(&h, Method::POST, "/v1/follow/milo", None, &leaver).await; // lena's request to milo
    api(&h, Method::POST, "/v1/blocks/nora", None, &leaver).await;
    assert_eq!(
        names(&api(&h, Method::GET, "/v1/requests", None, &friend).await.1),
        ["lena"]
    );

    assert_eq!(
        api(&h, Method::DELETE, "/v1/me", None, &leaver).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/lena", None, &friend)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert!(names(
        &api(&h, Method::GET, "/v1/search?q=lena", None, &friend)
            .await
            .1
    )
    .is_empty());
    assert!(names(&api(&h, Method::GET, "/v1/requests", None, &friend).await.1).is_empty());
    assert_eq!(
        api(&h, Method::GET, "/v1/profile", None, &fan).await.1["following"],
        0
    );
    // The name can be taken again by a new account with a clean profile.
    let again = user(&h, "lena").await;
    let (_, p) = api(&h, Method::GET, "/v1/profile", None, &again).await;
    assert_eq!(p["public"], false);
    assert_eq!(p["display_name"], "");
    assert_eq!(
        api(&h, Method::GET, "/v1/people/lena", None, &fan).await.1["relation"],
        "none",
        "the old block is gone too"
    );
}

// ---- identity keys ----

fn identity_body(id: &waypoint_core::identity::Identity, account: &str, user: &str) -> Value {
    json!({
        "public": B64.encode(id.public().as_bytes()),
        "claim": B64.encode(id.claim(account, user).unwrap()),
        "sealed": B64.encode(vec![1u8; 73]),
    })
}

async fn user_with_id(h: &Harness, name: &str) -> (String, String) {
    h.register(name, "pw").await.unwrap();
    let (token, id, _) = h.login(name, "pw").await.unwrap();
    (token, id)
}

#[tokio::test]
async fn an_identity_is_published_once_and_others_see_only_the_public_part() {
    use waypoint_core::identity::{Identity, PublicIdentity};
    let h = Harness::new();
    let (owner, owner_id) = user_with_id(&h, "iris").await;
    let viewer = user(&h, "jon").await;
    assert_eq!(
        api(&h, Method::GET, "/v1/me/identity", None, &owner)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let id = Identity::generate().unwrap();
    let body = identity_body(&id, &owner_id, "iris");
    assert_eq!(
        api(
            &h,
            Method::PUT,
            "/v1/me/identity",
            Some(body.clone()),
            &owner
        )
        .await
        .0,
        StatusCode::CREATED
    );
    // The same identity again is fine; a different one is refused.
    assert_eq!(
        api(
            &h,
            Method::PUT,
            "/v1/me/identity",
            Some(body.clone()),
            &owner
        )
        .await
        .0,
        StatusCode::OK
    );
    let other = Identity::generate().unwrap();
    assert_eq!(
        api(
            &h,
            Method::PUT,
            "/v1/me/identity",
            Some(identity_body(&other, &owner_id, "iris")),
            &owner
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    let (s, mine) = api(&h, Method::GET, "/v1/me/identity", None, &owner).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(mine["public"], body["public"]);
    assert_eq!(mine["sealed"], body["sealed"]);
    let (s, theirs) = api(&h, Method::GET, "/v1/people/iris/identity", None, &viewer).await;
    assert_eq!(s, StatusCode::OK);
    assert!(
        theirs.get("sealed").is_none(),
        "the sealed seed is never shown to others"
    );
    let keys = PublicIdentity::from_bytes(&B64.decode(theirs["public"].as_str().unwrap()).unwrap())
        .unwrap();
    assert_eq!(keys.fingerprint(), id.public().fingerprint());
    let claim = B64.decode(theirs["claim"].as_str().unwrap()).unwrap();
    assert!(keys.verify_claim(&owner_id, "iris", &claim).is_ok());
    // Public keys are looked up without sign-in too (plan-d4-follows.md), never the sealed seed.
    let (st, anon) = h
        .call(Method::GET, "/v1/people/iris/identity", None, None)
        .await;
    assert_eq!(st, StatusCode::OK);
    assert!(anon.get("sealed").is_none());
}

#[tokio::test]
async fn an_identity_with_a_claim_for_someone_else_is_refused() {
    use waypoint_core::identity::Identity;
    let h = Harness::new();
    let (token, account) = user_with_id(&h, "kara").await;
    let id = Identity::generate().unwrap();
    for body in [
        identity_body(&id, &account, "someone"),
        identity_body(&id, "another-account", "kara"),
        json!({"public": "AAAA", "claim": "AAAA", "sealed": "AAAA"}),
        json!({"public": B64.encode(id.public().as_bytes()), "claim": B64.encode(vec![0u8; 10]), "sealed": "AAAA"}),
        json!({"public": B64.encode(id.public().as_bytes()), "claim": B64.encode(id.claim(&account, "kara").unwrap()), "sealed": B64.encode(vec![0u8; 300])}),
    ] {
        assert_eq!(
            api(&h, Method::PUT, "/v1/me/identity", Some(body), &token)
                .await
                .0,
            StatusCode::BAD_REQUEST
        );
    }
    assert_eq!(
        api(&h, Method::GET, "/v1/me/identity", None, &token)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn identities_follow_blocks_and_go_with_the_account() {
    use waypoint_core::identity::Identity;
    let h = Harness::new();
    let (owner, owner_id) = user_with_id(&h, "lior").await;
    let pest = user(&h, "mace").await;
    let id = Identity::generate().unwrap();
    api(
        &h,
        Method::PUT,
        "/v1/me/identity",
        Some(identity_body(&id, &owner_id, "lior")),
        &owner,
    )
    .await;
    api(&h, Method::POST, "/v1/blocks/mace", None, &owner).await;
    assert_eq!(
        api(&h, Method::GET, "/v1/people/lior/identity", None, &pest)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    api(&h, Method::DELETE, "/v1/blocks/mace", None, &owner).await;
    assert_eq!(
        api(&h, Method::GET, "/v1/people/lior/identity", None, &pest)
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        api(&h, Method::DELETE, "/v1/me", None, &owner).await.0,
        StatusCode::NO_CONTENT
    );
    let (again, _) = user_with_id(&h, "lior").await;
    assert_eq!(
        api(&h, Method::GET, "/v1/me/identity", None, &again)
            .await
            .0,
        StatusCode::NOT_FOUND,
        "a new account starts without keys"
    );
    assert_eq!(
        api(&h, Method::GET, "/v1/people/lior/identity", None, &pest)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}
