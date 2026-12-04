//! The **ledger** on this node (docs/design-collective.md, sections 4 and 5; plan-to-launch
//! phase D1). Today's single server is the sequencer: it checks each account entry against the
//! rules in `waypoint_core::account_log`, appends it, and signs heads. Witness countersigning
//! between nodes arrives with the cluster (D3); until then a head carries the sequencer's
//! signature only, and says so (no `cosigs`).
//!
//! What is stored, all of it public by design: each entry (an account ID, public keys, a name
//! **label** and a day), the label each account holds, and the signed heads. No username is
//! stored here; a label is a VRF output only the name key can make (`waypoint_core::names`).
//! The log is append-only, so deleting an account adds a Delete entry and frees its label; the
//! account's old public keys stay in the history, as in any transparency log.
//!
//! This node is also the **credential node**: after a fresh password sign-in it co-signs the
//! two entries an owner needs when no older phone is at hand (`cosign`): adding the phone in
//! their hand, and resetting the account. It signs nothing else, and never without the
//! password having just been proven.
//!
//! What an entry does to sessions here: removing a device ends that device's sessions (and any
//! session no device is known for, but the caller's), and a reset ends every session but the
//! one that brought it. The session that brings a new
//! device's entry (the first entry, an added device, a reset) is that device's from then on.
//!
//! Deleting an account stays one step, with one check (a fresh login, `devices::delete_account`):
//! the node writes the Delete entry itself then. A Delete entry sent by a phone is refused.
//!
//! Lock order: the ledger, then the database.

use crate::routes::{authenticate, ApiError, ApiResult, Caller, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account_log::{
    self, AccountState, Action, Entry, Signatures, SignedEntry, MAX_DEVICES,
};
use waypoint_core::identity::{Identity, PublicIdentity};
use waypoint_core::ledger::{self as core_ledger, Hash, Head, Log, SignedHead};
use waypoint_core::names::{Label, NameKey};
use waypoint_core::nodes::TrustedNode;

/// A new head is signed at most this often, so entries are batched (design section 4).
pub const HEAD_EVERY_MS: u64 = 60_000;
/// A head older than this is re-signed when asked for, so phones always see a fresh one.
pub const HEAD_REFRESH_MS: u64 = 4 * 60_000;
/// The most entries one account may add in a day.
pub const ENTRIES_PER_DAY: i64 = 10;
/// The largest entry accepted (a few hybrid keys and signatures fit easily).
pub const MAX_ENTRY_BYTES: usize = 32 * 1024;

const DAY_MS: u64 = 24 * 60 * 60 * 1000;

pub(crate) fn today() -> u32 {
    (now_ms() / DAY_MS) as u32
}

/// This node's in-memory copy of the log, and the name key it labels names with.
pub struct Ledger {
    log: Log,
    names: NameKey,
}

impl Ledger {
    pub(crate) fn load(db: &crate::db::Db, names: NameKey) -> rusqlite::Result<Self> {
        Ok(Self {
            log: Log::from_leaves(db.ledger_leaves()?),
            names,
        })
    }

    /// Takes in entries another program wrote to the database: the host's `admin delete`
    /// closes an account's chain beside the running server.
    fn catch_up(&mut self, db: &crate::db::Db) -> rusqlite::Result<()> {
        // The last number, not a count: this runs for requests that need no sign-in.
        let held: i64 = db.0.query_row(
            "SELECT COALESCE(MAX(idx) + 1, 0) FROM ledger_entries",
            [],
            |r| r.get(0),
        )?;
        if held as u64 != self.log.size() {
            self.reload(db)?;
        }
        Ok(())
    }

    /// Rebuilds the tree from the entries in the database (after a copy took the primary's).
    pub(crate) fn reload(&mut self, db: &crate::db::Db) -> rusqlite::Result<()> {
        self.log = Log::from_leaves(db.ledger_leaves()?);
        Ok(())
    }

    pub(crate) fn name_public(&self) -> [u8; 32] {
        self.names.public()
    }
}

impl crate::db::Db {
    fn ledger_leaves(&self) -> rusqlite::Result<Vec<Hash>> {
        let mut stmt = self
            .0
            .prepare("SELECT leaf FROM ledger_entries ORDER BY idx")?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for r in rows {
            let b = r?;
            out.push(b.as_slice().try_into().map_err(|_| {
                rusqlite::Error::InvalidColumnType(0, "leaf".into(), rusqlite::types::Type::Blob)
            })?);
        }
        Ok(out)
    }

    fn ledger_entries_of(&self, account_id: &str) -> rusqlite::Result<Vec<(u64, Vec<u8>)>> {
        let mut stmt = self
            .0
            .prepare("SELECT idx, entry FROM ledger_entries WHERE account_id = ?1 ORDER BY idx")?;
        let rows = stmt.query_map([account_id], |r| {
            Ok((r.get::<_, i64>(0)? as u64, r.get(1)?))
        })?;
        rows.collect()
    }

    fn ledger_entries_today(&self, account_id: &str, day: u32) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COUNT(*) FROM ledger_entries WHERE account_id = ?1 AND day = ?2",
            params![account_id, day],
            |r| r.get(0),
        )
    }

    fn ledger_state(&self, account_id: &str) -> rusqlite::Result<Option<Vec<u8>>> {
        self.0
            .query_row(
                "SELECT state FROM ledger_state WHERE account_id = ?1",
                [account_id],
                |r| r.get(0),
            )
            .optional()
    }

    fn label_owner(&self, label: &Label) -> rusqlite::Result<Option<String>> {
        self.0
            .query_row(
                "SELECT account_id FROM ledger_labels WHERE label = ?1",
                [&label[..]],
                |r| r.get(0),
            )
            .optional()
    }

    fn latest_head(&self) -> rusqlite::Result<Option<Vec<u8>>> {
        self.0
            .query_row(
                "SELECT signed FROM ledger_heads ORDER BY size DESC, time_ms DESC LIMIT 1",
                [],
                |r| r.get(0),
            )
            .optional()
    }
}

/// Why an entry was refused, in words the app can show.
fn refused(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

/// The account's state as its accepted entries left it (kept beside the log, so old entries
/// are never re-judged against today's node list).
pub(crate) fn state_of(
    db: &crate::db::Db,
    account_id: &str,
) -> Result<Option<AccountState>, ApiError> {
    match db.ledger_state(account_id)? {
        Some(b) => Ok(Some(
            postcard::from_bytes(&b).map_err(|_| ApiError::internal())?,
        )),
        None => Ok(None),
    }
}

/// This node as the only trusted node, while there is no signed node list (today's single
/// server): it is the credential node and the moderation node.
pub(crate) fn standalone_nodes(key: &Identity, public_url: Option<&str>) -> Vec<TrustedNode> {
    vec![waypoint_core::nodes::standalone(
        key.public(),
        public_url.unwrap_or(""),
    )]
}

/// Takes the database's write lock before anything of the account is read. The host's
/// `admin delete` is another program writing this log: an entry must be made from what is there
/// once it has finished, or one account could get two entries with the same number.
fn writing(db: &crate::db::Db) -> rusqlite::Result<rusqlite::Transaction<'_>> {
    rusqlite::Transaction::new_unchecked(&db.0, rusqlite::TransactionBehavior::Immediate)
}

/// Writes one accepted entry, the label it holds and the account's new state, inside the
/// caller's transaction. Returns the entry's leaf hash, to add to the log once committed.
fn store(
    tx: &rusqlite::Connection,
    index: u64,
    account_id: &str,
    day: u32,
    bytes: &[u8],
    new_label: Option<Label>,
    after: &AccountState,
) -> Result<Hash, ApiError> {
    let leaf = core_ledger::leaf_hash(bytes);
    tx.execute(
        "INSERT INTO ledger_entries (idx, account_id, day, leaf, entry) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![index as i64, account_id, day, &leaf[..], bytes],
    )?;
    if let Some(label) = new_label {
        tx.execute(
            "DELETE FROM ledger_labels WHERE account_id = ?1",
            [account_id],
        )?;
        tx.execute(
            "INSERT INTO ledger_labels (label, account_id) VALUES (?1, ?2)",
            params![&label[..], account_id],
        )?;
    }
    if after.deleted {
        tx.execute(
            "DELETE FROM ledger_labels WHERE account_id = ?1",
            [account_id],
        )?;
    }
    let state = postcard::to_stdvec(after).map_err(|_| ApiError::internal())?;
    tx.execute(
        "INSERT OR REPLACE INTO ledger_state (account_id, state) VALUES (?1, ?2)",
        params![account_id, state],
    )?;
    Ok(leaf)
}

/// Checks one entry from the signed-in caller against the account's history and the label
/// rules, appends it, and applies what it means for the account's sessions on this node.
pub(crate) fn submit(
    ledger: &mut Ledger,
    db: &crate::db::Db,
    nodes: &[TrustedNode],
    c: &Caller,
    is_fresh: bool,
    bytes: &[u8],
) -> Result<u64, ApiError> {
    let caller_account = c.account_id.as_str();
    if bytes.len() > MAX_ENTRY_BYTES {
        return Err(refused("entry too large"));
    }
    let e = SignedEntry::decode(bytes).map_err(|_| refused("not a ledger entry"))?;
    let en = &e.entry;
    if en.account_id != caller_account {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "not your account"));
    }
    let day = today();
    if en.day != day {
        return Err(refused("the entry's day must be today"));
    }
    let tx = writing(db)?;
    if db.ledger_entries_today(caller_account, day)? >= ENTRIES_PER_DAY {
        return Err(ApiError::rate_limited(
            "too many account changes today",
            3600,
        ));
    }
    // Deleting the account is asked for on the account page, after a fresh login; the node
    // writes the entry then (`record_deletion`). An unlocked phone alone cannot end an account.
    if matches!(en.action, Action::Delete) {
        return Err(refused("delete the account from its account page"));
    }
    // Any session may bring the account's first entry, and a phone may take itself out (signing
    // out). Every other change needs a password or passkey sign-in of the last few minutes, as
    // approving a device does today: a stolen, unlocked phone must not add its thief's phone,
    // take out the owner's others, or change the keys.
    let needs_fresh = match &en.action {
        Action::Create { .. } => false,
        Action::RemoveDevice { device } => c.device.as_deref() != Some(&device[..]),
        _ => true,
    };
    if needs_fresh && !is_fresh {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    // A phone approved by QR code may add a device (itself, joining) and nothing else that
    // needs a fresh sign-in: not take others out, change keys, passkeys or the credential.
    if needs_fresh && c.via == "pairing" && !matches!(en.action, Action::AddDevice { .. }) {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    let before = state_of(db, caller_account)?;
    let after = account_log::apply(before.as_ref(), &e, nodes).map_err(|err| match err {
        account_log::LogError::OutOfOrder => {
            ApiError::new(StatusCode::CONFLICT, "not the next entry for this account")
        }
        account_log::LogError::Signature | account_log::LogError::UnknownDevice => {
            refused("a signature is missing or wrong")
        }
        account_log::LogError::NodeNotAllowed => refused("a node that may not sign this signed it"),
        account_log::LogError::Deleted => refused("the account is deleted"),
        account_log::LogError::TooMany => refused("too many devices or passkeys"),
        account_log::LogError::Generation => ApiError::new(
            StatusCode::CONFLICT,
            "the credential generation must go up by one",
        ),
        _ => refused("that change is not allowed"),
    })?;
    // A label may only be the label of the caller's own username, and only one account holds it.
    let new_label = match &en.action {
        Action::Create { label, .. } | Action::Rename { label } => Some(*label),
        _ => None,
    };
    if let Some(label) = new_label {
        let (own, _) = ledger
            .names
            .label(&c.username)
            .map_err(|_| refused("not an allowed username"))?;
        if own != label {
            return Err(refused("the label is not your username's label"));
        }
        if let Some(holder) = db.label_owner(&label)? {
            if holder != caller_account {
                return Err(ApiError::new(StatusCode::CONFLICT, "that name is taken"));
            }
        }
    }
    // The first entry names the identity keys the account already published, if it has: the
    // ledger and what followers were handed must never disagree. (Published later, the keys
    // must match the ledger: `profiles::put_identity`.)
    if let Action::Create { identity, .. } = &en.action {
        if db
            .identity(caller_account)?
            .is_some_and(|have| have.public != *identity)
        {
            return Err(refused(
                "these are not the identity keys this account published",
            ));
        }
    }
    ledger.catch_up(db)?;
    let index = ledger.log.size();
    let leaf = store(&tx, index, caller_account, day, bytes, new_label, &after)?;
    // What the entry means for sessions on this node.
    let newest = after.devices.last().map(|(fp, _)| *fp);
    let bind = match &en.action {
        // The removed device's sessions end. So do sessions no device key is known for (older
        // sign-ins that never brought an entry), other than the caller's own: a removed device
        // must not keep a way in because nobody recorded whose session it held.
        Action::RemoveDevice { device } => {
            tx.execute(
                "DELETE FROM sessions WHERE account_id = ?1
                 AND (device_fp = ?2 OR (device_fp IS NULL AND token_hash <> ?3))",
                params![caller_account, &device[..], c.token_hash],
            )?;
            None
        }
        Action::Reset { .. } => {
            tx.execute(
                "DELETE FROM sessions WHERE account_id = ?1 AND token_hash <> ?2",
                params![caller_account, c.token_hash],
            )?;
            newest
        }
        // The phone that brings a new device's entry is that device, unless this session
        // already belongs to another one.
        Action::Create { .. } | Action::AddDevice { .. } if c.device.is_none() => newest,
        _ => None,
    };
    if let Some(fp) = bind {
        tx.execute(
            "UPDATE sessions SET device_fp = ?2 WHERE token_hash = ?1",
            params![c.token_hash, &fp[..]],
        )?;
    }
    // Which devices may sign in with their key here (`device_trust`).
    match &en.action {
        Action::Create { .. } | Action::AddDevice { .. } => {
            if let Some(fp) = newest {
                tx.execute(
                    "INSERT OR IGNORE INTO device_trust (account_id, device_fp) VALUES (?1, ?2)",
                    params![caller_account, &fp[..]],
                )?;
            }
        }
        Action::RemoveDevice { device } => {
            tx.execute(
                "DELETE FROM device_trust WHERE account_id = ?1 AND device_fp = ?2",
                params![caller_account, &device[..]],
            )?;
        }
        Action::Reset { .. } => {
            tx.execute(
                "DELETE FROM device_trust WHERE account_id = ?1",
                [caller_account],
            )?;
            if let Some(fp) = newest {
                tx.execute(
                    "INSERT INTO device_trust (account_id, device_fp) VALUES (?1, ?2)",
                    params![caller_account, &fp[..]],
                )?;
            }
        }
        _ => {}
    }
    tx.commit()?;
    ledger.log.push_leaf(leaf);
    Ok(index)
}

/// When an account is deleted on this node: a Delete entry signed by this node (the moderation
/// node, today) closes the account's chain and frees its name label. Nothing to do for an
/// account that never had an entry, or is already closed.
pub(crate) fn record_deletion(
    ledger: &mut Ledger,
    db: &crate::db::Db,
    key: &Identity,
    nodes: &[TrustedNode],
    account_id: &str,
) -> Result<(), ApiError> {
    let tx = writing(db)?;
    let Some(state) = state_of(db, account_id)?.filter(|st| !st.deleted) else {
        return Ok(());
    };
    let day = today().max(state.day);
    let entry = account_log::next_entry(&state, day, Action::Delete);
    let node = account_log::sign::node(key, &entry).map_err(|_| ApiError::internal())?;
    let e = SignedEntry {
        entry,
        sigs: Signatures {
            node: Some(node),
            ..Default::default()
        },
    };
    let after = account_log::apply(Some(&state), &e, nodes).map_err(|_| ApiError::internal())?;
    let bytes = e.encode().map_err(|_| ApiError::internal())?;
    ledger.catch_up(db)?;
    let index = ledger.log.size();
    let leaf = store(&tx, index, account_id, day, &bytes, None, &after)?;
    tx.commit()?;
    ledger.log.push_leaf(leaf);
    Ok(())
}

/// The newest signed head, signing a new one when entries are waiting (at most once a minute)
/// or the last one is getting old.
pub(crate) fn current_head(
    ledger: &Ledger,
    db: &crate::db::Db,
    key: &Identity,
    now: u64,
) -> Result<SignedHead, ApiError> {
    let last: Option<SignedHead> = match db.latest_head()? {
        Some(b) => Some(postcard::from_bytes(&b).map_err(|_| ApiError::internal())?),
        None => None,
    };
    if let Some(h) = &last {
        let age = now.saturating_sub(h.head.time_ms);
        let waiting = ledger.log.size() > h.head.size;
        if (!waiting || age < HEAD_EVERY_MS) && age < HEAD_REFRESH_MS {
            return Ok(h.clone());
        }
    }
    let head = Head {
        log: log_id(key),
        size: ledger.log.size(),
        root: ledger.log.root(),
        time_ms: now.max(last.as_ref().map_or(0, |h| h.head.time_ms)),
    };
    let signed = core_ledger::sign_head(key, head).map_err(|_| ApiError::internal())?;
    let bytes = postcard::to_stdvec(&signed).map_err(|_| ApiError::internal())?;
    db.0.execute(
        "INSERT OR REPLACE INTO ledger_heads (size, time_ms, signed) VALUES (?1, ?2, ?3)",
        params![head.size as i64, head.time_ms as i64, bytes],
    )?;
    Ok(signed)
}

/// The log is named by the key of the server that started it.
fn log_id(key: &Identity) -> [u8; 32] {
    key.public().fingerprint()
}

// ---- HTTP ----

pub(crate) fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/ledger/head", get(head))
        .route("/v1/ledger/consistency", get(consistency))
        .route("/v1/ledger/accounts/{id}", get(account))
        .route("/v1/ledger/entries", post(add_entry))
        .route("/v1/ledger/cosign", post(cosign))
        .route("/v1/names/{username}", get(name))
}

#[derive(Serialize)]
struct HeadOut {
    /// The postcard-encoded `SignedHead`.
    head: String,
    /// The name key's public half, so the app can check labels.
    name_key: String,
    /// This node's public key (`PublicIdentity` bytes), which signs the head. The phone keeps
    /// the first one it sees and refuses another, until signed node lists exist.
    node: String,
}

async fn head(State(s): State<Shared>) -> ApiResult<HeadOut> {
    let mut l = lock(&s.ledger);
    let db = lock(&s.db);
    // What another program added (the host's command line) is in the head too.
    l.catch_up(&db)?;
    let h = current_head(&l, &db, &s.server_key, now_ms())?;
    let bytes = postcard::to_stdvec(&h).map_err(|_| ApiError::internal())?;
    Ok(Json(HeadOut {
        head: B64.encode(bytes),
        name_key: B64.encode(l.name_public()),
        node: B64.encode(s.server_key.public().as_bytes()),
    }))
}

#[derive(Deserialize)]
struct Sizes {
    old: u64,
    new: u64,
}

#[derive(Serialize)]
struct ProofOut {
    proof: Vec<String>,
}

async fn consistency(State(s): State<Shared>, Query(q): Query<Sizes>) -> ApiResult<ProofOut> {
    let l = lock(&s.ledger);
    let p = l
        .log
        .consistency_proof(q.old, q.new)
        .ok_or_else(|| refused("no such sizes"))?;
    Ok(Json(ProofOut {
        proof: p.iter().map(|h| B64.encode(h)).collect(),
    }))
}

#[derive(Serialize)]
struct AccountEntry {
    index: u64,
    entry: String,
    /// Inclusion proof at `size`; empty for entries newer than the head (not yet proven).
    proof: Vec<String>,
}

#[derive(Serialize)]
struct AccountOut {
    size: u64,
    /// The signed head the proofs are for (postcard `SignedHead`).
    head: String,
    entries: Vec<AccountEntry>,
}

async fn account(State(s): State<Shared>, Path(id): Path<String>) -> ApiResult<AccountOut> {
    let mut l = lock(&s.ledger);
    let db = lock(&s.db);
    l.catch_up(&db)?;
    let h = current_head(&l, &db, &s.server_key, now_ms())?;
    let size = h.head.size;
    let entries = db
        .ledger_entries_of(&id)?
        .into_iter()
        .map(|(index, bytes)| AccountEntry {
            index,
            entry: B64.encode(bytes),
            proof: if index < size {
                l.log
                    .inclusion_proof(index, size)
                    .unwrap_or_default()
                    .iter()
                    .map(|p| B64.encode(p))
                    .collect()
            } else {
                Vec::new()
            },
        })
        .collect();
    let head = B64.encode(postcard::to_stdvec(&h).map_err(|_| ApiError::internal())?);
    Ok(Json(AccountOut {
        size,
        head,
        entries,
    }))
}

#[derive(Deserialize)]
struct EntryIn {
    entry: String,
}

#[derive(Serialize)]
struct EntryOut {
    index: u64,
}

async fn add_entry(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(body): Json<EntryIn>,
) -> ApiResult<EntryOut> {
    let c = authenticate(&s, &headers)?;
    // A phone approved by QR code counts as fresh only to add itself (checked in `submit`).
    let is_fresh = crate::routes::fresh_session(&s, &c).is_ok();
    let bytes = B64.decode(body.entry).map_err(|_| refused("not base64"))?;
    let nodes = standalone_nodes(&s.server_key, s.config.public_url.as_deref());
    let mut l = lock(&s.ledger);
    let db = lock(&s.db);
    let index = submit(&mut l, &db, &nodes, &c, is_fresh, &bytes)?;
    Ok(Json(EntryOut { index }))
}

#[derive(Serialize)]
struct CosignOut {
    /// This node's key fingerprint.
    node: String,
    signature: String,
}

/// This node's signature, as the credential node, on an entry the phone is about to send
/// (`entry` here is the bare `Entry`, not yet a `SignedEntry`). Only right after a password or
/// passkey sign-in or another device's approval, only for the caller's own account, only for the
/// next entry in its chain, and only for the two changes that may lack an older phone: adding a
/// device, and (password or passkey only) resetting the account.
/// The signature alone changes nothing: the entry still needs its other signatures.
async fn cosign(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(body): Json<EntryIn>,
) -> ApiResult<CosignOut> {
    let c = authenticate(&s, &headers)?;
    // The password, a passkey, or another device's approval (QR code), which itself needed a
    // fresh password or passkey sign-in on that device. Never a device key: it proves the
    // phone, not the person.
    if !matches!(c.via.as_str(), "password" | "passkey" | "pairing") {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "sign in with your password to do this",
        ));
    }
    crate::routes::fresh_session(&s, &c)?;
    if body.entry.len() > MAX_ENTRY_BYTES * 2 {
        return Err(refused("entry too large"));
    }
    let bytes = B64.decode(body.entry).map_err(|_| refused("not base64"))?;
    let entry: Entry = postcard::from_bytes(&bytes).map_err(|_| refused("not a ledger entry"))?;
    if entry.account_id != c.account_id {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "not your account"));
    }
    if entry.day != today() {
        return Err(refused("the entry's day must be today"));
    }
    {
        let db = lock(&s.db);
        if db.ledger_entries_today(&c.account_id, entry.day)? >= ENTRIES_PER_DAY {
            return Err(ApiError::rate_limited(
                "too many account changes today",
                3600,
            ));
        }
        let state = state_of(&db, &c.account_id)?
            .filter(|st| !st.deleted)
            .ok_or_else(|| refused("this account has no entries in the ledger"))?;
        if entry.seq != state.seq + 1 || entry.prev != state.last {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "not the next entry for this account",
            ));
        }
        let key = |k: &[u8]| {
            PublicIdentity::from_bytes(k)
                .map(|p| p.fingerprint())
                .map_err(|_| refused("not a key"))
        };
        match &entry.action {
            Action::AddDevice { device } => {
                if state.has_device(&key(device)?) || state.devices.len() >= MAX_DEVICES {
                    return Err(refused("that change is not allowed"));
                }
            }
            Action::Reset {
                identity,
                device,
                generation,
            } => {
                // A reset puts out every device, so it rests on the person's own credential,
                // never on another device's word.
                if c.via == "pairing" {
                    return Err(ApiError::new(
                        StatusCode::FORBIDDEN,
                        "sign in with your password to do this",
                    ));
                }
                key(identity)?;
                key(device)?;
                if *generation != state.generation + 1 {
                    return Err(ApiError::new(
                        StatusCode::CONFLICT,
                        "the credential generation must go up by one",
                    ));
                }
            }
            _ => return Err(refused("this node does not co-sign that change")),
        }
    }
    let (node, signature) =
        account_log::sign::node(&s.server_key, &entry).map_err(|_| ApiError::internal())?;
    Ok(Json(CosignOut {
        node: B64.encode(node),
        signature: B64.encode(signature),
    }))
}

#[derive(Serialize)]
struct NameOut {
    label: String,
    proof: String,
    /// The account holding the name, if any.
    account_id: Option<String>,
}

/// A name's label, with the proof that it is the right one, and who holds it. The same as the
/// existing profile lookup by username reveals; the ledger itself never holds the name.
async fn name(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> ApiResult<NameOut> {
    authenticate(&s, &headers)?;
    let l = lock(&s.ledger);
    let (label, proof) = l
        .names
        .label(&username)
        .map_err(|_| refused("not an allowed username"))?;
    let account_id = lock(&s.db).label_owner(&label)?;
    Ok(Json(NameOut {
        label: B64.encode(label),
        proof: B64.encode(proof),
        account_id,
    }))
}
