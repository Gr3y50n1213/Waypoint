//! Profiles, finding people, following, and blocking (docs/social-plan.md). A profile is public
//! or private; a private one shows only a name until follower keys exist. Photos are kept only for
//! public profiles, as the phone re-encoded them (see `photo`).

use crate::photo::{self, Kind};
use crate::routes::{authenticate, decode, ApiError, ApiResult, Caller, Shared};
use crate::social::{FollowOutcome, Listed, Person, Relation};
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;

const MAX_NAME: usize = 40;
const MAX_BIO: usize = 200;
const LIST_LIMIT: i64 = 500;
const SEARCH_LIMIT: i64 = 20;
const MIN_SEARCH: usize = 3;
/// Searches per account per minute.
const SEARCHES_PER_MINUTE: u32 = 30;
/// A photo travels as base64 inside JSON.
const MAX_REQUEST: usize = 512 * 1024;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/profile", get(mine).put(save))
        .route("/v1/profile/counts", axum::routing::put(put_counts))
        .route(
            "/v1/profile/photo/{kind}",
            axum::routing::put(put_photo).delete(delete_photo),
        )
        .route("/v1/profile/locked-bio", axum::routing::put(put_locked_bio))
        .route("/v1/profile/medals", axum::routing::put(put_medals))
        .route(
            "/v1/profile/locked-medals",
            axum::routing::put(put_locked_medals),
        )
        .route("/v1/profile/badge", axum::routing::put(put_badge))
        .route("/v1/people/{username}", get(view))
        .route("/v1/people/{username}/photo/{kind}", get(photo_of))
        .route("/v1/search", get(search))
        .route("/v1/follow/{username}", post(follow).delete(unfollow))
        .route("/v1/followers", get(followers))
        .route("/v1/followers/{username}", delete(remove_follower))
        .route("/v1/following", get(following))
        .route("/v1/requests", get(requests))
        .route("/v1/requests/{username}/approve", post(approve))
        .route("/v1/requests/{username}/decline", post(decline))
        .route("/v1/me/identity", get(my_identity).put(put_identity))
        .route("/v1/people/{username}/identity", get(identity_of))
        .route("/v1/blocks", get(blocked))
        .route("/v1/blocks/{username}", post(block).delete(unblock))
        .layer(DefaultBodyLimit::max(MAX_REQUEST))
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such profile")
}

// One rule for the phone and the server: a signed name is cleaned before it is signed.
pub(crate) use waypoint_core::text::{clean_text, invisible};

fn name_of(username: &str) -> Result<String, ApiError> {
    normalize(username).ok_or_else(not_found)
}

/// The person a request names, unless they do not exist or either side has blocked the other.
fn visible(s: &Shared, me: &Caller, username: &str) -> Result<Person, ApiError> {
    visible_to(s, &me.account_id, username)
}

/// The same for a reader who may not be signed in (`me` empty): looking someone up without
/// sign-in says nothing about who looks (plan-d4-follows.md). Blocks apply to signed-in readers.
fn visible_to(s: &Shared, me: &str, username: &str) -> Result<Person, ApiError> {
    let db = lock(&s.db);
    let p = db
        .person_by_name(&name_of(username)?)?
        .ok_or_else(not_found)?;
    if !me.is_empty() && p.account_id != me && db.is_blocked_either_way(me, &p.account_id)? {
        return Err(not_found());
    }
    Ok(p)
}

/// The signed-in reader's account, or empty without sign-in. A token that does not check is
/// still refused, so a phone that thinks it is signed in learns it is not.
fn reader(s: &Shared, headers: &HeaderMap) -> Result<String, ApiError> {
    if headers.get(axum::http::header::AUTHORIZATION).is_none() {
        return Ok(String::new());
    }
    Ok(authenticate(s, headers)?.account_id)
}

// ---- your own profile ----

#[derive(Serialize)]
struct Mine {
    username: String,
    display_name: String,
    /// Public text on a public profile; empty on a private one, whose bio comes sealed.
    bio: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    bio_sealed: Option<String>,
    public: bool,
    findable: bool,
    followers: i64,
    following: i64,
    requests: i64,
    has_avatar: bool,
    has_cover: bool,
    photo_rev: i64,
    /// Which follower key locks each photo and the followers' copy of the bio (0: none).
    avatar_epoch: i64,
    cover_epoch: i64,
    bio_locked_epoch: i64,
    medals_locked_epoch: i64,
    /// The club shown beside your name, while it may be.
    #[serde(skip_serializing_if = "Option::is_none")]
    badge: Option<Badge>,
}

fn mine_of(s: &Shared, c: &Caller) -> Result<Mine, ApiError> {
    let db = lock(&s.db);
    let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
    let badge = badge_of(&db, &p)?;
    Ok(Mine {
        followers: db.count_followers(&c.account_id)?,
        following: db.count_following(&c.account_id)?,
        requests: db.count_requests(&c.account_id)?,
        username: p.username,
        display_name: p.display_name,
        bio: p.bio,
        bio_sealed: p.bio_sealed.as_ref().map(|b| B64.encode(b)),
        public: p.is_public,
        findable: p.findable,
        has_avatar: p.has_avatar,
        has_cover: p.has_cover,
        photo_rev: p.photo_rev,
        avatar_epoch: p.avatar_epoch,
        cover_epoch: p.cover_epoch,
        bio_locked_epoch: p.bio_locked_epoch,
        medals_locked_epoch: p.medals_locked_epoch,
        badge,
    })
}

async fn mine(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    Ok(Json(mine_of(&s, &c)?))
}

#[derive(Deserialize)]
struct Save {
    #[serde(default)]
    display_name: String,
    #[serde(default)]
    bio: String,
    /// The bio of a private profile, sealed on the phone (absent: keep the one kept; "": none).
    #[serde(default)]
    bio_sealed: Option<String>,
    #[serde(default)]
    public: bool,
    #[serde(default)]
    findable: bool,
}

async fn save(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Save>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    let sealed = match req.bio_sealed.as_deref() {
        None => None,
        Some("") => Some(None),
        Some(b) => {
            let bytes = decode(b)?;
            // A bio is short: the sealed form is the text plus 41 bytes of nonce and tag.
            if bytes.len() > MAX_BIO * 4 + 64 {
                return Err(ApiError::new(StatusCode::PAYLOAD_TOO_LARGE, "bio too long"));
            }
            Some(Some(bytes))
        }
    };
    lock(&s.db).set_profile(
        &c.account_id,
        &clean_text(&req.display_name, MAX_NAME),
        &clean_text(&req.bio, MAX_BIO),
        sealed.as_ref().map(|o| o.as_deref()),
        req.public,
        req.findable,
        now_ms() as i64,
    )?;
    Ok(Json(mine_of(&s, &c)?))
}

#[derive(Deserialize)]
struct LockedBio {
    /// The bio sealed with the follower key of `epoch` ("": none).
    data: String,
    epoch: i64,
}

/// A private profile's bio for its approved followers, sealed on the phone.
async fn put_locked_bio(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<LockedBio>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    let bytes = if req.data.is_empty() {
        None
    } else {
        Some(decode(&req.data)?)
    };
    {
        let db = lock(&s.db);
        let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
        if p.is_public {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "a public profile's bio is not locked",
            ));
        }
        if let Some(b) = &bytes {
            if req.epoch < 1 || req.epoch > follower_epoch(&db, &c.account_id)? {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "lock it with your newest follower key",
                ));
            }
            if !waypoint_core::envelope::well_formed_content(b)
                || b.len() > waypoint_core::crypto::padded_len(MAX_BIO * 4 + 4) + 64
            {
                return Err(ApiError::new(StatusCode::PAYLOAD_TOO_LARGE, "bio too long"));
            }
        }
        db.0.execute(
            "UPDATE profiles SET bio_locked = ?2, bio_locked_epoch = ?3 WHERE account_id = ?1",
            rusqlite::params![
                c.account_id,
                bytes,
                if bytes.is_some() { req.epoch } else { 0 }
            ],
        )?;
    }
    Ok(Json(mine_of(&s, &c)?))
}

/// The most medals a profile shows.
const MAX_SHOWN: usize = 60;

#[derive(Deserialize, Serialize)]
struct ShownMedal {
    key: String,
    earned_ms: i64,
}

#[derive(Deserialize)]
struct Medals {
    shown: Vec<ShownMedal>,
}

/// A public profile's shown medals (the owner's choice, empty: none). Keys are checked to be
/// short and plain; they are worked out on the phone, so the server only keeps what it is sent.
async fn put_medals(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Medals>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    if req.shown.len() > MAX_SHOWN
        || req.shown.iter().any(|m| {
            m.key.is_empty()
                || m.key.len() > 40
                || !m
                    .key
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b':')
                || m.earned_ms < 0
        })
    {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "not a list of medals",
        ));
    }
    {
        let db = lock(&s.db);
        let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
        if !p.is_public {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "a private profile's medals are locked for its followers",
            ));
        }
        let text = if req.shown.is_empty() {
            None
        } else {
            serde_json::to_string(&req.shown).ok()
        };
        db.0.execute(
            "UPDATE profiles SET medals_shown = ?2 WHERE account_id = ?1",
            rusqlite::params![c.account_id, text],
        )?;
    }
    Ok(Json(mine_of(&s, &c)?))
}

/// A private profile's shown medals, sealed for its approved followers ("": none).
async fn put_locked_medals(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<LockedBio>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    let bytes = if req.data.is_empty() {
        None
    } else {
        Some(decode(&req.data)?)
    };
    {
        let db = lock(&s.db);
        let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
        if p.is_public {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "a public profile's medals are not locked",
            ));
        }
        if let Some(b) = &bytes {
            if req.epoch < 1 || req.epoch > follower_epoch(&db, &c.account_id)? {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "lock it with your newest follower key",
                ));
            }
            if !waypoint_core::envelope::well_formed_content(b) || b.len() > 16 * 1024 {
                return Err(ApiError::new(
                    StatusCode::PAYLOAD_TOO_LARGE,
                    "too many medals",
                ));
            }
        }
        db.0.execute(
            "UPDATE profiles SET medals_locked = ?2, medals_locked_epoch = ?3 WHERE account_id = ?1",
            rusqlite::params![c.account_id, bytes, if bytes.is_some() { req.epoch } else { 0 }],
        )?;
    }
    Ok(Json(mine_of(&s, &c)?))
}

#[derive(Deserialize)]
struct BadgeReq {
    /// The club to show beside your name, "" for none.
    club_id: String,
}

/// A club shown beside a name: only a public club, on a public profile.
#[derive(Serialize)]
struct Badge {
    club_id: String,
    name: String,
}

/// The club shown beside [p]'s name, if it may still be shown: the profile and the club are
/// public, the club is not hidden, and they are still an active member.
fn badge_of(db: &crate::db::Db, p: &crate::social::Person) -> Result<Option<Badge>, ApiError> {
    let Some(id) = p.badge_club.as_deref() else {
        return Ok(None);
    };
    if !p.is_public {
        return Ok(None);
    }
    let Some(club) = db.club(id)? else {
        return Ok(None);
    };
    if !club.is_public || club.hidden || !db.is_club_member(id, &p.account_id)? {
        return Ok(None);
    }
    Ok(Some(Badge {
        club_id: id.to_string(),
        name: club.name,
    }))
}

/// Shows one club beside your name ("" clears it). Only a public club you are an active member
/// of, and only on a public profile: a private club's name is for its members, and a private
/// profile's followers are not known to the server.
async fn put_badge(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<BadgeReq>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    {
        let db = lock(&s.db);
        let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
        let club = if req.club_id.is_empty() {
            None
        } else {
            if !p.is_public {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "a club is shown beside the name only on a public profile",
                ));
            }
            let ok = match db.club(&req.club_id)? {
                Some(k) => {
                    k.is_public && !k.hidden && db.is_club_member(&req.club_id, &c.account_id)?
                }
                None => false,
            };
            if !ok {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "only a public club you are a member of",
                ));
            }
            Some(req.club_id)
        };
        db.0.execute(
            "UPDATE profiles SET badge_club = ?2 WHERE account_id = ?1",
            rusqlite::params![c.account_id, club],
        )?;
    }
    Ok(Json(mine_of(&s, &c)?))
}

// ---- photos ----

#[derive(Deserialize)]
struct PhotoBody {
    /// The JPEG, base64; on a private profile, the JPEG sealed with the follower key.
    data: String,
    /// The follower key epoch it is sealed with (private profiles only).
    #[serde(default)]
    epoch: i64,
}

/// The newest follower key epoch of an account (0: none yet).
fn follower_epoch(db: &crate::db::Db, account_id: &str) -> Result<i64, ApiError> {
    Ok(db
        .scope_state(&crate::groups::followers_scope(account_id))?
        .map(|x| x.epoch)
        .unwrap_or(0))
}

fn kind_of(raw: &str) -> Result<Kind, ApiError> {
    Kind::parse(raw).ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such photo"))
}

async fn put_photo(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(kind): Path<String>,
    Json(req): Json<PhotoBody>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    let kind = kind_of(&kind)?;
    let bytes = decode(&req.data)?;
    {
        let db = lock(&s.db);
        let p = db.person_by_id(&c.account_id)?.ok_or_else(not_found)?;
        if p.is_public {
            // A public profile's photo is a plain picture, checked as one.
            if req.epoch != 0 {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "a public profile's photo is not locked",
                ));
            }
            photo::check(&bytes, kind).map_err(|e| {
                let status = match e {
                    photo::PhotoError::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
                    _ => StatusCode::UNPROCESSABLE_ENTITY,
                };
                ApiError::new(status, e.message())
            })?;
        } else {
            // A private profile's photo is sealed for its followers: the server cannot look
            // inside, so only its size and its key are checked.
            if req.epoch < 1 || req.epoch > follower_epoch(&db, &c.account_id)? {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "lock it with your newest follower key",
                ));
            }
            // Sealed photos are padded to a size step (up to about 12% larger).
            if !waypoint_core::envelope::well_formed_content(&bytes)
                || bytes.len() > waypoint_core::crypto::padded_len(kind.max_bytes() + 4) + 64
            {
                return Err(ApiError::new(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "not a locked photo",
                ));
            }
        }
        db.set_photo_locked(
            &c.account_id,
            kind,
            Some(&bytes),
            req.epoch,
            now_ms() as i64,
        )?;
    }
    Ok(Json(mine_of(&s, &c)?))
}

async fn delete_photo(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(kind): Path<String>,
) -> ApiResult<Mine> {
    let c = authenticate(&s, &headers)?;
    let kind = kind_of(&kind)?;
    lock(&s.db).set_photo(&c.account_id, kind, None, now_ms() as i64)?;
    Ok(Json(mine_of(&s, &c)?))
}

#[derive(Serialize)]
struct PhotoReply {
    data: String,
    rev: i64,
    /// The follower key epoch the photo is sealed with (0: a plain picture).
    epoch: i64,
}

async fn photo_of(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((username, kind)): Path<(String, String)>,
) -> ApiResult<PhotoReply> {
    // Without sign-in too (a public profile's photo is public), so a list's pictures do not
    // tell the server who is on your lists.
    let me = reader(&s, &headers)?;
    let kind = kind_of(&kind)?;
    let p = visible_to(&s, &me, &username)?;
    let epoch = match kind {
        photo::Kind::Avatar => p.avatar_epoch,
        photo::Kind::Cover => p.cover_epoch,
    };
    // A private profile's photo is served only sealed for its followers: anyone may fetch it,
    // only someone holding that follower key can open it.
    if !p.is_public && p.account_id != me && epoch == 0 {
        return Err(not_found());
    }
    let bytes = lock(&s.db)
        .photo(&p.account_id, kind)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such photo"))?;
    Ok(Json(PhotoReply {
        data: B64.encode(bytes),
        rev: p.photo_rev,
        epoch,
    }))
}

// ---- someone else's profile ----

#[derive(Serialize)]
struct Locked {
    avatar_epoch: i64,
    cover_epoch: i64,
    photo_rev: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    bio: Option<String>,
    bio_epoch: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    medals: Option<String>,
    medals_epoch: i64,
}

#[derive(Serialize)]
struct View {
    username: String,
    display_name: String,
    public: bool,
    /// "self", "none", "requested" or "following".
    relation: &'static str,
    /// A private profile's photos and bio, sealed for its approved followers.
    #[serde(skip_serializing_if = "Option::is_none")]
    locked: Option<Locked>,
    /// Medals a public profile shows.
    #[serde(skip_serializing_if = "Option::is_none")]
    medals: Option<Vec<ShownMedal>>,
    /// The club shown beside the name.
    #[serde(skip_serializing_if = "Option::is_none")]
    badge: Option<Badge>,
    follows_you: bool,
    /// Present only when the person may see them: a public profile, or your own.
    #[serde(skip_serializing_if = "Option::is_none")]
    bio: Option<String>,
    /// Your own private profile's bio, sealed for your devices.
    #[serde(skip_serializing_if = "Option::is_none")]
    bio_sealed: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    followers: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    following: Option<i64>,
    has_avatar: bool,
    has_cover: bool,
    photo_rev: i64,
}

async fn view(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> ApiResult<View> {
    let me = reader(&s, &headers)?;
    let p = visible_to(&s, &me, &username)?;
    let db = lock(&s.db);
    let own = p.account_id == me;
    let relation = if own {
        "self"
    } else if me.is_empty() {
        "none"
    } else {
        match db.relation(&me, &p.account_id)? {
            Relation::None => "none",
            Relation::Requested => "requested",
            Relation::Following => "following",
        }
    };
    let open = own || p.is_public;
    Ok(Json(View {
        follows_you: !own && !me.is_empty() && db.follows_me(&me, &p.account_id)?,
        bio: open.then(|| p.bio.clone()),
        bio_sealed: if own {
            p.bio_sealed.as_ref().map(|b| B64.encode(b))
        } else {
            None
        },
        followers: if open {
            Some(db.count_followers(&p.account_id)?)
        } else {
            None
        },
        following: if open {
            Some(db.count_following(&p.account_id)?)
        } else {
            None
        },
        has_avatar: open && p.has_avatar,
        has_cover: open && p.has_cover,
        photo_rev: if open { p.photo_rev } else { 0 },
        username: p.username.clone(),
        display_name: p.display_name.clone(),
        public: p.is_public,
        relation,
        locked: (!open).then(|| Locked {
            avatar_epoch: if p.has_avatar { p.avatar_epoch } else { 0 },
            cover_epoch: if p.has_cover { p.cover_epoch } else { 0 },
            photo_rev: p.photo_rev,
            bio: p.bio_locked.as_ref().map(|b| B64.encode(b)),
            bio_epoch: p.bio_locked_epoch,
            medals: p.medals_locked.as_ref().map(|b| B64.encode(b)),
            medals_epoch: p.medals_locked_epoch,
        }),
        medals: if p.is_public {
            p.medals_shown
                .as_deref()
                .and_then(|t| serde_json::from_str(t).ok())
        } else {
            None
        },
        badge: badge_of(&db, &p)?,
    }))
}

// ---- lists ----

#[derive(Serialize)]
struct Entry {
    username: String,
    display_name: String,
    public: bool,
    since_ms: i64,
    /// So a list can show the person's photo (public profiles only, as their page does).
    has_avatar: bool,
    photo_rev: i64,
}

#[derive(Serialize)]
struct People {
    people: Vec<Entry>,
}

fn people(rows: Vec<Listed>) -> Json<People> {
    Json(People {
        people: rows
            .into_iter()
            .map(|l| Entry {
                username: l.username,
                display_name: l.display_name,
                public: l.is_public,
                since_ms: l.since_ms,
                has_avatar: l.is_public && l.has_avatar,
                photo_rev: if l.is_public { l.photo_rev } else { 0 },
            })
            .collect(),
    })
}

async fn followers(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<People> {
    let c = authenticate(&s, &headers)?;
    Ok(people(lock(&s.db).list_followers(
        &c.account_id,
        false,
        LIST_LIMIT,
    )?))
}

async fn requests(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<People> {
    let c = authenticate(&s, &headers)?;
    Ok(people(lock(&s.db).list_followers(
        &c.account_id,
        true,
        LIST_LIMIT,
    )?))
}

async fn following(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<People> {
    let c = authenticate(&s, &headers)?;
    Ok(people(
        lock(&s.db).list_following(&c.account_id, LIST_LIMIT)?,
    ))
}

async fn blocked(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<People> {
    let c = authenticate(&s, &headers)?;
    Ok(people(lock(&s.db).list_blocked(&c.account_id, LIST_LIMIT)?))
}

// ---- search ----

#[derive(Deserialize)]
struct SearchQuery {
    #[serde(default)]
    q: String,
}

/// Counts a search, and says how long to wait when there have been too many.
pub(crate) fn count_search(s: &Shared, account: &str) -> Result<(), u64> {
    let now = now_ms();
    let mut m = lock(&s.searches);
    if m.len() > 50_000 {
        m.retain(|_, (start, _)| now.saturating_sub(*start) < 60_000);
    }
    let e = m.entry(account.to_string()).or_insert((now, 0));
    if now.saturating_sub(e.0) >= 60_000 {
        *e = (now, 0);
    }
    if e.1 >= SEARCHES_PER_MINUTE {
        return Err((60_000 - now.saturating_sub(e.0)).div_ceil(1000));
    }
    e.1 += 1;
    Ok(())
}

async fn search(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<SearchQuery>,
) -> ApiResult<People> {
    let c = authenticate(&s, &headers)?;
    let term = q.q.trim().to_lowercase();
    if term.chars().count() < MIN_SEARCH || term.chars().count() > 32 {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "type at least 3 characters",
        ));
    }
    if let Err(secs) = count_search(&s, &c.account_id) {
        return Err(ApiError::rate_limited("too many searches, try later", secs));
    }
    Ok(people(lock(&s.db).search(
        &c.account_id,
        &term,
        SEARCH_LIMIT,
    )?))
}

// ---- following ----

#[derive(Serialize)]
struct State_ {
    /// "following" or "requested".
    state: &'static str,
}

async fn follow(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> ApiResult<State_> {
    let c = authenticate(&s, &headers)?;
    let p = visible(&s, &c, &username)?;
    if p.account_id == c.account_id {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "you cannot follow yourself",
        ));
    }
    let (before, outcome) = {
        let db = lock(&s.db);
        let before = db.relation(&c.account_id, &p.account_id)?;
        if before == Relation::None {
            crate::young::check(
                &s,
                &db,
                &c.account_id,
                crate::young::Kind::Follow,
                now_ms() as i64,
            )?;
        }
        (before, db.follow(&c.account_id, &p, now_ms() as i64)?)
    };
    let new = before == Relation::None;
    match outcome {
        FollowOutcome::Following => {
            if new {
                crate::interactions::notify(
                    &s,
                    &p.account_id,
                    "follow",
                    Some(&c.account_id),
                    &c.username,
                )?;
            }
            Ok(Json(State_ { state: "following" }))
        }
        FollowOutcome::Requested => {
            if new {
                crate::interactions::notify(
                    &s,
                    &p.account_id,
                    "follow_request",
                    Some(&c.account_id),
                    &c.username,
                )?;
            }
            Ok(Json(State_ { state: "requested" }))
        }
        FollowOutcome::TooManyFollowing => Err(ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "you follow as many people as is allowed",
        )),
        FollowOutcome::TooManyRequests => Err(ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "this person has too many waiting requests",
        )),
    }
}

async fn unfollow(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    if let Some(p) = db.person_by_name(&name_of(&username)?)? {
        db.unfollow(&c.account_id, &p.account_id)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn approve(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let (p, approved) = {
        let db = lock(&s.db);
        let p = db
            .person_by_name(&name_of(&username)?)?
            .ok_or_else(not_found)?;
        let ok = db.approve(&c.account_id, &p.account_id)?;
        (p, ok)
    };
    if approved {
        crate::interactions::notify(
            &s,
            &p.account_id,
            "follow_approved",
            Some(&c.account_id),
            &c.username,
        )?;
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::new(StatusCode::NOT_FOUND, "no such request"))
    }
}

async fn decline(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let p = db
        .person_by_name(&name_of(&username)?)?
        .ok_or_else(not_found)?;
    if db.remove_follower(&c.account_id, &p.account_id, true)? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::new(StatusCode::NOT_FOUND, "no such request"))
    }
}

async fn remove_follower(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let p = db
        .person_by_name(&name_of(&username)?)?
        .ok_or_else(not_found)?;
    if db.remove_follower(&c.account_id, &p.account_id, false)? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(ApiError::new(StatusCode::NOT_FOUND, "no such follower"))
    }
}

// ---- identity keys ----

/// Largest sealed seed: the format byte, nonce, a 32-byte seed and the tag, with room to spare.
const MAX_SEALED_SEED: usize = 256;

#[derive(Deserialize)]
struct IdentityBody {
    public: String,
    claim: String,
    sealed: String,
}

#[derive(Serialize)]
struct MyIdentity {
    public: String,
    claim: String,
    sealed: String,
}

#[derive(Serialize)]
struct TheirIdentity {
    /// The account the claim names. Not a secret; it lets the reader check the claim.
    account_id: String,
    public: String,
    claim: String,
}

/// Publishes this account's identity. The server checks that the keys can be read and that the
/// claim is signed by them for this account and name, so it never hands out keys it could not
/// stand behind. A second, different identity is refused; sending the same one again is fine.
/// Once the account has entries in the ledger, the ledger says which identity is the account's:
/// no other is accepted, and after a rotation or reset there the new one replaces the old.
async fn put_identity(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<IdentityBody>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let public = decode(&req.public)?;
    let claim = decode(&req.claim)?;
    let sealed = decode(&req.sealed)?;
    let bad = || ApiError::new(StatusCode::BAD_REQUEST, "bad identity");
    let keys = waypoint_core::identity::PublicIdentity::from_bytes(&public).map_err(|_| bad())?;
    keys.verify_claim(&c.account_id, &c.username, &claim)
        .map_err(|_| bad())?;
    if sealed.is_empty() || sealed.len() > MAX_SEALED_SEED {
        return Err(bad());
    }
    let db = lock(&s.db);
    let stored = crate::social::StoredIdentity {
        public,
        claim,
        sealed,
    };
    let in_ledger = crate::ledger::state_of(&db, &c.account_id)?
        .filter(|st| !st.deleted)
        .map(|st| st.identity);
    if in_ledger.as_ref().is_some_and(|id| *id != stored.public) {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "these are not the account's identity keys in the ledger",
        ));
    }
    if db.put_identity(&c.account_id, &stored, now_ms() as i64)? {
        return Ok(StatusCode::CREATED);
    }
    match db.identity(&c.account_id)? {
        Some(have) if have.public == stored.public => Ok(StatusCode::OK),
        Some(_) if in_ledger.is_some() => {
            db.set_identity(&c.account_id, &stored)?;
            Ok(StatusCode::OK)
        }
        _ => Err(ApiError::new(
            StatusCode::CONFLICT,
            "this account already has identity keys",
        )),
    }
}

async fn my_identity(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<MyIdentity> {
    let c = authenticate(&s, &headers)?;
    let id = lock(&s.db)
        .identity(&c.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no identity yet"))?;
    Ok(Json(MyIdentity {
        public: B64.encode(id.public),
        claim: B64.encode(id.claim),
        sealed: B64.encode(id.sealed),
    }))
}

/// Someone's public keys and claim. Never the sealed seed.
async fn identity_of(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> ApiResult<TheirIdentity> {
    let me = reader(&s, &headers)?;
    let p = visible_to(&s, &me, &username)?;
    let id = lock(&s.db)
        .identity(&p.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no identity yet"))?;
    Ok(Json(TheirIdentity {
        account_id: p.account_id,
        public: B64.encode(id.public),
        claim: B64.encode(id.claim),
    }))
}

// ---- blocking ----

async fn block(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let p = db
        .person_by_name(&name_of(&username)?)?
        .ok_or_else(not_found)?;
    if p.account_id == c.account_id {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "you cannot block yourself",
        ));
    }
    db.block(&c.account_id, &p.account_id, now_ms() as i64)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn unblock(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    if let Some(p) = db.person_by_name(&name_of(&username)?)? {
        db.unblock(&c.account_id, &p.account_id)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Counts {
    followers: i64,
    following: i64,
    requests: i64,
}

/// The owner's phone reports its own counts, from its follow list (plan-d4-follows.md): shown on
/// the profile instead of the server's old follow table.
async fn put_counts(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Counts>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let ok = |n: i64| (0..=1_000_000).contains(&n);
    if !ok(req.followers) || !ok(req.following) || !ok(req.requests) {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad counts"));
    }
    let n = lock(&s.db).0.execute(
        "UPDATE profiles SET followers_shown = ?2, following_shown = ?3, requests_shown = ?4 WHERE account_id = ?1",
        rusqlite::params![c.account_id, req.followers, req.following, req.requests],
    )?;
    if n == 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "save your profile first",
        ));
    }
    Ok(StatusCode::NO_CONTENT)
}
