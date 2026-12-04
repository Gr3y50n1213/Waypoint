//! The storage node (ADR 0035): `waypoint-server storage`. A folder of locked pieces named by
//! random ids, and nothing else: no database, no accounts, no one connects to it. It calls out to
//! the core, asks what to do, and obeys only orders signed by the core key it pinned when it first
//! joined, never with an older term. It deletes a piece only on such an order. It also pins the
//! recovery keys the core signs for it: when such an identity answers at the core's address (the
//! core was lost and is being recovered), it sends back the parts asked for, and does nothing
//! else for it.
//!
//! Settings from the environment: `WAYPOINT_STORAGE_CORE` (the core's https address),
//! `WAYPOINT_STORAGE_DIR`, `WAYPOINT_STORAGE_MAX_GB` (at least 20) and
//! `WAYPOINT_STORAGE_OPERATOR` (who runs it). `WAYPOINT_STORAGE_SETTINGS` may name a file of the
//! same `NAME=value` lines (the Windows kit's `node.env`), read as a person writes them.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use waypoint_core::identity::{fingerprint_hex, Identity, PublicIdentity};

use super::wire::{
    self, Answer, ChunkProof, Dropped, Head, Held, Join, Joined, Kind, Order, Poll, RecoveryKey,
    SignedOrder, Work,
};
use super::{audit, part, store};
use crate::netguard::is_loopback_http;

/// The largest piece accepted: one part of a backup.
const MOST_PIECE: usize = part::PIECE_MOST;
const MOST_ANSWER: usize = 64 * 1024;
/// The recovery keys remembered: the present one and those of earlier backup keys, whose copies
/// may still be here.
const MOST_RECOVERY_KEYS: usize = 3;
/// The most pieces listed to a recovery, newest first.
const MOST_LISTED: usize = 5000;

pub struct Settings {
    pub core: String,
    pub dir: PathBuf,
    pub max_bytes: u64,
    pub operator: String,
}

/// The settings a file may hold.
const FILE_SETTINGS: [&str; 3] = [
    "WAYPOINT_STORAGE_CORE",
    "WAYPOINT_STORAGE_MAX_GB",
    "WAYPOINT_STORAGE_OPERATOR",
];

/// Reads `NAME=value` lines as a person writes them: Notepad's byte order mark, spaces around the
/// name and the value and quotes around the value are left off, and lines starting with `#` are
/// notes. A name it does not know is an error, so a typing mistake is not passed over in silence.
fn file_settings(bytes: &[u8]) -> Result<Vec<(String, String)>, String> {
    let text = std::str::from_utf8(bytes).map_err(|_| "save node.env as UTF-8 text".to_string())?;
    let mut out = Vec::new();
    for line in text.trim_start_matches('\u{feff}').lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((name, value)) = line.split_once('=') else {
            return Err(format!("node.env: a line without = in it: {line}"));
        };
        let (name, mut value) = (name.trim(), value.trim());
        if !FILE_SETTINGS.contains(&name) {
            return Err(format!("node.env: unknown setting {name}"));
        }
        for quote in ['"', '\''] {
            if value.len() >= 2 && value.starts_with(quote) && value.ends_with(quote) {
                value = value[1..value.len() - 1].trim();
            }
        }
        out.push((name.to_string(), value.to_string()));
    }
    Ok(out)
}

impl Settings {
    pub fn from_env() -> Result<Settings, String> {
        let var = |k: &str| std::env::var(k).unwrap_or_default().trim().to_string();
        let path = var("WAYPOINT_STORAGE_SETTINGS");
        let file = if path.is_empty() {
            Vec::new()
        } else {
            let bytes = std::fs::read(&path).map_err(|e| format!("cannot read {path}: {e}"))?;
            file_settings(&bytes)?
        };
        // A line in the file counts before a variable of the same name.
        let get = |k: &str| {
            let written = file.iter().rev().find(|(name, _)| name == k);
            written.map_or_else(|| var(k), |(_, value)| value.clone())
        };
        let gigabytes: u64 = get("WAYPOINT_STORAGE_MAX_GB")
            .parse()
            .map_err(|_| "set WAYPOINT_STORAGE_MAX_GB to the room you give, in GB".to_string())?;
        Settings::new(
            &get("WAYPOINT_STORAGE_CORE"),
            PathBuf::from(get("WAYPOINT_STORAGE_DIR")),
            gigabytes.saturating_mul(1 << 30),
            &get("WAYPOINT_STORAGE_OPERATOR"),
        )
    }

    pub fn new(
        core: &str,
        dir: PathBuf,
        max_bytes: u64,
        operator: &str,
    ) -> Result<Settings, String> {
        let core = core.trim_end_matches('/').to_string();
        if !(core.starts_with("https://") || is_loopback_http(&core)) {
            return Err("WAYPOINT_STORAGE_CORE must be the core's https address".into());
        }
        if dir.as_os_str().is_empty() {
            return Err("set WAYPOINT_STORAGE_DIR to a folder for the pieces".into());
        }
        if max_bytes < store::MIN_OFFERED {
            return Err("give at least 20 GB".into());
        }
        if operator.trim().is_empty() {
            return Err("set WAYPOINT_STORAGE_OPERATOR to who runs this node".into());
        }
        Ok(Settings {
            core,
            dir,
            max_bytes,
            operator: operator.trim().to_string(),
        })
    }
}

/// What survives a restart besides the pieces and the key.
#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    counter: u64,
    core_key: Option<String>,
    /// Newest last.
    recovery_keys: Vec<String>,
    term: i64,
}

pub struct Node {
    settings: Settings,
    key: Identity,
    saved: Saved,
    http: reqwest::Client,
    state: String,
}

impl Node {
    /// Opens the node's folder, making its key on first use.
    pub fn open(settings: Settings) -> Result<Node, String> {
        let io = |what: &str, e: std::io::Error| format!("{what}: {e}");
        std::fs::create_dir_all(settings.dir.join("pieces"))
            .map_err(|e| io("cannot make the folder", e))?;
        let key_file = settings.dir.join("node-key");
        let seed: [u8; 32] = match std::fs::read(&key_file) {
            Ok(b) => b
                .try_into()
                .map_err(|_| "the node key file is damaged".to_string())?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                let mut seed = [0u8; 32];
                getrandom::fill(&mut seed).map_err(|_| "no random numbers".to_string())?;
                crate::write_private(&key_file, &seed)
                    .map_err(|e| io("cannot save the node key", e))?;
                seed
            }
            Err(e) => return Err(io("cannot read the node key", e)),
        };
        let saved = match std::fs::read(settings.dir.join("state.json")) {
            Ok(b) => serde_json::from_slice(&b).map_err(|_| {
                "state.json is damaged; delete it to join afresh (it forgets the pinned core)"
                    .to_string()
            })?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Saved::default(),
            Err(e) => return Err(io("cannot read state.json", e)),
        };
        // Pieces half written when the node was stopped.
        if let Ok(pieces) = std::fs::read_dir(settings.dir.join("pieces")) {
            for e in pieces.flatten() {
                if e.path().extension().is_some_and(|x| x == "part") {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
        let http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(600))
            .redirect(reqwest::redirect::Policy::none())
            .https_only(!is_loopback_http(&settings.core))
            .user_agent(concat!("waypoint-storage/", env!("CARGO_PKG_VERSION")))
            .build()
            .map_err(|e| format!("cannot start: {e}"))?;
        Ok(Node {
            settings,
            key: Identity::from_seed(&seed),
            saved,
            http,
            state: String::new(),
        })
    }

    /// The id the project approves (`waypoint-server pool approve <id>` on the core).
    pub fn id_hex(&self) -> String {
        fingerprint_hex(&self.key.public().fingerprint())
    }

    fn save(&self) -> Result<(), String> {
        let bytes = serde_json::to_vec(&self.saved).map_err(|e| e.to_string())?;
        let path = self.settings.dir.join("state.json");
        let part = self.settings.dir.join("state.json.part");
        crate::write_private(&part, &bytes).map_err(|e| format!("cannot save: {e}"))?;
        std::fs::rename(&part, &path).map_err(|e| format!("cannot save: {e}"))
    }

    fn piece_path(&self, id: &str) -> Option<PathBuf> {
        wire::valid_piece_id(id).then(|| self.settings.dir.join("pieces").join(id))
    }

    /// Bytes the node can still take: within what it offered, and leaving a tenth of the disk free.
    pub fn free(&self) -> u64 {
        let used: u64 = std::fs::read_dir(self.settings.dir.join("pieces"))
            .map(|d| {
                d.flatten()
                    .filter_map(|f| f.metadata().ok())
                    .map(|m| m.len())
                    .sum()
            })
            .unwrap_or(0);
        let offered = self.settings.max_bytes.saturating_sub(used);
        match crate::ops::disk_space(&self.settings.dir) {
            Some((free, total)) => offered.min(free.saturating_sub(total / 10)),
            None => offered,
        }
    }

    /// The core's id (its node key's fingerprint), from its public manifest.
    async fn core_id(&self) -> Result<String, String> {
        let url = format!("{}/v1/manifest", self.settings.core);
        let r = self
            .http
            .get(url)
            .send()
            .await
            .map_err(|e| format!("cannot reach the core: {e}"))?;
        let body = read_limited(r, 1 << 20).await?;
        let v: serde_json::Value = serde_json::from_slice(&body)
            .map_err(|_| "the core's manifest cannot be read".to_string())?;
        v["signed_body"]
            .as_str()
            .and_then(|b| serde_json::from_str::<serde_json::Value>(b).ok())
            .and_then(|b| b["server_fingerprint"].as_str().map(str::to_string))
            .ok_or_else(|| "that address is not a Waypoint server".to_string())
    }

    /// One signed request; if the core has seen a later counter, jumps past it once.
    async fn call(
        &mut self,
        core: &str,
        method: reqwest::Method,
        path: &str,
        body: &[u8],
        limit: usize,
    ) -> Result<Vec<u8>, String> {
        for attempt in 0..2 {
            let counter = self.saved.counter.saturating_add(1).max(crate::now_ms());
            self.saved.counter = counter;
            self.save()?;
            let message = wire::request_message(method.as_str(), path, core, counter, body);
            let signature = self
                .key
                .sign(wire::REQUEST_LABEL, &message)
                .map_err(|e| e.to_string())?;
            let response = self
                .http
                .request(method.clone(), format!("{}{path}", self.settings.core))
                .header(wire::NODE_HEADER, self.id_hex())
                .header(wire::COUNTER_HEADER, counter)
                .header(wire::SIGNATURE_HEADER, B64.encode(signature))
                .header("Content-Type", "application/json")
                .body(body.to_vec())
                .send()
                .await
                .map_err(|e| format!("cannot reach the core: {e}"))?;
            let status = response.status();
            let out = read_limited(response, limit).await?;
            if status == reqwest::StatusCode::CONFLICT && attempt == 0 {
                let have = serde_json::from_slice::<serde_json::Value>(&out)
                    .ok()
                    .and_then(|v| v["counter"].as_u64());
                if let Some(have) = have {
                    self.saved.counter = self.saved.counter.max(have);
                    continue;
                }
            }
            // Forgotten by the core (it was restored from before this node joined): join again.
            if status == reqwest::StatusCode::UNAUTHORIZED {
                self.state.clear();
            }
            if !status.is_success() {
                return Err(format!("the core answered {status} to {path}"));
            }
            return Ok(out);
        }
        Err("the core refused the counter twice".into())
    }

    /// Joins (or says it is still here) and pins the core's key.
    async fn join(&mut self, core: &str) -> Result<(), String> {
        let body = serde_json::to_vec(&Join {
            public_key: B64.encode(self.key.public().as_bytes()),
            operator: self.settings.operator.clone(),
            offered: self.settings.max_bytes,
        })
        .map_err(|e| e.to_string())?;
        let out = self
            .call(
                core,
                reqwest::Method::POST,
                "/v1/pool/join",
                &body,
                MOST_ANSWER,
            )
            .await?;
        let joined: Joined = serde_json::from_slice(&out)
            .map_err(|_| "the core's answer cannot be read".to_string())?;
        let core_key = B64
            .decode(&joined.core_key)
            .ok()
            .and_then(|b| PublicIdentity::from_bytes(&b).ok())
            .ok_or_else(|| "the core sent no usable key".to_string())?;
        if fingerprint_hex(&core_key.fingerprint()) != core {
            return Err("the core's key does not match its manifest".into());
        }
        if self
            .saved
            .core_key
            .as_ref()
            .is_some_and(|pinned| *pinned != joined.core_key)
        {
            return Err("the core's key changed since this node joined; to trust a new core, delete state.json".into());
        }
        // The recovery key is taken only as signed by the core for this node.
        self.pin_recovery(&core_key, &joined.recovery)?;
        self.saved.core_key = Some(joined.core_key.clone());
        self.save()?;
        self.state = joined.state;
        Ok(())
    }

    /// Remembers a recovery key, only as signed by the core for this node.
    fn pin_recovery(&mut self, core: &PublicIdentity, offered: &RecoveryKey) -> Result<(), String> {
        let signature = B64
            .decode(&offered.signature)
            .map_err(|_| "the core's answer cannot be read".to_string())?;
        core.verify(
            wire::RECOVERY_KEY_LABEL,
            &wire::order_message(&self.id_hex(), &offered.key),
            &signature,
        )
        .map_err(|_| "the core did not sign its recovery key".to_string())?;
        pinned(&offered.key)?;
        let keys = &mut self.saved.recovery_keys;
        if keys.last() == Some(&offered.key) {
            return Ok(());
        }
        keys.retain(|k| *k != offered.key);
        keys.push(offered.key.clone());
        let extra = keys.len().saturating_sub(MOST_RECOVERY_KEYS);
        keys.drain(..extra);
        self.save()
    }

    /// One round: join if needed, ask for work, do it. Returns how long to wait before the next.
    pub async fn step(&mut self) -> Result<u64, String> {
        let core = self.core_id().await?;
        if let Some(key) = self.recovering(&core) {
            // The core that comes back may not know this node: it joins again then.
            self.state.clear();
            return self.send_back(&core, &key).await;
        }
        if self.state != "approved" {
            self.join(&core).await?;
            // A blocked node still asks: it may be owed orders to drop what it holds.
            if !matches!(self.state.as_str(), "approved" | "blocked") {
                return Ok(300);
            }
        }
        let body = serde_json::to_vec(&Poll { free: self.free() }).map_err(|e| e.to_string())?;
        let out = self
            .call(
                &core,
                reqwest::Method::POST,
                "/v1/pool/poll",
                &body,
                1 << 20,
            )
            .await?;
        let work: Work = serde_json::from_slice(&out)
            .map_err(|_| "the core's answer cannot be read".to_string())?;
        self.state = work.state.clone();
        // The core's backup key may have changed since this node joined.
        if let Some(offered) = &work.recovery {
            let core_key = pinned(self.saved.core_key.as_deref().ok_or("not joined")?)?;
            if let Err(e) = self.pin_recovery(&core_key, offered) {
                eprintln!("waypoint-storage: {e}");
            }
        }
        let mut gone = Vec::new();
        for signed in &work.orders {
            // One order that cannot be trusted must not stop the others.
            let order = match self.verified(signed) {
                Ok(o) => o,
                Err(e) => {
                    eprintln!("waypoint-storage: {e}");
                    continue;
                }
            };
            let Some(path) = self.piece_path(&order.piece) else {
                continue;
            };
            let done = match order.kind {
                Kind::Store => self.store_piece(&core, &order.piece, &path).await,
                Kind::Check => self.answer(&core, &order, &path).await,
                Kind::Drop => match std::fs::remove_file(&path) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                        Err(format!("cannot delete: {e}"))
                    }
                    _ => {
                        gone.push(order.piece.clone());
                        Ok(())
                    }
                },
                Kind::Send => Err("only a recovery asks for parts back".into()),
            };
            if let Err(e) = done {
                eprintln!("waypoint-storage: {e}");
            }
        }
        if !gone.is_empty() {
            let body = serde_json::to_vec(&Dropped { pieces: gone }).map_err(|e| e.to_string())?;
            self.call(
                &core,
                reqwest::Method::POST,
                "/v1/pool/dropped",
                &body,
                MOST_ANSWER,
            )
            .await?;
        }
        Ok(work.wait_s.min(3600))
    }

    /// The order inside `signed`, only if the pinned core key signed it for this node, with a term
    /// no older than the newest seen.
    fn verified(&mut self, signed: &SignedOrder) -> Result<Order, String> {
        let order = self.signed_by(self.saved.core_key.as_deref(), signed)?;
        if order.term < self.saved.term {
            return Err("an order from an old primary was refused".into());
        }
        if order.term > self.saved.term {
            self.saved.term = order.term;
            self.save()?;
        }
        Ok(order)
    }

    /// The order inside `signed`, only if `key` signed it for this node.
    fn signed_by(&self, key: Option<&str>, signed: &SignedOrder) -> Result<Order, String> {
        let key = pinned(key.ok_or("not joined")?)?;
        let signature = B64.decode(&signed.signature).map_err(|_| "a bad order")?;
        key.verify(
            wire::ORDER_LABEL,
            &wire::order_message(&self.id_hex(), &signed.order),
            &signature,
        )
        .map_err(|_| "an order the core did not sign was refused".to_string())?;
        serde_json::from_str(&signed.order).map_err(|_| "a bad order".into())
    }

    /// The pinned recovery key of what answers at the core's address, if that is one.
    fn recovering(&self, core: &str) -> Option<String> {
        self.saved
            .recovery_keys
            .iter()
            .find(|k| pinned(k).is_ok_and(|k| fingerprint_hex(&k.fingerprint()) == core))
            .cloned()
    }

    /// The core is being recovered: say which parts are here and send the ones asked for. Nothing
    /// is stored or deleted for the recovery identity.
    async fn send_back(&mut self, core: &str, key: &str) -> Result<u64, String> {
        let held = Held {
            pieces: self.heads()?,
        };
        let body = serde_json::to_vec(&held).map_err(|e| e.to_string())?;
        let out = self
            .call(
                core,
                reqwest::Method::POST,
                "/v1/pool/recover/held",
                &body,
                1 << 20,
            )
            .await?;
        let work: Work = serde_json::from_slice(&out)
            .map_err(|_| "the core's answer cannot be read".to_string())?;
        for signed in &work.orders {
            let order = self.signed_by(Some(key), signed);
            let Ok(order) = order else {
                eprintln!("waypoint-storage: a recovery order that cannot be trusted was refused");
                continue;
            };
            let Some(path) = self
                .piece_path(&order.piece)
                .filter(|_| order.kind == Kind::Send)
            else {
                continue;
            };
            let sent = match std::fs::read(path) {
                Ok(bytes) => {
                    let to = format!("/v1/pool/recover/part/{}", order.piece);
                    self.call(core, reqwest::Method::POST, &to, &bytes, MOST_ANSWER)
                        .await
                        .map(drop)
                }
                Err(e) => Err(format!("cannot read a part: {e}")),
            };
            if let Err(e) = sent {
                eprintln!("waypoint-storage: {e}");
            }
        }
        Ok(work.wait_s.min(3600))
    }

    /// Each piece here with its first bytes, which are its label: the newest copies first.
    fn heads(&self) -> Result<Vec<Head>, String> {
        let dir = std::fs::read_dir(self.settings.dir.join("pieces"))
            .map_err(|e| format!("cannot read the pieces: {e}"))?;
        let mut out = Vec::new();
        for entry in dir.flatten() {
            let piece = entry.file_name().to_string_lossy().into_owned();
            if !wire::valid_piece_id(&piece) {
                continue;
            }
            let mut head = Vec::new();
            let read = std::fs::File::open(entry.path())
                .and_then(|f| f.take(part::HEAD_MOST as u64).read_to_end(&mut head));
            if read.is_err() {
                continue;
            }
            let Some(name) = part::read_label(&head).map(|(l, _)| l.name) else {
                continue;
            };
            let head = B64.encode(head);
            out.push((name, Head { piece, head }));
        }
        out.sort_by(|a, b| b.0.cmp(&a.0));
        out.truncate(MOST_LISTED);
        Ok(out.into_iter().map(|(_, head)| head).collect())
    }

    async fn store_piece(&mut self, core: &str, id: &str, path: &Path) -> Result<(), String> {
        let bytes = self
            .call(
                core,
                reqwest::Method::GET,
                &format!("/v1/pool/piece/{id}"),
                &[],
                MOST_PIECE,
            )
            .await?;
        if bytes.len() as u64 > self.free() {
            return Err("no room for a piece".into());
        }
        let part = path.with_extension("part");
        std::fs::write(&part, &bytes).map_err(|e| format!("cannot write a piece: {e}"))?;
        std::fs::rename(&part, path).map_err(|e| format!("cannot write a piece: {e}"))
    }

    async fn answer(&mut self, core: &str, order: &Order, path: &Path) -> Result<(), String> {
        let piece = std::fs::read(path).unwrap_or_default();
        // A missing or short piece answers with nothing, so the core learns it is gone.
        let proofs = order
            .chunks
            .iter()
            .filter_map(|&index| {
                audit::prove(&piece, index)
                    .filter(|_| !piece.is_empty())
                    .map(|p| ChunkProof {
                        index,
                        chunk: B64.encode(p.chunk),
                        path: p.path.iter().map(|h| B64.encode(h)).collect(),
                    })
            })
            .collect();
        let body = serde_json::to_vec(&Answer {
            piece: order.piece.clone(),
            proofs,
        })
        .map_err(|e| e.to_string())?;
        self.call(
            core,
            reqwest::Method::POST,
            "/v1/pool/answer",
            &body,
            MOST_ANSWER,
        )
        .await?;
        Ok(())
    }
}

fn pinned(key: &str) -> Result<PublicIdentity, String> {
    B64.decode(key)
        .ok()
        .and_then(|b| PublicIdentity::from_bytes(&b).ok())
        .ok_or_else(|| "a pinned key is damaged".to_string())
}

/// An answer's body, up to `limit` bytes.
async fn read_limited(mut response: reqwest::Response, limit: usize) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
        if out.len() + chunk.len() > limit {
            return Err("the core's answer is too large".into());
        }
        out.extend_from_slice(&chunk);
    }
    Ok(out)
}

/// `waypoint-server storage` runs the node; `storage id` prints the id to approve.
pub fn command(args: &[String]) -> i32 {
    let node = match Settings::from_env().and_then(Node::open) {
        Ok(n) => n,
        Err(e) => {
            eprintln!("waypoint-storage: {e}");
            return 1;
        }
    };
    match args.first().map(String::as_str) {
        Some("id") => {
            println!("{}", node.id_hex());
            0
        }
        None => match tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        {
            Ok(rt) => {
                rt.block_on(run(node));
                0
            }
            Err(e) => {
                eprintln!("waypoint-storage: {e}");
                1
            }
        },
        Some(_) => {
            eprintln!("usage: waypoint-server storage [id]");
            2
        }
    }
}

async fn run(mut node: Node) {
    println!("waypoint-storage: node id {}", node.id_hex());
    loop {
        let wait = match node.step().await {
            Ok(s) => s,
            Err(e) => {
                eprintln!("waypoint-storage: {e}");
                60
            }
        };
        tokio::time::sleep(Duration::from_secs(wait.max(1))).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings(dir: &Path) -> Settings {
        Settings::new(
            "https://core.example.org",
            dir.to_path_buf(),
            store::MIN_OFFERED,
            "op",
        )
        .unwrap()
    }

    #[test]
    fn a_settings_file_is_read_as_a_person_writes_it() {
        let text = "\u{feff}# a note\r\n\r\n WAYPOINT_STORAGE_CORE = https://core.example.org \r\n\
                    WAYPOINT_STORAGE_MAX_GB=\"30\"\r\nWAYPOINT_STORAGE_OPERATOR='Zoë and Sam'";
        let read = file_settings(text.as_bytes()).unwrap();
        let read: Vec<_> = read.iter().map(|(n, v)| (n.as_str(), v.as_str())).collect();
        assert_eq!(
            read,
            [
                ("WAYPOINT_STORAGE_CORE", "https://core.example.org"),
                ("WAYPOINT_STORAGE_MAX_GB", "30"),
                ("WAYPOINT_STORAGE_OPERATOR", "Zoë and Sam"),
            ]
        );
        let wrong = file_settings(b"WAYPOINT_STORAGE_CORRE=x").unwrap_err();
        assert!(wrong.contains("unknown"), "{wrong}");
        assert!(file_settings(b"https://core.example.org").is_err());
        let bytes = file_settings(b"WAYPOINT_STORAGE_OPERATOR=\xff").unwrap_err();
        assert!(bytes.contains("UTF-8"), "{bytes}");
    }

    #[test]
    fn only_recovery_keys_the_pinned_core_signed_for_this_node_are_remembered() {
        let dir = std::env::temp_dir().join(format!("waypoint-node-keys-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut node = Node::open(settings(&dir)).unwrap();
        let core = Identity::from_seed(&[1; 32]);
        let other = Identity::from_seed(&[2; 32]);
        let offer = |signer: &Identity, to: &str, seed: u8| {
            let key = B64.encode(Identity::from_seed(&[seed; 32]).public().as_bytes());
            let signature = signer
                .sign(wire::RECOVERY_KEY_LABEL, &wire::order_message(to, &key))
                .unwrap();
            RecoveryKey {
                key,
                signature: B64.encode(signature),
            }
        };
        let me = node.id_hex();
        let core_public = core.public();
        let someone_else = "00".repeat(32);
        for refused in [offer(&other, &me, 10), offer(&core, &someone_else, 10)] {
            assert!(node.pin_recovery(&core_public, &refused).is_err());
        }
        assert!(node.saved.recovery_keys.is_empty());
        for seed in [10, 11, 12, 13, 13] {
            node.pin_recovery(&core_public, &offer(&core, &me, seed))
                .unwrap();
        }
        // The newest few are kept, each once, and they survive a restart.
        let kept = |node: &Node, seed: u8| {
            let id = Identity::from_seed(&[seed; 32]).public().fingerprint();
            node.recovering(&fingerprint_hex(&id)).is_some()
        };
        let node = Node::open(settings(&dir)).unwrap();
        assert_eq!(node.saved.recovery_keys.len(), MOST_RECOVERY_KEYS);
        assert!(!kept(&node, 10), "the oldest went");
        assert!(kept(&node, 11) && kept(&node, 13));
        assert!(node.recovering("not a fingerprint").is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn only_orders_the_pinned_core_signed_with_a_current_term_are_obeyed() {
        let dir = std::env::temp_dir().join(format!("waypoint-node-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut node = Node::open(settings(&dir)).unwrap();
        let core = Identity::from_seed(&[1; 32]);
        let other = Identity::from_seed(&[2; 32]);
        node.saved.core_key = Some(B64.encode(core.public().as_bytes()));
        let order = |key: &Identity, to: &str, term: i64| {
            let order = serde_json::to_string(&Order {
                kind: Kind::Drop,
                piece: "ab".repeat(32),
                chunks: Vec::new(),
                term,
            })
            .unwrap();
            let signature = key
                .sign(wire::ORDER_LABEL, &wire::order_message(to, &order))
                .unwrap();
            SignedOrder {
                order,
                signature: B64.encode(signature),
            }
        };
        let me = node.id_hex();
        assert!(node.verified(&order(&core, &me, 3)).is_ok());
        assert!(
            node.verified(&order(&other, &me, 3)).is_err(),
            "not the pinned core"
        );
        assert!(
            node.verified(&order(&core, &"00".repeat(32), 3)).is_err(),
            "signed for another node"
        );
        assert!(
            node.verified(&order(&core, &me, 2)).is_err(),
            "an older term"
        );
        // The key, the pin and the term survive a restart.
        drop(node);
        let mut node = Node::open(settings(&dir)).unwrap();
        assert_eq!(node.id_hex(), me);
        assert!(node.verified(&order(&core, &me, 2)).is_err());
        assert!(node.verified(&order(&core, &me, 4)).is_ok());
        assert!(
            node.piece_path("../node-key").is_none(),
            "only piece ids become file names"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_settings_refuse_a_plain_address_a_small_offer_and_no_operator() {
        let dir = PathBuf::from("x");
        assert!(Settings::new(
            "http://core.example.org",
            dir.clone(),
            store::MIN_OFFERED,
            "op"
        )
        .is_err());
        assert!(Settings::new("https://c", dir.clone(), store::MIN_OFFERED - 1, "op").is_err());
        assert!(Settings::new("https://c", dir.clone(), store::MIN_OFFERED, "  ").is_err());
        assert!(Settings::new("https://c", PathBuf::new(), store::MIN_OFFERED, "op").is_err());
        assert!(Settings::new("http://127.0.0.1:9", dir, store::MIN_OFFERED, "op").is_ok());
    }
}
