//! Photos and videos in posts (docs/api/social-api.md, "Media"). Every item arrives sealed on
//! the phone under its own random key; the key is inside the post body, so the server keeps
//! bytes it cannot open. It sees an id, the post it belongs to, the size and when it arrived.
//!
//! The phone sends the items first and the post last, so followers never see a post whose
//! photos are still on the way. An item is given out only to people who may see its post
//! (`Db::may_see`, the rule every read goes through), and it is deleted with the post. Items
//! whose post never arrived are cleared after a day.

use crate::posts::valid_id;
use crate::routes::{authenticate, ApiError, Shared, SignedIn};
use crate::{lock, now_ms};
use axum::body::Bytes;
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use rusqlite::{params, OptionalExtension};
use serde::Deserialize;

/// Largest sealed item: a minute of 720p video (about 15 MB) with room to spare.
pub const MAX_ITEM: usize = 48 * 1024 * 1024;
/// Items one post may carry: 5 photos or videos, a video's still, and the map picture.
pub const MAX_PER_POST: i64 = 8;
/// Items whose post never arrived are removed after this long.
const ORPHAN_MS: i64 = 24 * 60 * 60 * 1000;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/media/{id}", get(fetch).put(store).delete(remove))
        .layer(DefaultBodyLimit::max(MAX_ITEM + 4096))
}

fn bad(msg: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, msg)
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such media")
}

impl crate::db::Db {
    fn media_owner_post(&self, media_id: &str) -> rusqlite::Result<Option<(String, String)>> {
        self.0
            .query_row(
                "SELECT owner_id, post_id FROM media WHERE media_id = ?1",
                [media_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
    }

    fn media_bytes(&self, media_id: &str) -> rusqlite::Result<Option<Vec<u8>>> {
        self.0
            .query_row(
                "SELECT bytes FROM media WHERE media_id = ?1",
                [media_id],
                |r| r.get(0),
            )
            .optional()
    }

    /// Bytes an account keeps in media, leaving out one item (the one being replaced).
    fn media_used(&self, owner_id: &str, except: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COALESCE(SUM(size), 0) FROM media WHERE owner_id = ?1 AND media_id != ?2",
            params![owner_id, except],
            |r| r.get(0),
        )
    }

    fn media_count(&self, post_id: &str, except: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COUNT(*) FROM media WHERE post_id = ?1 AND media_id != ?2",
            params![post_id, except],
            |r| r.get(0),
        )
    }

    fn put_media(
        &self,
        media_id: &str,
        owner_id: &str,
        post_id: &str,
        bytes: &[u8],
        at: i64,
    ) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(media_id) DO UPDATE SET post_id = ?3, bytes = ?4, size = ?5, created_ms = ?6",
            params![media_id, owner_id, post_id, bytes, bytes.len() as i64, at],
        )?;
        Ok(())
    }

    fn delete_media(&self, media_id: &str) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT OR IGNORE INTO media_spent (media_id, spent_ms)
             SELECT m.media_id, ?2 FROM media m
             WHERE m.media_id = ?1 AND EXISTS (SELECT 1 FROM posts p WHERE p.post_id = m.post_id)",
            params![media_id, now_ms() as i64],
        )?;
        self.0
            .execute("DELETE FROM media WHERE media_id = ?1", [media_id])?;
        Ok(())
    }

    /// Whether this id belonged to a post that was out and was then removed.
    fn media_spent(&self, media_id: &str) -> rusqlite::Result<bool> {
        self.0
            .query_row(
                "SELECT 1 FROM media_spent WHERE media_id = ?1",
                [media_id],
                |_| Ok(()),
            )
            .optional()
            .map(|r| r.is_some())
    }

    /// Removes the items whose post never arrived: one account's, or with none everyone's.
    pub(crate) fn clear_orphans(
        &self,
        owner_id: Option<&str>,
        now: i64,
    ) -> rusqlite::Result<usize> {
        let before = now - ORPHAN_MS;
        match owner_id {
            // Through the owner's index: this runs at every upload.
            Some(owner) => self.0.execute(
                "DELETE FROM media WHERE owner_id = ?1 AND created_ms < ?2
                   AND NOT EXISTS (SELECT 1 FROM posts p WHERE p.post_id = media.post_id)",
                params![owner, before],
            ),
            None => self.0.execute(
                "DELETE FROM media WHERE created_ms < ?1
                   AND NOT EXISTS (SELECT 1 FROM posts p WHERE p.post_id = media.post_id)",
                [before],
            ),
        }
    }
}

#[derive(Deserialize)]
struct Target {
    post: String,
}

async fn store(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    Path(id): Path<String>,
    Query(t): Query<Target>,
    body: Bytes,
) -> Result<StatusCode, ApiError> {
    if !valid_id(&id) || !valid_id(&t.post) {
        return Err(bad("bad id"));
    }
    if body.is_empty() {
        return Err(bad("empty media"));
    }
    if body.len() > MAX_ITEM {
        return Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "media too large",
        ));
    }
    let db = lock(&s.db);
    let now = now_ms() as i64;
    db.clear_orphans(Some(&c.account_id), now)?;
    if let Some((owner, post)) = db.media_owner_post(&id)? {
        if owner != c.account_id {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        // A held post's photos are evidence: never overwritten (security check 2026-11-17, M2).
        if crate::moderation::held(&db, "post", &post)? {
            return Err(crate::moderation::kept());
        }
        // Once its post is out, an item stays as it was (safety review L1): viewers' phones keep
        // their photo check by the item's id, and a reported photo must not be swapped before
        // anything is held. The same bytes again, for the same post (a lost answer), are fine.
        if db.post(&post)?.is_some() {
            if post == t.post && db.media_bytes(&id)?.as_deref() == Some(&body[..]) {
                return Ok(StatusCode::NO_CONTENT);
            }
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "a photo or video cannot be changed once its post is out; add it as a new one",
            ));
        }
    }
    if db.media_spent(&id)? {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "a photo or video cannot be changed once its post is out; add it as a new one",
        ));
    }
    if crate::moderation::held(&db, "post", &t.post)? {
        return Err(crate::moderation::kept());
    }
    // Media joins your own post (or one you are about to send), never someone else's.
    if let Some(p) = db.post(&t.post)? {
        if p.owner_id != c.account_id {
            return Err(ApiError::new(StatusCode::FORBIDDEN, "not your post"));
        }
    }
    if db.media_count(&t.post, &id)? >= MAX_PER_POST {
        return Err(bad("too many items in this post"));
    }
    let used = db.media_used(&c.account_id, &id)? as u64;
    if used + body.len() as u64 > s.config.media_quota_bytes {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "media storage is full",
        ));
    }
    if !crate::room::server_fits(&s, &db, body.len())? {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "this server's storage is full",
        ));
    }
    db.put_media(&id, &c.account_id, &t.post, &body, now)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn fetch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Response, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&id) {
        return Err(not_found());
    }
    let post_id = {
        let db = lock(&s.db);
        match db.media_owner_post(&id)? {
            Some((owner, _)) if owner == c.account_id => {
                let bytes = db.media_bytes(&id)?.ok_or_else(not_found)?;
                return Ok(octets(bytes));
            }
            Some((_, post)) => post,
            None => return Err(not_found()),
        }
    };
    // The same check as reading the post itself (audience, blocks, hidden posts), with the
    // owner's feed token when the follower follows without the server's follow list (D4.4).
    crate::posts::visible_post_with(&s, &c, &post_id, &headers).map_err(|_| not_found())?;
    let bytes = lock(&s.db).media_bytes(&id)?.ok_or_else(not_found)?;
    Ok(octets(bytes))
}

fn octets(bytes: Vec<u8>) -> Response {
    (
        [
            (header::CONTENT_TYPE, "application/octet-stream"),
            (header::CACHE_CONTROL, "private, max-age=86400, immutable"),
        ],
        bytes,
    )
        .into_response()
}

async fn remove(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    match db.media_owner_post(&id)? {
        Some((owner, post)) if owner == c.account_id => {
            if crate::moderation::held(&db, "post", &post)? {
                return Err(crate::moderation::kept());
            }
            db.delete_media(&id)?;
            Ok(StatusCode::NO_CONTENT)
        }
        _ => Err(not_found()),
    }
}
