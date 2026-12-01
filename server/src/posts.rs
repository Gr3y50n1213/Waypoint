//! Shared posts and the Feed (docs/api/social-api.md, "Posts and the Feed"). A post is an
//! activity, a route or a note, shared with an audience:
//! - `followers`: sealed on the phone under the owner's follower key of a given epoch;
//! - `public`: readable by anyone, as its owner chose;
//! - `club:<club id>`: sealed under the club's key (clubs, stage S6).
//!
//! The server stores the body as given and never parses it. It checks the owner's signature
//! (`core::signed::post`) with the owner's published identity keys, so it cannot alter a post
//! without that showing, and it decides who may fetch what.

use crate::db::Db;
use crate::groups::followers_scope;
use crate::routes::{authenticate, decode, ApiError, ApiResult, Caller, Shared};
use crate::social::Relation;
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;
use waypoint_core::identity::PublicIdentity;

/// Largest post body. An activity with its track and charts, compressed and sealed, fits well
/// under this; photos travel separately.
pub const MAX_POST: usize = 1024 * 1024;
const MAX_REQUEST: usize = MAX_POST / 3 * 4 + 64 * 1024;
const PAGE: i64 = 30;
const MAX_PAGE: i64 = 100;
const KINDS: &[&str] = &["activity", "route", "note"];

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/posts/{id}", get(fetch).put(store).delete(remove))
        .route("/v1/people/{username}/posts", get(of_person))
        .route("/v1/feed", get(feed))
        .layer(DefaultBodyLimit::max(MAX_REQUEST))
}

pub(crate) fn valid_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub struct Post {
    pub post_id: String,
    pub owner_id: String,
    pub owner_name: String,
    pub kind: String,
    pub audience: String,
    pub epoch: i64,
    pub body: Vec<u8>,
    pub signature: Vec<u8>,
    pub created_ms: i64,
    pub updated_ms: i64,
    pub hidden: bool,
}

/// How many posts past a page may be read so the page can end on a whole millisecond.
pub(crate) const TIES: i64 = 50;

/// The first `limit` of `rows` (newest first) and every later one made in the same millisecond
/// as the last of them. The next page asks only for older ones, so a post cut off from the rest
/// of its millisecond would never be shown (read `limit + TIES` rows for this).
pub(crate) fn whole_page<T>(mut rows: Vec<T>, limit: i64, at: impl Fn(&T) -> i64) -> Vec<T> {
    let limit = limit.max(1) as usize;
    if rows.len() > limit {
        let edge = at(&rows[limit - 1]);
        let more = rows[limit..].iter().take_while(|r| at(r) == edge).count();
        rows.truncate(limit + more);
    }
    rows
}

/// About the most bytes, as sent, one page of posts carries before it ends (at the end of a
/// millisecond; the first one always comes).
const PAGE_BYTES: usize = 4 * 1024 * 1024;

/// What a post takes in a reply: its body and signature as base64, and the fields around them.
fn sent_size(p: &Post) -> usize {
    (p.body.len() + p.signature.len()) / 3 * 4 + 512
}

/// Reads rows (newest first) until those the reader `may` see fill [PAGE_BYTES], then to the end
/// of that millisecond, so a few requests cannot make the server hold every large post at once
/// (audit 2026-12-01). A row the reader may not see keeps its place in the page but not its
/// body. The second value: rows were left unread.
fn within_budget(
    rows: impl Iterator<Item = rusqlite::Result<Post>>,
    may: impl Fn(&Post) -> rusqlite::Result<bool>,
) -> rusqlite::Result<(Vec<Post>, bool)> {
    let mut kept: Vec<Post> = Vec::new();
    let mut bytes = 0;
    for row in rows {
        let mut p = row?;
        let next_millisecond = kept.last().is_some_and(|l| l.created_ms != p.created_ms);
        if bytes >= PAGE_BYTES && next_millisecond {
            return Ok((kept, true));
        }
        if may(&p)? {
            bytes += sent_size(&p);
        } else {
            p.body = Vec::new();
        }
        kept.push(p);
    }
    Ok((kept, false))
}

const POST_COLUMNS: &str = "p.post_id, p.owner_id, a.username, p.kind, p.audience, p.epoch, p.body,
    p.signature, p.created_ms, p.updated_ms, p.hidden";

fn post_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Post> {
    Ok(Post {
        post_id: r.get(0)?,
        owner_id: r.get(1)?,
        owner_name: r.get(2)?,
        kind: r.get(3)?,
        audience: r.get(4)?,
        epoch: r.get(5)?,
        body: r.get(6)?,
        signature: r.get(7)?,
        created_ms: r.get(8)?,
        updated_ms: r.get(9)?,
        hidden: r.get::<_, i64>(10)? != 0,
    })
}

impl Db {
    pub fn post(&self, post_id: &str) -> rusqlite::Result<Option<Post>> {
        self.0
            .query_row(
                &format!("SELECT {POST_COLUMNS} FROM posts p JOIN accounts a ON a.account_id = p.owner_id WHERE p.post_id = ?1"),
                [post_id],
                post_row,
            )
            .optional()
    }

    #[allow(clippy::too_many_arguments)]
    pub fn put_post(
        &self,
        post_id: &str,
        owner_id: &str,
        kind: &str,
        audience: &str,
        epoch: i64,
        body: &[u8],
        signature: &[u8],
        now_ms: i64,
    ) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8)
             ON CONFLICT(post_id) DO UPDATE SET kind = ?3, audience = ?4, epoch = ?5, body = ?6,
                signature = ?7, updated_ms = ?8",
            params![post_id, owner_id, kind, audience, epoch, body, signature, now_ms],
        )?;
        Ok(())
    }

    pub fn delete_post(&self, post_id: &str) -> rusqlite::Result<()> {
        self.0
            .execute("DELETE FROM posts WHERE post_id = ?1", [post_id])?;
        // Its photos and videos go with it, and their ids are never used again (media.rs).
        self.0.execute(
            "INSERT OR IGNORE INTO media_spent (media_id, spent_ms)
             SELECT media_id, ?2 FROM media WHERE post_id = ?1",
            rusqlite::params![post_id, now_ms() as i64],
        )?;
        self.0
            .execute("DELETE FROM media WHERE post_id = ?1", [post_id])?;
        Ok(())
    }

    /// Posts of one owner, newest first, before `before_ms`, as one page by count and by size
    /// (`may`: whether the reader may see a post; `public_only` leaves the others out of the
    /// query). The second value: the size ended the page.
    pub fn posts_of(
        &self,
        owner_id: &str,
        before_ms: i64,
        limit: i64,
        public_only: bool,
        may: impl Fn(&Post) -> rusqlite::Result<bool>,
    ) -> rusqlite::Result<(Vec<Post>, bool)> {
        let mut stmt = self.0.prepare(&format!(
            "SELECT {POST_COLUMNS} FROM posts p JOIN accounts a ON a.account_id = p.owner_id
             WHERE p.owner_id = ?1 AND p.created_ms < ?2 AND (?4 = 0 OR p.audience = 'public')
             ORDER BY p.created_ms DESC, p.post_id DESC LIMIT ?3"
        ))?;
        let rows = stmt.query_map(
            params![owner_id, before_ms, limit + TIES, public_only],
            post_row,
        )?;
        let (rows, cut) = within_budget(rows, may)?;
        Ok((whole_page(rows, limit, |p| p.created_ms), cut))
    }

    /// A club's posts that are not hidden, newest first, before `before_ms`, as one page by
    /// count and by size. The second value: the size ended the page.
    pub fn posts_in_club(
        &self,
        audience: &str,
        before_ms: i64,
        limit: i64,
        may: impl Fn(&Post) -> rusqlite::Result<bool>,
    ) -> rusqlite::Result<(Vec<Post>, bool)> {
        let mut stmt = self.0.prepare(&format!(
            "SELECT {POST_COLUMNS} FROM posts p JOIN accounts a ON a.account_id = p.owner_id
             WHERE p.audience = ?1 AND p.hidden = 0 AND p.created_ms < ?2
             ORDER BY p.created_ms DESC, p.post_id DESC LIMIT ?3"
        ))?;
        let rows = stmt.query_map(params![audience, before_ms, limit + TIES], post_row)?;
        let (rows, cut) = within_budget(rows, may)?;
        Ok((whole_page(rows, limit, |p| p.created_ms), cut))
    }

    /// The Feed: your own posts and those of people you follow, newest first, leaving out
    /// anyone blocked (muting is done on the phone). Club posts join this in stage S6. Whether each post may be
    /// shown is checked again by `may_see`.
    pub fn feed(
        &self,
        me: &str,
        before_ms: i64,
        limit: i64,
        may: impl Fn(&Post) -> rusqlite::Result<bool>,
    ) -> rusqlite::Result<(Vec<Post>, bool)> {
        let mut stmt = self.0.prepare(&format!(
            "SELECT {POST_COLUMNS} FROM posts p JOIN accounts a ON a.account_id = p.owner_id
             WHERE p.created_ms < ?2 AND p.hidden = 0
               AND (p.owner_id = ?1
                 OR p.audience IN (SELECT 'club:' || club_id FROM club_members WHERE account_id = ?1 AND status = 'active')
                 OR (
                    p.audience IN ('followers', 'public')
                    AND EXISTS (SELECT 1 FROM follows f WHERE f.follower_id = ?1 AND f.followee_id = p.owner_id AND f.accepted = 1)
                    AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?1 AND b.blocked_id = p.owner_id) OR (b.blocker_id = p.owner_id AND b.blocked_id = ?1))))
             ORDER BY p.created_ms DESC, p.post_id DESC LIMIT ?3"
        ))?;
        let rows = stmt.query_map(params![me, before_ms, limit + TIES], post_row)?;
        let (rows, cut) = within_budget(rows, may)?;
        Ok((whole_page(rows, limit, |p| p.created_ms), cut))
    }

    /// The owner's published identity keys, if any.
    pub fn identity_keys(&self, account_id: &str) -> rusqlite::Result<Option<PublicIdentity>> {
        Ok(self
            .identity(account_id)?
            .and_then(|i| PublicIdentity::from_bytes(&i.public).ok()))
    }

    /// Whether `viewer` may see `post` (the one rule every read goes through).
    pub fn may_see(&self, viewer: &str, post: &Post) -> rusqlite::Result<bool> {
        self.may_see_with(viewer, post, false)
    }

    /// The same, where `token_ok` says the request showed the owner's current feed token
    /// (inbox.rs): a followers-only post is then readable without the server's follow list.
    pub fn may_see_with(
        &self,
        viewer: &str,
        post: &Post,
        token_ok: bool,
    ) -> rusqlite::Result<bool> {
        if !viewer.is_empty() && post.owner_id == viewer {
            return Ok(true);
        }
        if post.hidden
            || (!viewer.is_empty() && self.is_blocked_either_way(viewer, &post.owner_id)?)
        {
            return Ok(false);
        }
        Ok(match post.audience.as_str() {
            "public" => true,
            "followers" => {
                token_ok
                    || (!viewer.is_empty()
                        && self.relation(viewer, &post.owner_id)? == Relation::Following)
            }
            other => match other.strip_prefix("club:") {
                Some(club) => !viewer.is_empty() && self.is_club_member(club, viewer)?,
                None => false,
            },
        })
    }
}

#[derive(Serialize)]
pub(crate) struct PostOut {
    id: String,
    owner: String,
    owner_account_id: String,
    kind: String,
    audience: String,
    epoch: i64,
    body: String,
    signature: String,
    created_ms: i64,
    updated_ms: i64,
    cheers: i64,
    cheered: bool,
    comments: i64,
    /// Members' reports marked it sensitive (moderation.rs): the app blurs it until tapped.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    sensitive: bool,
}

pub(crate) fn out(db: &Db, viewer: &str, p: Post) -> rusqlite::Result<PostOut> {
    let (cheers, cheered, comments) = db.post_counts(&p.post_id, viewer)?;
    let sensitive = crate::moderation::state_of(db, "post", &p.post_id)?
        .is_some_and(|(state, _)| state == "blurred");
    Ok(PostOut {
        id: p.post_id,
        owner: p.owner_name,
        owner_account_id: p.owner_id,
        kind: p.kind,
        audience: p.audience,
        epoch: p.epoch,
        body: B64.encode(p.body),
        signature: B64.encode(p.signature),
        created_ms: p.created_ms,
        updated_ms: p.updated_ms,
        cheers,
        cheered,
        comments,
        sensitive,
    })
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such post")
}

fn bad(msg: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, msg)
}

/// A post the caller may see, or 404 (the same answer whether it does not exist or is hidden
/// from them).
pub(crate) fn visible_post(s: &Shared, c: &Caller, id: &str) -> Result<Post, ApiError> {
    visible_post_with(s, c, id, &HeaderMap::new())
}

/// The same, also taking the owner's feed token from the request (`X-Feed-Token`), so a follower
/// can open, cheer or comment on a followers-only post without the server's follow list. (That
/// signed-in request does tell the server this account can read the owner's posts: stated on
/// the privacy page.)
pub(crate) fn visible_post_with(
    s: &Shared,
    c: &Caller,
    id: &str,
    headers: &HeaderMap,
) -> Result<Post, ApiError> {
    if !valid_id(id) {
        return Err(not_found());
    }
    let db = lock(&s.db);
    let p = db.post(id)?.ok_or_else(not_found)?;
    let token_ok = crate::inbox::token_opens(&db, &p.owner_id, headers)?;
    if !db.may_see_with(&c.account_id, &p, token_ok)? {
        return Err(not_found());
    }
    Ok(p)
}

async fn fetch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<PostOut> {
    let c = authenticate(&s, &headers)?;
    let p = visible_post_with(&s, &c, &id, &headers)?;
    let db = lock(&s.db);
    Ok(Json(out(&db, &c.account_id, p)?))
}

#[derive(Deserialize)]
struct Store {
    kind: String,
    audience: String,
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

async fn store(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Store>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&id) {
        return Err(bad("bad post id"));
    }
    if !KINDS.contains(&req.kind.as_str()) {
        return Err(bad("unknown kind"));
    }
    let body = decode(&req.body)?;
    let signature = crate::routes::decode_signature(&req.signature)?;
    if body.is_empty() {
        return Err(bad("empty post"));
    }
    if body.len() > MAX_POST {
        return Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "post too large",
        ));
    }
    let db = lock(&s.db);
    crate::routes::check_room(&s, &db, &c.account_id, body.len())?;
    let existing = db.post(&id)?;
    // A held post cannot be edited: what was reported is kept as it was.
    if existing.is_some() && crate::moderation::held(&db, "post", &id)? {
        return Err(crate::moderation::kept());
    }
    match &existing {
        Some(existing) if existing.owner_id != c.account_id => {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        Some(_) => {}
        // An id a child-safety hold was ever on is not used again (moderation.rs).
        None if crate::moderation::id_retired(&db, "post", &id)? => {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        // Only a new post counts toward a new account's day, not an edit.
        None => crate::young::check(
            &s,
            &db,
            &c.account_id,
            crate::young::Kind::Post,
            now_ms() as i64,
        )?,
    }
    let was = existing.as_ref().map(|p| p.audience.as_str());
    crate::moderation::check_post(&s, &db, &c.account_id, &req.audience, was, now_ms() as i64)?;
    match req.audience.as_str() {
        "public" if req.epoch == 0 => {}
        "followers" => {
            let current = db
                .scope_state(&followers_scope(&c.account_id))?
                .map(|x| x.epoch)
                .unwrap_or(0);
            if req.epoch < 1 || req.epoch > current {
                return Err(bad("no follower key for that epoch"));
            }
        }
        other => match other.strip_prefix("club:") {
            Some(club) => {
                if !db.is_club_member(club, &c.account_id)? {
                    return Err(ApiError::new(
                        StatusCode::FORBIDDEN,
                        "not a member of that club",
                    ));
                }
                let current = db
                    .scope_state(&crate::clubs::club_scope(club))?
                    .map(|x| x.epoch)
                    .unwrap_or(0);
                let public_club = db.club_is_public(club)?;
                if !(public_club && req.epoch == 0) && (req.epoch < 1 || req.epoch > current) {
                    return Err(bad("no club key for that epoch"));
                }
            }
            None => return Err(bad("unknown audience")),
        },
    }
    let keys = db
        .identity_keys(&c.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::CONFLICT, "publish identity keys first"))?;
    let message =
        waypoint_core::signed::post(&id, &req.kind, &req.audience, req.epoch as u64, &body);
    keys.verify(waypoint_core::signed::POST_LABEL, &message, &signature)
        .map_err(|_| bad("the signature does not match"))?;
    let v = crate::versions::check_write(
        &db,
        &c.account_id,
        "post",
        &id,
        "",
        &message,
        req.version,
        req.stamp.as_deref(),
    )?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.put_post(
        &id,
        &c.account_id,
        &req.kind,
        &req.audience,
        req.epoch,
        &body,
        &signature,
        now_ms() as i64,
    )?;
    crate::versions::record_write(&db, "post", &id, &c.account_id, v)?;
    // A public photo like one hidden after reports is blurred (photo_marks.rs), off the request.
    // Queued in the same transaction: a post is never kept without its check, nor answered 500
    // after it was kept (review LOW 2026-11-25).
    let queued = req.epoch == 0 && crate::photo_marks::queue_check(&db, &id, now_ms() as i64)?;
    tx.commit()?;
    drop(db);
    if queued {
        let s = s.clone();
        tokio::task::spawn_blocking(move || {
            if let Err(e) = crate::photo_marks::work(&s) {
                eprintln!("waypoint-server: photo check failed: {e}");
            }
        });
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn remove(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    match db.post(&id)? {
        Some(p) if p.owner_id == c.account_id => {
            // A held post is evidence (security check 2026-11-17, M2). A held comment under it
            // is copied out first and kept by itself (safety review L6), so a stranger's comment
            // never stops anyone deleting their own post.
            if crate::moderation::held(&db, "post", &id)? {
                return Err(crate::moderation::kept());
            }
            let d = crate::versions::check_deletion(&db, &c.account_id, "post", &id, "", &body)?;
            // The change and its version are kept together or not at all.
            let tx = db.0.unchecked_transaction()?;
            crate::moderation::keep_held_comments(&db, &id, now_ms() as i64)?;
            db.delete_post(&id)?;
            crate::versions::record_deletion(&db, "post", &id, &c.account_id, d)?;
            tx.commit()?;
            Ok(StatusCode::NO_CONTENT)
        }
        _ => Err(not_found()),
    }
}

#[derive(Deserialize)]
struct Page {
    before: Option<i64>,
    limit: Option<i64>,
}

#[derive(Serialize)]
struct Posts {
    posts: Vec<PostOut>,
    /// Ask again with `before` set to this for older posts; absent at the end.
    #[serde(skip_serializing_if = "Option::is_none")]
    next: Option<i64>,
}

fn page(q: &Page) -> (i64, i64) {
    (
        q.before.unwrap_or(i64::MAX),
        q.limit.unwrap_or(PAGE).clamp(1, MAX_PAGE),
    )
}

fn listing(
    db: &Db,
    viewer: &str,
    rows: Vec<Post>,
    limit: i64,
    cut: bool,
) -> Result<Posts, ApiError> {
    listing_with(db, viewer, rows, limit, false, cut)
}

fn listing_with(
    db: &Db,
    viewer: &str,
    rows: Vec<Post>,
    limit: i64,
    token_ok: bool,
    cut: bool,
) -> Result<Posts, ApiError> {
    let full = cut || rows.len() as i64 >= limit;
    let next = if full {
        rows.last().map(|p| p.created_ms)
    } else {
        None
    };
    let mut posts = Vec::new();
    for p in rows {
        if db.may_see_with(viewer, &p, token_ok)? {
            posts.push(out(db, viewer, p)?);
        }
    }
    Ok(Posts { posts, next })
}

async fn of_person(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
    Query(q): Query<Page>,
) -> ApiResult<Posts> {
    // Works without sign-in (plan-d4-follows.md): public posts for anyone, followers-only ones
    // with the feed token, and the read says nothing about who is reading. A sign-in that does
    // not check is still refused.
    let viewer = if headers.get(axum::http::header::AUTHORIZATION).is_none() {
        String::new()
    } else {
        authenticate(&s, &headers)?.account_id
    };
    let name = normalize(&username).ok_or_else(not_found)?;
    let db = lock(&s.db);
    let p = db.person_by_name(&name)?.ok_or_else(not_found)?;
    if !viewer.is_empty()
        && p.account_id != viewer
        && db.is_blocked_either_way(&viewer, &p.account_id)?
    {
        return Err(not_found());
    }
    let token_ok = crate::inbox::token_opens(&db, &p.account_id, &headers)?;
    let (before, limit) = page(&q);
    // Without a sign-in or the token, only public posts can be read.
    let public_only = viewer.is_empty() && !token_ok;
    let (rows, cut) = db.posts_of(&p.account_id, before, limit, public_only, |post| {
        db.may_see_with(&viewer, post, token_ok)
    })?;
    Ok(Json(listing_with(
        &db, &viewer, rows, limit, token_ok, cut,
    )?))
}

async fn feed(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<Page>,
) -> ApiResult<Posts> {
    let c = authenticate(&s, &headers)?;
    let (before, limit) = page(&q);
    let db = lock(&s.db);
    let (rows, cut) = db.feed(&c.account_id, before, limit, |p| {
        db.may_see(&c.account_id, p)
    })?;
    Ok(Json(listing(&db, &c.account_id, rows, limit, cut)?))
}
