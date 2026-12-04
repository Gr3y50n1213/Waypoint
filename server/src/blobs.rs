//! Encrypted blob storage: the part of the server that holds a person's activities and routes.
//! Every blob arrives already encrypted on the phone, with its own key wrapped under the
//! account's master key. The server stores the bytes and cannot open them. It sees an id, a kind
//! word, a rounded size, and when it changed (docs/api/account-protocol.md, "Blob sync").
//!
//! **Signed headers** (plan-d2.md, D2.1): a blob from an up-to-date phone starts with a header
//! signed with the account's identity key, carrying a per-item counter; a deletion brings a signed
//! header with no body. The server checks both against the identity the account published, and
//! keeps what was signed signed: an unsigned version or deletion of a signed item is refused (an
//! older app), and a counter must go past the one stored, deletions included.

use crate::db::{DeleteOutcome, PutOutcome};
use crate::routes::{authenticate, decode, ApiError, ApiResult, Shared, SignedIn};
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use waypoint_core::identity::PublicIdentity;
use waypoint_core::sync;

/// Largest blob, before base64. A long activity with every sensor stream is a few megabytes.
pub const MAX_BLOB: usize = 16 * 1024 * 1024;
/// Request bodies carry the blob as base64 inside JSON.
const MAX_REQUEST: usize = MAX_BLOB / 3 * 4 + 64 * 1024;
const MAX_WRAPPED_KEY: usize = 256;
/// Items returned per listing; the client asks again from `next` while `more` is true.
const PAGE: usize = 500;
/// Most items one account may keep a row for, deletion markers included: far more than a
/// lifetime of activities, and few enough that making and deleting cannot fill the disk.
const MOST_ITEMS: i64 = 100_000;
/// The account's rows (?1), when the item being sent (?2) would add one; 0 when it has its row.
const ITEMS_BEFORE_A_NEW_ONE: &str = "SELECT COUNT(*) FROM blobs WHERE account_id = ?1
    AND NOT EXISTS (SELECT 1 FROM blobs WHERE account_id = ?1 AND blob_id = ?2)";

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/storage", get(storage))
        .route("/v1/blobs", get(list))
        .route("/v1/blobs/{id}", get(fetch).put(store).delete(remove))
        .route(
            "/v1/backup/health",
            get(health_backup).put(set_health_backup),
        )
        .layer(DefaultBodyLimit::max(MAX_REQUEST))
}

/// Ids are the 128-bit random ids the phone already uses, as 32 lower-case hex characters.
fn valid_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn valid_kind(kind: &str) -> bool {
    (1..=16).contains(&kind.len()) && kind.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
}

fn check_id(id: &str) -> Result<(), ApiError> {
    if valid_id(id) {
        Ok(())
    } else {
        Err(ApiError::new(StatusCode::BAD_REQUEST, "bad blob id"))
    }
}

#[derive(Serialize)]
struct Item {
    id: String,
    kind: String,
    seq: i64,
    size: i64,
    deleted: bool,
    /// The counter from the item's signed header; 0 for one made before signatures.
    counter: i64,
    /// A signed deletion's header (base64), so phones can check it.
    #[serde(skip_serializing_if = "Option::is_none")]
    tombstone: Option<String>,
}

#[derive(Serialize)]
struct Listing {
    items: Vec<Item>,
    /// Ask again with `since` set to this to continue.
    next: i64,
    more: bool,
    /// How many times the member has said no to health backup: a phone that sees it change sends
    /// its health items again as new (review of 306d78d, 3).
    health_cycle: i64,
}

#[derive(Deserialize)]
struct ListQuery {
    #[serde(default)]
    since: i64,
}

/// One allowance: what is used and the limit.
#[derive(Serialize)]
struct Allowance {
    used: u64,
    limit: u64,
}

/// What your account holds on this server against its allowances (plan-to-launch.md, phase E4),
/// for Backup health: locked backups, locked media, and what you wrote (posts, comments,
/// messages, events, shared routes). Your own numbers only.
#[derive(Serialize)]
struct Storage {
    backups: Allowance,
    media: Allowance,
    written: Allowance,
}

async fn storage(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Storage> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let backups: i64 = db.0.query_row(
        "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE account_id = ?1 AND deleted = 0",
        [&c.account_id],
        |r| r.get(0),
    )?;
    let media: i64 = db.0.query_row(
        "SELECT COALESCE(SUM(size), 0) FROM media WHERE owner_id = ?1",
        [&c.account_id],
        |r| r.get(0),
    )?;
    Ok(Json(Storage {
        backups: Allowance {
            used: backups.max(0) as u64,
            limit: s.config.quota_bytes,
        },
        media: Allowance {
            used: media.max(0) as u64,
            limit: s.config.media_quota_bytes,
        },
        written: Allowance {
            used: db.written_by(&c.account_id)?,
            limit: s.config.written_quota_bytes,
        },
    }))
}

async fn list(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<ListQuery>,
) -> ApiResult<Listing> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    // Read first: a "no" made while this page is read shows at the next page or run.
    let health_cycle = lock(&s.db).health_backup_cycles(&c.account_id)?;
    let mut rows = lock(&s.db).blob_list(&c.account_id, q.since.max(0), PAGE + 1)?;
    let more = rows.len() > PAGE;
    rows.truncate(PAGE);
    let next = rows.last().map(|r| r.seq).unwrap_or(q.since.max(0));
    Ok(Json(Listing {
        items: rows
            .into_iter()
            .map(|r| Item {
                id: r.id,
                kind: r.kind,
                seq: r.seq,
                size: r.size,
                deleted: r.deleted,
                counter: r.counter,
                tombstone: r.tombstone.map(|t| B64.encode(t)),
            })
            .collect(),
        next,
        more,
        health_cycle,
    }))
}

#[derive(Serialize)]
struct Fetched {
    kind: String,
    seq: i64,
    counter: i64,
    wrapped_key: String,
    data: String,
}

async fn fetch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Fetched> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    check_id(&id)?;
    let b = lock(&s.db)
        .blob_get(&c.account_id, &id)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such blob"))?;
    if b.deleted {
        return Err(ApiError::new(StatusCode::GONE, "deleted"));
    }
    Ok(Json(Fetched {
        kind: b.kind,
        seq: b.seq,
        counter: b.counter,
        wrapped_key: B64.encode(b.wrapped_key),
        data: B64.encode(b.body),
    }))
}

/// Health data in the backup: activities (heart rate, routes, times) and their details (effort,
/// notes), saved routes (they often start at home) and strength routines. Backing them up is
/// asked separately and can be taken back (GDPR article 9, docs/health-data.md); routes and
/// routines follow the same answer since the full review 2026-11-17, as the
/// consent page says. The places list (privacy zones and where routes start, ADR 0032) is
/// location data and follows it too. The follow list is not health data and is backed up either
/// way.
pub const HEALTH_KINDS: &[&str] = &["activity", "activity_info", "route", "strength", "places"];

fn is_health(kind: &str) -> bool {
    HEALTH_KINDS.contains(&kind)
}

#[derive(Serialize, Deserialize)]
struct HealthBackup {
    on: bool,
}

/// Whether this account backs up health data. On unless the member said no.
async fn health_backup(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<HealthBackup> {
    let c = authenticate(&s, &headers)?;
    let off = lock(&s.db).health_backup_off(&c.account_id)?;
    Ok(Json(HealthBackup { on: !off }))
}

/// The member's choice. No: the stored health items are emptied at once, and new ones are refused
/// until they say yes again. Other phones are not told to delete anything: their copies are theirs.
/// A token alone can only stop the backup, never delete what the phones hold.
async fn set_health_backup(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    Json(req): Json<HealthBackup>,
) -> ApiResult<HealthBackup> {
    lock(&s.db).set_health_backup(&c.account_id, req.on, now_ms() as i64)?;
    Ok(Json(HealthBackup { on: req.on }))
}

/// What a phone gets when it sends health data after the member said no on any of their phones.
pub const HEALTH_BACKUP_OFF: &str = "health backup is off";

#[derive(Deserialize)]
struct Store {
    kind: String,
    /// The blob's key, sealed under the master key (base64). The server cannot open it.
    wrapped_key: String,
    /// The encrypted blob (base64).
    data: String,
    /// The version this replaces: 0 for a new blob. A different number means another device
    /// changed it first, and the answer is 409 with the current version.
    #[serde(default)]
    base_seq: i64,
}

#[derive(Serialize)]
struct Seq {
    seq: i64,
}

async fn store(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    Path(id): Path<String>,
    Json(req): Json<Store>,
) -> Result<Json<Seq>, ApiError> {
    check_id(&id)?;
    if !valid_kind(&req.kind) {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad kind"));
    }
    if is_health(&req.kind) && lock(&s.db).health_backup_off(&c.account_id)? {
        return Err(ApiError::new(StatusCode::FORBIDDEN, HEALTH_BACKUP_OFF));
    }
    let wrapped = decode(&req.wrapped_key)?;
    let data = decode(&req.data)?;
    if wrapped.is_empty() || wrapped.len() > MAX_WRAPPED_KEY || data.is_empty() {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad blob"));
    }
    if data.len() > MAX_BLOB {
        return Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "blob too large",
        ));
    }
    let counter = signed_counter(&s, &c.account_id, &req.kind, &id, &wrapped, &data)?;
    check_server_room(&s, &c.account_id, &id, data.len())?;
    let put = lock(&s.db).blob_put(
        &c.account_id,
        &id,
        &req.kind,
        &wrapped,
        &data,
        req.base_seq,
        now_ms() as i64,
        s.config.quota_bytes,
        counter,
    );
    if !matches!(put, Ok(PutOutcome::Stored(_))) {
        crate::room::give_back(&s, data.len());
    }
    match put? {
        PutOutcome::Stored(seq) => Ok(Json(Seq { seq })),
        PutOutcome::Conflict(have) => Err(ApiError::behind(have)),
        PutOutcome::OverQuota => Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "storage limit reached",
        )),
        PutOutcome::Unsigned => Err(unsigned()),
        PutOutcome::HealthOff => Err(ApiError::new(StatusCode::FORBIDDEN, HEALTH_BACKUP_OFF)),
    }
}

/// Refuses an item that would pass the account's most items or the server's disk budget.
fn check_server_room(
    s: &Shared,
    account_id: &str,
    id: &str,
    adding: usize,
) -> Result<(), ApiError> {
    let db = lock(&s.db);
    crate::room::check_count(
        &db,
        ITEMS_BEFORE_A_NEW_ONE,
        rusqlite::params![account_id, id],
        MOST_ITEMS,
    )?;
    if !crate::room::server_fits(s, &db, adding)? {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "this server's storage is full",
        ));
    }
    Ok(())
}

/// What an older app gets when it writes over a signed item.
fn unsigned() -> ApiError {
    ApiError::new(
        StatusCode::BAD_REQUEST,
        "this item is signed: update the app to change it",
    )
}

fn bad_signature() -> ApiError {
    ApiError::new(
        StatusCode::BAD_REQUEST,
        "the blob's signature does not check",
    )
}

/// The account's published identity keys, which sign its headers.
fn identity_of(s: &Shared, account_id: &str) -> Result<PublicIdentity, ApiError> {
    let stored = lock(&s.db).identity(account_id)?.ok_or_else(|| {
        ApiError::new(StatusCode::BAD_REQUEST, "publish your identity keys first")
    })?;
    PublicIdentity::from_bytes(&stored.public).map_err(|_| ApiError::internal())
}

/// The counter from a blob's signed header, checked; 0 for a blob made before signatures.
fn signed_counter(
    s: &Shared,
    account_id: &str,
    kind: &str,
    id: &str,
    wrapped: &[u8],
    data: &[u8],
) -> Result<i64, ApiError> {
    // Only a version-2 blob has a header; the server never opened blobs before, so anything
    // else is stored as it was, as made before signatures.
    if data.first() != Some(&2) {
        return Ok(0);
    }
    let kind = sync::Kind::parse(kind).ok_or_else(bad_signature)?;
    let public = identity_of(s, account_id)?;
    match sync::check(&public, account_id, kind, id, wrapped, data) {
        // Far below the largest number, so going one past it never overflows on any phone.
        Ok(sync::Checked::Signed(n)) if n > 0 && n < 1 << 53 => Ok(n as i64),
        _ => Err(bad_signature()),
    }
}

#[derive(Deserialize)]
struct Remove {
    kind: String,
    /// The deletion's signed header (base64).
    tombstone: String,
}

/// Deletes a blob. An up-to-date phone sends `{kind, tombstone}`, the signed deletion; an older
/// one sends nothing, which only works for an item made before signatures.
async fn remove(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<Json<Seq>, ApiError> {
    check_id(&id)?;
    let signed = if body.is_empty() {
        None
    } else {
        let req: Remove = serde_json::from_slice(&body)
            .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
        let tomb = decode(&req.tombstone)?;
        let kind = sync::Kind::parse(&req.kind).ok_or_else(bad_signature)?;
        let public = identity_of(&s, &c.account_id)?;
        let n = sync::check_tombstone(&public, &c.account_id, kind, &id, &tomb)
            .map_err(|_| bad_signature())?;
        if n == 0 || n >= 1 << 53 {
            return Err(bad_signature());
        }
        Some((n as i64, tomb))
    };
    let out = lock(&s.db).blob_delete(
        &c.account_id,
        &id,
        now_ms() as i64,
        signed.as_ref().map(|(n, t)| (*n, t.as_slice())),
    )?;
    match out {
        DeleteOutcome::Deleted(seq) => Ok(Json(Seq { seq })),
        DeleteOutcome::Missing => Err(ApiError::new(StatusCode::NOT_FOUND, "no such blob")),
        DeleteOutcome::Unsigned => Err(unsigned()),
        DeleteOutcome::Stale(have) => Err(ApiError::behind(have)),
    }
}

#[cfg(test)]
mod tests {
    /// The query that empties health items when the member says no lists the same kinds as
    /// [super::HEALTH_KINDS] (one list in two places; ADR 0032 added "places").
    #[test]
    fn the_emptying_query_names_every_health_kind() {
        let quoted: Vec<String> = super::HEALTH_KINDS
            .iter()
            .map(|k| format!("'{k}'"))
            .collect();
        let list = format!("kind IN ({})", quoted.join(", "));
        assert!(
            include_str!("db.rs").contains(&list),
            "db.rs must use: {list}"
        );
    }
}
