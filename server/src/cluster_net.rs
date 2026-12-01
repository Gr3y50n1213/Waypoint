//! **The cluster between nodes** (plan-d3.md, stage 3): the primary sends its write log to every
//! other node, a write is answered only once a majority holds it, and a write that reaches another
//! node is passed on to the primary. Every request between nodes is signed with the sending
//! node's key and checked against the keys this node was given.
//!
//! A single node (no cluster setting, as today) is untouched: the gate lets everything through.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::{to_bytes, Body};
use axum::extract::{Request, State};
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use axum::Router;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use waypoint_core::identity::{Identity, PublicIdentity};

use crate::routes::Shared;
use crate::{cluster, lock, now_ms};

const LABEL: &[u8] = b"waypoint node request v1";
const CLIENT_LABEL: &[u8] = b"waypoint node client v1";
const CLIENT_HEADER: &str = "x-waypoint-client";
const CLIENT_TIME_HEADER: &str = "x-waypoint-client-time";
const CLIENT_SIG_HEADER: &str = "x-waypoint-client-signature";
const TIME_HEADER: &str = "x-waypoint-node-time";
const SIG_HEADER: &str = "x-waypoint-node-signature";
/// The hash of the body the signature covers, so the signature can be checked before the body
/// is read.
const DIGEST_HEADER: &str = "x-waypoint-node-digest";
const APPEND_PATH: &str = "/v1/cluster/append";
/// How far apart two nodes' clocks may be.
const SKEW_MS: i64 = 60_000;
/// The most a copy passes on of an upload: the largest is a photo or video (media.rs).
const MAX_FORWARDED_UPLOAD: usize = crate::media::MAX_ITEM + 4096;
/// The most a copy passes on of any other request.
const MAX_FORWARDED: usize = 2 << 20;

/// Another node: where it answers and the key it signs with.
#[derive(Clone)]
pub struct Peer {
    pub url: String,
    pub key: PublicIdentity,
}

#[derive(Clone)]
pub enum Role {
    /// Takes the writes for `term`; sends its log to `peers`.
    Primary { term: i64, peers: Vec<Peer> },
    /// Copies `primary` and passes writes on to it.
    Copy { primary: Peer },
}

/// A node's part in the cluster while it runs.
pub struct Net {
    role: Role,
    /// A hash of the password and name secrets every node of the cluster shares: a node with
    /// different ones would serve wrong name labels and refuse passwords.
    secrets: [u8; 32],
    client: reqwest::Client,
    /// Per peer, the newest entry it holds (primary only).
    acked: Mutex<Vec<i64>>,
    /// The newest entry a majority holds.
    majority: tokio::sync::watch::Sender<i64>,
    /// How long a write waits for a majority before its answer says it is not safe yet.
    pub wait: Duration,
    stopped: AtomicBool,
}

impl Net {
    fn node_count(&self) -> usize {
        match &self.role {
            Role::Primary { peers, .. } => peers.len() + 1,
            Role::Copy { .. } => 1,
        }
    }

    /// Recomputes the newest entry a majority holds, counting this node's own `newest`.
    fn recount(&self, newest: i64) {
        let mut held: Vec<i64> = lock(&self.acked).clone();
        held.push(newest);
        held.sort_unstable_by(|a, b| b.cmp(a));
        let need = self.node_count() / 2 + 1;
        let m = held.get(need - 1).copied().unwrap_or(0);
        self.majority.send_if_modified(|v| {
            if m > *v {
                *v = m;
                true
            } else {
                false
            }
        });
    }
}

fn message(method: &str, path: &str, time: i64, digest: &[u8]) -> Vec<u8> {
    let mut m = format!("{method}\n{path}\n{time}\n").into_bytes();
    m.extend_from_slice(digest);
    m
}

/// Headers that sign a request from this node.
pub fn sign(key: &Identity, method: &str, path: &str, body: &[u8]) -> Vec<(&'static str, String)> {
    let time = now_ms() as i64;
    let digest = Sha256::digest(body);
    let sig = key
        .sign(LABEL, &message(method, path, time, &digest))
        .unwrap_or_default();
    vec![
        (TIME_HEADER, time.to_string()),
        (SIG_HEADER, B64.encode(sig)),
        (DIGEST_HEADER, B64.encode(digest)),
    ]
}

/// The body hash a request's headers were signed for by `key`, recently; none otherwise. It
/// needs none of the body, which must then hash to it.
fn signed_digest(
    headers: &HeaderMap,
    key: &PublicIdentity,
    method: &str,
    path: &str,
) -> Option<Vec<u8>> {
    let text = |h: &str| headers.get(h).and_then(|v| v.to_str().ok());
    let time: i64 = text(TIME_HEADER)?.parse().ok()?;
    if (now_ms() as i64).saturating_sub(time).saturating_abs() > SKEW_MS {
        return None;
    }
    let sig = B64.decode(text(SIG_HEADER)?).ok()?;
    let digest = B64.decode(text(DIGEST_HEADER)?).ok()?;
    key.verify(LABEL, &message(method, path, time, &digest), &sig)
        .ok()?;
    Some(digest)
}

// ---- joining ----

/// Starts this node's part in the cluster (leaving any earlier part first). A primary starts
/// sending its log to each peer.
pub fn join(state: &Shared, role: Role, wait: Duration) -> Result<(), String> {
    leave(state);
    let own = state.server_public();
    let peers = match &role {
        Role::Primary { term, peers } => {
            if peers.iter().any(|p| p.key.as_bytes() == own.as_bytes()) {
                return Err("a peer cannot be this node".into());
            }
            state.db.make_primary(*term)?;
            peers.len()
        }
        Role::Copy { primary } => {
            if primary.key.as_bytes() == own.as_bytes() {
                return Err("a copy cannot copy itself".into());
            }
            {
                let db = lock(&state.db);
                cluster::init(&db.0).map_err(|e| e.to_string())?;
                cluster::set_copy(&db.0, true).map_err(|e| e.to_string())?;
            }
            // A primary stepping down to a copy stops writing the log.
            state.db.step_down();
            0
        }
    };
    let (majority, _) = tokio::sync::watch::channel(0);
    let net = Arc::new(Net {
        secrets: secrets_of(state)?,
        role,
        client: reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| e.to_string())?,
        acked: Mutex::new(vec![0; peers]),
        majority,
        wait,
        stopped: AtomicBool::new(false),
    });
    net.recount(state.db.newest());
    *lock(&state.cluster) = Some(net.clone());
    if let Role::Primary { peers, .. } = &net.role {
        for (i, peer) in peers.iter().enumerate() {
            tokio::spawn(ship(state.clone(), net.clone(), i, peer.clone()));
        }
        tokio::spawn(keep_trimmed(state.clone(), net.clone()));
    }
    Ok(())
}

/// A one-way hash of this node's password and name secrets (it reveals nothing of them).
fn secrets_of(state: &Shared) -> Result<[u8; 32], String> {
    let mut h = Sha256::new();
    h.update(b"waypoint cluster secrets v1");
    for f in [crate::ops::SECRET_FILE, crate::ops::NAME_KEY_FILE] {
        let bytes =
            std::fs::read(state.config.data_dir.join(f)).map_err(|e| format!("{f}: {e}"))?;
        h.update((bytes.len() as u64).to_le_bytes());
        h.update(&bytes);
    }
    Ok(h.finalize().into())
}

/// Stops this node's part in the cluster (the senders stop).
pub fn leave(state: &Shared) {
    if let Some(net) = lock(&state.cluster).take() {
        net.stopped.store(true, Ordering::SeqCst);
    }
}

/// Entries sent to a copy: each with its own term, after the entry `prev_seq` of `prev_term`.
#[derive(Serialize, Deserialize)]
struct Append {
    /// The sender's secrets hash: a copy refuses a primary that does not share its secrets.
    secrets: [u8; 32],
    prev_seq: i64,
    prev_term: i64,
    /// `(term, seq, changeset)`, in order (empty: only asking where the copy stands).
    entries: Vec<(i64, i64, Vec<u8>)>,
}

/// What a copy holds after an append.
#[derive(Serialize, Deserialize)]
struct Held {
    /// Its newest entry and that entry's term.
    seq: i64,
    term: i64,
    /// It holds a different entry than the primary somewhere: it needs a fresh copy.
    diverged: bool,
    /// Why an entry was not applied, if one was not.
    reason: Option<String>,
}

const MAX_BATCH_BYTES: usize = 8 * 1024 * 1024;
/// The most one append may carry (one entry larger than a batch is sent alone).
const MAX_APPEND: usize = 256 * 1024 * 1024;

/// Every ten minutes, drops the log entries every node holds that are older than a day.
async fn keep_trimmed(state: Shared, net: Arc<Net>) {
    while !net.stopped.load(Ordering::SeqCst) {
        tokio::time::sleep(Duration::from_secs(600)).await;
        let held_by_all = lock(&net.acked)
            .iter()
            .copied()
            .min()
            .unwrap_or(0)
            .min(state.db.newest());
        let db = lock(&state.db);
        if let Err(e) = cluster::trim(&db.0, held_by_all, now_ms() as i64 - cluster::KEEP_MS) {
            eprintln!("waypoint-server: the cluster log could not be trimmed ({e})");
        }
    }
}

async fn send(state: &Shared, net: &Net, peer: &Peer, body: &Append) -> Option<Held> {
    let bytes = postcard::to_allocvec(body).ok()?;
    let path = APPEND_PATH;
    let mut req = net
        .client
        .post(format!("{}{path}", peer.url))
        .header("content-type", "application/octet-stream");
    for (k, v) in sign(&state.server_key, "POST", path, &bytes) {
        req = req.header(k, v);
    }
    let r = req.body(bytes).send().await.ok()?;
    if r.status() != StatusCode::OK && r.status() != StatusCode::CONFLICT {
        return None;
    }
    postcard::from_bytes(&r.bytes().await.ok()?).ok()
}

/// Sends the log to one peer, from where it stands, for as long as this node is primary. It
/// first asks where the peer stands and checks that entry is the same one here; a peer holding a
/// different entry is left alone (it needs a fresh copy) and said so in the log.
async fn ship(state: Shared, net: Arc<Net>, i: usize, peer: Peer) {
    let mut backoff = Duration::from_millis(100);
    let mut known = false;
    while !net.stopped.load(Ordering::SeqCst) {
        let newest = state.db.newest();
        let acked = lock(&net.acked)[i];
        if known && acked >= newest {
            let _ = tokio::time::timeout(Duration::from_millis(500), state.db.written()).await;
            continue;
        }
        let body = if !known {
            Append {
                secrets: net.secrets,
                prev_seq: 0,
                prev_term: 0,
                entries: Vec::new(),
            }
        } else {
            let db = lock(&state.db);
            let prev_term = cluster::term_at(&db.0, acked).ok().flatten().unwrap_or(0);
            let entries =
                cluster::since_bytes(&db.0, acked, 200, MAX_BATCH_BYTES).unwrap_or_default();
            Append {
                secrets: net.secrets,
                prev_seq: acked,
                prev_term,
                entries,
            }
        };
        let sent_up_to = body.entries.last().map(|e| e.1);
        let Some(held) = send(&state, &net, &peer, &body).await else {
            tokio::time::sleep(backoff).await;
            backoff = (backoff * 2).min(Duration::from_secs(5));
            continue;
        };
        // What the peer says it holds must be what this node holds at that number.
        let ours = {
            let db = lock(&state.db);
            cluster::term_at(&db.0, held.seq).ok().flatten()
        };
        let same = held.seq == 0 || held.term == 0 || ours.is_none_or(|t| t == held.term);
        if held.diverged || held.seq > newest.max(state.db.newest()) || !same {
            eprintln!(
                "waypoint-server: the node at {} holds different entries (at {}); it needs a fresh copy from a backup",
                peer.url, held.seq
            );
            tokio::time::sleep(Duration::from_secs(60)).await;
            known = false;
            continue;
        }
        let moved = held.seq > acked || !known;
        known = true;
        lock(&net.acked)[i] = held.seq;
        net.recount(state.db.newest());
        if let Some(r) = &held.reason {
            if sent_up_to.is_some_and(|s| held.seq < s) {
                eprintln!(
                    "waypoint-server: the node at {} did not apply an entry: {r}",
                    peer.url
                );
            }
        }
        if moved {
            backoff = Duration::from_millis(100);
        } else {
            tokio::time::sleep(backoff).await;
            backoff = (backoff * 2).min(Duration::from_secs(5));
        }
    }
}

// ---- the copy's side ----

/// The node-to-node routes, kept outside the public request limits (each request is checked
/// against the node keys before anything of it is read).
pub fn routes() -> Router<Shared> {
    Router::new().route(APPEND_PATH, post(append))
}

static APPENDS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// This node's part and its primary, when it is a copy.
fn copied_from(net: Arc<Net>) -> Option<(Arc<Net>, Peer)> {
    match &net.role {
        Role::Copy { primary } => Some((net.clone(), primary.clone())),
        Role::Primary { .. } => None,
    }
}

/// The primary's next log entries. Anything but a copy answers 404, and a copy checks the
/// primary's signature on the headers: nothing of the body is read before both, so nobody else
/// can make a node hold a large one (audit 2026-12-01).
async fn append(State(s): State<Shared>, req: Request) -> Response {
    let net = lock(&s.cluster).clone();
    let Some((net, primary)) = net.and_then(copied_from) else {
        return (StatusCode::NOT_FOUND, "not a copy").into_response();
    };
    let unsigned = || (StatusCode::UNAUTHORIZED, "not signed by the primary").into_response();
    let Some(digest) = signed_digest(req.headers(), &primary.key, "POST", APPEND_PATH) else {
        return unsigned();
    };
    let Ok(body) = to_bytes(req.into_body(), MAX_APPEND).await else {
        return (StatusCode::PAYLOAD_TOO_LARGE, "too large").into_response();
    };
    if Sha256::digest(&body)[..] != digest[..] {
        return unsigned();
    }
    let Ok(entries) = postcard::from_bytes::<Append>(&body) else {
        return (StatusCode::BAD_REQUEST, "bad entries").into_response();
    };
    apply_append(&s, &net, &entries)
}

/// Applies checked entries in order. Answers with the newest entry held.
fn apply_append(s: &Shared, net: &Net, req: &Append) -> Response {
    if net.secrets != req.secrets {
        let (_, seq) = cluster::applied(&lock(&s.db).0).unwrap_or((0, 0));
        let held = Held {
            seq,
            term: 0,
            diverged: false,
            reason: Some("the nodes do not share the name and password secrets".into()),
        };
        eprintln!("waypoint-server: the primary does not share this node's name and password secrets; nothing applied");
        return (
            StatusCode::CONFLICT,
            postcard::to_allocvec(&held).unwrap_or_default(),
        )
            .into_response();
    }
    let mut ledger_touched = false;
    let mut diverged = false;
    let mut reason = None;
    let (term, seq) = {
        let db = lock(&s.db);
        let mut prev = req.prev_term;
        for (term, seq, cs) in &req.entries {
            match cluster::apply(&db.0, *term, *seq, prev, cs, now_ms() as i64) {
                Ok(()) => ledger_touched |= cluster::touches(cs, "ledger_entries"),
                // Already held (and the same entry): skipped.
                Err(cluster::ClusterError::OutOfOrder { have, got }) if got <= have => {}
                Err(cluster::ClusterError::Diverged { .. }) => {
                    diverged = true;
                    break;
                }
                Err(e) => {
                    reason = Some(format!("{e:?}"));
                    break;
                }
            }
            prev = *term;
        }
        if APPENDS.fetch_add(1, Ordering::SeqCst).is_multiple_of(100) {
            // A copy keeps a day of its log too (it needs it only if it becomes the primary).
            let (_, held) = cluster::applied(&db.0).unwrap_or((0, 0));
            let _ = cluster::trim(&db.0, held, now_ms() as i64 - cluster::KEEP_MS);
        }
        let (_, seq) = cluster::applied(&db.0).unwrap_or((0, 0));
        (
            cluster::term_at(&db.0, seq).ok().flatten().unwrap_or(0),
            seq,
        )
    };
    if ledger_touched {
        // The ledger's tree is kept in memory: rebuilt from the rows just copied (the ledger lock
        // first, then the database, the same order the ledger's own routes take them).
        let mut ledger = lock(&s.ledger);
        let db = lock(&s.db);
        if let Err(e) = ledger.reload(&db) {
            eprintln!("waypoint-server: the ledger could not be reloaded ({e})");
        }
    }
    let status = if diverged || reason.is_some() {
        StatusCode::CONFLICT
    } else {
        StatusCode::OK
    };
    let held = Held {
        seq,
        term,
        diverged,
        reason,
    };
    (status, postcard::to_allocvec(&held).unwrap_or_default()).into_response()
}

/// The newest entry this node holds.
fn applied_seq(s: &Shared) -> i64 {
    cluster::applied(&lock(&s.db).0)
        .map(|(_, seq)| seq)
        .unwrap_or(0)
}

/// On a primary: the address of the person behind a write a copy passed on, when that copy
/// signed it (otherwise the copy's own address counts, as for anyone).
pub fn forwarded_client(
    s: &Shared,
    method: &str,
    path: &str,
    headers: &HeaderMap,
) -> Option<String> {
    let net = lock(&s.cluster).clone()?;
    let Role::Primary { peers, .. } = &net.role else {
        return None;
    };
    let text = |h: &str| headers.get(h).and_then(|v| v.to_str().ok());
    let client = text(CLIENT_HEADER).filter(|c| !c.is_empty() && c.len() <= 64)?;
    let time: i64 = text(CLIENT_TIME_HEADER)?.parse().ok()?;
    // The time is the sender's word: any number at all, before any signature is checked.
    if (now_ms() as i64).saturating_sub(time).saturating_abs() > SKEW_MS {
        return None;
    }
    let sig = B64.decode(text(CLIENT_SIG_HEADER)?).ok()?;
    let m = format!("{method}\n{path}\n{time}\n{client}");
    peers
        .iter()
        .any(|p| p.key.verify(CLIENT_LABEL, m.as_bytes(), &sig).is_ok())
        .then(|| client.to_string())
}

// ---- settings ----

/// Reads `WAYPOINT_CLUSTER`: `primary;term=N;peer=URL|KEY;peer=URL|KEY` or
/// `copy;primary=URL|KEY` (KEY: the other node's public key, base64, from
/// `waypoint-server node-key`). Empty or unset: a single node.
pub fn role_from_setting(text: &str) -> Result<Option<Role>, String> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(None);
    }
    let mut parts = text.split(';').map(str::trim);
    let kind = parts.next().unwrap_or("");
    let peer = |v: &str| -> Result<Peer, String> {
        let (url, key) = v.split_once('|').ok_or("a peer is URL|KEY")?;
        let key = B64.decode(key.trim()).map_err(|_| "a key is base64")?;
        let key = PublicIdentity::from_bytes(&key).map_err(|_| "not a node key")?;
        let url = url.trim().trim_end_matches('/').to_string();
        // Nodes send each other everything, so only over https (or on this machine, for tests).
        let local = ["http://127.0.0.1", "http://localhost", "http://[::1]"]
            .iter()
            .any(|p| url.starts_with(p));
        if !url.starts_with("https://") && !local {
            return Err(format!("a node is reached over https: {url}"));
        }
        Ok(Peer { url, key })
    };
    match kind {
        "primary" => {
            let mut term = 0;
            let mut peers = Vec::new();
            for p in parts {
                if let Some(t) = p.strip_prefix("term=") {
                    term = t.parse().map_err(|_| "term is a number")?;
                } else if let Some(v) = p.strip_prefix("peer=") {
                    peers.push(peer(v)?);
                } else if !p.is_empty() {
                    return Err(format!("unknown part: {p}"));
                }
            }
            if term < 1 {
                return Err("a primary needs term=1 or more".into());
            }
            Ok(Some(Role::Primary { term, peers }))
        }
        "copy" => {
            let mut primary = None;
            for p in parts {
                if let Some(v) = p.strip_prefix("primary=") {
                    primary = Some(peer(v)?);
                } else if !p.is_empty() {
                    return Err(format!("unknown part: {p}"));
                }
            }
            Ok(Some(Role::Copy {
                primary: primary.ok_or("a copy needs primary=URL|KEY")?,
            }))
        }
        other => Err(format!(
            "WAYPOINT_CLUSTER starts with primary or copy, not {other}"
        )),
    }
}

// ---- the gate every request passes ----

fn writes(method: &Method) -> bool {
    !matches!(*method, Method::GET | Method::HEAD | Method::OPTIONS)
}

/// Reads a copy cannot answer itself: the ledger (its heads are signed by the primary, the one
/// sequencer) and device pairing (kept in the primary's memory).
fn read_on_primary(path: &str) -> bool {
    path.starts_with("/v1/ledger/")
        || path.starts_with("/v1/names/")
        || path.starts_with("/v1/pair/")
}

/// Marks a request a copy passed on, so it is never passed on again (a loop between copies).
const HOP_HEADER: &str = "x-waypoint-hop";
/// The log entry a write was given, so the copy that passed it on can wait until it holds it.
const SEQ_HEADER: &str = "x-waypoint-seq";

/// A single node lets everything through. A copy passes writes (and the reads above) on to the
/// primary. A primary answers a write only once a majority holds it, and refuses writes when its
/// log is broken.
pub async fn gate(State(s): State<Shared>, req: Request, next: Next) -> Response {
    let net = lock(&s.cluster).clone();
    let Some(net) = net else {
        return next.run(req).await;
    };
    let path = req.uri().path().to_string();
    if path.starts_with("/v1/cluster/") {
        return next.run(req).await;
    }
    match &net.role {
        Role::Copy { primary } => {
            if !writes(req.method()) && !read_on_primary(&path) {
                return next.run(req).await;
            }
            if req.headers().contains_key(HOP_HEADER) {
                return (
                    StatusCode::LOOP_DETECTED,
                    "passed on twice: the cluster is set up in a loop",
                )
                    .into_response();
            }
            forward(&s, &net, primary, req).await
        }
        Role::Primary { .. } => {
            if !writes(req.method()) {
                return next.run(req).await;
            }
            if s.db.term() == 0 {
                return (
                    StatusCode::SERVICE_UNAVAILABLE,
                    "this node cannot take writes now",
                )
                    .into_response();
            }
            let (mut resp, wrote) = cluster::WROTE
                .scope(std::cell::Cell::new(0), async move {
                    let resp = next.run(req).await;
                    (resp, cluster::WROTE.with(|w| w.get()))
                })
                .await;
            if wrote == 0 {
                return resp;
            }
            if let Ok(v) = HeaderValue::from_str(&wrote.to_string()) {
                resp.headers_mut().insert(SEQ_HEADER, v);
            }
            if net.node_count() == 1 {
                return resp;
            }
            let mut rx = net.majority.subscribe();
            let held = tokio::time::timeout(net.wait, rx.wait_for(|m| *m >= wrote)).await;
            match held {
                Ok(Ok(_)) => resp,
                // Not a failure: the change is here and goes on to the other nodes. Marked, so
                // the app says that instead of inviting a second try (plan-d3.md).
                _ => (
                    StatusCode::SERVICE_UNAVAILABLE,
                    [("retry-after", "5")],
                    axum::Json(serde_json::json!({
                        "error": "the change is kept here but not yet by enough nodes",
                        "kept": true,
                        "retry_after_s": 5,
                    })),
                )
                    .into_response(),
            }
        }
    }
}

/// The routes whose bodies are large: photos, videos and backup items.
fn is_upload(path: &str) -> bool {
    path.starts_with("/v1/media/") || path.starts_with("/v1/blobs/")
}

/// Headers never passed on as they came: hop-by-hop ones, and anything a client could use to
/// pass for another address or another node.
fn passed_on(name: &str) -> bool {
    !matches!(
        name,
        "host"
            | "content-length"
            | "connection"
            | "transfer-encoding"
            | "keep-alive"
            | "upgrade"
            | "te"
            | "trailer"
            | "proxy-authorization"
            | "cf-connecting-ip"
            | "x-forwarded-for"
            | "x-real-ip"
            | "forwarded"
    ) && !name.starts_with("x-waypoint-")
}

/// Passes a request on to the primary, signed by this node with the real client's address, and
/// hands back its answer, after this node holds the change it made (so the person sees their own
/// write here at once).
async fn forward(s: &Shared, net: &Net, primary: &Peer, req: Request) -> Response {
    // An upload is read only for someone signed in, as the primary itself would.
    let upload = is_upload(req.uri().path());
    let refused = upload
        .then(|| crate::routes::authenticate(s, req.headers()).err())
        .flatten();
    if let Some(e) = refused {
        return e.into_response();
    }
    let most = if upload {
        MAX_FORWARDED_UPLOAD
    } else {
        MAX_FORWARDED
    };
    let (parts, body) = req.into_parts();
    let Ok(bytes) = to_bytes(body, most).await else {
        return (StatusCode::PAYLOAD_TOO_LARGE, "too large").into_response();
    };
    let path = parts
        .uri
        .path_and_query()
        .map(|p| p.as_str().to_string())
        .unwrap_or_else(|| "/".into());
    let mut out = net
        .client
        .request(parts.method.clone(), format!("{}{path}", primary.url));
    for (k, v) in &parts.headers {
        if passed_on(k.as_str()) {
            out = out.header(k, v);
        }
    }
    for (k, v) in sign(&s.server_key, parts.method.as_str(), &path, &bytes) {
        out = out.header(k, v);
    }
    out = out.header(HOP_HEADER, "1");
    // Who the request really comes from, so the primary's limits count that person, not this node.
    if let Some(client) = parts.extensions.get::<crate::ratelimit::ClientAddr>() {
        let time = now_ms() as i64;
        let m = format!("{}\n{path}\n{time}\n{}", parts.method.as_str(), client.0);
        let sig = s
            .server_key
            .sign(CLIENT_LABEL, m.as_bytes())
            .unwrap_or_default();
        out = out
            .header(CLIENT_HEADER, client.0.clone())
            .header(CLIENT_TIME_HEADER, time.to_string())
            .header(CLIENT_SIG_HEADER, B64.encode(sig));
    }
    match out.body(bytes.to_vec()).send().await {
        Ok(r) => {
            let status = r.status();
            let headers = r.headers().clone();
            let body = r.bytes().await.unwrap_or_default();
            // Wait (a little) until this node holds the change, so a read here sees it.
            if let Some(seq) = headers
                .get(SEQ_HEADER)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.parse::<i64>().ok())
            {
                for _ in 0..100 {
                    if applied_seq(s) >= seq {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
            }
            let mut resp = Response::new(Body::from(body));
            *resp.status_mut() = status;
            for (k, v) in &headers {
                if passed_on(k.as_str()) {
                    resp.headers_mut().insert(k, v.clone());
                }
            }
            resp
        }
        Err(_) => {
            let mut r = (
                StatusCode::SERVICE_UNAVAILABLE,
                "the primary cannot be reached; try again",
            )
                .into_response();
            r.headers_mut()
                .insert("retry-after", HeaderValue::from_static("5"));
            r
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_cluster_setting_reads_a_primary_a_copy_or_nothing() {
        let key = B64.encode(Identity::generate().unwrap().public().as_bytes());
        assert!(role_from_setting("").unwrap().is_none());
        match role_from_setting(&format!("primary;term=3;peer=https://b.example/|{key}")).unwrap() {
            Some(Role::Primary { term, peers }) => {
                assert_eq!(
                    (term, peers.len(), peers[0].url.as_str()),
                    (3, 1, "https://b.example")
                );
            }
            _ => panic!("a primary"),
        }
        assert!(matches!(
            role_from_setting(&format!("copy;primary=https://a.example|{key}")).unwrap(),
            Some(Role::Copy { .. })
        ));
        let plain = format!("copy;primary=http://a.example|{key}");
        let bads = [
            "primary;peer=x",
            "copy",
            "copy;primary=https://a.example|notakey",
            "leader;term=1",
            "primary;term=0",
            "primary;term=1;color=red",
            plain.as_str(),
        ];
        for bad in bads {
            assert!(role_from_setting(bad).is_err(), "{bad}");
        }
    }
}
