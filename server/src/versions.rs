//! **Versions and signed deletions** (plan-d2.md, D2.3).
//!
//! Posts, comments, segment efforts, shared routes, segments and events may carry a **version
//! stamp**: the writer's identity-key signature over the kind, id, parent (a comment's post, an
//! effort's segment), a version number, and the digest of the item's own signed message. A
//! deletion may carry a **signed deletion** of the same kind, id and parent at a version. Both are
//! checked against the writer's published keys, and the item's version, and its deletion, are
//! kept here after the item itself is gone (one row per item, no times).
//!
//! The rules, the same as for backups (D2.1):
//! - a version must go past the stored one, deletions included (409, "a newer version of this
//!   item exists"; `GET /v1/versions/{kind}/{id}` says which);
//! - once an item is versioned, an unversioned write or deletion of it is refused (an older app:
//!   400, "update the app"), so nothing deleted comes back and no old version replaces a newer;
//! - an item made before versions works as before until it is first written with one.

use crate::db::Db;
use crate::lock;
use crate::routes::{authenticate, ApiError, ApiResult, Shared};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::signed;

/// The kinds that carry versions.
pub(crate) const KINDS: [&str; 6] = ["post", "comment", "effort", "route", "segment", "event"];

pub(crate) fn routes() -> Router<Shared> {
    Router::new().route("/v1/versions/{kind}/{id}", get(current))
}

/// A checked version or deletion, to record once the change itself is made.
pub(crate) struct Checked {
    version: i64,
    signature: Vec<u8>,
}

fn update_the_app() -> ApiError {
    ApiError::new(
        StatusCode::BAD_REQUEST,
        "this item is versioned: update the app to change it",
    )
}

fn newer_exists() -> ApiError {
    ApiError::new(StatusCode::CONFLICT, "a newer version of this item exists")
}

fn bad_signature() -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, "the signature does not match")
}

/// Refuses to make again, under another account, an item someone else deleted: that would erase
/// their signed deletion.
fn refuse_anothers_deleted(db: &Db, writer: &str, kind: &str, id: &str) -> Result<(), ApiError> {
    let theirs: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM item_versions
                       WHERE kind = ?1 AND item_id = ?2 AND deleted = 1 AND owner_id != ?3)",
        params![kind, id, writer],
        |r| r.get(0),
    )?;
    if theirs {
        return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
    }
    Ok(())
}

/// The stored version of an item (0: none, made before versions).
fn stored(db: &Db, kind: &str, id: &str) -> Result<i64, ApiError> {
    Ok(db
        .0
        .query_row(
            "SELECT version FROM item_versions WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0))
}

fn keys(db: &Db, account_id: &str) -> Result<waypoint_core::identity::PublicIdentity, ApiError> {
    db.identity_keys(account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "publish your identity keys first"))
}

/// How far ahead of the server's clock a version may be (versions are times in ms). Without a
/// limit, anyone allowed one write (a commenter, a club admin) could set a version nobody could
/// ever go past, and the owner could no longer change or remove the item.
const MAX_AHEAD_MS: i64 = 24 * 3600 * 1000;

fn not_too_far_ahead(v: i64) -> Result<(), ApiError> {
    if v > crate::now_ms() as i64 + MAX_AHEAD_MS {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "the version is ahead of the clock; check the phone's date and time",
        ));
    }
    Ok(())
}

/// Checks a write's version stamp against the writer's keys and the stored version. `item` is the
/// item's own signed message (`signed::post` and the rest), built from what was sent.
#[allow(clippy::too_many_arguments)]
pub(crate) fn check_write(
    db: &Db,
    writer: &str,
    kind: &str,
    id: &str,
    parent: &str,
    item: &[u8],
    version: Option<i64>,
    stamp: Option<&str>,
) -> Result<Option<Checked>, ApiError> {
    refuse_anothers_deleted(db, writer, kind, id)?;
    let have = stored(db, kind, id)?;
    match (version, stamp.filter(|s| !s.is_empty())) {
        (None, None) if have > 0 => Err(update_the_app()),
        (None, None) => Ok(None),
        (Some(v), Some(st)) if v > 0 => {
            not_too_far_ahead(v)?;
            let sig = crate::routes::decode_signature(st)?;
            let m = signed::version_stamp(kind, id, parent, v as u64, item);
            keys(db, writer)?
                .verify(signed::VERSION_LABEL, &m, &sig)
                .map_err(|_| bad_signature())?;
            if v <= have {
                return Err(newer_exists());
            }
            Ok(Some(Checked {
                version: v,
                signature: sig,
            }))
        }
        _ => Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "a version needs its stamp",
        )),
    }
}

/// Records a written version (nothing for one made before versions).
pub(crate) fn record_write(
    db: &Db,
    kind: &str,
    id: &str,
    owner: &str,
    c: Option<Checked>,
) -> Result<(), ApiError> {
    if let Some(c) = c {
        db.0.execute(
            "INSERT INTO item_versions (kind, item_id, owner_id, version, stamp, deleted, deletion)
             VALUES (?1, ?2, ?3, ?4, ?5, 0, NULL)
             ON CONFLICT(kind, item_id) DO UPDATE SET version = ?4, stamp = ?5, deleted = 0, deletion = NULL",
            params![kind, id, owner, c.version, c.signature],
        )?;
    }
    Ok(())
}

#[derive(Deserialize)]
struct Deletion {
    version: i64,
    signature: String,
}

/// Checks a deletion: the request body, empty from an older app, else `{version, signature}`
/// signed by the one deleting.
pub(crate) fn check_deletion(
    db: &Db,
    deleter: &str,
    kind: &str,
    id: &str,
    parent: &str,
    body: &[u8],
) -> Result<Option<Checked>, ApiError> {
    let have = stored(db, kind, id)?;
    if body.is_empty() {
        return if have > 0 {
            Err(update_the_app())
        } else {
            Ok(None)
        };
    }
    let d: Deletion = serde_json::from_slice(body)
        .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "bad message"))?;
    if d.version <= 0 {
        return Err(bad_signature());
    }
    not_too_far_ahead(d.version)?;
    let sig = crate::routes::decode_signature(&d.signature)?;
    let m = signed::deletion(kind, id, parent, d.version as u64);
    keys(db, deleter)?
        .verify(signed::DELETE_LABEL, &m, &sig)
        .map_err(|_| bad_signature())?;
    if d.version <= have {
        return Err(newer_exists());
    }
    Ok(Some(Checked {
        version: d.version,
        signature: sig,
    }))
}

/// Records a deletion, kept after the item goes.
pub(crate) fn record_deletion(
    db: &Db,
    kind: &str,
    id: &str,
    owner: &str,
    c: Option<Checked>,
) -> Result<(), ApiError> {
    if let Some(c) = c {
        db.0.execute(
            "INSERT INTO item_versions (kind, item_id, owner_id, version, stamp, deleted, deletion)
             VALUES (?1, ?2, ?3, ?4, NULL, 1, ?5)
             ON CONFLICT(kind, item_id) DO UPDATE SET version = ?4, stamp = NULL, deleted = 1, deletion = ?5",
            params![kind, id, owner, c.version, c.signature],
        )?;
    }
    Ok(())
}

#[derive(Serialize)]
struct Current {
    version: i64,
    deleted: bool,
    /// A deletion's signature (base64), so anyone can check it with the deleter's keys.
    #[serde(skip_serializing_if = "Option::is_none")]
    deletion: Option<String>,
}

/// An item's current version, and whether it was deleted: what a phone asks after a 409.
/// Whether `caller` may change or delete the item, and so read its version (versions are times:
/// they would tell anyone else when it was edited). Its owner; a comment's post owner; a club
/// event's admins.
pub(crate) fn may_change(
    db: &Db,
    caller: &str,
    kind: &str,
    id: &str,
    owner: &str,
) -> Result<bool, ApiError> {
    if owner == caller {
        return Ok(true);
    }
    Ok(match kind {
        "comment" => db
            .0
            .query_row(
                "SELECT p.owner_id FROM comments c JOIN posts p ON p.post_id = c.post_id WHERE c.comment_id = ?1",
                [id],
                |r| r.get::<_, String>(0),
            )
            .optional()?
            .is_some_and(|o| o == caller),
        "event" => {
            let club: Option<Option<String>> =
                db.0.query_row("SELECT club_id FROM events WHERE event_id = ?1", [id], |r| r.get(0)).optional()?;
            match club.flatten() {
                Some(club) => db
                    .membership(&club, caller)?
                    .is_some_and(|m| m.status == "active" && m.role != "member"),
                None => false,
            }
        }
        _ => false,
    })
}

async fn current(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((kind, id)): Path<(String, String)>,
) -> ApiResult<Current> {
    let c = authenticate(&s, &headers)?;
    if !KINDS.contains(&kind.as_str()) {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no such kind"));
    }
    let db = lock(&s.db);
    let row: Option<(i64, i64, Option<Vec<u8>>, String)> = db
        .0
        .query_row(
            "SELECT version, deleted, deletion, owner_id FROM item_versions WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    if let Some((_, _, _, owner)) = &row {
        if !may_change(&db, &c.account_id, &kind, &id, owner)? {
            return Err(ApiError::new(StatusCode::NOT_FOUND, "no such item"));
        }
    }
    Ok(Json(match row {
        Some((version, deleted, deletion, _)) => Current {
            version,
            deleted: deleted != 0,
            deletion: deletion.map(|d| B64.encode(d)),
        },
        None => Current {
            version: 0,
            deleted: false,
            deletion: None,
        },
    }))
}
