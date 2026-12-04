//! Keeping the server safe without reading anyone's content (PLAN.md 6.2): reports, invite codes,
//! suspended accounts, and the host's admin commands (run on the server, never over the web).
//!
//! A report names an item and a reason code. Nobody reads reports (ADR 0029), so the words a
//! reporter types are not kept, and neither is anything an older app sends of a sealed item
//! (2026-11-25). The host sees counts and what the system did, never
//! who reported whom. Hosts can still hide public items, clear a profile and suspend accounts by
//! command, for a legal order.

use crate::db::Db;
use crate::routes::{authenticate, ApiError, Shared};
use crate::{lock, now_ms};
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use waypoint_core::identity::Identity;

const KINDS: &[&str] = &[
    "profile",
    "post",
    "comment",
    "message",
    "club",
    "event",
    "segment",
    "effort",
    "route",
    "challenge",
];
const REPORTS_PER_DAY: i64 = 20;
/// Items that can be hidden, and the table and id column that hold them.
const HIDEABLE: &[(&str, &str, &str)] = &[
    ("post", "posts", "post_id"),
    ("comment", "comments", "comment_id"),
    ("club", "clubs", "club_id"),
    ("event", "events", "event_id"),
    ("segment", "segments", "segment_id"),
    ("effort", "efforts", "effort_id"),
    ("route", "public_routes", "route_id"),
    ("challenge", "challenges", "challenge_id"),
];

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/reports", post(report))
        .route("/v1/verdicts/{kind}/{id}", axum::routing::get(verdict))
        .route("/v1/message-stops", axum::routing::get(message_stops))
        .route(
            "/v1/message-stops/{username}",
            axum::routing::delete(lift_message_stop),
        )
}

#[derive(Deserialize)]
struct Report {
    kind: String,
    id: String,
    /// What the reporter typed. Taken from older apps and dropped at once: nobody reads it
    /// (ADR 0029), so it is not kept (safety review M7). The reason code is what counts.
    #[serde(default, rename = "reason")]
    _reason: Option<String>,
    /// What the reporter saw of a sealed item, sent by older apps. Dropped at once like the
    /// typed reason: nobody reads reports, so it would only sit there readable (goals check
    /// 2026-11-25).
    #[serde(default, rename = "revealed")]
    _revealed: Option<String>,
    /// The reason as a code (moderation.rs `CODES`); none from an older app is "other".
    #[serde(default)]
    code: Option<String>,
    /// Whether the reporter's phone check (nudity or violence, run on their phone on the photos
    /// they saw) agrees. Advisory: counted only for sexual and violence reports, capped
    /// (moderation.rs `PHONE_EACH`).
    #[serde(default)]
    check: Option<bool>,
}

async fn report(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Report>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !KINDS.contains(&req.kind.as_str()) {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "unknown kind"));
    }
    if req.id.is_empty()
        || req.id.len() > 128
        || !req
            .id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"_.-".contains(&b))
    {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad id"));
    }
    let now = now_ms() as i64;
    // Only a report of something the reporter can see counts toward its score.
    let can_see = crate::moderation::reporter_can_see(&s, &c, &req.kind, &req.id);
    let db = lock(&s.db);
    let today: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM reports WHERE reporter_id = ?1 AND created_ms > ?2",
        params![c.account_id, now - 86_400_000],
        |r| r.get(0),
    )?;
    if today >= REPORTS_PER_DAY {
        return Err(ApiError::rate_limited("too many reports today", 3600));
    }
    let code = match req.code.as_deref() {
        Some(c) if crate::moderation::CODES.contains(&c) => c,
        Some(_) => {
            return Err(ApiError::new(
                StatusCode::BAD_REQUEST,
                "unknown reason code",
            ))
        }
        None => "other",
    };
    let check = if crate::moderation::CHECKED_CODES.contains(&code) {
        req.check
    } else {
        None
    };
    // A profile is reported by username but kept by account id, so a freed name never inherits
    // its reports; a message keeps its sender, so the report outlives the chat (full review
    // 2026-11-17).
    let (target_id, target_owner) = match req.kind.as_str() {
        "profile" => match db.person_by_name(&req.id)? {
            Some(p) => (p.account_id.clone(), Some(p.account_id)),
            None => return Err(ApiError::new(StatusCode::NOT_FOUND, "no such profile")),
        },
        "message" => (
            req.id.clone(),
            crate::moderation::owner_of(&db, "message", &req.id)?,
        ),
        _ => (req.id.clone(), None),
    };
    let report_id: String = db.0.query_row(
        "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code, phone_check, target_owner)
         VALUES (lower(hex(randomblob(16))), ?1, ?2, ?3, '', ?4, ?5, ?6, ?7) RETURNING report_id",
        params![c.account_id, req.kind, target_id, now, code, check, target_owner],
        |r| r.get(0),
    )?;
    if req.kind == "message" {
        // The reporter and the sender stop messaging each other at once, whatever else
        // happens (safety review H6); only the reporter can lift it.
        crate::moderation::stop_messages(&db, &c.account_id, &req.id, now)?;
    }
    let wake = crate::moderation::on_report(&s, &db, &report_id, can_see, now)?;
    drop(db);
    for account in wake {
        crate::push::wake(&s, &account);
    }
    Ok(StatusCode::CREATED)
}

// ---- invite codes ----

fn invite_hash(code: &str) -> Vec<u8> {
    let mut h = Sha256::new();
    h.update(b"waypoint invite v1");
    h.update(code.trim().to_uppercase().replace('-', "").as_bytes());
    h.finalize().to_vec()
}

impl Db {
    /// Whether an invite code is good (exists, unused, not expired).
    pub fn invite_ok(&self, code: &str, now: i64) -> rusqlite::Result<bool> {
        self.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM invites WHERE code_hash = ?1 AND used_by IS NULL AND expires_ms > ?2)",
            params![invite_hash(code), now],
            |r| r.get::<_, i64>(0).map(|n| n != 0),
        )
    }

    /// Marks an invite used by a new account. False when it was not good any more.
    pub fn use_invite(&self, code: &str, account: &str, now: i64) -> rusqlite::Result<bool> {
        Ok(self.0.execute(
            "UPDATE invites SET used_by = ?2, used_ms = ?3 WHERE code_hash = ?1 AND used_by IS NULL AND expires_ms > ?3",
            params![invite_hash(code), account, now],
        )? > 0)
    }

    pub fn is_suspended(&self, account: &str) -> rusqlite::Result<bool> {
        self.0.query_row(
            "SELECT COALESCE((SELECT suspended FROM accounts WHERE account_id = ?1), 0)",
            [account],
            |r| r.get::<_, i64>(0).map(|n| n != 0),
        )
    }
}

// ---- admin (command line) ----

/// Makes invite codes, valid for `days`. Returns the codes; only their hashes are kept.
pub fn make_invites(db: &Db, count: usize, days: i64) -> Result<Vec<String>, String> {
    const ALPHABET: &[u8; 32] = b"ABCDEFGHJKMNPQRSTVWXYZ0123456789";
    let now = now_ms() as i64;
    let mut out = Vec::new();
    for _ in 0..count {
        let mut b = [0u8; 12];
        getrandom::fill(&mut b).map_err(|_| "random number generator failed")?;
        let raw: String = b
            .iter()
            .map(|x| ALPHABET[(*x % 32) as usize] as char)
            .collect();
        let code = format!("{}-{}-{}", &raw[0..4], &raw[4..8], &raw[8..12]);
        db.0.execute(
            "INSERT INTO invites (code_hash, created_ms, expires_ms) VALUES (?1, ?2, ?3)",
            params![invite_hash(&code), now, now + days * 86_400_000],
        )
        .map_err(|e| e.to_string())?;
        out.push(code);
    }
    Ok(out)
}

/// Reports of the last 30 days as counts, for the owner (ADR 0029: a log without content):
/// (kind, reason code, still open, settled). Never who reported, never what anyone wrote.
pub type ReportCount = (String, String, i64, i64);

pub fn report_counts(db: &Db) -> Result<Vec<ReportCount>, String> {
    let now = now_ms() as i64;
    let mut stmt = db
        .0
        .prepare(
            "SELECT target_kind, code, SUM(settled_ms IS NULL), SUM(settled_ms IS NOT NULL) FROM reports
             WHERE created_ms > ?1 GROUP BY target_kind, code ORDER BY target_kind, code",
        )
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([now - 30 * 86_400_000], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<_, _>>().map_err(|e| e.to_string())
}

/// What the system did lately, newest first: (when, kind, action, why). Without the item or
/// the account it was about: the owner judges the system's numbers, never a member.
pub type ActionRow = (i64, String, String, String);

pub fn recent_actions(db: &Db, limit: i64) -> Result<Vec<ActionRow>, String> {
    let mut stmt =
        db.0.prepare("SELECT at_ms, kind, action, why FROM mod_log ORDER BY id DESC LIMIT ?1")
            .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([limit], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<_, _>>().map_err(|e| e.to_string())
}

/// Hides or shows a public item, with a verdict signed by this node (plan-d2.md, D2.4): the
/// version is the time in ms, past any earlier verdict on the item, and the verdict is kept so
/// anyone can check who decided and that no node quietly flipped it.
pub fn set_hidden(
    db: &Db,
    node: &Identity,
    kind: &str,
    id: &str,
    hidden: bool,
) -> Result<(), String> {
    let (_, table, column) = HIDEABLE
        .iter()
        .find(|(k, _, _)| *k == kind)
        .ok_or("kind is post, comment, club, event, segment, effort, route or challenge")?;
    let before: i64 =
        db.0.query_row(
            "SELECT version FROM verdicts WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| r.get(0),
        )
        .optional()
        .map_err(|e| e.to_string())?
        .unwrap_or(0);
    let version = (now_ms() as i64).max(before + 1);
    let m = waypoint_core::signed::verdict(kind, id, hidden, version as u64);
    let sig = node
        .sign(waypoint_core::signed::VERDICT_LABEL, &m)
        .map_err(|e| e.to_string())?;
    let n =
        db.0.execute(
            &format!("UPDATE {table} SET hidden = ?2 WHERE {column} = ?1"),
            params![id, hidden as i64],
        )
        .map_err(|e| e.to_string())?;
    if n == 0 {
        return Err(format!("no such {kind}"));
    }
    db.0.execute(
        "INSERT INTO verdicts (kind, item_id, hidden, version, node, signature) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT(kind, item_id) DO UPDATE SET hidden = ?3, version = ?4, node = ?5, signature = ?6",
        params![kind, id, hidden as i64, version, &node.public().fingerprint()[..], sig],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

#[derive(Serialize)]
struct VerdictOut {
    kind: String,
    id: String,
    hidden: bool,
    version: i64,
    /// The fingerprint of the node that signed it (base64).
    node: String,
    signature: String,
}

/// The latest verdict on an item, so anyone can check it with the node's key. 404 when none.
async fn verdict(
    State(s): State<Shared>,
    headers: HeaderMap,
    axum::extract::Path((kind, id)): axum::extract::Path<(String, String)>,
) -> Result<Json<VerdictOut>, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    if !HIDEABLE.iter().any(|(k, _, _)| *k == kind) {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no such kind"));
    }
    let db = lock(&s.db);
    // Posts and comments can be private: only their owner (and a comment's post owner) learns
    // when one was hidden. Everything else that can be hidden is public anyway.
    if kind == "post" || kind == "comment" {
        let owner: Option<String> =
            db.0.query_row(
                if kind == "post" {
                    "SELECT owner_id FROM posts WHERE post_id = ?1"
                } else {
                    "SELECT author_id FROM comments WHERE comment_id = ?1"
                },
                [&id],
                |r| r.get(0),
            )
            .optional()?;
        let allowed = match owner {
            Some(o) => crate::versions::may_change(&db, &c.account_id, &kind, &id, &o)?,
            None => false,
        };
        if !allowed {
            return Err(ApiError::new(StatusCode::NOT_FOUND, "no verdict"));
        }
    }
    let row: Option<(i64, i64, Vec<u8>, Vec<u8>)> = db
        .0
        .query_row(
            "SELECT hidden, version, node, signature FROM verdicts WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    let (hidden, version, node, sig) =
        row.ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no verdict"))?;
    use base64::{engine::general_purpose::STANDARD as B64, Engine};
    Ok(Json(VerdictOut {
        kind,
        id,
        hidden: hidden != 0,
        version,
        node: B64.encode(node),
        signature: B64.encode(sig),
    }))
}

/// Clears a profile's public text and photos and makes it private (for an abusive profile).
pub fn clear_profile(db: &Db, username: &str) -> Result<(), String> {
    let id = account_id(db, username)?;
    db.0.execute(
        "UPDATE profiles SET display_name = '', bio = '', bio_sealed = NULL, avatar = NULL, cover = NULL, is_public = 0, findable = 0, photo_rev = photo_rev + 1 WHERE account_id = ?1",
        [&id],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

/// Clears a profile's photos, cover and bio (public, sealed and the followers' copy), keeping
/// its name and settings: what moderation does to a reported profile (moderation.rs). The
/// member may set new ones.
pub fn clear_profile_media(db: &Db, account_id: &str) -> rusqlite::Result<()> {
    db.0.execute(
        "UPDATE profiles SET bio = '', bio_sealed = NULL, bio_locked = NULL, bio_locked_epoch = 0, avatar = NULL, cover = NULL,
                avatar_epoch = 0, cover_epoch = 0, photo_rev = photo_rev + 1 WHERE account_id = ?1",
        [account_id],
    )?;
    Ok(())
}

#[derive(Serialize)]
struct Stops {
    /// People you reported a message from: neither of you can message the other.
    people: Vec<String>,
}

/// The message stops your reports made (the sender is never told who stopped what).
async fn message_stops(
    State(s): State<Shared>,
    headers: HeaderMap,
) -> Result<Json<Stops>, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT a.username FROM message_stops m JOIN accounts a ON a.account_id = m.sender_id WHERE m.reporter_id = ?1 ORDER BY m.created_ms",
    )?;
    let people = stmt
        .query_map([&c.account_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(Json(Stops { people }))
}

/// Lifts a message stop your report made. Only the reporter can; the sender cannot.
async fn lift_message_stop(
    State(s): State<Shared>,
    headers: HeaderMap,
    axum::extract::Path(username): axum::extract::Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let name = waypoint_core::account::normalize_username(&username)
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such stop"))?;
    let n = lock(&s.db).0.execute(
        "DELETE FROM message_stops WHERE reporter_id = ?1 AND sender_id = (SELECT account_id FROM accounts WHERE username = ?2)",
        params![c.account_id, name],
    )?;
    if n == 0 {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no such stop"));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Suspends an account (its sessions end; it may sign in again only to an appeal-only session,
/// routes.rs `authenticate_appeal_only`) or lifts that.
pub fn set_suspended(db: &Db, username: &str, suspended: bool) -> Result<(), String> {
    let id = account_id(db, username)?;
    db.0.execute(
        "UPDATE accounts SET suspended = ?2 WHERE account_id = ?1",
        params![id, suspended as i64],
    )
    .map_err(|e| e.to_string())?;
    // So moderation never lifts what the owner decided (moderation::lift_suspensions).
    crate::moderation::note_owner_suspension(db, &id, suspended, now_ms() as i64)
        .map_err(|e| e.to_string())?;
    if suspended {
        db.0.execute("DELETE FROM sessions WHERE account_id = ?1", [&id])
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub(crate) fn account_id(db: &Db, username: &str) -> Result<String, String> {
    let name = waypoint_core::account::normalize_username(username).ok_or("not a username")?;
    db.0.query_row(
        "SELECT account_id FROM accounts WHERE username = ?1",
        [name],
        |r| r.get(0),
    )
    .optional()
    .map_err(|e| e.to_string())?
    .ok_or_else(|| "no such account".into())
}

/// Text from a report as it is printed in the terminal: control and invisible characters shown
/// as escapes (\u{1b}), so nothing someone typed can move the cursor, recolour the terminal or
/// reach its clipboard.
pub fn plain(s: &str) -> String {
    s.chars()
        .flat_map(|c| {
            if c.is_control() || crate::profiles::invisible(c) {
                c.escape_unicode().collect::<Vec<_>>()
            } else {
                vec![c]
            }
        })
        .collect()
}
