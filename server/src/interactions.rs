//! Cheers, comments and the notification inbox (docs/api/social-api.md). Muting is kept on the
//! phone (plan-d4.md, D4.1).
//!
//! A comment is sealed on the phone under the same audience key as its post (or plain on a
//! public post), and signed by its author, so the server stores it without reading it.
//! Notifications hold only who did what to which item: never content. Each new one also wakes
//! the person's phones with an empty push (`push`).

use crate::db::Db;
use crate::posts::{valid_id, visible_post_with};
use crate::routes::{authenticate, decode, ApiError, ApiResult, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};

/// Largest comment body, sealed.
const MAX_COMMENT: usize = 16 * 1024;
/// Notifications kept per person; older ones are dropped.
const KEEP_NOTIFICATIONS: i64 = 1000;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/posts/{id}/cheer", post(cheer).delete(uncheer))
        .route("/v1/posts/{id}/cheers", get(cheers))
        .route("/v1/posts/{id}/comments", get(comments))
        .route(
            "/v1/posts/{id}/comments/{comment}",
            axum::routing::put(add_comment).delete(remove_comment),
        )
        .route("/v1/notifications", get(inbox))
        .route("/v1/notifications/read", post(mark_read))
}

impl Db {
    /// (cheers, whether `viewer` cheered, comments) for a post.
    pub fn post_counts(&self, post_id: &str, viewer: &str) -> rusqlite::Result<(i64, bool, i64)> {
        self.0.query_row(
            "SELECT (SELECT COUNT(*) FROM cheers WHERE post_id = ?1),
                    EXISTS(SELECT 1 FROM cheers WHERE post_id = ?1 AND account_id = ?2),
                    (SELECT COUNT(*) FROM comments WHERE post_id = ?1 AND hidden = 0)",
            params![post_id, viewer],
            |r| Ok((r.get(0)?, r.get::<_, i64>(1)? != 0, r.get(2)?)),
        )
    }

    /// Records a notification, unless the recipient and the actor have blocked each other, or it is
    /// about themselves. True when one was recorded.
    pub fn notify(
        &self,
        recipient: &str,
        kind: &str,
        actor: Option<&str>,
        target: &str,
        now_ms: i64,
    ) -> rusqlite::Result<bool> {
        if let Some(a) = actor {
            if a == recipient || self.is_blocked_either_way(recipient, a)? {
                return Ok(false);
            }
            // Toggling (cheer, uncheer, cheer) tells the same person the same thing once, and
            // one account can wake others at most 60 times an hour.
            let (same, hour): (i64, i64) = self.0.query_row(
                "SELECT
                    (SELECT COUNT(*) FROM notifications WHERE account_id = ?1 AND kind = ?2 AND actor_id = ?3 AND target = ?4 AND created_ms > ?5 - 21600000),
                    (SELECT COUNT(*) FROM notifications WHERE actor_id = ?3 AND created_ms > ?5 - 3600000)",
                params![recipient, kind, a, target, now_ms],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            if same > 0 || hour >= 60 {
                return Ok(false);
            }
        }
        self.0.execute(
            "INSERT INTO notifications (account_id, kind, actor_id, target, created_ms) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![recipient, kind, actor, target, now_ms],
        )?;
        self.0.execute(
            "DELETE FROM notifications WHERE account_id = ?1 AND id <= (
                SELECT id FROM notifications WHERE account_id = ?1 ORDER BY id DESC LIMIT 1 OFFSET ?2)",
            params![recipient, KEEP_NOTIFICATIONS],
        )?;
        Ok(true)
    }
}

/// Records a notification and wakes the recipient's phones.
impl Db {
    /// Records a notice of a moderation decision, with the rule that decided it and how (EU DSA
    /// articles 16(5) and 17). Never names anyone: there is no actor. True when one was recorded.
    pub fn notify_decision(
        &self,
        recipient: &str,
        kind: &str,
        target: &str,
        rule: Option<&str>,
        decided: &str,
        now_ms: i64,
    ) -> rusqlite::Result<bool> {
        if !self.notify(recipient, kind, None, target, now_ms)? {
            return Ok(false);
        }
        self.0.execute(
            "UPDATE notifications SET rule = ?2, decided = ?3 WHERE id = ?1",
            params![self.0.last_insert_rowid(), rule, decided],
        )?;
        Ok(true)
    }
}

pub(crate) fn notify(
    s: &Shared,
    recipient: &str,
    kind: &str,
    actor: Option<&str>,
    target: &str,
) -> Result<(), ApiError> {
    let recorded = lock(&s.db).notify(recipient, kind, actor, target, now_ms() as i64)?;
    if recorded {
        crate::push::wake(s, recipient);
    }
    Ok(())
}

// ---- cheers ----

async fn cheer(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    let added = {
        let db = lock(&s.db);
        crate::young::check(
            &s,
            &db,
            &c.account_id,
            crate::young::Kind::Cheer,
            now_ms() as i64,
        )?;
        db.0.execute(
            "INSERT OR IGNORE INTO cheers (post_id, account_id, created_ms) VALUES (?1, ?2, ?3)",
            params![p.post_id, c.account_id, now_ms() as i64],
        )? > 0
    };
    if added {
        notify(&s, &p.owner_id, "cheer", Some(&c.account_id), &p.post_id)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn uncheer(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    lock(&s.db).0.execute(
        "DELETE FROM cheers WHERE post_id = ?1 AND account_id = ?2",
        params![p.post_id, c.account_id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Names {
    people: Vec<String>,
}

/// Who cheered, leaving out anyone blocked either way.
async fn cheers(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Names> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT a.username FROM cheers ch JOIN accounts a ON a.account_id = ch.account_id
         WHERE ch.post_id = ?1
           AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?2 AND b.blocked_id = ch.account_id) OR (b.blocker_id = ch.account_id AND b.blocked_id = ?2))
         ORDER BY ch.created_ms LIMIT 500",
    )?;
    let people = stmt
        .query_map(params![p.post_id, c.account_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(Json(Names { people }))
}

// ---- comments ----

#[derive(Serialize)]
struct CommentOut {
    id: String,
    author: String,
    author_account_id: String,
    epoch: i64,
    body: String,
    signature: String,
    created_ms: i64,
}

#[derive(Serialize)]
struct Comments {
    comments: Vec<CommentOut>,
}

async fn comments(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Comments> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT cm.comment_id, a.username, cm.author_id, cm.epoch, cm.body, cm.signature, cm.created_ms
         FROM comments cm JOIN accounts a ON a.account_id = cm.author_id
         WHERE cm.post_id = ?1 AND cm.hidden = 0
           AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?2 AND b.blocked_id = cm.author_id) OR (b.blocker_id = cm.author_id AND b.blocked_id = ?2))
         ORDER BY cm.created_ms LIMIT 1000",
    )?;
    let comments = stmt
        .query_map(params![p.post_id, c.account_id], |r| {
            Ok(CommentOut {
                id: r.get(0)?,
                author: r.get(1)?,
                author_account_id: r.get(2)?,
                epoch: r.get(3)?,
                body: B64.encode(r.get::<_, Vec<u8>>(4)?),
                signature: B64.encode(r.get::<_, Vec<u8>>(5)?),
                created_ms: r.get(6)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(Comments { comments }))
}

#[derive(Deserialize)]
struct NewComment {
    #[serde(default)]
    epoch: i64,
    body: String,
    signature: String,
    /// Version stamp (versions.rs); absent from older apps.
    #[serde(default)]
    version: Option<i64>,
    #[serde(default)]
    stamp: Option<String>,
}

async fn add_comment(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, comment_id)): Path<(String, String)>,
    Json(req): Json<NewComment>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    if !valid_id(&comment_id) {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad comment id"));
    }
    let body = decode(&req.body)?;
    let signature = crate::routes::decode_signature(&req.signature)?;
    if body.is_empty() || body.len() > MAX_COMMENT {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "comment empty or too long",
        ));
    }
    // A public post's comments are plain; others are sealed under the post's own key epoch.
    let expected_epoch = if p.audience == "public" { 0 } else { p.epoch };
    if req.epoch != expected_epoch {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "use the post's key epoch",
        ));
    }
    {
        let db = lock(&s.db);
        crate::routes::check_room(&s, &db, &c.account_id, body.len())?;
        let taken = db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM comments WHERE comment_id = ?1)",
            [&comment_id],
            |r| r.get::<_, i64>(0),
        )? != 0;
        // Nor an id a child-safety hold was ever on (moderation.rs).
        if taken || crate::moderation::id_retired(&db, "comment", &comment_id)? {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        crate::young::check(
            &s,
            &db,
            &c.account_id,
            crate::young::Kind::Comment,
            now_ms() as i64,
        )?;
        let keys = db
            .identity_keys(&c.account_id)?
            .ok_or_else(|| ApiError::new(StatusCode::CONFLICT, "publish identity keys first"))?;
        let m = waypoint_core::signed::comment(&comment_id, &p.post_id, req.epoch as u64, &body);
        keys.verify(waypoint_core::signed::COMMENT_LABEL, &m, &signature)
            .map_err(|_| ApiError::new(StatusCode::BAD_REQUEST, "the signature does not match"))?;
        let v = crate::versions::check_write(
            &db,
            &c.account_id,
            "comment",
            &comment_id,
            &p.post_id,
            &m,
            req.version,
            req.stamp.as_deref(),
        )?;
        // The change and its version are kept together or not at all.
        let tx = db.0.unchecked_transaction()?;
        db.0.execute(
            "INSERT INTO comments (comment_id, post_id, author_id, epoch, body, signature, created_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![comment_id, p.post_id, c.account_id, req.epoch, body, signature, now_ms() as i64],
        )?;
        crate::versions::record_write(&db, "comment", &comment_id, &c.account_id, v)?;
        tx.commit()?;
    }
    notify(&s, &p.owner_id, "comment", Some(&c.account_id), &p.post_id)?;
    Ok(StatusCode::CREATED)
}

/// The comment's author or the post's owner may remove it.
async fn remove_comment(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, comment_id)): Path<(String, String)>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    let db = lock(&s.db);
    let author: Option<String> =
        db.0.query_row(
            "SELECT author_id FROM comments WHERE comment_id = ?1 AND post_id = ?2",
            params![comment_id, p.post_id],
            |r| r.get(0),
        )
        .optional()?;
    // Who may delete it is checked first: anyone else is told "no such comment", whether it is
    // held or not, so nothing says a hold exists (review 2026-11-25, server #10).
    let may = author
        .as_deref()
        .is_some_and(|a| a == c.account_id || p.owner_id == c.account_id);
    match author {
        Some(_) if may && crate::moderation::held(&db, "comment", &comment_id)? => {
            Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "this comment is kept while a report about it is settled",
            ))
        }
        Some(a) if may => {
            // Signed by whoever deletes it: its author, or the post's owner.
            let d = crate::versions::check_deletion(
                &db,
                &c.account_id,
                "comment",
                &comment_id,
                &p.post_id,
                &body,
            )?;
            // The change and its version are kept together or not at all.
            let tx = db.0.unchecked_transaction()?;
            db.0.execute("DELETE FROM comments WHERE comment_id = ?1", [&comment_id])?;
            crate::versions::record_deletion(&db, "comment", &comment_id, &a, d)?;
            tx.commit()?;
            Ok(StatusCode::NO_CONTENT)
        }
        _ => Err(ApiError::new(StatusCode::NOT_FOUND, "no such comment")),
    }
}

// ---- notifications ----

#[derive(Deserialize)]
struct Since {
    #[serde(default)]
    after: i64,
}

#[derive(Serialize)]
struct Note {
    id: i64,
    kind: String,
    actor: Option<String>,
    target: String,
    created_ms: i64,
    read: bool,
    /// On a moderation notice: the community-rule code that decided it (a reason code).
    #[serde(skip_serializing_if = "Option::is_none")]
    rule: Option<String>,
    /// On a moderation notice: how it was decided ("reports", "hold", "appeal"; "notice" later).
    #[serde(skip_serializing_if = "Option::is_none")]
    decided: Option<String>,
}

#[derive(Serialize)]
struct Inbox {
    notifications: Vec<Note>,
    unread: i64,
}

async fn inbox(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<Since>,
) -> ApiResult<Inbox> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT n.id, n.kind, a.username, n.target, n.created_ms, n.read, n.rule, n.decided FROM notifications n
         LEFT JOIN accounts a ON a.account_id = n.actor_id
         WHERE n.account_id = ?1 AND n.id > ?2 ORDER BY n.id DESC LIMIT 200",
    )?;
    let notifications = stmt
        .query_map(params![c.account_id, q.after], |r| {
            Ok(Note {
                id: r.get(0)?,
                kind: r.get(1)?,
                actor: r.get(2)?,
                target: r.get(3)?,
                created_ms: r.get(4)?,
                read: r.get::<_, i64>(5)? != 0,
                rule: r.get(6)?,
                decided: r.get(7)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    let unread = db.0.query_row(
        "SELECT COUNT(*) FROM notifications WHERE account_id = ?1 AND read = 0",
        [&c.account_id],
        |r| r.get(0),
    )?;
    Ok(Json(Inbox {
        notifications,
        unread,
    }))
}

#[derive(Deserialize)]
struct ReadUpTo {
    up_to: i64,
}

async fn mark_read(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<ReadUpTo>,
) -> Result<StatusCode, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    lock(&s.db).0.execute(
        "UPDATE notifications SET read = 1 WHERE account_id = ?1 AND id <= ?2",
        params![c.account_id, req.up_to],
    )?;
    Ok(StatusCode::NO_CONTENT)
}
