//! Getting the server back from the storage nodes (ADR 0035). On a new computer at the same
//! address, with the backup key, `waypoint-server pool recover <folder>` runs this small server in
//! place of Waypoint. It has only the recovery identity, which the nodes pinned when they joined:
//! they tell it which parts they hold and send the ones it asks for, and do nothing else for it.
//! The newest copy whose every part has arrived is opened into the folder, for `restore`; one
//! that does not make a whole backup is passed over for the next newest. Newest means made last,
//! as the names order them, whatever the clock said.
//!
//! - `GET /v1/manifest`, `GET /v1/health`: anyone.
//! - `POST /v1/pool/recover/held`, `POST /v1/pool/recover/part/{id}`: anyone, because the new
//!   computer knows no node. Nothing is trusted: a part is kept only if it opens with the backup
//!   key, as the part its label says. Only so many requests are read at once.

use std::collections::{BTreeMap, HashSet};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::Bytes;
use axum::extract::{Path as UrlPath, Request, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use tokio::sync::{Semaphore, SemaphorePermit};
use waypoint_core::crypto::SecretKey;
use waypoint_core::identity::{fingerprint_hex, Identity};
use zeroize::Zeroizing;

use super::part::{self, Label, PART_BYTES, PIECE_MOST};
use super::wire::{self, Head, Held, Kind, Order, SignedOrder, Work};
use crate::lock;
use crate::ops::{DB_FILE, NAME_KEY_FILE, SECRET_FILE, SERVER_KEY_FILE};
use crate::routes::ApiError;

/// A node with more parts to send is asked again this soon.
const AGAIN_S: u64 = 1;
const HELD_BODY: usize = 8 << 20;
/// Parts are kept here, under the folder, until a whole copy is in.
const PARTS: &str = ".parts";
/// A copy is opened here, and moved into the folder only once it is a whole backup.
const OPENING: &str = ".opening";
/// Requests read at once, and how long one may take to arrive.
const AT_ONCE: usize = 16;
const BODY_TIME: Duration = Duration::from_secs(300);
/// The most piece ids remembered as not opening.
const MOST_REFUSED: usize = 10_000;
/// The wait before opening the same copy again, when the trouble was on this computer.
const TRY_AGAIN: Duration = Duration::from_secs(30);

/// What the nodes have brought so far.
#[derive(Default)]
struct Seen {
    /// Copies of which at least one part has arrived and opened, and how many parts each has.
    copies: BTreeMap<String, u32>,
    /// Copies that arrived whole and did not make a backup.
    bad: HashSet<String>,
    /// Pieces that did not open: not asked for again.
    refused: HashSet<String>,
}

pub struct Recovery {
    key: Zeroizing<[u8; 32]>,
    identity: Identity,
    folder: PathBuf,
    seen: Mutex<Seen>,
    /// Held while the folder is written to: true once the backup is in it, when nothing more is
    /// kept.
    done: Mutex<bool>,
    turns: Semaphore,
}

/// The copies an earlier try left parts of.
fn left_before(parts: &Path) -> BTreeMap<String, u32> {
    let mut out = BTreeMap::new();
    let Ok(copies) = std::fs::read_dir(parts) else {
        return out;
    };
    for copy in copies.flatten() {
        let Ok(files) = std::fs::read_dir(copy.path()) else {
            continue;
        };
        for file in files.flatten() {
            let Some(label) = label_of(&file.path()) else {
                continue;
            };
            if copy.file_name() == label.name.as_str()
                && file.file_name() == label.part.to_string().as_str()
            {
                out.insert(label.name, label.parts);
            }
        }
    }
    out
}

fn label_of(path: &Path) -> Option<Label> {
    let mut head = Vec::new();
    std::fs::File::open(path)
        .ok()?
        .take(part::HEAD_MOST as u64)
        .read_to_end(&mut head)
        .ok()?;
    part::read_label(&head).map(|(label, _)| label)
}

impl Recovery {
    /// Recovery into `folder`, which must be new or empty, or hold only what an earlier try left.
    pub fn new(key_hex: &str, folder: &Path) -> Result<Arc<Recovery>, String> {
        let key = crate::offsite::parse_key(key_hex)?;
        // A try that stopped while moving the backup into place left some of its files beside
        // the parts: they are written over.
        let unfinished = folder.join(PARTS).is_dir();
        let ours = |name: std::ffi::OsString| {
            let backup = [
                DB_FILE,
                SECRET_FILE,
                SERVER_KEY_FILE,
                NAME_KEY_FILE,
                crate::deletions::FILE,
            ];
            name == PARTS || name == OPENING || unfinished && backup.iter().any(|f| name == *f)
        };
        if let Ok(entries) = std::fs::read_dir(folder) {
            if entries.flatten().any(|e| !ours(e.file_name())) {
                return Err(format!(
                    "{} is not empty; choose a new folder",
                    folder.display()
                ));
            }
        }
        // A half-opened copy from a try that was stopped is not trusted.
        let _ = std::fs::remove_dir_all(folder.join(OPENING));
        let parts = folder.join(PARTS);
        std::fs::create_dir_all(&parts)
            .map_err(|e| format!("cannot make {}: {e}", folder.display()))?;
        let identity = Identity::derived(&key, wire::RECOVERY_IDENTITY);
        let seen = Seen {
            copies: left_before(&parts),
            ..Seen::default()
        };
        Ok(Arc::new(Recovery {
            key,
            identity,
            folder: folder.to_path_buf(),
            seen: Mutex::new(seen),
            done: Mutex::new(false),
            turns: Semaphore::new(AT_ONCE),
        }))
    }

    pub fn router(self: &Arc<Self>) -> Router {
        Router::new()
            .route("/v1/health", get(|| async { "ok" }))
            .route("/v1/manifest", get(manifest))
            .route("/v1/pool/recover/held", post(held))
            .route("/v1/pool/recover/part/{id}", post(receive))
            .with_state(self.clone())
    }

    fn path(&self, name: &str, part: u32) -> PathBuf {
        self.folder.join(PARTS).join(name).join(part.to_string())
    }

    fn complete(&self, name: &str, parts: u32) -> bool {
        parts > 0 && (0..parts).all(|i| self.path(name, i).is_file())
    }

    /// The newest copy whose every part is here.
    pub fn best(&self) -> Option<String> {
        let seen = lock(&self.seen);
        seen.copies
            .iter()
            .rev()
            .find(|(name, &parts)| !seen.bad.contains(*name) && self.complete(name, parts))
            .map(|(name, _)| name.clone())
    }

    /// The newest copy a part has arrived of, complete or not.
    pub fn newest_arriving(&self) -> Option<String> {
        let seen = lock(&self.seen);
        seen.copies
            .keys()
            .rev()
            .find(|name| !seen.bad.contains(*name))
            .cloned()
    }

    /// Opens the copy `name` into the folder, if it is a whole backup. A part that does not open
    /// is thrown away (it will be asked for again); a copy that opens but is no backup is passed
    /// over from now on.
    pub fn assemble(&self, name: &str) -> Result<(), String> {
        // Nodes may still be sending: their parts wait until this is over.
        let mut done = lock(&self.done);
        let parts = lock(&self.seen).copies.get(name).copied().unwrap_or(0);
        if !self.complete(name, parts) {
            return Err(format!("{name} is not all here"));
        }
        let key = SecretKey::from_bytes(*self.key);
        let most = (crate::offsite::MAX_BYTES / PART_BYTES) as u32;
        let mut packed = Zeroizing::new(Vec::with_capacity(parts.min(most) as usize * PART_BYTES));
        for i in 0..parts {
            let path = self.path(name, i);
            let piece = std::fs::read(&path).map_err(|e| e.to_string())?;
            let opened = part::unlock(&key, &piece)
                .filter(|(l, _)| l.name == name && l.part == i && l.parts == parts);
            let Some((_, bytes)) = opened else {
                let _ = std::fs::remove_file(&path);
                return Err(format!(
                    "part {i} of {name} does not open; asking for it again"
                ));
            };
            packed.extend(Zeroizing::new(bytes).iter());
        }
        // Only the copy's own fault passes it over, never this computer's (a full disk, say).
        let pass_over = |e: String| {
            lock(&self.seen).bad.insert(name.to_string());
            format!("{name} is not a whole backup: {e}")
        };
        crate::offsite::entries(&packed).map_err(pass_over)?;
        let opening = self.folder.join(OPENING);
        let _ = std::fs::remove_dir_all(&opening);
        if let Err(e) = crate::offsite::unpack(&packed, &opening) {
            let _ = std::fs::remove_dir_all(&opening);
            return Err(format!("{name} could not be written out: {e}"));
        }
        if let Err(e) = crate::ops::verify_backup(&opening) {
            let _ = std::fs::remove_dir_all(&opening);
            return Err(pass_over(e));
        }
        let moved = std::fs::read_dir(&opening).and_then(|entries| {
            for e in entries.flatten() {
                std::fs::rename(e.path(), self.folder.join(e.file_name()))?;
            }
            Ok(())
        });
        moved.map_err(|e| format!("cannot move the backup into the folder: {e}"))?;
        // The backup is in place; leftovers are only locked parts and an empty folder.
        let _ = std::fs::remove_dir_all(&opening);
        let _ = std::fs::remove_dir_all(self.folder.join(PARTS));
        *done = true;
        Ok(())
    }

    /// The orders to send the parts this node holds that are still missing, newest copies first.
    fn wanted(&self, node: &str, heads: &[Head]) -> Result<Vec<SignedOrder>, ApiError> {
        let mut labels = Vec::new();
        for h in heads {
            let Some(label) = B64
                .decode(&h.head)
                .ok()
                .and_then(|b| part::read_label(&b).map(|(l, _)| l))
            else {
                continue;
            };
            if wire::valid_piece_id(&h.piece) {
                labels.push((label, h.piece.clone()));
            }
        }
        labels.sort_by(|a, b| b.0.name.cmp(&a.0.name).then(a.0.part.cmp(&b.0.part)));
        // Nothing older than a copy already whole.
        let whole = self.best();
        let seen = lock(&self.seen);
        let mut orders = Vec::new();
        let mut asked = HashSet::new();
        for (label, piece) in labels {
            if orders.len() >= wire::MOST_ORDERS {
                break;
            }
            if seen.bad.contains(&label.name)
                || seen.refused.contains(&piece)
                || whole.as_ref().is_some_and(|w| label.name < *w)
                || self.path(&label.name, label.part).is_file()
                || !asked.insert((label.name.clone(), label.part))
            {
                continue;
            }
            let order = Order {
                kind: Kind::Send,
                piece,
                chunks: Vec::new(),
                term: 0,
            };
            let order = serde_json::to_string(&order).map_err(|_| ApiError::internal())?;
            let signature = self
                .identity
                .sign(wire::ORDER_LABEL, &wire::order_message(node, &order))
                .map_err(|_| ApiError::internal())?;
            orders.push(SignedOrder {
                order,
                signature: B64.encode(signature),
            });
        }
        Ok(orders)
    }

    /// Keeps the part sent as piece `id`, if it opens with the backup key.
    fn keep(&self, id: &str, piece: &[u8]) -> Result<(), ApiError> {
        let key = SecretKey::from_bytes(*self.key);
        let Some((label, _)) = part::unlock(&key, piece) else {
            let mut seen = lock(&self.seen);
            if seen.refused.len() < MOST_REFUSED {
                seen.refused.insert(id.to_string());
            }
            return Err(ApiError::new(
                StatusCode::UNPROCESSABLE_ENTITY,
                "that part does not open",
            ));
        };
        let done = lock(&self.done);
        if *done {
            return Ok(());
        }
        let path = self.path(&label.name, label.part);
        if !path.is_file() {
            let arriving = path.with_extension(format!("{id}.arriving"));
            let written = path
                .parent()
                .map_or(Ok(()), std::fs::create_dir_all)
                .and_then(|()| crate::write_private(&arriving, piece))
                .and_then(|()| std::fs::rename(&arriving, &path));
            written.map_err(|_| ApiError::internal())?;
        }
        lock(&self.seen).copies.insert(label.name, label.parts);
        Ok(())
    }

    fn turn(&self) -> Result<SemaphorePermit<'_>, ApiError> {
        self.turns
            .try_acquire()
            .map_err(|_| ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "busy; ask again"))
    }
}

/// A request's body, up to `limit` bytes, if it arrives in time.
async fn body_of(req: Request, limit: usize) -> Result<Bytes, ApiError> {
    tokio::time::timeout(BODY_TIME, axum::body::to_bytes(req.into_body(), limit))
        .await
        .map_err(|_| ApiError::new(StatusCode::REQUEST_TIMEOUT, "too slow"))?
        .map_err(|_| ApiError::new(StatusCode::PAYLOAD_TOO_LARGE, "too large"))
}

async fn manifest(State(r): State<Arc<Recovery>>) -> Json<serde_json::Value> {
    let body = serde_json::json!({
        "server_fingerprint": fingerprint_hex(&r.identity.public().fingerprint()),
    });
    Json(serde_json::json!({ "signed_body": body.to_string() }))
}

async fn held(
    State(r): State<Arc<Recovery>>,
    headers: HeaderMap,
    req: Request,
) -> Result<Json<Work>, ApiError> {
    let node = headers
        .get(wire::NODE_HEADER)
        .and_then(|v| v.to_str().ok())
        .filter(|v| wire::valid_piece_id(v))
        .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "no node id"))?
        .to_string();
    let _turn = r.turn()?;
    let body = body_of(req, HELD_BODY).await?;
    let list: Held = serde_json::from_slice(&body)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "not a list of parts"))?;
    let orders = r.wanted(&node, &list.pieces)?;
    let wait_s = if orders.is_empty() { 30 } else { AGAIN_S };
    Ok(Json(Work {
        state: "recovery".into(),
        orders,
        recovery: None,
        wait_s,
    }))
}

async fn receive(
    State(r): State<Arc<Recovery>>,
    UrlPath(id): UrlPath<String>,
    req: Request,
) -> Result<StatusCode, ApiError> {
    if !wire::valid_piece_id(&id) {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "no such piece id"));
    }
    let _turn = r.turn()?;
    let body = body_of(req, PIECE_MOST).await?;
    let recovery = r.clone();
    tokio::task::spawn_blocking(move || recovery.keep(&id, &body))
        .await
        .map_err(|_| ApiError::internal())??;
    Ok(StatusCode::NO_CONTENT)
}

/// `waypoint-server pool recover <folder> [minutes]`: serves on `bind` until a whole copy is in.
/// It waits `minutes` (15) for nodes to turn up, so as to take the newest copy there is, then
/// takes the newest whole one as soon as no newer one is arriving (or after three times as long).
pub async fn run(
    recovery: Arc<Recovery>,
    listener: tokio::net::TcpListener,
    wait: Duration,
) -> Result<String, String> {
    let app = recovery.router();
    let server = tokio::spawn(async move { axum::serve(listener, app).await });
    let started = std::time::Instant::now();
    loop {
        tokio::time::sleep(Duration::from_secs(1)).await;
        if server.is_finished() {
            return Err("the recovery server stopped".into());
        }
        let Some(best) = recovery.best() else {
            continue;
        };
        let nothing_newer = recovery.newest_arriving().is_none_or(|n| n <= best);
        let waited = started.elapsed();
        if waited >= wait && (nothing_newer || waited >= wait.saturating_mul(3)) {
            let (r, name) = (recovery.clone(), best.clone());
            let opened = tokio::task::spawn_blocking(move || r.assemble(&name))
                .await
                .map_err(|e| format!("opening the backup stopped: {e}"))?;
            match opened {
                Ok(()) => {
                    server.abort();
                    return Ok(best);
                }
                // Another copy, or the same part from another node, may still do.
                Err(e) => {
                    eprintln!("waypoint-server: {e}");
                    if recovery.best().as_ref() == Some(&best) {
                        tokio::time::sleep(TRY_AGAIN).await;
                    }
                }
            }
        }
    }
}
