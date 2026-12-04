//! Clubs and events (PLAN.md 6.3; docs/api/social-api.md, "Clubs"). A club's id is the
//! fingerprint of its own identity keys, made on the founder's phone, never a counter or a
//! server name, so it stays the same when federation moves clubs between servers. A private
//! club's posts and events are sealed under the club's group key (scope `club/<id>`), handed to
//! members in envelopes by admins; the server cannot read them. `anchor` records which server
//! orders the club's changes; it is this server until federation.
//!
//! Roles: one `owner` (the founder, can delete the club and set roles), `admin` (approve, invite,
//! remove members, hand out keys, edit details), `member`. Statuses: `active`, `requested`,
//! `invited`.

use crate::db::Db;
use crate::groups::envelope_bytes;
use crate::interactions::notify;
use crate::posts::{out as post_out, valid_id, PostOut};
use crate::routes::{authenticate, decode, owner_signature, ApiError, ApiResult, Caller, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;
use waypoint_core::identity::{fingerprint_hex, PublicIdentity};

const MAX_NAME: usize = 60;
const MAX_DESCRIPTION: usize = 1000;
const MAX_EVENT: usize = 64 * 1024;
const MAX_ENVELOPES: usize = 500;
/// Most clubs one account may own at once.
const MOST_CLUBS: i64 = 100;

pub fn club_scope(club_id: &str) -> String {
    format!("club/{club_id}")
}

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/clubs", post(create).get(search))
        .route("/v1/clubs/{id}", get(view).put(edit).delete(remove))
        .route("/v1/clubs/{id}/info", put(put_info))
        .route("/v1/clubs/{id}/join", post(join))
        .route("/v1/clubs/{id}/leave", post(leave))
        .route("/v1/clubs/{id}/members", get(members))
        .route(
            "/v1/clubs/{id}/members/{username}/{action}",
            post(member_action),
        )
        .route("/v1/clubs/{id}/keys", get(my_keys).post(start_epoch))
        .route("/v1/clubs/{id}/keys/status", get(key_status))
        .route("/v1/clubs/{id}/keys/{epoch}", put(add_keys))
        .route("/v1/clubs/{id}/posts", get(club_posts))
        .route("/v1/clubs/{id}/events", get(club_events))
        .route(
            "/v1/events/{id}",
            get(event).put(put_event).delete(delete_event),
        )
        .route("/v1/events/{id}/rsvp", put(rsvp))
        .route("/v1/events/{id}/rsvps", get(rsvps))
        .route("/v1/events", get(upcoming))
}

pub struct Club {
    pub club_id: String,
    pub public_key: Vec<u8>,
    pub name: String,
    pub description: String,
    pub is_public: bool,
    pub join_policy: String,
    pub anchor: String,
    pub hidden: bool,
    /// A private club's name and description, sealed with the club key at `info_epoch`; the
    /// server keeps no readable name for a private club (security audit H2).
    pub info_sealed: Option<Vec<u8>>,
    pub info_epoch: i64,
}

/// One person's place in a club.
pub struct Membership {
    pub role: String,
    pub status: String,
}

impl Db {
    pub fn club(&self, id: &str) -> rusqlite::Result<Option<Club>> {
        self.0
            .query_row(
                "SELECT club_id, public_key, name, description, is_public, join_policy, anchor, hidden, info_sealed, info_epoch FROM clubs WHERE club_id = ?1",
                [id],
                |r| {
                    Ok(Club {
                        club_id: r.get(0)?,
                        public_key: r.get(1)?,
                        name: r.get(2)?,
                        description: r.get(3)?,
                        is_public: r.get::<_, i64>(4)? != 0,
                        join_policy: r.get(5)?,
                        anchor: r.get(6)?,
                        hidden: r.get::<_, i64>(7)? != 0,
                        info_sealed: r.get(8)?,
                        info_epoch: r.get(9)?,
                    })
                },
            )
            .optional()
    }

    pub fn membership(&self, club: &str, account: &str) -> rusqlite::Result<Option<Membership>> {
        self.0
            .query_row(
                "SELECT role, status FROM club_members WHERE club_id = ?1 AND account_id = ?2",
                params![club, account],
                |r| {
                    Ok(Membership {
                        role: r.get(0)?,
                        status: r.get(1)?,
                    })
                },
            )
            .optional()
    }

    pub fn is_club_member(&self, club: &str, account: &str) -> rusqlite::Result<bool> {
        Ok(self
            .membership(club, account)?
            .map(|m| m.status == "active")
            .unwrap_or(false))
    }

    pub fn club_is_public(&self, club: &str) -> rusqlite::Result<bool> {
        Ok(self.club(club)?.map(|c| c.is_public).unwrap_or(false))
    }

    fn set_member(
        &self,
        club: &str,
        account: &str,
        role: &str,
        status: &str,
        now: i64,
    ) -> rusqlite::Result<()> {
        self.0.execute(
            "INSERT INTO club_members (club_id, account_id, role, status, since_ms) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(club_id, account_id) DO UPDATE SET role = ?3, status = ?4, since_ms = ?5",
            params![club, account, role, status, now],
        )?;
        Ok(())
    }

    fn drop_member(&self, club: &str, account: &str, now: i64) -> rusqlite::Result<()> {
        self.0.execute(
            "DELETE FROM club_members WHERE club_id = ?1 AND account_id = ?2",
            params![club, account],
        )?;
        self.leave_scope(&club_scope(club), account, now)
    }

    fn club_admins(&self, club: &str) -> rusqlite::Result<Vec<String>> {
        let mut stmt = self.0.prepare(
            "SELECT account_id FROM club_members WHERE club_id = ?1 AND status = 'active' AND role IN ('owner', 'admin')",
        )?;
        let rows = stmt.query_map([club], |r| r.get(0))?;
        rows.collect()
    }

    fn active_count(&self, club: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COUNT(*) FROM club_members WHERE club_id = ?1 AND status = 'active'",
            [club],
            |r| r.get(0),
        )
    }
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such club")
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

fn clean(raw: &str, max: usize) -> String {
    crate::profiles::clean_text(raw, max)
}

fn valid_club_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// A club the caller may see: public and not hidden, or one they belong to (any status).
fn visible_club(s: &Shared, c: &Caller, id: &str) -> Result<(Club, Option<Membership>), ApiError> {
    if !valid_club_id(id) {
        return Err(not_found());
    }
    let db = lock(&s.db);
    let club = db.club(id)?.ok_or_else(not_found)?;
    let m = db.membership(id, &c.account_id)?;
    if (club.is_public && !club.hidden) || m.is_some() {
        Ok((club, m))
    } else {
        Err(not_found())
    }
}

fn require_admin(m: &Option<Membership>) -> Result<(), ApiError> {
    match m {
        Some(m) if m.status == "active" && (m.role == "admin" || m.role == "owner") => Ok(()),
        _ => Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "only the club's admins can do that",
        )),
    }
}

fn require_member(m: &Option<Membership>) -> Result<(), ApiError> {
    match m {
        Some(m) if m.status == "active" => Ok(()),
        _ => Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "only members can do that",
        )),
    }
}

// ---- clubs ----

#[derive(Deserialize)]
struct Create {
    /// The club's own public identity keys (base64); the id is their fingerprint.
    public_key: String,
    name: String,
    #[serde(default)]
    description: String,
    public: bool,
    /// "open", "request" or "invite".
    join_policy: String,
}

#[derive(Serialize)]
struct ClubOut {
    id: String,
    public_key: String,
    name: String,
    description: String,
    public: bool,
    join_policy: String,
    anchor: String,
    members: i64,
    /// Your role and status, when you have one.
    #[serde(skip_serializing_if = "Option::is_none")]
    role: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    status: Option<String>,
    /// A private club's name and description, sealed for its members.
    #[serde(skip_serializing_if = "Option::is_none")]
    info_sealed: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    info_epoch: Option<i64>,
}

fn club_out(db: &Db, club: Club, m: Option<Membership>) -> Result<ClubOut, ApiError> {
    Ok(ClubOut {
        members: db.active_count(&club.club_id)?,
        id: club.club_id,
        public_key: B64.encode(club.public_key),
        name: club.name,
        description: club.description,
        public: club.is_public,
        join_policy: club.join_policy,
        anchor: club.anchor,
        role: m.as_ref().map(|m| m.role.clone()),
        status: m.map(|m| m.status),
        info_epoch: club.info_sealed.as_ref().map(|_| club.info_epoch),
        info_sealed: club.info_sealed.map(|b| B64.encode(b)),
    })
}

fn policy(p: &str) -> Result<&'static str, ApiError> {
    match p {
        "open" => Ok("open"),
        "request" => Ok("request"),
        "invite" => Ok("invite"),
        _ => Err(bad("join policy must be open, request or invite")),
    }
}

async fn create(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Create>,
) -> ApiResult<ClubOut> {
    let c = authenticate(&s, &headers)?;
    let key =
        PublicIdentity::from_bytes(&decode(&req.public_key)?).map_err(|_| bad("bad club key"))?;
    let id = fingerprint_hex(&key.fingerprint());
    // A private club's name and description are sealed on the founder's phone once its key
    // exists (PUT /v1/clubs/{id}/info); whatever an app sends here is not kept.
    let (name, description) = if req.public {
        (
            clean(&req.name, MAX_NAME),
            clean(&req.description, MAX_DESCRIPTION),
        )
    } else {
        (String::new(), String::new())
    };
    if req.public && name.is_empty() {
        return Err(bad("a club needs a name"));
    }
    let join = policy(&req.join_policy)?;
    let now = now_ms() as i64;
    let anchor = s.config.public_url.clone().unwrap_or_default();
    let db = lock(&s.db);
    if db.club(&id)?.is_some() {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "that club already exists",
        ));
    }
    crate::room::check_count(
        &db,
        "SELECT COUNT(*) FROM club_members WHERE account_id = ?1 AND role = 'owner'",
        [&c.account_id],
        MOST_CLUBS,
    )?;
    let adding = key.as_bytes().len() + name.len() + description.len();
    crate::routes::check_room(&s, &db, &c.account_id, adding)?;
    db.0.execute(
        "INSERT INTO clubs (club_id, public_key, name, description, is_public, join_policy, anchor, created_ms, updated_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8)",
        params![id, key.as_bytes(), name, description, req.public as i64, join, anchor, now],
    )?;
    db.set_member(&id, &c.account_id, "owner", "active", now)?;
    let club = db.club(&id)?.ok_or_else(ApiError::internal)?;
    let m = db.membership(&id, &c.account_id)?;
    Ok(Json(club_out(&db, club, m)?))
}

#[derive(Deserialize)]
struct SearchQ {
    #[serde(default)]
    q: String,
}

#[derive(Serialize)]
struct ClubList {
    clubs: Vec<ClubOut>,
}

/// Public clubs whose name contains the text (at least 2 characters), and the caller's own clubs
/// when the text is empty.
async fn search(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<SearchQ>,
) -> ApiResult<ClubList> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let term = q.q.trim().to_lowercase();
    let ids: Vec<String> = if term.is_empty() {
        let mut stmt = db.0.prepare("SELECT club_id FROM club_members WHERE account_id = ?1 ORDER BY since_ms DESC LIMIT 200")?;
        let rows = stmt.query_map([&c.account_id], |r| r.get(0))?;
        rows.collect::<Result<_, _>>()?
    } else {
        if term.chars().count() < 2 {
            return Err(bad("type at least 2 characters"));
        }
        if term.chars().count() > 64 {
            return Err(bad("search for at most 64 characters"));
        }
        if let Err(secs) = crate::profiles::count_search(&s, &c.account_id) {
            return Err(ApiError::rate_limited("too many searches, try later", secs));
        }
        let pattern = format!(
            "%{}%",
            term.replace('\\', "\\\\")
                .replace('%', "\\%")
                .replace('_', "\\_")
        );
        let mut stmt = db.0.prepare(
            "SELECT club_id FROM clubs WHERE is_public = 1 AND hidden = 0 AND lower(name) LIKE ?1 ESCAPE '\\' ORDER BY name LIMIT 30",
        )?;
        let rows = stmt.query_map([pattern], |r| r.get(0))?;
        rows.collect::<Result<_, _>>()?
    };
    let mut clubs = Vec::new();
    for id in ids {
        if let Some(club) = db.club(&id)? {
            let m = db.membership(&id, &c.account_id)?;
            clubs.push(club_out(&db, club, m)?);
        }
    }
    Ok(Json(ClubList { clubs }))
}

async fn view(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<ClubOut> {
    let c = authenticate(&s, &headers)?;
    let (club, m) = visible_club(&s, &c, &id)?;
    let db = lock(&s.db);
    Ok(Json(club_out(&db, club, m)?))
}

#[derive(Deserialize)]
struct Edit {
    name: String,
    #[serde(default)]
    description: String,
    join_policy: String,
}

async fn edit(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Edit>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    let club = db_club(&s, &id)?;
    let (name, description) = if club.is_public {
        (
            clean(&req.name, MAX_NAME),
            clean(&req.description, MAX_DESCRIPTION),
        )
    } else {
        (String::new(), String::new())
    };
    if club.is_public && name.is_empty() {
        return Err(bad("a club needs a name"));
    }
    lock(&s.db).0.execute(
        "UPDATE clubs SET name = ?2, description = ?3, join_policy = ?4, updated_ms = ?5 WHERE club_id = ?1",
        params![id, name, description, policy(&req.join_policy)?, now_ms() as i64],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

fn db_club(s: &Shared, id: &str) -> Result<Club, ApiError> {
    lock(&s.db).club(id)?.ok_or_else(not_found)
}

#[derive(Deserialize)]
struct Info {
    sealed: String,
    epoch: i64,
}

/// A private club's name and description, sealed with the club key of the current epoch by an
/// admin's phone. Clears any readable name an older app left (security audit H2).
async fn put_info(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Info>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (club, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    if club.is_public {
        return Err(bad("a public club's name is public"));
    }
    let sealed = decode(&req.sealed)?;
    if sealed.is_empty() || sealed.len() > (MAX_NAME + MAX_DESCRIPTION) * 4 + 256 {
        return Err(bad("bad club details"));
    }
    let db = lock(&s.db);
    let current = db
        .scope_state(&club_scope(&id))?
        .map(|x| x.epoch)
        .unwrap_or(0);
    if current == 0 || req.epoch != current {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "seal it with the club's current key",
        ));
    }
    db.0.execute(
        "UPDATE clubs SET name = '', description = '', info_sealed = ?2, info_epoch = ?3, updated_ms = ?4 WHERE club_id = ?1",
        params![id, sealed, req.epoch, now_ms() as i64],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn remove(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    if m.map(|m| m.role) != Some("owner".into()) {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "only the club's owner can delete it",
        ));
    }
    let db = lock(&s.db);
    let tx = db.0.unchecked_transaction()?;
    delete_club(&db, &id)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes a club with its posts, photos and keys, keeping first what a child-safety hold keeps.
/// Run inside a transaction.
fn delete_club(db: &Db, id: &str) -> rusqlite::Result<()> {
    let scope = format!("club:{id}");
    let now = now_ms() as i64;
    // What a child-safety hold keeps is copied out first (independent review 2026-11-25, S1).
    crate::moderation::keep_held_of_club(db, &scope, now)?;
    // Their photos' ids are never used again (media.rs), and the photos go with the posts.
    db.0.execute(
        "INSERT OR IGNORE INTO media_spent (media_id, spent_ms)
         SELECT m.media_id, ?2 FROM media m JOIN posts p ON p.post_id = m.post_id WHERE p.audience = ?1",
        params![scope, now],
    )?;
    db.0.execute(
        "DELETE FROM media WHERE post_id IN (SELECT post_id FROM posts WHERE audience = ?1)",
        [&scope],
    )?;
    db.0.execute("DELETE FROM posts WHERE audience = ?1", [&scope])?;
    db.0.execute(
        "DELETE FROM group_scopes WHERE scope = ?1",
        [club_scope(id)],
    )?;
    db.0.execute("DELETE FROM clubs WHERE club_id = ?1", [id])?;
    Ok(())
}

/// Before an account is deleted: each club it owns passes to its longest-standing admin, else
/// member; a club with nobody else in it is deleted. Run in the deletion's transaction.
pub(crate) fn leave_owned_clubs(db: &Db, account: &str) -> rusqlite::Result<()> {
    let owned: Vec<String> = {
        let mut stmt = db
            .0
            .prepare("SELECT club_id FROM club_members WHERE account_id = ?1 AND role = 'owner'")?;
        let rows = stmt.query_map([account], |r| r.get(0))?;
        rows.collect::<rusqlite::Result<_>>()?
    };
    for club in owned {
        let heir: Option<String> =
            db.0.query_row(
                "SELECT account_id FROM club_members
                 WHERE club_id = ?1 AND status = 'active' AND account_id != ?2
                 ORDER BY role != 'admin', since_ms LIMIT 1",
                params![club, account],
                |r| r.get(0),
            )
            .optional()?;
        match heir {
            Some(heir) => {
                db.0.execute(
                    "UPDATE club_members SET role = 'owner' WHERE club_id = ?1 AND account_id = ?2",
                    params![club, heir],
                )?;
            }
            None => delete_club(db, &club)?,
        }
    }
    Ok(())
}

#[derive(Serialize)]
struct JoinOut {
    /// "active" (joined) or "requested" (waiting for an admin).
    status: String,
}

async fn join(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<JoinOut> {
    let c = authenticate(&s, &headers)?;
    let (club, m) = visible_club(&s, &c, &id)?;
    let now = now_ms() as i64;
    // A club hidden after reports takes nobody new (moderation.rs); its members stay.
    if club.hidden && m.as_ref().map(|m| m.status.as_str()) != Some("active") {
        return Err(not_found());
    }
    // Already in, or already asked: nothing is written. Writing it again made an owner or an
    // admin an ordinary member, and a club without an owner cannot be deleted or hidden.
    if let Some(m) = &m {
        if m.status == "active" || m.status == "requested" {
            return Ok(Json(JoinOut {
                status: m.status.clone(),
            }));
        }
    }
    let status: String = match (&m, club.join_policy.as_str()) {
        (Some(m), _) if m.status == "invited" => "active".into(),
        (None, "open") => "active".into(),
        (None, "request") => "requested".into(),
        _ => {
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "this club is by invitation only",
            ))
        }
    };
    let admins = {
        let db = lock(&s.db);
        db.set_member(&id, &c.account_id, "member", &status, now)?;
        db.club_admins(&id)?
    };
    let kind = if status == "requested" {
        "club_request"
    } else {
        "club_join"
    };
    for a in admins {
        notify(&s, &a, kind, Some(&c.account_id), &id)?;
    }
    Ok(Json(JoinOut { status }))
}

async fn leave(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    let db = lock(&s.db);
    if m.as_ref().map(|m| m.role.as_str()) == Some("owner") {
        let others: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM club_members WHERE club_id = ?1 AND status = 'active' AND account_id != ?2",
            params![id, c.account_id],
            |r| r.get(0),
        )?;
        if others > 0 {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "hand the club to another admin, or delete it, before leaving",
            ));
        }
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "you are the only one in this club: delete it instead of leaving",
        ));
    }
    db.drop_member(&id, &c.account_id, now_ms() as i64)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct MembersQ {
    status: Option<String>,
}

#[derive(Serialize)]
struct MemberOut {
    username: String,
    display_name: String,
    role: String,
    status: String,
    since_ms: i64,
}

#[derive(Serialize)]
struct MemberList {
    members: Vec<MemberOut>,
}

/// Members see the active members; admins also see requests and invitations.
async fn members(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<MembersQ>,
) -> ApiResult<MemberList> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_member(&m)?;
    let status = q.status.unwrap_or_else(|| "active".into());
    if status != "active" {
        require_admin(&m)?;
    }
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT a.username, COALESCE(p.display_name, ''), cm.role, cm.status, cm.since_ms
         FROM club_members cm JOIN accounts a ON a.account_id = cm.account_id
         LEFT JOIN profiles p ON p.account_id = cm.account_id
         WHERE cm.club_id = ?1 AND cm.status = ?2
         ORDER BY cm.role = 'member', cm.since_ms LIMIT 2000",
    )?;
    let members = stmt
        .query_map(params![id, status], |r| {
            Ok(MemberOut {
                username: r.get(0)?,
                display_name: r.get(1)?,
                role: r.get(2)?,
                status: r.get(3)?,
                since_ms: r.get(4)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(MemberList { members }))
}

/// approve, decline, invite, remove, make_admin, make_member, make_owner (owner only; the old
/// owner becomes an admin).
async fn member_action(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, username, action)): Path<(String, String, String)>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (club, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    // A club hidden after reports takes nobody new (moderation.rs): no approving or inviting.
    if club.hidden && (action == "approve" || action == "invite") {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "this club is hidden after reports and cannot take new members",
        ));
    }
    let is_owner = m.as_ref().map(|m| m.role.as_str()) == Some("owner");
    let name = normalize(&username)
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such person"))?;
    let now = now_ms() as i64;
    let (target, theirs) = {
        let db = lock(&s.db);
        let p = db
            .person_by_name(&name)?
            .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such person"))?;
        if db.is_blocked_either_way(&c.account_id, &p.account_id)? {
            return Err(ApiError::new(StatusCode::NOT_FOUND, "no such person"));
        }
        let t = db.membership(&id, &p.account_id)?;
        (p.account_id, t)
    };
    let their_role = theirs.as_ref().map(|t| t.role.clone()).unwrap_or_default();
    if their_role == "owner" && target != c.account_id {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "the owner cannot be changed by others",
        ));
    }
    // The owner's own place changes only by handing the club over: it is never left ownerless.
    if their_role == "owner" && action != "make_owner" {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "hand the club to another member first",
        ));
    }
    let db = lock(&s.db);
    let mut tell: Option<&str> = None;
    match action.as_str() {
        "approve" => {
            if theirs.as_ref().map(|t| t.status.as_str()) != Some("requested") {
                return Err(ApiError::new(StatusCode::NOT_FOUND, "no such request"));
            }
            db.set_member(&id, &target, "member", "active", now)?;
            tell = Some("club_approved");
        }
        "decline" => {
            if theirs.as_ref().map(|t| t.status.as_str()) != Some("requested") {
                return Err(ApiError::new(StatusCode::NOT_FOUND, "no such request"));
            }
            db.drop_member(&id, &target, now)?;
        }
        "invite" => {
            if theirs.is_some() {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "already in the club or asked",
                ));
            }
            db.set_member(&id, &target, "member", "invited", now)?;
            tell = Some("club_invite");
        }
        "remove" => {
            if theirs.is_none() {
                return Err(ApiError::new(StatusCode::NOT_FOUND, "not in the club"));
            }
            if their_role == "admin" && !is_owner {
                return Err(ApiError::new(
                    StatusCode::FORBIDDEN,
                    "only the owner can remove an admin",
                ));
            }
            db.drop_member(&id, &target, now)?;
        }
        "make_admin" | "make_member" | "make_owner" => {
            if !is_owner {
                return Err(ApiError::new(
                    StatusCode::FORBIDDEN,
                    "only the owner can change roles",
                ));
            }
            if theirs.as_ref().map(|t| t.status.as_str()) != Some("active") {
                return Err(ApiError::new(StatusCode::NOT_FOUND, "not an active member"));
            }
            let role = match action.as_str() {
                "make_admin" => "admin",
                "make_member" => "member",
                _ => "owner",
            };
            if role == "owner" {
                db.set_member(&id, &c.account_id, "admin", "active", now)?;
            }
            db.set_member(&id, &target, role, "active", now)?;
        }
        _ => return Err(ApiError::new(StatusCode::NOT_FOUND, "unknown action")),
    }
    drop(db);
    if let Some(kind) = tell {
        notify(&s, &target, kind, Some(&c.account_id), &id)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

// ---- club keys (private clubs) ----

#[derive(Deserialize)]
struct EnvelopeIn {
    username: String,
    envelope: String,
}

#[derive(Deserialize)]
struct StartEpoch {
    epoch: i64,
    envelopes: Vec<EnvelopeIn>,
}

#[derive(Deserialize)]
struct AddKeys {
    envelopes: Vec<EnvelopeIn>,
}

fn active_recipients(
    db: &Db,
    club: &str,
    list: &[EnvelopeIn],
) -> Result<Vec<(String, Vec<u8>)>, ApiError> {
    if list.len() > MAX_ENVELOPES {
        return Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "too many envelopes at once",
        ));
    }
    let mut out = Vec::new();
    for e in list {
        let name = normalize(&e.username).ok_or_else(|| bad("bad username"))?;
        let p = db
            .person_by_name(&name)?
            .ok_or_else(|| bad("not a member"))?;
        if !db.is_club_member(club, &p.account_id)? {
            return Err(bad("not a member"));
        }
        let bytes = decode(&e.envelope)?;
        if !waypoint_core::envelope::well_formed(&bytes) {
            return Err(bad("bad envelope"));
        }
        out.push((p.account_id, bytes));
    }
    Ok(out)
}

async fn start_epoch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<StartEpoch>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    let db = lock(&s.db);
    let list = active_recipients(&db, &id, &req.envelopes)?;
    if !list.iter().any(|(a, _)| *a == c.account_id) {
        return Err(bad("include an envelope for yourself"));
    }
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    if db.start_epoch(
        &club_scope(&id),
        &c.account_id,
        &c.account_id,
        req.epoch,
        &list,
        now_ms() as i64,
    )? {
        Ok(StatusCode::CREATED)
    } else {
        Err(ApiError::new(
            StatusCode::CONFLICT,
            "that is not the next epoch",
        ))
    }
}

async fn add_keys(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, epoch)): Path<(String, i64)>,
    Json(req): Json<AddKeys>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    let db = lock(&s.db);
    let current = db
        .scope_state(&club_scope(&id))?
        .map(|x| x.epoch)
        .unwrap_or(0);
    if epoch != current || current == 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "keys go to the current epoch only",
        ));
    }
    let list = active_recipients(&db, &id, &req.envelopes)?;
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    db.add_envelopes(
        &club_scope(&id),
        &c.account_id,
        epoch,
        &list,
        now_ms() as i64,
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
pub(crate) struct EnvelopeOut {
    pub epoch: i64,
    pub envelope: String,
    /// The admin who sealed it, to check its signature with their identity keys.
    pub sealed_by: Option<String>,
    pub sealed_by_account_id: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct KeyList {
    pub keys: Vec<EnvelopeOut>,
}

pub(crate) fn keys_for(db: &Db, scope: &str, member: &str) -> Result<KeyList, ApiError> {
    Ok(KeyList {
        keys: db
            .envelopes_for(scope, member)?
            .into_iter()
            .map(|e| EnvelopeOut {
                epoch: e.epoch,
                envelope: B64.encode(e.envelope),
                sealed_by_account_id: e.sealed_by.as_ref().map(|s| s.0.clone()),
                sealed_by: e.sealed_by.map(|s| s.1),
            })
            .collect(),
    })
}

async fn my_keys(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<KeyList> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_member(&m)?;
    let db = lock(&s.db);
    Ok(Json(keys_for(&db, &club_scope(&id), &c.account_id)?))
}

#[derive(Serialize)]
pub(crate) struct KeyStatus {
    pub epoch: i64,
    pub needs_rotation: bool,
    pub missing: Vec<String>,
}

async fn key_status(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<KeyStatus> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_admin(&m)?;
    let db = lock(&s.db);
    let scope = club_scope(&id);
    let st = db.scope_state(&scope)?;
    let epoch = st.as_ref().map(|x| x.epoch).unwrap_or(0);
    let have = db.members_with_keys(&scope, epoch)?;
    let mut stmt = db.0.prepare(
        "SELECT a.account_id, a.username FROM club_members cm JOIN accounts a ON a.account_id = cm.account_id
         WHERE cm.club_id = ?1 AND cm.status = 'active'",
    )?;
    let all: Vec<(String, String)> = stmt
        .query_map([&id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    Ok(Json(KeyStatus {
        epoch,
        needs_rotation: st.map(|x| x.needs_rotation).unwrap_or(false),
        missing: all
            .into_iter()
            .filter(|(a, _)| !have.contains(a))
            .map(|(_, n)| n)
            .collect(),
    }))
}

// ---- club posts ----

/// How many of a club's posts one page holds.
const CLUB_PAGE: i64 = 50;

#[derive(Deserialize)]
struct Page {
    before: Option<i64>,
}

#[derive(Serialize)]
struct Posts {
    posts: Vec<PostOut>,
    /// Ask again with `before` set to this for older posts; absent at the end.
    #[serde(skip_serializing_if = "Option::is_none")]
    next: Option<i64>,
}

/// A club's posts: members only (a public club's posts are readable by members too; its
/// listing is public, its conversation is the members').
async fn club_posts(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<Page>,
) -> ApiResult<Posts> {
    let c = authenticate(&s, &headers)?;
    let (_, m) = visible_club(&s, &c, &id)?;
    require_member(&m)?;
    let db = lock(&s.db);
    let (rows, cut) = db.posts_in_club(
        &format!("club:{id}"),
        q.before.unwrap_or(i64::MAX),
        CLUB_PAGE,
        |p| {
            db.is_blocked_either_way(&c.account_id, &p.owner_id)
                .map(|blocked| !blocked)
        },
    )?;
    let full = cut || rows.len() as i64 >= CLUB_PAGE;
    let next = rows.last().map(|p| p.created_ms).filter(|_| full);
    let mut posts = Vec::new();
    for p in rows {
        if !db.is_blocked_either_way(&c.account_id, &p.owner_id)? {
            posts.push(post_out(&db, &c.account_id, p)?);
        }
    }
    Ok(Json(Posts { posts, next }))
}

// ---- events ----

struct Event {
    event_id: String,
    owner_id: String,
    owner_name: String,
    club_id: Option<String>,
    audience: String,
    epoch: i64,
    body: Vec<u8>,
    starts_ms: i64,
    ends_ms: i64,
    hidden: bool,
}

impl Db {
    fn event(&self, id: &str) -> rusqlite::Result<Option<Event>> {
        self.0
            .query_row(
                "SELECT e.event_id, e.owner_id, a.username, e.club_id, e.audience, e.epoch, e.body, e.starts_ms, e.ends_ms, e.hidden
                 FROM events e JOIN accounts a ON a.account_id = e.owner_id WHERE e.event_id = ?1",
                [id],
                |r| {
                    Ok(Event {
                        event_id: r.get(0)?,
                        owner_id: r.get(1)?,
                        owner_name: r.get(2)?,
                        club_id: r.get(3)?,
                        audience: r.get(4)?,
                        epoch: r.get(5)?,
                        body: r.get(6)?,
                        starts_ms: r.get(7)?,
                        ends_ms: r.get(8)?,
                        hidden: r.get::<_, i64>(9)? != 0,
                    })
                },
            )
            .optional()
    }

    /// Whether `viewer` may see the event `id` (moderation.rs: only then does their report count).
    pub(crate) fn event_visible_to(&self, viewer: &str, id: &str) -> rusqlite::Result<bool> {
        match self.event(id)? {
            Some(e) => self.may_see_event(viewer, &e),
            None => Ok(false),
        }
    }

    fn may_see_event(&self, viewer: &str, e: &Event) -> rusqlite::Result<bool> {
        if e.owner_id == viewer {
            return Ok(true);
        }
        if e.hidden || self.is_blocked_either_way(viewer, &e.owner_id)? {
            return Ok(false);
        }
        Ok(match e.audience.as_str() {
            "public" => true,
            "followers" => {
                self.relation(viewer, &e.owner_id)? == crate::social::Relation::Following
            }
            a => match a.strip_prefix("club:") {
                Some(club) => self.is_club_member(club, viewer)?,
                None => false,
            },
        })
    }
}

#[derive(Serialize)]
struct EventOut {
    id: String,
    owner: String,
    club_id: Option<String>,
    audience: String,
    epoch: i64,
    /// Sealed under the audience's key, or plain for a public event. Holds the title, place and
    /// details.
    body: String,
    starts_ms: i64,
    ends_ms: i64,
    going: i64,
    my_rsvp: Option<String>,
    /// On a single event's page: the signature on this version, and who wrote it (the owner or a
    /// club admin, by username). Absent for a version made before signatures.
    #[serde(skip_serializing_if = "Option::is_none")]
    signature: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    signed_by: Option<String>,
}

fn event_out(db: &Db, viewer: &str, e: Event) -> Result<EventOut, ApiError> {
    let going: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM rsvps WHERE event_id = ?1 AND status = 'going'",
        [&e.event_id],
        |r| r.get(0),
    )?;
    let mine: Option<String> =
        db.0.query_row(
            "SELECT status FROM rsvps WHERE event_id = ?1 AND account_id = ?2",
            params![e.event_id, viewer],
            |r| r.get(0),
        )
        .optional()?;
    Ok(EventOut {
        id: e.event_id,
        owner: e.owner_name,
        club_id: e.club_id,
        audience: e.audience,
        epoch: e.epoch,
        body: B64.encode(e.body),
        starts_ms: e.starts_ms,
        ends_ms: e.ends_ms,
        going,
        my_rsvp: mine,
        signature: None,
        signed_by: None,
    })
}

fn visible_event(s: &Shared, c: &Caller, id: &str) -> Result<Event, ApiError> {
    let nf = || ApiError::new(StatusCode::NOT_FOUND, "no such event");
    if !valid_id(id) {
        return Err(nf());
    }
    let db = lock(&s.db);
    let e = db.event(id)?.ok_or_else(nf)?;
    if !db.may_see_event(&c.account_id, &e)? {
        return Err(nf());
    }
    Ok(e)
}

async fn event(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<EventOut> {
    let c = authenticate(&s, &headers)?;
    let e = visible_event(&s, &c, &id)?;
    let db = lock(&s.db);
    let mut out = event_out(&db, &c.account_id, e)?;
    let (sig, by): (Option<Vec<u8>>, Option<String>) = db.0.query_row(
        "SELECT e.signature, a.username FROM events e LEFT JOIN accounts a ON a.account_id = e.signed_by
         WHERE e.event_id = ?1",
        [&id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    if let Some(sig) = sig {
        out.signature = Some(B64.encode(sig));
        out.signed_by = by;
    }
    Ok(Json(out))
}

#[derive(Deserialize)]
struct PutEvent {
    audience: String,
    #[serde(default)]
    epoch: i64,
    body: String,
    starts_ms: i64,
    ends_ms: i64,
    /// The writer's signature on this version (`core::signed::event`); absent from older apps.
    #[serde(default)]
    signature: Option<String>,
    /// Version stamp (versions.rs); absent from older apps.
    #[serde(default)]
    version: Option<i64>,
    #[serde(default)]
    stamp: Option<String>,
}

/// Creates or updates an event. A club event needs a club admin; a personal one (public or for
/// followers) anyone.
async fn put_event(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<PutEvent>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&id) {
        return Err(bad("bad event id"));
    }
    let body = decode(&req.body)?;
    if body.is_empty() || body.len() > MAX_EVENT {
        return Err(bad("event empty or too large"));
    }
    if req.ends_ms < req.starts_ms {
        return Err(bad("an event cannot end before it starts"));
    }
    let club_id = req.audience.strip_prefix("club:").map(str::to_string);
    let db = lock(&s.db);
    let m = waypoint_core::signed::event(
        &id,
        &req.audience,
        req.epoch.max(0) as u64,
        req.starts_ms,
        req.ends_ms,
        &body,
    );
    let sig = owner_signature(
        &db,
        &c.account_id,
        waypoint_core::signed::EVENT_LABEL,
        &m,
        req.signature.as_deref(),
    )?;
    let signed_by = sig.as_ref().map(|_| c.account_id.clone());
    let v = crate::versions::check_write(
        &db,
        &c.account_id,
        "event",
        &id,
        "",
        &m,
        req.version,
        req.stamp.as_deref(),
    )?;
    crate::routes::check_room(&s, &db, &c.account_id, body.len())?;
    if let Some(existing) = db.event(&id)? {
        let admin_of_club = match &existing.club_id {
            Some(club) => db
                .membership(club, &c.account_id)?
                .map(|m| m.status == "active" && m.role != "member")
                .unwrap_or(false),
            None => false,
        };
        if existing.owner_id != c.account_id && !admin_of_club {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        // An event stays where it was made: a club's event cannot be moved out of the club.
        if existing.club_id.is_some() && existing.club_id != club_id {
            return Err(bad("a club's event stays in the club"));
        }
    }
    match (req.audience.as_str(), &club_id) {
        ("public", _) if req.epoch == 0 => {}
        ("followers", _) => {
            let current = db
                .scope_state(&crate::groups::followers_scope(&c.account_id))?
                .map(|x| x.epoch)
                .unwrap_or(0);
            if req.epoch < 1 || req.epoch > current {
                return Err(bad("no follower key for that epoch"));
            }
        }
        (_, Some(club)) => {
            let m = db.membership(club, &c.account_id)?;
            require_admin(&m)?;
            let current = db
                .scope_state(&club_scope(club))?
                .map(|x| x.epoch)
                .unwrap_or(0);
            let public_club = db.club_is_public(club)?;
            if !(public_club && req.epoch == 0) && (req.epoch < 1 || req.epoch > current) {
                return Err(bad("no club key for that epoch"));
            }
        }
        _ => return Err(bad("unknown audience")),
    }
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute(
        "INSERT INTO events (event_id, owner_id, club_id, audience, epoch, body, starts_ms, ends_ms, created_ms, signature, signed_by)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
         ON CONFLICT(event_id) DO UPDATE SET audience = ?4, epoch = ?5, body = ?6, starts_ms = ?7, ends_ms = ?8, signature = ?10, signed_by = ?11",
        params![id, c.account_id, club_id, req.audience, req.epoch, body, req.starts_ms, req.ends_ms, now_ms() as i64, sig, signed_by],
    )?;
    // The row belongs to the event's owner (an admin may write a version).
    let owner = db
        .event(&id)?
        .map(|e| e.owner_id)
        .unwrap_or_else(|| c.account_id.clone());
    crate::versions::record_write(&db, "event", &id, &owner, v)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

async fn delete_event(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let e = visible_event(&s, &c, &id)?;
    let db = lock(&s.db);
    let admin = match &e.club_id {
        Some(club) => db
            .membership(club, &c.account_id)?
            .map(|m| m.status == "active" && m.role != "member")
            .unwrap_or(false),
        None => false,
    };
    if e.owner_id != c.account_id && !admin {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "only its organiser can delete it",
        ));
    }
    let d = crate::versions::check_deletion(&db, &c.account_id, "event", &id, "", &body)?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute("DELETE FROM events WHERE event_id = ?1", [&id])?;
    crate::versions::record_deletion(&db, "event", &id, &e.owner_id, d)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Rsvp {
    /// "going", "maybe" or "no".
    status: String,
}

async fn rsvp(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Rsvp>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let e = visible_event(&s, &c, &id)?;
    if !["going", "maybe", "no"].contains(&req.status.as_str()) {
        return Err(bad("status must be going, maybe or no"));
    }
    lock(&s.db).0.execute(
        "INSERT INTO rsvps (event_id, account_id, status, updated_ms) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(event_id, account_id) DO UPDATE SET status = ?3, updated_ms = ?4",
        params![e.event_id, c.account_id, req.status, now_ms() as i64],
    )?;
    if req.status == "going" {
        notify(&s, &e.owner_id, "rsvp", Some(&c.account_id), &e.event_id)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct RsvpList {
    going: Vec<String>,
    maybe: Vec<String>,
}

async fn rsvps(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<RsvpList> {
    let c = authenticate(&s, &headers)?;
    let e = visible_event(&s, &c, &id)?;
    let db = lock(&s.db);
    let names = |status: &str| -> rusqlite::Result<Vec<String>> {
        let mut stmt = db.0.prepare(
            "SELECT a.username FROM rsvps r JOIN accounts a ON a.account_id = r.account_id
             WHERE r.event_id = ?1 AND r.status = ?2
               AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?3 AND b.blocked_id = r.account_id) OR (b.blocker_id = r.account_id AND b.blocked_id = ?3))
             ORDER BY r.updated_ms LIMIT 1000",
        )?;
        let rows = stmt.query_map(params![e.event_id, status, c.account_id], |r| r.get(0))?;
        rows.collect()
    };
    Ok(Json(RsvpList {
        going: names("going")?,
        maybe: names("maybe")?,
    }))
}

#[derive(Deserialize)]
struct FromQ {
    from: Option<i64>,
}

#[derive(Serialize)]
struct EventList {
    events: Vec<EventOut>,
}

async fn club_events(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<FromQ>,
) -> ApiResult<EventList> {
    let c = authenticate(&s, &headers)?;
    let (_, _) = visible_club(&s, &c, &id)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare("SELECT event_id FROM events WHERE club_id = ?1 AND ends_ms >= ?2 ORDER BY starts_ms LIMIT 100")?;
    let ids: Vec<String> = stmt
        .query_map(params![id, q.from.unwrap_or(now_ms() as i64)], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut events = Vec::new();
    for eid in ids {
        if let Some(e) = db.event(&eid)? {
            if db.may_see_event(&c.account_id, &e)? {
                events.push(event_out(&db, &c.account_id, e)?);
            }
        }
    }
    Ok(Json(EventList { events }))
}

/// Coming events: from your clubs, from people you follow, and any you answered.
async fn upcoming(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<FromQ>,
) -> ApiResult<EventList> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT e.event_id FROM events e
         WHERE e.ends_ms >= ?2 AND (
              e.owner_id = ?1
           OR e.club_id IN (SELECT club_id FROM club_members WHERE account_id = ?1 AND status = 'active')
           OR e.owner_id IN (SELECT followee_id FROM follows WHERE follower_id = ?1 AND accepted = 1)
           OR e.event_id IN (SELECT event_id FROM rsvps WHERE account_id = ?1))
         ORDER BY e.starts_ms LIMIT 100",
    )?;
    let ids: Vec<String> = stmt
        .query_map(
            params![c.account_id, q.from.unwrap_or(now_ms() as i64)],
            |r| r.get(0),
        )?
        .collect::<Result<_, _>>()?;
    let mut events = Vec::new();
    for eid in ids {
        if let Some(e) = db.event(&eid)? {
            if db.may_see_event(&c.account_id, &e)? {
                events.push(event_out(&db, &c.account_id, e)?);
            }
        }
    }
    Ok(Json(EventList { events }))
}
