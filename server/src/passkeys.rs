//! Passkeys (docs/adr/0012-passkeys.md): WebAuthn registration and sign-in for the server's
//! own domain (the host of `WAYPOINT_PUBLIC_URL`), plus the Android Digital Asset Links file
//! that lets the Waypoint app use passkeys for that domain.
//!
//! What the server checks, per the WebAuthn rules:
//! - the challenge is one it handed out, for this purpose, under five minutes old, used once;
//! - the origin is the server's own site or the Waypoint app (by its signing certificate);
//! - the passkey is for this server's domain (the RP ID hash), and the person was present and
//!   verified (fingerprint, face or screen lock);
//! - on sign-in, the signature over the authenticator data and the client data, with the
//!   public key stored at registration (ES256 or RS256), and a signature counter that never
//!   goes backwards (a counter of zero, as synced passkeys use, is allowed).
//!
//! Each passkey also stores the sealed copy of the master key the phone made with the passkey's
//! PRF secret. The server cannot open it; it returns it after a good sign-in.

use crate::routes::{authenticate, decode, ApiError, ApiResult, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD as B64URL};
use base64::Engine;
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

const CHALLENGE_MS: u64 = 5 * 60_000;
/// Open challenges kept at most (sign-in start needs no account, so it must not grow memory).
const MAX_CHALLENGES: usize = 20_000;
const MAX_PASSKEYS: i64 = 10;
const MAX_BUNDLE: usize = 512;
const MAX_FIELD: usize = 16 * 1024;
const ALG_ES256: i64 = -7;
const ALG_RS256: i64 = -257;
pub const APP_PACKAGE: &str = "org.waypoint.waypoint_app";
/// The official app's signing certificates (SHA-256, ADR 0011): the upload key (made
/// 2026-11-27), which signs store builds. Add Google Play's app signing key once Play shows it.
/// No debug key is built in: a build signed with one (the test phones') needs its certificate
/// listed in `WAYPOINT_ANDROID_CERTS` (comma-separated), which adds to these.
pub const OFFICIAL_APP_CERTS: &[&str] = &[
    "DF:6A:F6:F3:BB:AF:D7:84:DC:97:40:59:93:BB:DA:64:13:1F:CE:95:19:D9:3E:05:B6:4E:78:02:29:48:61:B7",
];

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/.well-known/assetlinks.json", get(assetlinks))
        .route("/v1/passkeys", get(list).post(register))
        .route("/v1/passkeys/options", post(register_options))
        .route("/v1/passkeys/{id}", delete(remove))
        .route("/v1/passkeys/login/start", post(login_start))
        .route("/v1/passkeys/login/finish", post(login_finish))
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

fn refused() -> ApiError {
    ApiError::new(StatusCode::UNAUTHORIZED, "passkey sign-in failed")
}

// ---- configuration ----

/// The relying party id: the host of the server's public address. Passkeys are off without it.
pub(crate) fn rp_id(s: &Shared) -> Result<String, ApiError> {
    let url =
        s.config.public_url.as_deref().ok_or_else(|| {
            ApiError::new(StatusCode::NOT_FOUND, "passkeys need WAYPOINT_PUBLIC_URL")
        })?;
    let rest = url
        .strip_prefix("https://")
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "passkeys need an https address"))?;
    let host = rest
        .split(['/', ':'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if host.is_empty() {
        return Err(ApiError::new(
            StatusCode::NOT_FOUND,
            "passkeys need WAYPOINT_PUBLIC_URL",
        ));
    }
    Ok(host)
}

fn certs(s: &Shared) -> Vec<String> {
    let mut out: Vec<String> = OFFICIAL_APP_CERTS.iter().map(|c| c.to_string()).collect();
    for c in &s.config.android_app_certs {
        if !out.contains(c) {
            out.push(c.clone());
        }
    }
    out
}

/// "AB:CD:..." -> "android:apk-key-hash:<base64url of the bytes>", the origin Android gives.
fn android_origin(fingerprint: &str) -> Option<String> {
    let bytes: Option<Vec<u8>> = fingerprint
        .split(':')
        .map(|h| u8::from_str_radix(h, 16).ok())
        .collect();
    let bytes = bytes?;
    (bytes.len() == 32).then(|| format!("android:apk-key-hash:{}", B64URL.encode(bytes)))
}

fn origin_ok(s: &Shared, rp: &str, origin: &str) -> bool {
    origin == format!("https://{rp}")
        || certs(s)
            .iter()
            .filter_map(|c| android_origin(c))
            .any(|o| o == origin)
}

async fn assetlinks(State(s): State<Shared>) -> Json<Value> {
    Json(json!([{
        "relation": ["delegate_permission/common.handle_all_urls", "delegate_permission/common.get_login_creds"],
        "target": {
            "namespace": "android_app",
            "package_name": APP_PACKAGE,
            "sha256_cert_fingerprints": certs(&s),
        }
    }]))
}

// ---- challenges ----

#[derive(Clone, PartialEq, Eq)]
enum Purpose {
    Register(String),
    Login,
}

fn challenges() -> &'static Mutex<HashMap<String, (Purpose, u64)>> {
    static C: OnceLock<Mutex<HashMap<String, (Purpose, u64)>>> = OnceLock::new();
    C.get_or_init(|| Mutex::new(HashMap::new()))
}

fn new_challenge(p: Purpose) -> Result<String, ApiError> {
    let mut b = [0u8; 32];
    getrandom::fill(&mut b).map_err(|_| ApiError::internal())?;
    let c = B64URL.encode(b);
    let now = now_ms();
    let mut m = lock(challenges());
    m.retain(|_, (_, at)| now.saturating_sub(*at) < CHALLENGE_MS);
    if m.len() >= MAX_CHALLENGES {
        return Err(ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "too many passkey requests; try again in a few minutes",
        ));
    }
    m.insert(c.clone(), (p, now));
    Ok(c)
}

/// Takes a challenge back, once: only if it was handed out for this purpose and is fresh.
fn take_challenge(c: &str, p: &Purpose) -> bool {
    let now = now_ms();
    match lock(challenges()).remove(c) {
        Some((q, at)) => &q == p && now.saturating_sub(at) < CHALLENGE_MS,
        None => false,
    }
}

// ---- the client data and the authenticator data ----

fn b64url(v: &str) -> Result<Vec<u8>, ApiError> {
    if v.len() > MAX_FIELD * 2 {
        return Err(bad("field too large"));
    }
    B64URL
        .decode(v.trim_end_matches('='))
        .map_err(|_| bad("bad base64url"))
}

/// Checks clientDataJSON: its type, its challenge (taken once) and its origin.
fn check_client(
    s: &Shared,
    rp: &str,
    raw: &[u8],
    kind: &str,
    purpose: &Purpose,
) -> Result<(), ApiError> {
    let v: Value = serde_json::from_slice(raw).map_err(|_| bad("bad client data"))?;
    if v["type"] != kind {
        return Err(bad("wrong kind of passkey answer"));
    }
    let challenge = v["challenge"].as_str().ok_or_else(|| bad("no challenge"))?;
    if !take_challenge(challenge, purpose) {
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "that passkey request is old or not ours; try again",
        ));
    }
    let origin = v["origin"].as_str().unwrap_or("");
    if !origin_ok(s, rp, origin) {
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "the passkey was used from somewhere else",
        ));
    }
    Ok(())
}

struct AuthData<'a> {
    sign_count: u32,
    /// With registration: the credential id and its public key (COSE, as bytes).
    attested: Option<(Vec<u8>, &'a [u8])>,
}

const FLAG_UP: u8 = 0x01;
const FLAG_UV: u8 = 0x04;
const FLAG_AT: u8 = 0x40;

fn parse_auth_data<'a>(d: &'a [u8], rp: &str) -> Result<AuthData<'a>, ApiError> {
    if d.len() < 37 {
        return Err(bad("authenticator data too short"));
    }
    if d[..32] != Sha256::digest(rp.as_bytes())[..] {
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "the passkey is for another site",
        ));
    }
    let flags = d[32];
    if flags & FLAG_UP == 0 || flags & FLAG_UV == 0 {
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "the passkey needs your fingerprint, face or screen lock",
        ));
    }
    let sign_count = u32::from_be_bytes([d[33], d[34], d[35], d[36]]);
    let attested = if flags & FLAG_AT != 0 {
        let rest = &d[37..];
        if rest.len() < 18 {
            return Err(bad("credential data too short"));
        }
        let len = u16::from_be_bytes([rest[16], rest[17]]) as usize;
        if len == 0 || len > 1023 || rest.len() < 18 + len {
            return Err(bad("bad credential id"));
        }
        let id = rest[18..18 + len].to_vec();
        let key_and_more = &rest[18 + len..];
        let (_, used) = cbor::decode(key_and_more).map_err(|_| bad("bad public key"))?;
        Some((id, &key_and_more[..used]))
    } else {
        None
    };
    Ok(AuthData {
        sign_count,
        attested,
    })
}

/// The algorithm of a COSE public key, if Waypoint accepts it (ES256 on P-256, or RS256).
fn cose_alg(key: &[u8]) -> Result<i64, ApiError> {
    let (v, _) = cbor::decode(key).map_err(|_| bad("bad public key"))?;
    let kty = v.int_key(1).ok_or_else(|| bad("bad public key"))?;
    let alg = v.int_key(3).ok_or_else(|| bad("bad public key"))?;
    match (kty, alg) {
        (2, ALG_ES256)
            if v.int_key(-1) == Some(1)
                && v.bytes_key(-2).is_some_and(|x| x.len() == 32)
                && v.bytes_key(-3).is_some_and(|y| y.len() == 32) =>
        {
            Ok(ALG_ES256)
        }
        (3, ALG_RS256)
            if v.bytes_key(-1).is_some_and(|n| n.len() >= 256) && v.bytes_key(-2).is_some() =>
        {
            Ok(ALG_RS256)
        }
        _ => Err(bad("this kind of passkey is not supported")),
    }
}

fn verify(key: &[u8], alg: i64, message: &[u8], sig: &[u8]) -> bool {
    let Ok((v, _)) = cbor::decode(key) else {
        return false;
    };
    match alg {
        ALG_ES256 => {
            let (Some(x), Some(y)) = (v.bytes_key(-2), v.bytes_key(-3)) else {
                return false;
            };
            let mut point = Vec::with_capacity(65);
            point.push(4);
            point.extend_from_slice(x);
            point.extend_from_slice(y);
            ring::signature::UnparsedPublicKey::new(&ring::signature::ECDSA_P256_SHA256_ASN1, point)
                .verify(message, sig)
                .is_ok()
        }
        ALG_RS256 => {
            let (Some(n), Some(e)) = (v.bytes_key(-1), v.bytes_key(-2)) else {
                return false;
            };
            ring::signature::RsaPublicKeyComponents { n, e }
                .verify(&ring::signature::RSA_PKCS1_2048_8192_SHA256, message, sig)
                .is_ok()
        }
        _ => false,
    }
}

// ---- adding a passkey (signed in) ----

async fn register_options(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Value> {
    let c = authenticate(&s, &headers)?;
    // A passkey signs in as freshly as a password: adding one needs a fresh sign-in.
    crate::routes::fresh(&s, &c)?;
    let rp = rp_id(&s)?;
    let existing: Vec<String> = {
        let db = lock(&s.db);
        let mut st =
            db.0.prepare("SELECT credential_id FROM passkeys WHERE account_id = ?1")?;
        let rows = st
            .query_map([&c.account_id], |r| r.get::<_, String>(0))?
            .collect::<Result<_, _>>()?;
        rows
    };
    let username = c.username.clone();
    let challenge = new_challenge(Purpose::Register(c.account_id.clone()))?;
    Ok(Json(json!({
        "challenge": challenge,
        "rp": {"id": rp, "name": "Waypoint"},
        "user": {"id": B64URL.encode(c.account_id.as_bytes()), "name": username, "displayName": username},
        "pubKeyCredParams": [{"type": "public-key", "alg": ALG_ES256}, {"type": "public-key", "alg": ALG_RS256}],
        "timeout": 120000,
        "attestation": "none",
        "authenticatorSelection": {"residentKey": "required", "requireResidentKey": true, "userVerification": "required"},
        "excludeCredentials": existing.iter().map(|id| json!({"type": "public-key", "id": id})).collect::<Vec<_>>(),
        "extensions": {"prf": {"eval": {"first": B64URL.encode(waypoint_core::passkey::PRF_INPUT)}}},
    })))
}

#[derive(Deserialize)]
struct RegResponse {
    #[serde(rename = "clientDataJSON")]
    client_data: String,
    #[serde(rename = "attestationObject")]
    attestation: String,
}

#[derive(Deserialize)]
struct RegCredential {
    #[serde(rename = "rawId")]
    raw_id: String,
    response: RegResponse,
}

#[derive(Deserialize)]
struct Register {
    credential: RegCredential,
    /// The master key sealed with the passkey's PRF secret (core/src/passkey.rs).
    bundle: String,
    #[serde(default)]
    name: String,
}

#[derive(Serialize)]
struct PasskeyOut {
    id: String,
    name: String,
    created_ms: i64,
    last_used_ms: i64,
}

async fn register(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Register>,
) -> ApiResult<PasskeyOut> {
    let c = authenticate(&s, &headers)?;
    crate::routes::fresh(&s, &c)?;
    let rp = rp_id(&s)?;
    let client = b64url(&req.credential.response.client_data)?;
    check_client(
        &s,
        &rp,
        &client,
        "webauthn.create",
        &Purpose::Register(c.account_id.clone()),
    )?;
    let att = b64url(&req.credential.response.attestation)?;
    let (obj, _) = cbor::decode(&att).map_err(|_| bad("bad attestation"))?;
    let auth = obj
        .bytes_text_key("authData")
        .ok_or_else(|| bad("no authenticator data"))?;
    let ad = parse_auth_data(auth, &rp)?;
    let (cred_id, key) = ad
        .attested
        .ok_or_else(|| bad("no credential in the answer"))?;
    if cred_id != b64url(&req.credential.raw_id)? {
        return Err(bad("credential ids differ"));
    }
    let alg = cose_alg(key)?;
    let bundle = decode(&req.bundle)?;
    if bundle.is_empty() || bundle.len() > MAX_BUNDLE {
        return Err(bad("bad bundle"));
    }
    let name = crate::profiles::clean_text(&req.name, 60);
    let name = if name.is_empty() {
        "Passkey".to_string()
    } else {
        name
    };
    let id = B64URL.encode(&cred_id);
    let now = now_ms() as i64;
    let db = lock(&s.db);
    let count: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM passkeys WHERE account_id = ?1",
        [&c.account_id],
        |r| r.get(0),
    )?;
    if count >= MAX_PASSKEYS {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "ten passkeys is the most; remove one first",
        ));
    }
    let n = db.0.execute(
        "INSERT INTO passkeys (credential_id, account_id, public_key, alg, sign_count, bundle, name, created_ms, last_used_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0) ON CONFLICT(credential_id) DO NOTHING",
        params![id, c.account_id, key, alg, ad.sign_count, bundle, name, now],
    )?;
    if n == 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "that passkey is already added",
        ));
    }
    Ok(Json(PasskeyOut {
        id,
        name,
        created_ms: now,
        last_used_ms: 0,
    }))
}

#[derive(Serialize)]
struct PasskeyList {
    passkeys: Vec<PasskeyOut>,
}

async fn list(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<PasskeyList> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut st = db.0.prepare("SELECT credential_id, name, created_ms, last_used_ms FROM passkeys WHERE account_id = ?1 ORDER BY created_ms")?;
    let passkeys = st
        .query_map([&c.account_id], |r| {
            Ok(PasskeyOut {
                id: r.get(0)?,
                name: r.get(1)?,
                created_ms: r.get(2)?,
                last_used_ms: r.get(3)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(PasskeyList { passkeys }))
}

async fn remove(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    crate::routes::fresh(&s, &c)?;
    let n = lock(&s.db).0.execute(
        "DELETE FROM passkeys WHERE credential_id = ?1 AND account_id = ?2",
        params![id, c.account_id],
    )?;
    if n == 0 {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no such passkey"));
    }
    Ok(StatusCode::NO_CONTENT)
}

// ---- signing in with a passkey ----

async fn login_start(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
) -> ApiResult<Value> {
    crate::ratelimit::costly(
        &s,
        addr.as_ref().map(|a| &a.0),
        "passkey-start",
        crate::ratelimit::SIGN_IN_STARTS_PER_HOUR,
    )?;
    let rp = rp_id(&s)?;
    let challenge = new_challenge(Purpose::Login)?;
    Ok(Json(json!({
        "challenge": challenge,
        "rpId": rp,
        "timeout": 120000,
        "userVerification": "required",
        "allowCredentials": [],
        "extensions": {"prf": {"eval": {"first": B64URL.encode(waypoint_core::passkey::PRF_INPUT)}}},
    })))
}

#[derive(Deserialize)]
struct AssertResponse {
    #[serde(rename = "clientDataJSON")]
    client_data: String,
    #[serde(rename = "authenticatorData")]
    authenticator_data: String,
    signature: String,
    #[serde(rename = "userHandle", default)]
    user_handle: Option<String>,
}

#[derive(Deserialize)]
struct AssertCredential {
    #[serde(rename = "rawId")]
    raw_id: String,
    response: AssertResponse,
}

#[derive(Deserialize)]
struct LoginFinish {
    credential: AssertCredential,
    #[serde(default)]
    device_name: String,
}

#[derive(Serialize)]
struct PasskeySession {
    session_token: String,
    account_id: String,
    username: String,
    expires_ms: u64,
    /// The id of the passkey used and its sealed copy of the master key.
    credential_id: String,
    bundle: String,
    /// The account is suspended: an appeal-only session (docs/api/suspended-session.md).
    suspended: bool,
}

/// A stored passkey with its account: account id, public key, algorithm, signature count,
/// sealed bundle and username.
type StoredPasskey = (String, Vec<u8>, i64, i64, Vec<u8>, String);

async fn login_finish(
    State(s): State<Shared>,
    Json(req): Json<LoginFinish>,
) -> ApiResult<PasskeySession> {
    let rp = rp_id(&s)?;
    let client = b64url(&req.credential.response.client_data)?;
    check_client(&s, &rp, &client, "webauthn.get", &Purpose::Login)?;
    let cred = b64url(&req.credential.raw_id)?;
    let id = B64URL.encode(&cred);
    let row: Option<StoredPasskey> = lock(&s.db)
        .0
        .query_row(
            "SELECT p.account_id, p.public_key, p.alg, p.sign_count, p.bundle, a.username FROM passkeys p
             JOIN accounts a ON a.account_id = p.account_id WHERE p.credential_id = ?1",
            [&id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)),
        )
        .optional()?;
    let (account_id, key, alg, stored_count, bundle, username) = row.ok_or_else(refused)?;
    if let Some(h) = &req.credential.response.user_handle {
        if !h.is_empty() && b64url(h)? != account_id.as_bytes() {
            return Err(refused());
        }
    }
    let auth = b64url(&req.credential.response.authenticator_data)?;
    let ad = parse_auth_data(&auth, &rp)?;
    let sig = b64url(&req.credential.response.signature)?;
    let mut message = auth.clone();
    message.extend_from_slice(&Sha256::digest(&client));
    if !verify(&key, alg, &message, &sig) {
        return Err(refused());
    }
    // A counter that goes backwards means a copied passkey (synced passkeys keep it at zero).
    let count = i64::from(ad.sign_count);
    if (count != 0 || stored_count != 0) && count <= stored_count {
        return Err(copied());
    }
    // A suspended account still signs in, to an appeal-only session (safety review M6).
    let suspended = lock(&s.db).is_suspended(&account_id)?;
    let now = now_ms();
    let token = crate::routes::random_hex(32)?;
    let expires = now + crate::routes::SESSION_MS;
    {
        let db = lock(&s.db);
        // Checked again as it is written: two copies used at the same time both passed above.
        if !use_counter(&db, &id, count, now as i64)? {
            return Err(copied());
        }
        db.purge_expired(now as i64)?;
        db.put_session(
            &crate::routes::token_hash(&token),
            &account_id,
            now as i64,
            expires as i64,
            &crate::devices::clean_name(&req.device_name),
            "passkey",
            None,
        )?;
    }
    Ok(Json(PasskeySession {
        session_token: token,
        account_id,
        username,
        expires_ms: expires,
        credential_id: id,
        bundle: B64.encode(bundle),
        suspended,
    }))
}

fn copied() -> ApiError {
    ApiError::new(
        StatusCode::UNAUTHORIZED,
        "this passkey looks copied; sign in with your password",
    )
}

/// Records a sign-in with the passkey's counter. False when the counter has not moved on
/// (a passkey that keeps it at zero may use zero again).
fn use_counter(db: &crate::db::Db, id: &str, count: i64, now: i64) -> rusqlite::Result<bool> {
    let n = db.0.execute(
        "UPDATE passkeys SET sign_count = ?2, last_used_ms = ?3
         WHERE credential_id = ?1 AND (sign_count < ?2 OR (sign_count = 0 AND ?2 = 0))",
        params![id, count, now],
    )?;
    Ok(n == 1)
}

/// Just enough CBOR (RFC 8949) for WebAuthn: definite lengths, no tags beyond skipping them,
/// with limits on size and depth so a hostile answer cannot exhaust anything.
pub(crate) mod cbor {
    #[derive(Debug, Clone, PartialEq)]
    pub enum V {
        Int(i128),
        Bytes(Vec<u8>),
        Text(String),
        Array(Vec<V>),
        Map(Vec<(V, V)>),
        Bool(bool),
        Null,
    }

    impl V {
        fn get(&self, k: &V) -> Option<&V> {
            match self {
                V::Map(m) => m.iter().find(|(a, _)| a == k).map(|(_, v)| v),
                _ => None,
            }
        }
        pub fn int_key(&self, k: i64) -> Option<i64> {
            match self.get(&V::Int(k as i128))? {
                V::Int(i) => i64::try_from(*i).ok(),
                _ => None,
            }
        }
        pub fn bytes_key(&self, k: i64) -> Option<&[u8]> {
            match self.get(&V::Int(k as i128))? {
                V::Bytes(b) => Some(b),
                _ => None,
            }
        }
        pub fn bytes_text_key(&self, k: &str) -> Option<&[u8]> {
            match self.get(&V::Text(k.to_string()))? {
                V::Bytes(b) => Some(b),
                _ => None,
            }
        }
    }

    const MAX_DEPTH: usize = 8;
    const MAX_ITEMS: u64 = 256;
    const MAX_LEN: u64 = 64 * 1024;

    /// Decodes one item; returns it and how many bytes it took.
    pub fn decode(data: &[u8]) -> Result<(V, usize), ()> {
        let mut pos = 0;
        let v = item(data, &mut pos, 0)?;
        Ok((v, pos))
    }

    fn arg(data: &[u8], pos: &mut usize, info: u8) -> Result<u64, ()> {
        let n = match info {
            0..=23 => return Ok(u64::from(info)),
            24 => 1,
            25 => 2,
            26 => 4,
            27 => 8,
            _ => return Err(()), // indefinite lengths and reserved values are not accepted
        };
        let bytes = data.get(*pos..*pos + n).ok_or(())?;
        *pos += n;
        Ok(bytes.iter().fold(0u64, |a, b| (a << 8) | u64::from(*b)))
    }

    fn item(data: &[u8], pos: &mut usize, depth: usize) -> Result<V, ()> {
        if depth > MAX_DEPTH {
            return Err(());
        }
        let first = *data.get(*pos).ok_or(())?;
        *pos += 1;
        let (major, info) = (first >> 5, first & 0x1f);
        if major == 7 {
            return match info {
                20 => Ok(V::Bool(false)),
                21 => Ok(V::Bool(true)),
                22 | 23 => Ok(V::Null),
                _ => Err(()),
            };
        }
        let a = arg(data, pos, info)?;
        match major {
            0 => Ok(V::Int(i128::from(a))),
            1 => Ok(V::Int(-1 - i128::from(a))),
            2 | 3 => {
                if a > MAX_LEN {
                    return Err(());
                }
                let end = pos.checked_add(a as usize).ok_or(())?;
                let b = data.get(*pos..end).ok_or(())?.to_vec();
                *pos = end;
                if major == 2 {
                    Ok(V::Bytes(b))
                } else {
                    String::from_utf8(b).map(V::Text).map_err(|_| ())
                }
            }
            4 => {
                if a > MAX_ITEMS {
                    return Err(());
                }
                (0..a)
                    .map(|_| item(data, pos, depth + 1))
                    .collect::<Result<_, _>>()
                    .map(V::Array)
            }
            5 => {
                if a > MAX_ITEMS {
                    return Err(());
                }
                let mut m = Vec::with_capacity(a as usize);
                for _ in 0..a {
                    let k = item(data, pos, depth + 1)?;
                    let v = item(data, pos, depth + 1)?;
                    m.push((k, v));
                }
                Ok(V::Map(m))
            }
            // A tag: skip it and read what it wraps.
            6 => item(data, pos, depth + 1),
            _ => Err(()),
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn reads_what_webauthn_sends_and_refuses_the_rest() {
            // {1: 2, 3: -7, -1: 1, "a": h'0102'}
            let d = [
                0xa4, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x61, b'a', 0x42, 1, 2,
            ];
            let (v, used) = decode(&d).unwrap();
            assert_eq!(used, d.len());
            assert_eq!(v.int_key(1), Some(2));
            assert_eq!(v.int_key(3), Some(-7));
            assert_eq!(v.int_key(-1), Some(1));
            assert_eq!(v.bytes_text_key("a"), Some(&[1u8, 2][..]));
            // Trailing bytes are left for the caller (authenticator data extensions).
            let (_, used) = decode(&[0x01, 0xff]).unwrap();
            assert_eq!(used, 1);
            // Truncated, indefinite, too deep, too long: refused.
            assert!(decode(&[0x42, 1]).is_err());
            assert!(decode(&[0x5f]).is_err());
            assert!(decode(&[0x81; 20]).is_err());
            assert!(decode(&[0x5a, 0xff, 0xff, 0xff, 0xff]).is_err());
            assert!(decode(&[]).is_err());
        }
    }
}

#[cfg(test)]
mod counter_tests {
    use super::use_counter;

    #[test]
    fn a_counter_that_has_not_moved_on_is_not_recorded() {
        let dir = std::env::temp_dir().join(format!("waypoint-counter-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = crate::db::Db::open(&dir.join("t.db")).unwrap();
        db.0.execute_batch(
            "PRAGMA foreign_keys = OFF;
             INSERT INTO passkeys (credential_id, account_id, name, alg, sign_count, created_ms, last_used_ms, public_key, bundle)
             VALUES ('a', 'x', '', -7, 0, 0, 0, x'00', x'00');",
        )
        .unwrap();
        let used = |n| use_counter(&db, "a", n, 1).unwrap();
        // A synced passkey stays at zero; one that counts must go up each time.
        assert!(used(0) && used(0));
        assert!(used(5));
        for stale in [5, 4, 0] {
            assert!(!used(stale), "{stale}");
        }
        assert!(used(6));
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
