//! Devices and adding a device without the password (docs/api/account-protocol.md, "Device
//! authorisation"). The server relays the new device's public keys and the approval, which is
//! sealed to the new device and which the server cannot open. It also issues the new device's
//! session once a signed-in device has approved it.

use crate::routes::{authenticate, decode, fresh, ApiError, ApiResult, Shared};
use crate::{lock, now_ms, PendingPairing};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use waypoint_core::pairing::PUBLIC_LEN;

/// Pairings waiting at once, across everyone. Starting one needs no account, so the number is
/// capped to keep a flood from filling memory.
const MAX_PAIRINGS: usize = 2_000;
const MAX_NAME: usize = 40;
const EPH_LEN: usize = 32;
const PQ_CT_LEN: usize = 1088;
const MAX_SEALED: usize = 256;
const SESSION_MS: u64 = 30 * 24 * 3600 * 1000;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/devices", get(list))
        .route("/v1/devices/{id}", delete(revoke))
        .route("/v1/pair/start", post(start))
        .route("/v1/pair/{id}", get(inspect))
        .route("/v1/pair/{id}/approve", post(approve))
        .route("/v1/pair/{id}/deny", post(deny))
        .route("/v1/pair/{id}/result", get(result))
}

/// A device name as the person sees it: trimmed, no control characters, at most 40 characters.
pub fn clean_name(raw: &str) -> String {
    // No control, invisible or direction-flipping characters (the same rule as names).
    let s: String = raw
        .chars()
        .filter(|c| !c.is_control() && !crate::profiles::invisible(*c))
        .collect();
    let s: String = s.trim().chars().take(MAX_NAME).collect();
    if s.is_empty() {
        "Unnamed device".into()
    } else {
        s
    }
}

fn random_hex(n: usize) -> Result<String, ApiError> {
    let mut b = vec![0u8; n];
    getrandom::fill(&mut b)
        .map_err(|_| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "server error"))?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

fn hash(s: &str) -> Vec<u8> {
    Sha256::digest(s.as_bytes()).to_vec()
}

/// Compares in constant time.
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

fn valid_pair_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such pairing")
}

// ---- devices ----

#[derive(Serialize)]
struct DeviceItem {
    id: String,
    name: String,
    created_ms: i64,
    last_seen_ms: i64,
    current: bool,
    /// The device key's fingerprint (base64), so the phone can find it in the ledger. Absent for
    /// a session no key is known for.
    #[serde(skip_serializing_if = "Option::is_none")]
    device: Option<String>,
}

#[derive(Serialize)]
struct Devices {
    devices: Vec<DeviceItem>,
}

async fn list(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Devices> {
    let c = authenticate(&s, &headers)?;
    let current = hex(&c.token_hash[..16]);
    let rows = lock(&s.db).devices(&c.account_id)?;
    Ok(Json(Devices {
        devices: rows
            .into_iter()
            .map(|d| DeviceItem {
                current: d.id == current,
                id: d.id,
                name: d.name,
                created_ms: d.created_ms,
                last_seen_ms: d.last_seen_ms,
                device: d.device_fp.map(|f| B64.encode(f)),
            })
            .collect(),
    }))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Signs a device out. Its session ends, so it needs the password (or a new pairing) to return.
async fn revoke(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_pair_id(&id) {
        return Err(not_found());
    }
    if lock(&s.db).delete_device(&c.account_id, &id)? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(not_found())
    }
}

// ---- pairing ----

#[derive(Deserialize)]
struct Start {
    device_name: String,
    /// The new device's public keys (base64): X25519 then ML-KEM-768.
    bundle: String,
}

#[derive(Serialize)]
struct Started {
    pair_id: String,
    /// Kept by the new device; needed to collect the answer. Never shown in the QR code.
    poll_token: String,
    expires_ms: u64,
}

async fn start(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    Json(req): Json<Start>,
) -> ApiResult<Started> {
    // Anyone may start one (it is how a new phone signs in), so each address may start only so
    // many an hour and cannot fill the list of waiting pairings for everyone else.
    crate::ratelimit::costly(
        &s,
        addr.as_ref().map(|a| &a.0),
        "pairings",
        s.config.pairings_per_hour,
    )?;
    let bundle = decode(&req.bundle)?;
    if bundle.len() != PUBLIC_LEN {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad keys"));
    }
    let now = now_ms();
    let pair_id = random_hex(16)?;
    let poll_token = random_hex(32)?;
    let expires = now + s.config.pairing_ms;
    {
        let mut map = lock(&s.pairings);
        map.retain(|_, p| p.expires_ms > now);
        if map.len() >= MAX_PAIRINGS {
            return Err(ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "busy, try again",
            ));
        }
        map.insert(
            pair_id.clone(),
            PendingPairing {
                device_name: clean_name(&req.device_name),
                bundle,
                poll_hash: hash(&poll_token),
                expires_ms: expires,
                outcome: None,
            },
        );
    }
    Ok(Json(Started {
        pair_id,
        poll_token,
        expires_ms: expires,
    }))
}

#[derive(Serialize)]
struct Inspected {
    device_name: String,
    bundle: String,
    expires_ms: u64,
}

/// What a signed-in device sees after scanning the new device's QR code.
async fn inspect(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Inspected> {
    authenticate(&s, &headers)?;
    let now = now_ms();
    let map = lock(&s.pairings);
    let p = map
        .get(&id)
        .filter(|p| p.expires_ms > now && p.outcome.is_none())
        .ok_or_else(not_found)?;
    Ok(Json(Inspected {
        device_name: p.device_name.clone(),
        bundle: B64.encode(&p.bundle),
        expires_ms: p.expires_ms,
    }))
}

#[derive(Deserialize)]
struct Approve {
    eph_pub: String,
    pq_ct: String,
    sealed: String,
}

/// A signed-in device approves the new one. Needs a login in the last few minutes, so a stolen
/// session alone cannot add a device that then holds the master key.
async fn approve(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Approve>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    fresh(&s, &c)?;
    // Approving another phone needs the password or a passkey on this one: a phone that was
    // itself just approved by QR code cannot pass the approval on.
    if c.via == "pairing" {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    let eph = decode(&req.eph_pub)?;
    let ct = decode(&req.pq_ct)?;
    let sealed = decode(&req.sealed)?;
    if eph.len() != EPH_LEN
        || ct.len() != PQ_CT_LEN
        || sealed.is_empty()
        || sealed.len() > MAX_SEALED
    {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad approval"));
    }
    let now = now_ms();
    // Check the pairing exists and is waiting before making a session for it.
    let name = {
        let map = lock(&s.pairings);
        map.get(&id)
            .filter(|p| p.expires_ms > now && p.outcome.is_none())
            .map(|p| p.device_name.clone())
            .ok_or_else(not_found)?
    };
    let token = random_hex(32)?;
    let expires = now + SESSION_MS;
    lock(&s.db).put_session(
        &hash(&token),
        &c.account_id,
        now as i64,
        expires as i64,
        &name,
        "pairing",
        None,
    )?;
    let mut map = lock(&s.pairings);
    let p = map
        .get_mut(&id)
        .filter(|p| p.outcome.is_none())
        .ok_or_else(not_found)?;
    p.outcome = Some(crate::PairOutcome::Approved {
        account_id: c.account_id,
        username: c.username,
        session_token: token,
        session_expires_ms: expires,
        eph_pub: eph,
        pq_ct: ct,
        sealed,
    });
    Ok(StatusCode::NO_CONTENT)
}

async fn deny(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    authenticate(&s, &headers)?;
    let now = now_ms();
    let mut map = lock(&s.pairings);
    let p = map
        .get_mut(&id)
        .filter(|p| p.expires_ms > now && p.outcome.is_none())
        .ok_or_else(not_found)?;
    p.outcome = Some(crate::PairOutcome::Denied);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Outcome {
    status: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    account_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    username: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    session_token: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    eph_pub: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pq_ct: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    sealed: Option<String>,
}

impl Outcome {
    fn status(status: &'static str) -> Self {
        Outcome {
            status,
            account_id: None,
            username: None,
            session_token: None,
            expires_ms: None,
            eph_pub: None,
            pq_ct: None,
            sealed: None,
        }
    }
}

/// The new device collects the answer with the poll token it kept. An answer is handed over once.
async fn result(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Outcome> {
    let token = headers
        .get("x-pair-token")
        .and_then(|v| v.to_str().ok())
        .ok_or_else(not_found)?;
    let now = now_ms();
    let mut map = lock(&s.pairings);
    map.retain(|_, p| p.expires_ms > now);
    // Unknown, expired and wrong-token all answer the same.
    let p = map
        .get(&id)
        .filter(|p| same(&p.poll_hash, &hash(token)))
        .ok_or_else(not_found)?;
    // 0 waiting, 1 denied, 2 approved. Read first so the map can be changed below.
    let state = match &p.outcome {
        None => 0,
        Some(crate::PairOutcome::Denied) => 1,
        Some(crate::PairOutcome::Approved { .. }) => 2,
    };
    match state {
        0 => Ok(Json(Outcome::status("pending"))),
        1 => {
            map.remove(&id);
            Ok(Json(Outcome::status("denied")))
        }
        _ => {
            let Some(PendingPairing {
                outcome:
                    Some(crate::PairOutcome::Approved {
                        account_id,
                        username,
                        session_token,
                        session_expires_ms,
                        eph_pub,
                        pq_ct,
                        sealed,
                    }),
                ..
            }) = map.remove(&id)
            else {
                return Err(not_found());
            };
            Ok(Json(Outcome {
                status: "approved",
                account_id: Some(account_id),
                username: Some(username),
                session_token: Some(session_token),
                expires_ms: Some(session_expires_ms),
                eph_pub: Some(B64.encode(eph_pub)),
                pq_ct: Some(B64.encode(pq_ct)),
                sealed: Some(B64.encode(sealed)),
            }))
        }
    }
}

// ---- account deletion ----

/// Deletes the account and everything stored for it. Needs a login in the last few minutes.
pub async fn delete_account(
    State(s): State<Shared>,
    headers: HeaderMap,
) -> Result<StatusCode, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    fresh(&s, &c)?;
    {
        let mut ledger = lock(&s.ledger);
        let db = lock(&s.db);
        end_account(&s, &mut ledger, &db, &c.account_id)?;
    }
    // Noted so that restoring an older backup deletes it again. The account is gone either way,
    // so a failure here is said in the log and does not fail the request. The database is let go
    // first: the list has a lock of its own, which another program may be holding.
    if let Err(e) = crate::deletions::note(&s.config, &c.account_id, crate::now_ms()) {
        eprintln!("waypoint-server: a deletion was not noted for restores: {e}");
    }
    Ok(StatusCode::NO_CONTENT)
}

/// For a restore: deletes an account that had been deleted before (deletions.rs).
pub(crate) fn remove_account(s: &crate::AppState, account_id: &str) -> Result<(), ApiError> {
    let mut ledger = lock(&s.ledger);
    let db = lock(&s.db);
    end_account(s, &mut ledger, &db, account_id)
}

fn end_account(
    s: &crate::AppState,
    ledger: &mut crate::ledger::Ledger,
    db: &crate::db::Db,
    account_id: &str,
) -> Result<(), ApiError> {
    // The ledger first: a Delete entry signed by this node closes the account's chain and frees
    // its name. If the account then fails to go, asking again finishes the job.
    let nodes = crate::ledger::standalone_nodes(&s.server_key, s.config.public_url.as_deref());
    crate::ledger::record_deletion(ledger, db, &s.server_key, &nodes, account_id)?;
    db.delete_account(account_id)?;
    Ok(())
}
