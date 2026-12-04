//! **Inboxes, mailboxes and feed tokens** (plan-d4-follows.md, D4.4): how follows work without
//! the server learning who follows whom.
//!
//! - **Inbox:** anyone may leave a sealed note for an account **without sign-in** (a follow
//!   request, an unfollow, a mailbox ID handed over: `core/src/notes.rs`). The server sees only
//!   that someone left something, from which network address; the recipient's phone opens it,
//!   checks the sender's signature, and drops what it does not want. Limited per address and per
//!   recipient; each recipient keeps its newest notes only.
//! - **Mailboxes:** an owner's phone leaves its follower key, sealed to a follower, under a random
//!   mailbox ID the follower chose. Anyone holding the ID may collect it, **without sign-in**; the
//!   server knows how many mailboxes an owner fills, not whose they are.
//! - **Feed tokens:** the owner publishes, signed, only the hash of the token its followers derive
//!   from the newest follower key. Showing the token (in the `X-Feed-Token` header) lets anyone
//!   read the owner's followers-only posts, still sealed, without saying who they are.

use crate::routes::{authenticate, decode, ApiError, ApiResult, Shared};
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;
use waypoint_core::notes;

/// Notes a recipient keeps; older ones go.
const KEEP_NOTES: i64 = 1000;
/// Notes one recipient may be sent in a day: large, so a few addresses cannot fill it.
const NOTES_PER_RECIPIENT_DAY: i64 = 2000;
/// Notes one address may send in an hour: small, but room for an owner's move-over (one note
/// per follower, paced by the app).
const NOTES_PER_ADDRESS_HOUR: u32 = 120;
/// Notes one recipient may be sent in an hour, counted apart from what is kept (so reading and
/// clearing the inbox does not reset it).
const NOTES_PER_RECIPIENT_HOUR: u32 = 300;
/// What one address may leave one account in an hour: its share of the limit above.
const NOTES_PER_PAIR_HOUR: u32 = 30;
/// Notes, mailboxes or envelopes listed per request.
const PAGE: i64 = 200;
const DAY_MS: i64 = 24 * 3600 * 1000;
/// Mailboxes one owner may fill: more than anyone has followers. Also the most IDs it may close
/// that never held anything.
const MAX_MAILBOXES: i64 = 20_000;

pub(crate) fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/inbox", get(read_inbox))
        .route("/v1/inbox/clear", post(clear_inbox))
        .route("/v1/inbox/{username}", post(leave_note))
        .route("/v1/mailboxes", get(my_mailboxes))
        .route(
            "/v1/mailboxes/{mailbox}",
            get(collect).put(fill).delete(empty),
        )
        .route("/v1/feed-token", put(publish_token))
        .route("/v1/people/{username}/feed-token", get(token_of))
        .layer(DefaultBodyLimit::max(notes::MAX_SEALED * 2))
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

// ---- inbox ----

#[derive(Deserialize)]
struct NoteIn {
    note: String,
}

/// Leaves a sealed note for an account. No sign-in: the note itself says who sent it, sealed.
async fn leave_note(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    Path(username): Path<String>,
    Json(req): Json<NoteIn>,
) -> Result<StatusCode, ApiError> {
    let note = decode(&req.note)?;
    if note.is_empty() || note.len() > notes::MAX_SEALED {
        return Err(bad("bad note"));
    }
    crate::ratelimit::costly(
        &s,
        addr.as_ref().map(|a| &a.0),
        "notes",
        NOTES_PER_ADDRESS_HOUR,
    )?;
    let nf = || ApiError::new(StatusCode::NOT_FOUND, "no such profile");
    let name = normalize(&username).ok_or_else(nf)?;
    let recipient = {
        let db = lock(&s.db);
        let p = db.person_by_name(&name)?.ok_or_else(nf)?;
        // Counted before the account's own limit, so what is refused here takes nothing from
        // what everyone else may still leave.
        crate::ratelimit::costly(
            &s,
            addr.as_ref().map(|a| &a.0),
            &format!("notes-pair:{}", p.account_id),
            NOTES_PER_PAIR_HOUR,
        )?;
        let to = crate::ratelimit::ClientAddr(p.account_id.clone());
        crate::ratelimit::costly(&s, Some(&to), "notes-to", NOTES_PER_RECIPIENT_HOUR)?;
        let now = now_ms() as i64;
        let today: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM inbox WHERE recipient_id = ?1 AND created_ms > ?2",
            params![p.account_id, now - DAY_MS],
            |r| r.get(0),
        )?;
        if today >= NOTES_PER_RECIPIENT_DAY {
            return Err(ApiError::rate_limited(
                "this inbox is full for today, try again tomorrow",
                3600,
            ));
        }
        db.0.execute(
            "INSERT INTO inbox (recipient_id, note, created_ms) VALUES (?1, ?2, ?3)",
            params![p.account_id, note, now],
        )?;
        db.0.execute(
            "DELETE FROM inbox WHERE recipient_id = ?1 AND id <= (
                SELECT id FROM inbox WHERE recipient_id = ?1 ORDER BY id DESC LIMIT 1 OFFSET ?2)",
            params![p.account_id, KEEP_NOTES],
        )?;
        p.account_id
    };
    // A wake-up that names nothing (no notice row, so older apps show nothing odd): the phone
    // checks its inbox when it next opens.
    crate::push::wake(&s, &recipient);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct After {
    #[serde(default)]
    after: i64,
}

#[derive(Serialize)]
struct NoteOut {
    id: i64,
    note: String,
    created_ms: i64,
}

#[derive(Serialize)]
struct Notes {
    notes: Vec<NoteOut>,
}

async fn read_inbox(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<After>,
) -> ApiResult<Notes> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT id, note, created_ms FROM inbox WHERE recipient_id = ?1 AND id > ?2 ORDER BY id LIMIT ?3",
    )?;
    let notes = stmt
        .query_map(params![c.account_id, q.after, PAGE], |r| {
            Ok(NoteOut {
                id: r.get(0)?,
                note: B64.encode(r.get::<_, Vec<u8>>(1)?),
                created_ms: r.get(2)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(Notes { notes }))
}

#[derive(Deserialize)]
struct UpTo {
    up_to: i64,
}

/// The phone has read (and kept what it wanted of) the notes up to `up_to`.
async fn clear_inbox(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<UpTo>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    lock(&s.db).0.execute(
        "DELETE FROM inbox WHERE recipient_id = ?1 AND id <= ?2",
        params![c.account_id, req.up_to],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

// ---- mailboxes ----

#[derive(Deserialize)]
struct Fill {
    epoch: i64,
    envelope: String,
}

/// The owner leaves a follower key, sealed to the follower, under the follower's mailbox ID.
async fn fill(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(mailbox): Path<String>,
    Json(req): Json<Fill>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !notes::valid_mailbox(&mailbox) {
        return Err(bad("bad mailbox"));
    }
    let envelope = decode(&req.envelope)?;
    if !waypoint_core::envelope::well_formed(&envelope) {
        return Err(bad("bad envelope"));
    }
    let db = lock(&s.db);
    let closed: bool =
        db.0.query_row(
            "SELECT 1 FROM closed_mailboxes WHERE mailbox = ?1",
            [&mailbox],
            |_| Ok(()),
        )
        .optional()?
        .is_some();
    if closed {
        return Err(ApiError::new(StatusCode::GONE, "that follower was removed"));
    }
    let current = db
        .scope_state(&crate::groups::followers_scope(&c.account_id))?
        .map(|x| x.epoch)
        .unwrap_or(0);
    if req.epoch < 1 || req.epoch > current {
        return Err(bad("no follower key for that epoch"));
    }
    let owner: Option<String> =
        db.0.query_row(
            "SELECT owner_id FROM mailboxes WHERE mailbox = ?1 LIMIT 1",
            [&mailbox],
            |r| r.get(0),
        )
        .optional()?;
    if owner.is_some_and(|o| o != c.account_id) {
        return Err(ApiError::new(StatusCode::CONFLICT, "that mailbox is taken"));
    }
    let mine: i64 = db.0.query_row(
        "SELECT COUNT(DISTINCT mailbox) FROM mailboxes WHERE owner_id = ?1",
        [&c.account_id],
        |r| r.get(0),
    )?;
    if mine >= MAX_MAILBOXES {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "too many mailboxes",
        ));
    }
    crate::routes::check_room(&s, &db, &c.account_id, envelope.len())?;
    db.0.execute(
        "INSERT INTO mailboxes (mailbox, epoch, owner_id, envelope, created_ms) VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(mailbox, epoch) DO UPDATE SET envelope = ?4",
        params![mailbox, req.epoch, c.account_id, envelope, now_ms() as i64],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Envelope {
    epoch: i64,
    envelope: String,
}

#[derive(Serialize)]
struct Collected {
    envelopes: Vec<Envelope>,
}

/// What is in a mailbox, to anyone holding its ID (no sign-in). An empty answer for an unknown ID
/// too, so asking says nothing about whether it exists.
async fn collect(State(s): State<Shared>, Path(mailbox): Path<String>) -> ApiResult<Collected> {
    if !notes::valid_mailbox(&mailbox) {
        return Err(bad("bad mailbox"));
    }
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT epoch, envelope FROM mailboxes WHERE mailbox = ?1 ORDER BY epoch DESC LIMIT ?2",
    )?;
    let envelopes = stmt
        .query_map(params![mailbox, PAGE], |r| {
            Ok(Envelope {
                epoch: r.get(0)?,
                envelope: B64.encode(r.get::<_, Vec<u8>>(1)?),
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(Collected { envelopes }))
}

/// The owner empties a mailbox (a follower removed).
async fn empty(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(mailbox): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !notes::valid_mailbox(&mailbox) {
        return Err(bad("bad mailbox"));
    }
    let db = lock(&s.db);
    let held = db.0.execute(
        "DELETE FROM mailboxes WHERE mailbox = ?1 AND owner_id = ?2",
        params![mailbox, c.account_id],
    )?;
    // A mailbox that held a key is always closed (a follower removed). Closing IDs that never
    // held one is limited, so made-up IDs cannot fill the disk.
    if held == 0 {
        crate::room::check_count(
            &db,
            "SELECT COUNT(*) FROM closed_mailboxes WHERE owner_id = ?1",
            [&c.account_id],
            MAX_MAILBOXES,
        )?;
    }
    // Closed for good, unless it is someone else's (then nothing happens, as before).
    db.0.execute(
        "INSERT OR IGNORE INTO closed_mailboxes (mailbox, owner_id)
         SELECT ?1, ?2 WHERE NOT EXISTS (SELECT 1 FROM mailboxes WHERE mailbox = ?1 AND owner_id != ?2)",
        params![mailbox, c.account_id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct MyMailbox {
    mailbox: String,
    /// The newest epoch left in it, so the owner's phone sees which still need the newest key.
    epoch: i64,
}

#[derive(Serialize)]
struct MyMailboxes {
    mailboxes: Vec<MyMailbox>,
}

async fn my_mailboxes(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<MyMailboxes> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT mailbox, MAX(epoch) FROM mailboxes WHERE owner_id = ?1 GROUP BY mailbox",
    )?;
    let mailboxes = stmt
        .query_map([&c.account_id], |r| {
            Ok(MyMailbox {
                mailbox: r.get(0)?,
                epoch: r.get(1)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(MyMailboxes { mailboxes }))
}

// ---- feed tokens ----

#[derive(Deserialize)]
struct TokenIn {
    epoch: i64,
    hash: String,
    signature: String,
}

/// The owner publishes the hash of its followers' feed token, signed.
async fn publish_token(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<TokenIn>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let hash: [u8; 32] = decode(&req.hash)?.try_into().map_err(|_| bad("bad hash"))?;
    let sig = crate::routes::decode_signature(&req.signature)?;
    if req.epoch < 1 {
        return Err(bad("bad epoch"));
    }
    let db = lock(&s.db);
    let keys = db
        .identity_keys(&c.account_id)?
        .ok_or_else(|| bad("publish your identity keys first"))?;
    keys.verify(
        notes::TOKEN_LABEL,
        &notes::token_message(&c.account_id, req.epoch as u64, &hash),
        &sig,
    )
    .map_err(|_| bad("the signature does not match"))?;
    db.0.execute(
        "INSERT INTO feed_tokens (owner_id, epoch, hash, signature) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(owner_id) DO UPDATE SET epoch = ?2, hash = ?3, signature = ?4",
        params![c.account_id, req.epoch, &hash[..], sig],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct TokenOut {
    epoch: i64,
    hash: String,
    signature: String,
}

/// An owner's published token hash and signature, so a phone can check the server's copy.
async fn token_of(State(s): State<Shared>, Path(username): Path<String>) -> ApiResult<TokenOut> {
    let nf = || ApiError::new(StatusCode::NOT_FOUND, "no such token");
    let name = normalize(&username).ok_or_else(nf)?;
    let db = lock(&s.db);
    let p = db.person_by_name(&name)?.ok_or_else(nf)?;
    let row: Option<(i64, Vec<u8>, Vec<u8>)> =
        db.0.query_row(
            "SELECT epoch, hash, signature FROM feed_tokens WHERE owner_id = ?1",
            [&p.account_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let (epoch, hash, sig) = row.ok_or_else(nf)?;
    Ok(Json(TokenOut {
        epoch,
        hash: B64.encode(hash),
        signature: B64.encode(sig),
    }))
}

/// Whether the request carries the owner's current feed token (`X-Feed-Token`, base64), compared
/// in constant time.
pub(crate) fn token_opens(
    db: &crate::db::Db,
    owner_id: &str,
    headers: &HeaderMap,
) -> Result<bool, ApiError> {
    let Some(t) = headers.get("x-feed-token").and_then(|v| v.to_str().ok()) else {
        return Ok(false);
    };
    let Ok(token) = <[u8; 32]>::try_from(B64.decode(t.trim()).unwrap_or_default()) else {
        return Ok(false);
    };
    let stored: Option<Vec<u8>> =
        db.0.query_row(
            "SELECT hash FROM feed_tokens WHERE owner_id = ?1",
            [owner_id],
            |r| r.get(0),
        )
        .optional()?;
    let Some(stored) = stored else {
        return Ok(false);
    };
    let given = notes::token_hash(&token);
    let mut diff = (stored.len() != 32) as u8;
    for (a, b) in given.iter().zip(stored.iter()) {
        diff |= a ^ b;
    }
    Ok(diff == 0)
}
