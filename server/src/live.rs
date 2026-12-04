//! Live share (ADR 0009): while you record, the people you chose see where you are. The phone
//! makes a key for this one recording and seals it to each chosen person (the same hybrid
//! envelope as follower and club keys); every update is locked with it. The server holds the
//! envelopes and the locked updates, and can read neither.
//!
//! Rules the server keeps, whatever a phone sends:
//! - The owner's phone chooses the viewers (it offers only people it follows both ways; the
//!   server no longer sees follows, plan-d4-follows.md). The server refuses blocked people, and
//!   a share stops for a viewer at once when one blocks the other. At most three run at once.
//! - Only the owner adds updates, and only while the share is open.
//! - Ending a share deletes it and every update. A share that hears nothing for 12 hours is
//!   deleted too (a phone that died), so nothing lingers.

use crate::db::Db;
use crate::posts::valid_id;
use crate::routes::{authenticate, decode, ApiError, ApiResult, Caller, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;

const MAX_VIEWERS: usize = 20;
/// Live shares one account may run at once.
const MAX_RUNNING: i64 = 3;
const MAX_UPDATE: usize = 4096;
const MAX_UPDATES: i64 = 3000;
/// Nothing for this long and the share is gone (a phone that died mid-recording).
const QUIET_MS: i64 = 12 * 3600 * 1000;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/live", get(watching).post(start))
        .route("/v1/live/{id}", get(read).delete(end))
        .route("/v1/live/{id}/updates/{seq}", put(add))
        .route(
            "/v1/live/{id}/viewers/{username}",
            axum::routing::delete(drop_viewer),
        )
        .route(
            "/v1/live/viewers/{username}",
            axum::routing::delete(drop_everywhere),
        )
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

fn gone() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such live share")
}

/// Whether `a` and `b` may share live: neither blocks the other. Who follows whom both ways is
/// the owner's phone's to decide (it keeps the follow list, plan-d4-follows.md): it offers only
/// people it follows both ways, and the viewers are the ones it chose.
fn mutual(db: &Db, a: &str, b: &str) -> rusqlite::Result<bool> {
    Ok(!db.is_blocked_either_way(a, b)?)
}

/// Deletes shares that went quiet.
pub(crate) fn tidy(db: &Db, now: i64) -> rusqlite::Result<()> {
    db.0.execute(
        "DELETE FROM live_shares WHERE last_ms < ?1",
        [now - QUIET_MS],
    )?;
    Ok(())
}

#[derive(Deserialize)]
struct ViewerIn {
    username: String,
    /// The share's key sealed to this person (from the phone's account_group_seal).
    envelope: String,
}

#[derive(Deserialize)]
struct Start {
    id: String,
    viewers: Vec<ViewerIn>,
}

#[derive(Serialize)]
struct Started {
    /// The people who could not be chosen (not following each other, blocked, unknown).
    refused: Vec<String>,
    viewers: Vec<String>,
}

async fn start(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Start>,
) -> ApiResult<Started> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&req.id) {
        return Err(bad("bad live share id"));
    }
    if req.viewers.is_empty() || req.viewers.len() > MAX_VIEWERS {
        return Err(bad("choose between 1 and 20 people"));
    }
    let now = now_ms() as i64;
    let mut ok: Vec<(String, String, Vec<u8>)> = Vec::new();
    let mut refused = Vec::new();
    {
        let db = lock(&s.db);
        tidy(&db, now)?;
        if db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM live_shares WHERE share_id = ?1)",
            [&req.id],
            |r| r.get::<_, i64>(0),
        )? != 0
        {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        // Old shares were tidied above, so these are the ones still running.
        let running: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM live_shares WHERE owner_id = ?1",
            [&c.account_id],
            |r| r.get(0),
        )?;
        if running >= MAX_RUNNING {
            return Err(ApiError::rate_limited(
                "three live shares are running already; stop one first",
                60,
            ));
        }
        for v in &req.viewers {
            let Some(name) = normalize(&v.username) else {
                refused.push(v.username.clone());
                continue;
            };
            let Some(p) = db.person_by_name(&name)? else {
                refused.push(v.username.clone());
                continue;
            };
            if p.account_id == c.account_id || !mutual(&db, &c.account_id, &p.account_id)? {
                refused.push(name);
                continue;
            }
            let bytes = decode(&v.envelope)?;
            if !waypoint_core::envelope::well_formed(&bytes) {
                return Err(bad("bad envelope"));
            }
            ok.push((p.account_id, name, bytes));
        }
        if ok.is_empty() {
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "live share is only for people who follow you and whom you follow",
            ));
        }
        let tx = db.0.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO live_shares (share_id, owner_id, created_ms, last_ms) VALUES (?1, ?2, ?3, ?3)",
            params![req.id, c.account_id, now],
        )?;
        for (id, _, env) in &ok {
            tx.execute(
                "INSERT INTO live_viewers (share_id, viewer_id, envelope) VALUES (?1, ?2, ?3)",
                params![req.id, id, env],
            )?;
        }
        tx.commit()?;
    }
    // Wake the viewers' phones: a content-free push, as all of Waypoint's are.
    for (id, _, _) in &ok {
        crate::push::wake(&s, id);
    }
    Ok(Json(Started {
        refused,
        viewers: ok.into_iter().map(|(_, n, _)| n).collect(),
    }))
}

#[derive(Deserialize)]
struct UpdateIn {
    /// Locked with the share's key on the phone; the server cannot read it.
    body: String,
}

async fn add(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, seq)): Path<(String, i64)>,
    Json(req): Json<UpdateIn>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if seq < 1 {
        return Err(bad("updates are numbered from 1"));
    }
    let body = decode(&req.body)?;
    if body.is_empty() || body.len() > MAX_UPDATE {
        return Err(bad("update empty or too large"));
    }
    let now = now_ms() as i64;
    let db = lock(&s.db);
    tidy(&db, now)?;
    let owner: Option<String> =
        db.0.query_row(
            "SELECT owner_id FROM live_shares WHERE share_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    if owner.as_deref() != Some(c.account_id.as_str()) {
        return Err(gone());
    }
    db.0.execute(
        "INSERT INTO live_updates (share_id, seq, body, time_ms) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(share_id, seq) DO NOTHING",
        params![id, seq, body, now],
    )?;
    db.0.execute(
        "UPDATE live_shares SET last_ms = ?2 WHERE share_id = ?1",
        params![id, now],
    )?;
    // Only the newest updates are kept: a long day out stays small.
    db.0.execute(
        "DELETE FROM live_updates WHERE share_id = ?1 AND seq <= (SELECT MAX(seq) FROM live_updates WHERE share_id = ?1) - ?2",
        params![id, MAX_UPDATES],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Watched {
    id: String,
    owner: String,
    owner_account_id: String,
    envelope: String,
    started_ms: i64,
    last_ms: i64,
}

#[derive(Serialize)]
struct WatchList {
    live: Vec<Watched>,
}

/// The live shares you are a viewer of, now.
async fn watching(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<WatchList> {
    let c = authenticate(&s, &headers)?;
    let now = now_ms() as i64;
    let db = lock(&s.db);
    tidy(&db, now)?;
    let mut st = db.0.prepare(
        "SELECT l.share_id, a.username, l.owner_id, v.envelope, l.created_ms, l.last_ms
         FROM live_viewers v JOIN live_shares l ON l.share_id = v.share_id
         JOIN accounts a ON a.account_id = l.owner_id
         WHERE v.viewer_id = ?1 ORDER BY l.created_ms DESC",
    )?;
    let rows: Vec<(Watched, String)> = st
        .query_map([&c.account_id], |r| {
            Ok((
                Watched {
                    id: r.get(0)?,
                    owner: r.get(1)?,
                    owner_account_id: r.get(2)?,
                    envelope: B64.encode(r.get::<_, Vec<u8>>(3)?),
                    started_ms: r.get(4)?,
                    last_ms: r.get(5)?,
                },
                r.get::<_, String>(2)?,
            ))
        })?
        .collect::<Result<_, _>>()?;
    let mut live = Vec::new();
    for (w, owner) in rows {
        if mutual(&db, &c.account_id, &owner)? {
            live.push(w);
        }
    }
    Ok(Json(WatchList { live }))
}

#[derive(Deserialize)]
struct After {
    #[serde(default)]
    after: i64,
}

#[derive(Serialize)]
struct UpdateOut {
    seq: i64,
    body: String,
    time_ms: i64,
}

#[derive(Serialize)]
struct Updates {
    updates: Vec<UpdateOut>,
    last_ms: i64,
}

/// May [c] see share [id]: its owner, or a viewer who still follows the owner both ways.
fn may_see(db: &Db, c: &Caller, id: &str) -> Result<i64, ApiError> {
    let row: Option<(String, i64)> =
        db.0.query_row(
            "SELECT owner_id, last_ms FROM live_shares WHERE share_id = ?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let (owner, last) = row.ok_or_else(gone)?;
    if owner == c.account_id {
        return Ok(last);
    }
    let viewer: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM live_viewers WHERE share_id = ?1 AND viewer_id = ?2)",
        params![id, c.account_id],
        |r| r.get::<_, i64>(0).map(|n| n != 0),
    )?;
    if !viewer || !mutual(db, &c.account_id, &owner)? {
        return Err(gone());
    }
    Ok(last)
}

async fn read(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<After>,
) -> ApiResult<Updates> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    tidy(&db, now_ms() as i64)?;
    let last_ms = may_see(&db, &c, &id)?;
    let mut st = db.0.prepare("SELECT seq, body, time_ms FROM live_updates WHERE share_id = ?1 AND seq > ?2 ORDER BY seq LIMIT 500")?;
    let updates = st
        .query_map(params![id, q.after], |r| {
            Ok(UpdateOut {
                seq: r.get(0)?,
                body: B64.encode(r.get::<_, Vec<u8>>(1)?),
                time_ms: r.get(2)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(Updates { updates, last_ms }))
}

/// Ends a share: it and every update are deleted at once.
/// The owner takes one viewer off a share at once (their phone does, when it stops following
/// them or removes them as a follower).
async fn drop_viewer(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, username)): Path<(String, String)>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let owner: Option<String> =
        db.0.query_row(
            "SELECT owner_id FROM live_shares WHERE share_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    if owner.as_deref() != Some(c.account_id.as_str()) {
        return Err(gone());
    }
    if let Some(name) = waypoint_core::account::normalize_username(&username) {
        if let Some(p) = db.person_by_name(&name)? {
            db.0.execute(
                "DELETE FROM live_viewers WHERE share_id = ?1 AND viewer_id = ?2",
                params![id, p.account_id],
            )?;
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Takes someone off every share of yours at once (your phone does when you remove them as a
/// follower, stop following them, or block them).
async fn drop_everywhere(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    if let Some(name) = waypoint_core::account::normalize_username(&username) {
        if let Some(p) = db.person_by_name(&name)? {
            db.0.execute(
                "DELETE FROM live_viewers WHERE viewer_id = ?2
                 AND share_id IN (SELECT share_id FROM live_shares WHERE owner_id = ?1)",
                params![c.account_id, p.account_id],
            )?;
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn end(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let n = lock(&s.db).0.execute(
        "DELETE FROM live_shares WHERE share_id = ?1 AND owner_id = ?2",
        params![id, c.account_id],
    )?;
    if n == 0 {
        return Err(gone());
    }
    Ok(StatusCode::NO_CONTENT)
}
