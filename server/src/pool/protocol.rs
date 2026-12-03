//! The core's side of the storage node protocol (ADR 0035). Only when `WAYPOINT_POOL=on` with a
//! backup key, and not in a cluster; otherwise every address here answers 404.
//!
//! - `POST /v1/pool/join`: anyone may ask to join, signed with the key they offer. It records the
//!   node as waiting (or says what was decided). It gives nothing and gets nothing. New keys are
//!   limited per address.
//! - `POST /v1/pool/poll`, `GET /v1/pool/piece/{id}`, `POST /v1/pool/answer`,
//!   `POST /v1/pool/dropped`: only a node that joined, signed with its own key; orders, pieces and
//!   answers are only ever its own. Only approved nodes get copies and checks; a blocked node gets
//!   only drop orders. While recovering from a restore, no orders at all.

use std::collections::HashMap;
use std::sync::Mutex;

use axum::body::Bytes;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Extension, Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use waypoint_core::identity::{fingerprint_hex, Identity, PublicIdentity};

use super::wire::{
    self, Answer, Dropped, Join, Joined, Kind, Order, Poll, RecoveryKey, SignedOrder, Work,
};
use super::{audit, store, work};
use crate::ratelimit::ClientAddr;
use crate::routes::{ApiError, Shared};
use crate::{lock, now_ms};

/// A held copy is checked again after this long.
pub const CHECK_EVERY_MS: i64 = 24 * 3_600_000;
/// A node asked this many times about a copy without answering loses it.
pub const MOST_ASKS: u32 = 3;
/// A part is given out this many times at most before it is given up.
pub const MOST_SERVES: i64 = 3;
/// New node keys one address may bring each hour.
const NEW_NODES_PER_HOUR: u32 = 5;
/// A node with nothing to do waits this long before asking again.
const IDLE_WAIT_S: u64 = 60;
const WAITING_WAIT_S: u64 = 300;
const SMALL_BODY: usize = 16 * 1024;
const ANSWER_BODY: usize = 1 << 20;

/// The chunks asked of each (node, piece) and how many times, in memory only: a restarted core
/// asks again.
#[derive(Default)]
pub struct Asked(Mutex<Chunks>);

/// (node id, piece id) to the chunk numbers asked and the times asked.
type Chunks = HashMap<(Vec<u8>, String), (Vec<u64>, u32)>;
pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/pool/join", post(join))
        .route("/v1/pool/poll", post(poll))
        .route("/v1/pool/dropped", post(dropped))
        .layer(DefaultBodyLimit::max(SMALL_BODY))
        .merge(
            Router::new()
                .route("/v1/pool/answer", post(answer))
                .layer(DefaultBodyLimit::max(ANSWER_BODY)),
        )
        .route("/v1/pool/piece/{id}", get(piece))
}

/// Whether the pool is on: asked for, with a usable backup key, and not in a cluster (not built
/// for one yet, ADR 0035).
pub(super) fn on(s: &Shared) -> bool {
    s.config.pool && work::backup_key(&s.config).is_some() && lock(&s.cluster).is_none()
}

fn off() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "not found")
}

fn refused() -> ApiError {
    ApiError::new(
        StatusCode::UNAUTHORIZED,
        "not a node this server knows, or a bad signature",
    )
}

fn bad(msg: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, msg)
}

struct Node {
    id: Vec<u8>,
    state: String,
    counter: i64,
}

/// Checks a node's signed request: the key is `key` (when joining) or the one stored for the id
/// in the header, and the counter must go past the last one accepted.
fn authenticate(
    s: &Shared,
    headers: &HeaderMap,
    method: &str,
    path: &str,
    body: &[u8],
    key: Option<&PublicIdentity>,
) -> Result<Node, ApiError> {
    if !on(s) {
        return Err(off());
    }
    let text = |h: &str| headers.get(h).and_then(|v| v.to_str().ok()).unwrap_or("");
    let node_hex = text(wire::NODE_HEADER).to_string();
    let counter: u64 = text(wire::COUNTER_HEADER).parse().map_err(|_| refused())?;
    let signature = B64
        .decode(text(wire::SIGNATURE_HEADER))
        .map_err(|_| refused())?;
    let counter = i64::try_from(counter).map_err(|_| refused())?;
    let core = fingerprint_hex(&s.server_key.public().fingerprint());
    let db = lock(&s.db);
    let (public, state) = match key {
        Some(k) => (k.clone(), String::new()),
        None => {
            let id = unhex(&node_hex).ok_or_else(refused)?;
            let row: Option<(Vec<u8>, String)> =
                db.0.query_row(
                    "SELECT public_key, state FROM pool_nodes WHERE node_id = ?1",
                    [&id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            let (bytes, state) = row.ok_or_else(refused)?;
            (
                PublicIdentity::from_bytes(&bytes).map_err(|_| refused())?,
                state,
            )
        }
    };
    let id = public.fingerprint().to_vec();
    if fingerprint_hex(&public.fingerprint()) != node_hex {
        return Err(refused());
    }
    let message = wire::request_message(method, path, &core, counter as u64, body);
    public
        .verify(wire::REQUEST_LABEL, &message, &signature)
        .map_err(|_| refused())?;
    let last: Option<i64> =
        db.0.query_row(
            "SELECT counter FROM pool_seen WHERE node_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(last) = last.filter(|&l| counter <= l) {
        // Only now, after the signature, is the last counter told: the node jumps ahead.
        return Err(ApiError::behind(last));
    }
    // A joining node is not remembered until it is recorded, so junk leaves nothing.
    if key.is_none() {
        seen(&db, &id, counter)?;
    }
    Ok(Node { id, state, counter })
}

fn seen(db: &crate::db::Db, id: &[u8], counter: i64) -> rusqlite::Result<()> {
    db.0.execute(
        "INSERT INTO pool_seen (node_id, counter, seen_ms) VALUES (?1, ?2, ?3)
         ON CONFLICT(node_id) DO UPDATE SET counter = ?2, seen_ms = ?3",
        params![id, counter, now_ms() as i64],
    )?;
    Ok(())
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    if text.len() != 64 || !text.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    (0..32)
        .map(|i| u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok())
        .collect()
}

async fn join(
    State(s): State<Shared>,
    addr: Option<Extension<ClientAddr>>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Joined>, ApiError> {
    if !on(&s) {
        return Err(off());
    }
    let req: Join = serde_json::from_slice(&body).map_err(|_| bad("not a join request"))?;
    let key = B64
        .decode(&req.public_key)
        .ok()
        .and_then(|b| PublicIdentity::from_bytes(&b).ok())
        .ok_or_else(|| bad("that is not a node key"))?;
    let node = authenticate(&s, &headers, "POST", "/v1/pool/join", &body, Some(&key))?;
    let known: i64 = lock(&s.db).0.query_row(
        "SELECT COUNT(*) FROM pool_nodes WHERE node_id = ?1",
        [&node.id],
        |r| r.get(0),
    )?;
    if known == 0 {
        let addr = addr.as_ref().map(|Extension(a)| a);
        crate::ratelimit::costly(&s, addr, "pool-join", NEW_NODES_PER_HOUR)?;
    }
    let db = lock(&s.db);
    let asked = store::ask(
        &db,
        key.as_bytes(),
        &req.operator,
        req.offered,
        now_ms() as i64,
    )?;
    let state = match asked {
        store::Asked::Pending => "pending",
        store::Asked::Approved => "approved",
        store::Asked::Blocked => "blocked",
        store::Asked::Refused(why) => return Err(bad(why)),
    };
    seen(&db, &node.id, node.counter)?;
    Ok(Json(Joined {
        state: state.into(),
        core_key: B64.encode(s.server_key.public().as_bytes()),
        recovery: recovery_key(&s, &node.id)?,
    }))
}

/// The recovery public key for this node to pin, signed by the core for it.
fn recovery_key(s: &Shared, node: &[u8]) -> Result<RecoveryKey, ApiError> {
    let key = work::backup_key(&s.config).ok_or_else(off)?;
    let public = Identity::derived(&key, wire::RECOVERY_IDENTITY).public();
    let public = B64.encode(public.as_bytes());
    let signature = s
        .server_key
        .sign(
            wire::RECOVERY_KEY_LABEL,
            &wire::order_message(&node_hex(node), &public),
        )
        .map_err(|_| ApiError::internal())?;
    Ok(RecoveryKey {
        key: public,
        signature: B64.encode(signature),
    })
}

fn node_hex(node: &[u8]) -> String {
    node.iter().map(|b| format!("{b:02x}")).collect()
}

async fn poll(
    State(s): State<Shared>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Work>, ApiError> {
    let node = authenticate(&s, &headers, "POST", "/v1/pool/poll", &body, None)?;
    let req: Poll = serde_json::from_slice(&body).map_err(|_| bad("not a poll"))?;
    let free = i64::try_from(req.free).unwrap_or(i64::MAX);
    lock(&s.db).0.execute(
        "UPDATE pool_seen SET free = ?2 WHERE node_id = ?1",
        params![node.id, free],
    )?;
    let (orders, wait_s) = match node.state.as_str() {
        "approved" => {
            let orders = orders_for(&s, &node.id, false)?;
            let wait = if orders.is_empty() { IDLE_WAIT_S } else { 0 };
            (orders, wait)
        }
        "blocked" => (orders_for(&s, &node.id, true)?, WAITING_WAIT_S),
        _ => (Vec::new(), WAITING_WAIT_S),
    };
    Ok(Json(Work {
        state: node.state,
        orders,
        recovery: Some(recovery_key(&s, &node.id)?),
        wait_s,
    }))
}

/// What this node should do now, worked out from the records: drops first, then new copies, first
/// checks and checks that are due. A copy asked about `MOST_ASKS` times without an answer is lost.
fn orders_for(s: &Shared, node: &[u8], drops_only: bool) -> Result<Vec<SignedOrder>, ApiError> {
    let now = now_ms() as i64;
    let mut orders: Vec<(Kind, String, Vec<u64>)> = Vec::new();
    {
        let db = lock(&s.db);
        if store::in_recovery(&s.config.data_dir) {
            return Ok(Vec::new());
        }
        for piece in store::drops_for(&db, &s.config.data_dir, node, wire::MOST_ORDERS as i64)? {
            orders.push((Kind::Drop, piece, Vec::new()));
        }
        let rows: Vec<(String, Option<i64>)> = if drops_only {
            Vec::new()
        } else {
            let mut st = db.0.prepare(
                "SELECT piece_id, len FROM pool_copies
                 WHERE node_id = ?1 AND (state = 'placing' OR checked_ms IS NULL OR checked_ms <= ?2)
                 ORDER BY placed_ms, piece_id LIMIT ?3",
            )?;
            let rows = st
                .query_map(
                    params![node, now - CHECK_EVERY_MS, wire::MOST_ORDERS as i64],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )?
                .collect::<Result<_, _>>()?;
            rows
        };
        for (piece, len) in rows {
            if orders.len() >= wire::MOST_ORDERS {
                break;
            }
            let Some(len) = len else {
                orders.push((Kind::Store, piece, Vec::new()));
                continue;
            };
            match ask(s, node, &piece, len)? {
                Some(chunks) => orders.push((Kind::Check, piece, chunks)),
                None => {
                    store::lose_copy(&db, &piece, now)?;
                }
            }
        }
    }
    sign_orders(s, node, orders)
}

/// The chunks to ask about a copy: the same ones until answered (so a node cannot keep asking for
/// easier ones). None once it has been asked `MOST_ASKS` times without answering.
fn ask(s: &Shared, node: &[u8], piece: &str, len: i64) -> Result<Option<Vec<u64>>, ApiError> {
    let mut asked = lock(&s.pool_asked.0);
    let key = (node.to_vec(), piece.to_string());
    if let Some((chunks, times)) = asked.get_mut(&key) {
        if *times >= MOST_ASKS {
            asked.remove(&key);
            return Ok(None);
        }
        *times += 1;
        return Ok(Some(chunks.clone()));
    }
    let chunks =
        audit::pick(len.max(0) as u64, wire::CHUNKS_ASKED).map_err(|_| ApiError::internal())?;
    asked.insert(key, (chunks.clone(), 1));
    Ok(Some(chunks))
}

fn sign_orders(
    s: &Shared,
    node: &[u8],
    orders: Vec<(Kind, String, Vec<u64>)>,
) -> Result<Vec<SignedOrder>, ApiError> {
    let node_hex = node_hex(node);
    orders
        .into_iter()
        .map(|(kind, piece, chunks)| {
            // A single core today: its term is 0 until the pool works in a cluster.
            let order = Order {
                kind,
                piece,
                chunks,
                term: 0,
            };
            let order = serde_json::to_string(&order).map_err(|_| ApiError::internal())?;
            let signature = s
                .server_key
                .sign(wire::ORDER_LABEL, &wire::order_message(&node_hex, &order))
                .map_err(|_| ApiError::internal())?;
            Ok(SignedOrder {
                order,
                signature: B64.encode(signature),
            })
        })
        .collect()
}

/// A part this node is to keep. Its root and length are recorded as served, so the first check is
/// against what was given.
async fn piece(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Response, ApiError> {
    let path = format!("/v1/pool/piece/{id}");
    let node = authenticate(&s, &headers, "GET", &path, &[], None)?;
    if node.state != "approved" || !wire::valid_piece_id(&id) {
        return Err(off());
    }
    let (name, part) = take_part(&s, &id, &node.id)?;
    let file = work::part_path(&s.config.data_dir, &name, part);
    // Reading and hashing 8 MB: not on the threads that serve requests.
    let read = tokio::task::spawn_blocking(move || {
        let bytes = std::fs::read(file)?;
        let root = audit::root(&bytes);
        Ok::<_, std::io::Error>((bytes, root))
    })
    .await
    .map_err(|_| ApiError::internal())?;
    let Ok((bytes, root)) = read else {
        store::lose_copy(&lock(&s.db), &id, now_ms() as i64)?;
        return Err(off());
    };
    lock(&s.db).0.execute(
        "UPDATE pool_copies SET root = ?3, len = ?4
         WHERE piece_id = ?1 AND node_id = ?2 AND state = 'placing'",
        params![id, node.id, &root[..], bytes.len() as i64],
    )?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response())
}

/// Which part the copy `id` of this node is, counted as one more time given out. The count is
/// taken here, before the work, so requests made together cannot all pass the limit.
fn take_part(s: &Shared, id: &str, node: &[u8]) -> Result<(String, u32), ApiError> {
    let db = lock(&s.db);
    let found: Option<(String, u32, i64)> =
        db.0.query_row(
            "SELECT name, part, served FROM pool_copies
             WHERE piece_id = ?1 AND node_id = ?2 AND state = 'placing'",
            params![id, node],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let (name, part, served) = found.ok_or_else(off)?;
    if served >= MOST_SERVES {
        store::lose_copy(&db, id, now_ms() as i64)?;
        return Err(off());
    }
    db.0.execute(
        "UPDATE pool_copies SET served = served + 1 WHERE piece_id = ?1",
        [id],
    )?;
    Ok((name, part))
}

async fn answer(
    State(s): State<Shared>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<StatusCode, ApiError> {
    let node = authenticate(&s, &headers, "POST", "/v1/pool/answer", &body, None)?;
    let req: Answer = serde_json::from_slice(&body).map_err(|_| bad("not an answer"))?;
    let (asked, _) = lock(&s.pool_asked.0)
        .remove(&(node.id.clone(), req.piece.clone()))
        .ok_or_else(|| {
            ApiError::new(
                StatusCode::CONFLICT,
                "nothing was asked about that piece; ask again",
            )
        })?;
    let copy: Option<(Vec<u8>, i64)> = lock(&s.db)
        .0
        .query_row(
            "SELECT root, len FROM pool_copies WHERE piece_id = ?1 AND node_id = ?2 AND root IS NOT NULL",
            params![req.piece, node.id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let (root, len) = copy.ok_or_else(off)?;
    let root: [u8; 32] = root.try_into().map_err(|_| ApiError::internal())?;
    let right = req.proofs.len() == asked.len()
        && asked.iter().zip(&req.proofs).all(|(&index, p)| {
            p.index == index
                && proof_of(p)
                    .is_some_and(|proof| audit::check(&root, len.max(0) as u64, index, &proof))
        });
    let db = lock(&s.db);
    if right {
        store::copy_checked(&db, &req.piece, &node.id, now_ms() as i64)?;
        Ok(StatusCode::NO_CONTENT)
    } else {
        store::lose_copy(&db, &req.piece, now_ms() as i64)?;
        Err(ApiError::new(
            StatusCode::UNPROCESSABLE_ENTITY,
            "the check failed",
        ))
    }
}

fn proof_of(p: &wire::ChunkProof) -> Option<audit::Proof> {
    let chunk = B64.decode(&p.chunk).ok()?;
    let path = p
        .path
        .iter()
        .map(|h| {
            B64.decode(h)
                .ok()
                .and_then(|b| <[u8; 32]>::try_from(b).ok())
        })
        .collect::<Option<Vec<_>>>()?;
    Some(audit::Proof { chunk, path })
}

async fn dropped(
    State(s): State<Shared>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<StatusCode, ApiError> {
    let node = authenticate(&s, &headers, "POST", "/v1/pool/dropped", &body, None)?;
    let req: Dropped = serde_json::from_slice(&body).map_err(|_| bad("not a list of pieces"))?;
    if req.pieces.len() > 2 * wire::MOST_ORDERS {
        return Err(bad("too many pieces at once"));
    }
    let db = lock(&s.db);
    for piece in &req.pieces {
        store::dropped(&db, &node.id, piece)?;
    }
    Ok(StatusCode::NO_CONTENT)
}
