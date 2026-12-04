//! **Signing in with a device key** (docs/design-collective.md, section 5; plan-to-launch D1).
//!
//! A phone that is one of the account's devices in the ledger gets a session without the
//! password: the node sends a random challenge, the phone signs it with its device key, and the
//! node checks the signature against the account's devices in the ledger. The signature names
//! this node (`waypoint_core::device_login`), so it is good here and nowhere else.
//!
//! What such a session may do: everything an ordinary session may, **except** what needs a fresh
//! login (changing the password, approving a new device, deleting the account, a co-signature
//! for a reset). A device key proves the phone, not the person: whoever holds an unlocked phone
//! can use it. Those steps keep asking for the password or a passkey (`routes::fresh`).
//!
//! The session ends when the device is removed in the ledger, or the account is reset.
//!
//! A password change or recovery stops every other device signing in this way (a phone someone
//! added with a stolen password must not sign back in with its own key). Each signs in with the
//! new password once, then proves its key (`/v1/auth/device/trust`), and may use it again.
//!
//! Starting a sign-in reads nothing: the answer is the same whether or not the account or the
//! device exists. Every failure when finishing is the same 401.

use crate::routes::{
    authenticate, decode, decode_signature, random_hex, token_hash, ApiError, ApiResult, Shared,
    LOGIN_WINDOW_MS, MAX_PENDING, SESSION_MS,
};
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::OptionalExtension;
use serde::{Deserialize, Serialize};
use waypoint_core::account_log::Fingerprint;
use waypoint_core::device_login::{self, CHALLENGE_LEN};

/// The largest request body here: an account ID and a fingerprint, or one signature.
const MAX_BODY: usize = 16 * 1024;
const MAX_ACCOUNT_ID: usize = 64;

/// A device sign-in waiting for its signature.
pub(crate) struct PendingDeviceLogin {
    pub account_id: String,
    pub device: Fingerprint,
    pub challenge: [u8; CHALLENGE_LEN],
    pub created_ms: u64,
}

pub(crate) fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/auth/device/start", post(start))
        .route("/v1/auth/device/finish", post(finish))
        .route("/v1/auth/device/trust", post(trust))
        .layer(DefaultBodyLimit::max(MAX_BODY))
}

#[derive(Deserialize)]
struct Start {
    account_id: String,
    /// The device key's fingerprint.
    device: String,
}

#[derive(Serialize)]
struct Offer {
    login_id: String,
    challenge: String,
}

async fn start(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    Json(req): Json<Start>,
) -> ApiResult<Offer> {
    crate::ratelimit::costly(
        &s,
        addr.as_ref().map(|a| &a.0),
        "device-start",
        crate::ratelimit::SIGN_IN_STARTS_PER_HOUR,
    )?;
    let bad = || ApiError::new(StatusCode::BAD_REQUEST, "bad message");
    if req.account_id.is_empty() || req.account_id.len() > MAX_ACCOUNT_ID || req.device.len() > 64 {
        return Err(bad());
    }
    let device: Fingerprint = decode(&req.device)?.try_into().map_err(|_| bad())?;
    let mut challenge = [0u8; CHALLENGE_LEN];
    getrandom::fill(&mut challenge).map_err(|_| ApiError::internal())?;
    let login_id = random_hex(16)?;
    let now = now_ms();
    let mut pending = lock(&s.device_logins);
    pending.retain(|_, p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS);
    if pending.len() >= MAX_PENDING {
        return Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "busy, try again",
        ));
    }
    pending.insert(
        login_id.clone(),
        PendingDeviceLogin {
            account_id: req.account_id,
            device,
            challenge,
            created_ms: now,
        },
    );
    Ok(Json(Offer {
        login_id,
        challenge: B64.encode(challenge),
    }))
}

#[derive(Deserialize)]
struct Done {
    login_id: String,
    signature: String,
    /// What the person sees in the device list ("Pixel 8"). Optional.
    #[serde(default)]
    device_name: String,
}

#[derive(Serialize)]
struct Session {
    session_token: String,
    account_id: String,
    expires_ms: u64,
    /// The account is suspended: an appeal-only session (docs/api/suspended-session.md).
    suspended: bool,
}

async fn finish(State(s): State<Shared>, Json(req): Json<Done>) -> ApiResult<Session> {
    let failed = || ApiError::new(StatusCode::UNAUTHORIZED, "sign-in failed");
    let now = now_ms();
    // One try per challenge: it is gone whether or not the signature is good.
    let p = lock(&s.device_logins)
        .remove(&req.login_id)
        .filter(|p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS)
        .ok_or_else(failed)?;
    let signature = decode_signature(&req.signature).map_err(|_| failed())?;
    let node = s.server_key.public().fingerprint();
    let token = random_hex(32)?;
    let expires = now + SESSION_MS;
    let db = lock(&s.db);
    let state = crate::ledger::state_of(&db, &p.account_id)?.ok_or_else(failed)?;
    device_login::verify(&state, &p.device, &node, &p.challenge, &signature)
        .map_err(|_| failed())?;
    // The ledger outlives an account removed from this node; the session needs the account.
    let exists =
        db.0.query_row(
            "SELECT 1 FROM accounts WHERE account_id = ?1",
            [&p.account_id],
            |_| Ok(()),
        )
        .optional()?
        .is_some();
    // And the device must not have been put out by a password change since it joined.
    if !exists || !db.device_trusted(&p.account_id, &p.device)? {
        return Err(failed());
    }
    // A suspended account still signs in, to an appeal-only session (safety review M6).
    let suspended = db.is_suspended(&p.account_id)?;
    db.purge_expired(now as i64)?;
    db.put_session(
        &token_hash(&token),
        &p.account_id,
        now as i64,
        expires as i64,
        &crate::devices::clean_name(&req.device_name),
        "device",
        Some(&p.device),
    )?;
    Ok(Json(Session {
        session_token: token,
        account_id: p.account_id,
        expires_ms: expires,
        suspended,
    }))
}

#[derive(Deserialize)]
struct Trust {
    login_id: String,
    signature: String,
}

/// After a password change or recovery: a phone that has just signed in with the password (or a
/// passkey) proves its device key, answering a challenge from `/v1/auth/device/start`, and may
/// sign in with that key again. The session then belongs to that device.
async fn trust(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Trust>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    // A phone just approved by QR code proves its own key here, as one that signed in with the
    // password does.
    crate::routes::fresh_session(&s, &c)?;
    let failed = || ApiError::new(StatusCode::UNAUTHORIZED, "sign-in failed");
    let now = now_ms();
    let p = lock(&s.device_logins)
        .remove(&req.login_id)
        .filter(|p| now.saturating_sub(p.created_ms) < LOGIN_WINDOW_MS)
        .ok_or_else(failed)?;
    if p.account_id != c.account_id {
        return Err(failed());
    }
    // One session belongs to one phone.
    if c.device.as_deref().is_some_and(|d| d != &p.device[..]) {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "this sign-in belongs to another device",
        ));
    }
    let signature = decode_signature(&req.signature).map_err(|_| failed())?;
    let node = s.server_key.public().fingerprint();
    let db = lock(&s.db);
    let state = crate::ledger::state_of(&db, &p.account_id)?.ok_or_else(failed)?;
    device_login::verify(&state, &p.device, &node, &p.challenge, &signature)
        .map_err(|_| failed())?;
    db.trust_device(&p.account_id, &p.device)?;
    db.0.execute(
        "UPDATE sessions SET device_fp = ?2 WHERE token_hash = ?1",
        rusqlite::params![c.token_hash, &p.device[..]],
    )?;
    Ok(StatusCode::NO_CONTENT)
}
