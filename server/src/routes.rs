//! HTTP API, version 1. See docs/api/account-protocol.md.

use crate::{lock, now_ms, AppState, Pending, PendingRecovery};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use waypoint_core::account::{server, KDF_VERSION};

pub(crate) type Shared = Arc<AppState>;

/// Largest request body. Account messages are a few hundred bytes; the key bundle is tiny.
const MAX_BODY: usize = 64 * 1024;
const MAX_BUNDLE: usize = 16 * 1024;
pub(crate) const SESSION_MS: u64 = 30 * 24 * 3600 * 1000;
/// A login must be finished within this time.
pub(crate) const LOGIN_WINDOW_MS: u64 = 60_000;
pub(crate) const MAX_PENDING: usize = 10_000;

pub fn router(state: Shared) -> Router {
    // Registration has its own daily limit per address (ratelimit::signups).
    let registration = Router::new()
        .route("/v1/auth/register/start", post(register_start))
        .route("/v1/auth/register/finish", post(register_finish))
        .route("/v1/auth/pow", get(pow_challenge))
        .route_layer(axum::middleware::from_fn_with_state(
            state.clone(),
            crate::ratelimit::signups,
        ));
    Router::new()
        .route("/v1/health", get(health))
        .route("/v1/manifest", get(manifest))
        .merge(registration)
        .route("/v1/auth/login/start", post(login_start))
        .route("/v1/auth/login/finish", post(login_finish))
        .route("/v1/auth/logout", post(logout))
        .route("/v1/me", get(me).delete(crate::devices::delete_account))
        .route("/v1/me/key-bundle", get(get_bundle).put(put_bundle))
        .route("/v1/me/recovery", put(put_recovery))
        .route("/v1/me/password/start", post(password_start))
        .route("/v1/me/password/finish", post(password_finish))
        .route("/v1/auth/recover/start", post(recover_start))
        .route("/v1/auth/recover/finish", post(recover_finish))
        .layer(DefaultBodyLimit::max(MAX_BODY))
        .merge(crate::blobs::routes())
        .merge(crate::devices::routes())
        .merge(crate::profiles::routes())
        .merge(crate::audience::routes())
        .merge(crate::posts::routes())
        .merge(crate::media::routes())
        .merge(crate::interactions::routes())
        .merge(crate::ledger::routes())
        .merge(crate::device_login::routes())
        .merge(crate::versions::routes())
        .merge(crate::inbox::routes())
        .merge(crate::clubs::routes())
        .merge(crate::conversations::routes())
        .merge(crate::segments::routes())
        .merge(crate::push::routes())
        .merge(crate::live::routes())
        .merge(crate::passkeys::routes())
        .merge(
            crate::routing::routes().route_layer(axum::middleware::from_fn_with_state(
                state.clone(),
                crate::ratelimit::map_files,
            )),
        )
        .merge(crate::email::routes())
        .merge(crate::safety::routes())
        .merge(crate::moderation::routes())
        .merge(crate::export::routes())
        .merge(crate::pool::protocol::routes())
        .merge(
            crate::maps::routes().route_layer(axum::middleware::from_fn_with_state(
                state.clone(),
                crate::ratelimit::map_files,
            )),
        )
        .merge(crate::tiles::routes())
        // A copy passes writes on to the primary; a primary answers once a majority holds them.
        .layer(axum::middleware::from_fn_with_state(
            state.clone(),
            crate::cluster_net::gate,
        ))
        .layer(axum::middleware::from_fn_with_state(
            state.clone(),
            crate::ratelimit::limit,
        ))
        // Between nodes only: outside the public limits, checked against the node keys.
        .merge(crate::cluster_net::routes())
        .with_state(state)
        .layer(axum::middleware::map_response(security_headers))
}

/// Headers on every answer (full review 2026-11-17): HTTPS only from now on, no guessing a
/// type other than the one sent, never shown inside another site's page, no referrer.
async fn security_headers(mut r: Response) -> Response {
    use axum::http::HeaderValue;
    let h = r.headers_mut();
    h.entry(header::STRICT_TRANSPORT_SECURITY)
        .or_insert(HeaderValue::from_static("max-age=31536000"));
    h.entry(header::X_CONTENT_TYPE_OPTIONS)
        .or_insert(HeaderValue::from_static("nosniff"));
    h.entry(header::X_FRAME_OPTIONS)
        .or_insert(HeaderValue::from_static("DENY"));
    h.entry(header::REFERRER_POLICY)
        .or_insert(HeaderValue::from_static("no-referrer"));
    r
}

// ---- errors ----

#[derive(Debug)]
pub struct ApiError(StatusCode, &'static str, Option<u64>, Option<i64>);

/// What went wrong, for the host's command line.
impl std::fmt::Display for ApiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.1)
    }
}

impl ApiError {
    pub(crate) fn new(status: StatusCode, msg: &'static str) -> Self {
        ApiError(status, msg, None, None)
    }
    pub(crate) fn rate_limited(msg: &'static str, secs: u64) -> Self {
        ApiError(StatusCode::TOO_MANY_REQUESTS, msg, Some(secs), None)
    }
    /// A backup item's version or deletion that lost to another phone's, with the counter it
    /// must go past (review of fa8cca6, 1): the account's own phones see it in the listing
    /// anyway, but not for an item emptied by a "no", which is never listed.
    pub(crate) fn behind(counter: i64) -> Self {
        ApiError(
            StatusCode::CONFLICT,
            "changed on another device",
            None,
            Some(counter),
        )
    }
    pub(crate) fn status(&self) -> StatusCode {
        self.0
    }
    pub(crate) fn internal() -> Self {
        ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "server error")
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let mut body = serde_json::json!({ "error": self.1 });
        if let Some(n) = self.3 {
            body["counter"] = n.into();
        }
        let mut resp_headers = HeaderMap::new();
        if let Some(secs) = self.2 {
            body["retry_after_s"] = secs.into();
            if let Ok(v) = secs.to_string().parse() {
                resp_headers.insert(header::RETRY_AFTER, v);
            }
        }
        (self.0, resp_headers, Json(body)).into_response()
    }
}

impl From<rusqlite::Error> for ApiError {
    fn from(_: rusqlite::Error) -> Self {
        ApiError::internal()
    }
}

pub(crate) type ApiResult<T> = Result<Json<T>, ApiError>;

// ---- helpers ----

use waypoint_core::account::normalize_username as normalize;

/// Before keeping [adding] more bytes of posts, comments, messages, events or shared routes for
/// an account: refused when that account's share, or the server's whole disk budget, is used up.
pub(crate) fn check_room(
    s: &crate::AppState,
    db: &crate::db::Db,
    account_id: &str,
    adding: usize,
) -> Result<(), ApiError> {
    if db.written_by(account_id)?.saturating_add(adding as u64) > s.config.written_quota_bytes {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "your posts and messages have used all the room this server gives an account",
        ));
    }
    if !crate::room::server_fits(s, db, adding)? {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "this server is full",
        ));
    }
    Ok(())
}

/// A signature from the phone: refused at once unless it has the exact length of one.
/// An owner's signature on something they create (plan-d2.md, D2.2), checked against the identity
/// keys they published. None when none was sent: made before signatures (older apps).
pub(crate) fn owner_signature(
    db: &crate::db::Db,
    account_id: &str,
    label: &[u8],
    message: &[u8],
    signature: Option<&str>,
) -> Result<Option<Vec<u8>>, ApiError> {
    let Some(b64) = signature.filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    let sig = decode_signature(b64)?;
    let stored = db.identity(account_id)?.ok_or_else(|| {
        ApiError::new(StatusCode::BAD_REQUEST, "publish your identity keys first")
    })?;
    let keys = waypoint_core::identity::PublicIdentity::from_bytes(&stored.public)
        .map_err(|_| ApiError::internal())?;
    keys.verify(label, message, &sig)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "the signature does not match"))?;
    Ok(Some(sig))
}

/// A signed name or title must be stored exactly as it was signed, or nobody could check it.
pub(crate) fn kept_as_signed(signed: bool, sent: &str, kept: &str) -> Result<(), ApiError> {
    if signed && sent != kept {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "the name has characters that are not kept, so its signature would not match",
        ));
    }
    Ok(())
}

pub(crate) fn decode_signature(b64: &str) -> Result<Vec<u8>, ApiError> {
    // Base64 of SIGNATURE_LEN bytes is at most this long; anything longer is not decoded.
    if b64.len() > waypoint_core::identity::SIGNATURE_LEN.div_ceil(3) * 4 {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad signature"));
    }
    let sig = decode(b64)?;
    if sig.len() != waypoint_core::identity::SIGNATURE_LEN {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad signature"));
    }
    Ok(sig)
}

pub(crate) fn decode(b64: &str) -> Result<Vec<u8>, ApiError> {
    B64.decode(b64)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))
}

pub(crate) fn random_hex(n: usize) -> Result<String, ApiError> {
    let mut b = vec![0u8; n];
    getrandom::fill(&mut b).map_err(|_| ApiError::internal())?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

pub(crate) fn token_hash(token: &str) -> Vec<u8> {
    Sha256::digest(token.as_bytes()).to_vec()
}

pub(crate) struct Caller {
    pub account_id: String,
    pub username: String,
    pub token_hash: Vec<u8>,
    pub login_ms: i64,
    /// How the session was made: "password", "passkey", "pairing", "device", or "" (older).
    pub via: String,
    /// The fingerprint of the device key this session belongs to, once known.
    pub device: Option<Vec<u8>>,
}

/// The signed-in caller, or 401. A suspended account's session is refused here with 403 "this
/// account is suspended", the same answer from every endpoint but the few that use
/// [`authenticate_appeal_only`].
pub(crate) fn authenticate(state: &AppState, headers: &HeaderMap) -> Result<Caller, ApiError> {
    let c = caller(state, headers)?;
    if lock(&state.db).is_suspended(&c.account_id)? {
        return Err(suspended());
    }
    Ok(c)
}

/// The same, but a suspended account's session gets through too (safety review M6): it may
/// appeal, read its standing, its notices and the verdicts on its items, download its data
/// (the export, its backups and its key bundle), sign out and delete the account. Nothing else.
/// Used only by those endpoints; the suspension is checked on the account at every request, so
/// a session that outlives the suspension works fully again, and one made during it never does
/// more than this.
pub(crate) fn authenticate_appeal_only(
    state: &AppState,
    headers: &HeaderMap,
) -> Result<Caller, ApiError> {
    caller(state, headers)
}

/// A signed-in caller, checked before the request body is read, for the routes that take large
/// uploads: without a session nobody can make the server hold megabytes (audit 2026-12-01).
/// Put it before the body in a handler's arguments.
pub(crate) struct SignedIn(pub(crate) Caller);

impl axum::extract::FromRequestParts<Shared> for SignedIn {
    type Rejection = ApiError;

    async fn from_request_parts(
        parts: &mut axum::http::request::Parts,
        s: &Shared,
    ) -> Result<Self, Self::Rejection> {
        authenticate(s, &parts.headers).map(SignedIn)
    }
}

/// What every endpoint but the appeal-only ones answers a suspended account.
pub(crate) fn suspended() -> ApiError {
    ApiError::new(StatusCode::FORBIDDEN, "this account is suspended")
}

fn caller(state: &AppState, headers: &HeaderMap) -> Result<Caller, ApiError> {
    let unauthorized = || ApiError::new(StatusCode::UNAUTHORIZED, "not signed in");
    let token = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .ok_or_else(unauthorized)?;
    let hash = token_hash(token);
    let s = lock(&state.db)
        .session(&hash, now_ms() as i64)?
        .ok_or_else(unauthorized)?;
    Ok(Caller {
        account_id: s.account_id,
        username: s.username,
        token_hash: hash,
        login_ms: s.created_ms,
        via: s.via,
        device: s.device,
    })
}

// ---- simple endpoints ----

async fn health() -> &'static str {
    "ok"
}

#[derive(Serialize)]
struct Manifest {
    software: &'static str,
    version: &'static str,
    protocol: u8,
    kdf_version: u8,
    registration: &'static str,
    stores: &'static str,
    public_url: Option<String>,
    /// The server's public identity keys (base64) and their fingerprint.
    server_key: String,
    server_fingerprint: String,
    signed: bool,
    /// Passkeys can be used here (the server has an https public address, ADR 0012).
    passkeys: bool,
    /// Maps, map tiles and path data are given to any copy of the app with no account
    /// (ADR 0013); older servers ask for one.
    maps_open: bool,
}

/// The transparency manifest, signed by the server's identity keys. `signed_body` is the exact
/// text that was signed; a reader checks `signature` against it with `server_key`.
#[derive(Serialize)]
struct SignedManifest {
    #[serde(flatten)]
    manifest: Manifest,
    signed_body: String,
    signature: String,
}

pub(crate) const MANIFEST_LABEL: &[u8] = b"waypoint server manifest v1";

async fn manifest(State(s): State<Shared>) -> Result<Json<SignedManifest>, ApiError> {
    let public = s.server_key.public();
    let m = manifest_body(&s, &public);
    let body = serde_json::to_string(&m).map_err(|_| ApiError::internal())?;
    let signature = s
        .server_key
        .sign(MANIFEST_LABEL, body.as_bytes())
        .map_err(|_| ApiError::internal())?;
    Ok(Json(SignedManifest {
        manifest: m,
        signed_body: body,
        signature: B64.encode(signature),
    }))
}

fn manifest_body(s: &Shared, public: &waypoint_core::identity::PublicIdentity) -> Manifest {
    Manifest {
        software: "waypoint-server",
        version: env!("CARGO_PKG_VERSION"),
        protocol: 1,
        kdf_version: KDF_VERSION,
        registration: if !s.config.registration_open {
            "closed"
        } else if s.config.registration == "invite" {
            "invite"
        } else {
            "open"
        },
        stores:
            "ciphertext only; password files that cannot be used to recover a password; sessions",
        public_url: s.config.public_url.clone(),
        server_key: B64.encode(public.as_bytes()),
        server_fingerprint: waypoint_core::identity::fingerprint_hex(&public.fingerprint()),
        signed: true,
        passkeys: crate::passkeys::rp_id(s).is_ok(),
        maps_open: true,
    }
}

// ---- registration ----

#[derive(Deserialize)]
struct Step {
    username: String,
    message: String,
    /// Needed when the server takes new accounts by invitation only.
    #[serde(default)]
    invite: Option<String>,
    /// The answer to a challenge from `GET /v1/auth/pow`, when the server asks for work.
    #[serde(default)]
    pow: Option<PowAnswer>,
}

#[derive(Deserialize)]
struct PowAnswer {
    challenge: String,
    nonce: u64,
}

#[derive(Serialize)]
struct PowChallenge {
    challenge: String,
    bits: u32,
}

/// A challenge to answer before an account is made (pow.rs). `bits` 0: none is asked.
async fn pow_challenge(State(s): State<Shared>) -> Json<PowChallenge> {
    let bits = s.config.signup_pow_bits;
    Json(PowChallenge {
        challenge: if bits == 0 {
            String::new()
        } else {
            B64.encode(s.pow.issue(now_ms()))
        },
        bits,
    })
}

/// Takes the answer to the sign-up challenge, when one is asked. Returns its id, to give it
/// back if no account is made after all.
fn take_pow(s: &Shared, req: &Step) -> Result<Option<[u8; 16]>, ApiError> {
    let bits = s.config.signup_pow_bits;
    if bits == 0 {
        return Ok(None);
    }
    let refused = || {
        ApiError::new(
            StatusCode::BAD_REQUEST,
            "the sign-up check was missing or out of date, try again",
        )
    };
    let a = req.pow.as_ref().ok_or_else(|| {
        ApiError::new(
            StatusCode::BAD_REQUEST,
            "update Waypoint to make an account on this server",
        )
    })?;
    let challenge = B64.decode(&a.challenge).map_err(|_| refused())?;
    match s.pow.redeem(&challenge, a.nonce, bits, now_ms()) {
        Ok(id) => Ok(Some(id)),
        Err(crate::pow::Refused::Busy) => Err(ApiError::rate_limited(
            "too many new accounts right now, try again later",
            600,
        )),
        Err(_) => Err(refused()),
    }
}

/// On an invitation-only server, a good invite code is needed to start and to finish.
fn check_invite(s: &Shared, req: &Step) -> Result<(), ApiError> {
    if s.config.registration != "invite" {
        return Ok(());
    }
    let ok = match &req.invite {
        Some(code) => lock(&s.db).invite_ok(code, now_ms() as i64)?,
        None => false,
    };
    if ok {
        Ok(())
    } else {
        Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "an invite code is needed to join this server",
        ))
    }
}

#[derive(Serialize)]
struct Msg {
    message: String,
}

async fn register_start(State(s): State<Shared>, Json(req): Json<Step>) -> ApiResult<Msg> {
    if !s.config.registration_open {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "registration is closed",
        ));
    }
    check_invite(&s, &req)?;
    let name = normalize(&req.username)
        .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "invalid username"))?;
    if lock(&s.db).account_by_username(&name)?.is_some() {
        return Err(ApiError::new(StatusCode::CONFLICT, "username taken"));
    }
    let out = server::register_start(&s.setup, name.as_bytes(), &decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    Ok(Json(Msg {
        message: B64.encode(out),
    }))
}

#[derive(Serialize)]
struct Created {
    account_id: String,
}

async fn register_finish(
    State(s): State<Shared>,
    Json(req): Json<Step>,
) -> Result<(StatusCode, Json<Created>), ApiError> {
    if !s.config.registration_open {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "registration is closed",
        ));
    }
    let name = normalize(&req.username)
        .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "invalid username"))?;
    let file = server::register_finish(&decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    check_invite(&s, &req)?;
    let pow = take_pow(&s, &req)?;
    let made = make_account(&s, &req, &name, &file);
    if made.is_err() {
        // No account came of it (a name just taken): the same answer may be used again.
        if let Some(id) = &pow {
            s.pow.release(id);
        }
    }
    made
}

fn make_account(
    s: &Shared,
    req: &Step,
    name: &str,
    file: &[u8],
) -> Result<(StatusCode, Json<Created>), ApiError> {
    let account_id = random_hex(16)?;
    let created =
        lock(&s.db).create_account(&account_id, name, file, KDF_VERSION, now_ms() as i64)?;
    if !created {
        return Err(ApiError::new(StatusCode::CONFLICT, "username taken"));
    }
    if let Some(code) = &req.invite {
        if s.config.registration == "invite"
            && !lock(&s.db).use_invite(code, &account_id, now_ms() as i64)?
        {
            lock(&s.db).delete_account(&account_id)?;
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "that invite code was just used",
            ));
        }
    }
    Ok((StatusCode::CREATED, Json(Created { account_id })))
}

// ---- login ----

#[derive(Serialize)]
struct LoginOffer {
    login_id: String,
    message: String,
}

async fn login_start(State(s): State<Shared>, Json(req): Json<Step>) -> ApiResult<LoginOffer> {
    // A name that cannot exist gets the same treatment as one that does not.
    let name = normalize(&req.username)
        .unwrap_or_else(|| req.username.to_lowercase().chars().take(33).collect());
    let now = now_ms();
    if let Err(secs) = lock(&s.limiter).check(&name, now) {
        let mut e = ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "too many attempts, try later",
        );
        e.2 = Some(secs);
        return Err(e);
    }
    // Every attempt counts until it is completed. With OPAQUE a client with the wrong password
    // can tell from the first answer alone and just stops, so the server never sees a bad proof;
    // an attempt that never finishes is the only sign of a guess. A completed login clears it.
    lock(&s.limiter).failed(&name, now);
    let account = lock(&s.db).account_by_username(&name)?;
    let (state, message) = server::login_start(
        &s.setup,
        name.as_bytes(),
        account.as_ref().map(|a| a.password_file.as_slice()),
        &decode(&req.message)?,
    )
    .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    let login_id = random_hex(16)?;
    {
        let mut pending = lock(&s.pending);
        pending.retain(|_, p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS);
        if pending.len() >= MAX_PENDING {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "busy, try again",
            ));
        }
        pending.insert(
            login_id.clone(),
            Pending {
                state,
                username: name,
                account: account.as_ref().map(login_stamp),
                created_ms: now,
            },
        );
    }
    Ok(Json(LoginOffer {
        login_id,
        message: B64.encode(message),
    }))
}

/// Which account, with which password, a login was started against: its id and a hash of its
/// password file. A login is finished only while both are still the same, so one started before
/// a password change, a recovery, or the name passing to a new account opens nothing.
fn login_stamp(a: &crate::db::Account) -> (String, Vec<u8>) {
    (
        a.account_id.clone(),
        Sha256::digest(&a.password_file).to_vec(),
    )
}

#[derive(Deserialize)]
struct LoginDone {
    login_id: String,
    message: String,
    /// What the person sees in the device list ("Pixel 8"). Optional.
    #[serde(default)]
    device_name: String,
}

#[derive(Serialize)]
struct Session {
    session_token: String,
    account_id: String,
    expires_ms: u64,
    /// The account is suspended: this session may only appeal, read its standing, notices and
    /// verdicts, download its data, sign out and delete the account (docs/api/suspended-session.md).
    suspended: bool,
}

async fn login_finish(State(s): State<Shared>, Json(req): Json<LoginDone>) -> ApiResult<Session> {
    let failed = || ApiError::new(StatusCode::UNAUTHORIZED, "login failed");
    let now = now_ms();
    let pending = lock(&s.pending)
        .remove(&req.login_id)
        .filter(|p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS)
        .ok_or_else(failed)?;
    let Pending {
        state,
        username: name,
        account: started,
        ..
    } = pending;
    // A bad or malformed proof stays counted: the attempt was counted when it started.
    let proof = decode(&req.message).map_err(|_| failed())?;
    if server::login_finish(state, &proof).is_err() {
        return Err(failed());
    }
    let account = lock(&s.db).account_by_username(&name)?.ok_or_else(failed)?;
    if started != Some(login_stamp(&account)) {
        return Err(failed());
    }
    if s.config.moderation {
        // A suspension from strikes ends once they have faded (moderation.rs).
        crate::moderation::lift_suspensions(&lock(&s.db), now as i64)?;
    }
    // A suspended account still signs in, to an appeal-only session (safety review M6).
    let suspended = lock(&s.db).is_suspended(&account.account_id)?;
    lock(&s.limiter).succeeded(&name);
    let token = random_hex(32)?;
    let expires = now + SESSION_MS;
    {
        let db = lock(&s.db);
        db.purge_expired(now as i64)?;
        db.put_session(
            &token_hash(&token),
            &account.account_id,
            now as i64,
            expires as i64,
            &crate::devices::clean_name(&req.device_name),
            "password",
            None,
        )?;
    }
    Ok(Json(Session {
        session_token: token,
        account_id: account.account_id,
        expires_ms: expires,
        suspended,
    }))
}

// ---- signed-in endpoints ----

#[derive(Serialize)]
struct Me {
    account_id: String,
    username: String,
    /// Whether a recovery key has been set up (the app shows this on the Account page).
    recovery_set: bool,
    /// The account is suspended: only the appeal-only endpoints work (docs/api/suspended-session.md).
    suspended: bool,
}

async fn me(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Me> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let (recovery_set, suspended) = {
        let db = lock(&s.db);
        (
            db.has_recovery(&c.account_id)?,
            db.is_suspended(&c.account_id)?,
        )
    };
    Ok(Json(Me {
        account_id: c.account_id,
        username: c.username,
        recovery_set,
        suspended,
    }))
}

#[derive(Serialize, Deserialize)]
struct Bundle {
    /// The encrypted key bundle (base64). The server cannot open it.
    bundle: String,
}

async fn put_bundle(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Bundle>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    // The bundle unlocks everything: only a session just made with the password or a passkey
    // may replace it (a taken session or a device key cannot).
    fresh(&s, &c)?;
    let bytes = decode(&req.bundle)?;
    if bytes.is_empty() || bytes.len() > MAX_BUNDLE {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad bundle size"));
    }
    let db = lock(&s.db);
    // Only the first bundle is stored here. A stored one is rewrapped only by a password change
    // or a recovery, which carry their own; replacing it would make a new master key and lock
    // the account out of everything sealed under the old one (full review 2026-11-17, HIGH 1).
    if db.key_bundle(&c.account_id)?.is_some() {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "a key bundle is already stored; sign in again to open it",
        ));
    }
    db.set_key_bundle(&c.account_id, &bytes)?;
    Ok(StatusCode::NO_CONTENT)
}

// ---- recovery key ----

/// Compares in constant time, so the time taken does not hint at how much matched.
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

#[derive(Deserialize)]
struct RecoverySet {
    /// The master key sealed under the recovery key (base64). The server cannot open it.
    bundle: String,
    /// SHA-256 of the recovery auth token (base64, 32 bytes).
    check: String,
}

fn recovery_values(bundle: &str, check: &str) -> Result<(Vec<u8>, Vec<u8>), ApiError> {
    let bundle = decode(bundle)?;
    let check = decode(check)?;
    if bundle.is_empty() || bundle.len() > MAX_BUNDLE || check.len() != 32 {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "bad recovery values",
        ));
    }
    Ok((bundle, check))
}

async fn put_recovery(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<RecoverySet>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    // A recovery key resets the password: setting one needs a fresh sign-in, except the first
    // one of a new account, saved after its owner has written it down (up to half an hour,
    // with the password sign-in that made the account).
    if fresh(&s, &c).is_err() {
        let (created, has): (i64, bool) = lock(&s.db).0.query_row(
            "SELECT created_ms, recovery_check IS NOT NULL FROM accounts WHERE account_id = ?1",
            [&c.account_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let new_account =
            !has && c.via == "password" && (now_ms() as i64).saturating_sub(created) < 30 * 60_000;
        if !new_account {
            fresh(&s, &c)?;
        }
    }
    let (bundle, check) = recovery_values(&req.bundle, &req.check)?;
    lock(&s.db).set_recovery(&c.account_id, &bundle, &check)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct RecoverStart {
    username: String,
    /// The recovery auth token (base64), derived from the recovery key on the phone.
    auth: String,
    /// OPAQUE registration request for the new password.
    message: String,
}

#[derive(Serialize)]
struct RecoverOffer {
    recovery_id: String,
    account_id: String,
    /// OPAQUE registration response.
    message: String,
    /// The recovery bundle, so the phone can unlock the master key with the recovery key.
    bundle: String,
}

async fn recover_start(
    State(s): State<Shared>,
    Json(req): Json<RecoverStart>,
) -> ApiResult<RecoverOffer> {
    let failed = || ApiError::new(StatusCode::UNAUTHORIZED, "recovery failed");
    let name = normalize(&req.username)
        .unwrap_or_else(|| req.username.to_lowercase().chars().take(33).collect());
    let key = format!("recover:{name}");
    let now = now_ms();
    if let Err(secs) = lock(&s.limiter).check(&key, now) {
        let mut e = ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "too many attempts, try later",
        );
        e.2 = Some(secs);
        return Err(e);
    }
    lock(&s.limiter).failed(&key, now);
    let auth = decode(&req.auth)?;
    // No account, no recovery set up and a wrong key all give the same answer.
    let rec = lock(&s.db).recovery(&name)?.ok_or_else(failed)?;
    if !same(&waypoint_core::recovery::check_of(&auth), &rec.check) {
        return Err(failed());
    }
    let message = server::register_start(&s.setup, name.as_bytes(), &decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    let recovery_id = random_hex(16)?;
    {
        let mut pending = lock(&s.recoveries);
        pending.retain(|_, p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS);
        if pending.len() >= MAX_PENDING {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "busy, try again",
            ));
        }
        pending.insert(
            recovery_id.clone(),
            PendingRecovery {
                account_id: rec.account_id.clone(),
                username: name,
                created_ms: now,
            },
        );
    }
    Ok(Json(RecoverOffer {
        recovery_id,
        account_id: rec.account_id,
        message: B64.encode(message),
        bundle: B64.encode(rec.bundle),
    }))
}

#[derive(Deserialize)]
struct RecoverFinish {
    recovery_id: String,
    /// OPAQUE registration upload for the new password.
    message: String,
    /// The master key wrapped under the new password.
    key_bundle: String,
    /// A new recovery key's bundle and check: the old key was shown to the server, so it is
    /// replaced.
    recovery_bundle: String,
    recovery_check: String,
}

async fn recover_finish(
    State(s): State<Shared>,
    Json(req): Json<RecoverFinish>,
) -> Result<StatusCode, ApiError> {
    let now = now_ms();
    let p = lock(&s.recoveries)
        .remove(&req.recovery_id)
        .filter(|p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS)
        .ok_or_else(|| ApiError::new(StatusCode::UNAUTHORIZED, "recovery failed"))?;
    let file = server::register_finish(&decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    let bundle = decode(&req.key_bundle)?;
    if bundle.is_empty() || bundle.len() > MAX_BUNDLE {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad bundle size"));
    }
    let (rb, rc) = recovery_values(&req.recovery_bundle, &req.recovery_check)?;
    {
        let mut db = lock(&s.db);
        db.replace_credentials(&p.account_id, &file, &bundle, Some((&rb, &rc)))?;
        // Whoever had a session before (perhaps the reason for recovering) is signed out, and no
        // phone signs back in with its device key until it has used the new password.
        db.end_sessions(&p.account_id, None)?;
        db.untrust_devices(&p.account_id, None)?;
    }
    let mut limiter = lock(&s.limiter);
    limiter.succeeded(&format!("recover:{}", p.username));
    limiter.succeeded(&p.username);
    Ok(StatusCode::NO_CONTENT)
}

// ---- password change ----

/// A fresh sign-in by the person: the password or a passkey in the last few minutes. A phone
/// approved by QR code is refused too: it proves another phone's approval, not the person, so
/// one mistaken approval cannot change the password, the recovery key, passkeys or devices, or
/// delete the account (security check 2026-11-17, M1). What such a phone needs to join (its
/// own ledger entry, the co-signature and its device key) uses [`fresh_session`].
pub(crate) fn fresh(s: &AppState, c: &Caller) -> Result<(), ApiError> {
    if c.via == "pairing" {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    fresh_session(s, c)
}

/// A session made in the last few minutes by the password, a passkey, or another device's
/// approval: enough for a new phone to finish joining, never for account changes.
pub(crate) fn fresh_session(s: &AppState, c: &Caller) -> Result<(), ApiError> {
    // A session made with a device key proves the phone, not the person: whoever holds the
    // unlocked phone can make one. What needs a fresh login keeps needing the password or a
    // passkey, however new the session is.
    if c.via == "device" {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    let age = (now_ms() as i64).saturating_sub(c.login_ms);
    if age as u64 > s.config.fresh_login_ms {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in again to change the password",
        ));
    }
    Ok(())
}

#[derive(Deserialize)]
struct PasswordStart {
    message: String,
}

async fn password_start(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<PasswordStart>,
) -> ApiResult<Msg> {
    let c = authenticate(&s, &headers)?;
    fresh(&s, &c)?;
    let out = server::register_start(&s.setup, c.username.as_bytes(), &decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    Ok(Json(Msg {
        message: B64.encode(out),
    }))
}

#[derive(Deserialize)]
struct PasswordFinish {
    message: String,
    /// The same master key wrapped under the new password.
    key_bundle: String,
}

async fn password_finish(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<PasswordFinish>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    fresh(&s, &c)?;
    let file = server::register_finish(&decode(&req.message)?)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    let bundle = decode(&req.key_bundle)?;
    if bundle.is_empty() || bundle.len() > MAX_BUNDLE {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad bundle size"));
    }
    let mut db = lock(&s.db);
    db.replace_credentials(&c.account_id, &file, &bundle, None)?;
    // Other devices sign in again with the new password; this one stays signed in. Their device
    // keys stop working too: a phone someone added with the old password must not sign back in
    // with its own key. Passkeys went with the old password (`replace_credentials`).
    db.end_sessions(&c.account_id, Some(&c.token_hash))?;
    db.untrust_devices(&c.account_id, c.device.as_deref())?;
    Ok(StatusCode::NO_CONTENT)
}

/// Ends this session on the server, so a copy of the token is useless after signing out.
async fn logout(State(s): State<Shared>, headers: HeaderMap) -> Result<StatusCode, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let db = lock(&s.db);
    db.end_session(&c.token_hash)?;
    // The phone signs itself out: its device key no longer opens a session here either.
    if let Some(fp) = &c.device {
        db.0.execute(
            "DELETE FROM device_trust WHERE account_id = ?1 AND device_fp = ?2",
            rusqlite::params![c.account_id, fp],
        )?;
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn get_bundle(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Bundle> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let bytes = lock(&s.db)
        .key_bundle(&c.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no key bundle yet"))?;
    Ok(Json(Bundle {
        bundle: B64.encode(bytes),
    }))
}
