//! Follower keys over HTTP (docs/api/social-api.md, "Follower keys"). An account's followers
//! share one group key per epoch; the owner's phone seals it to each approved follower and to the
//! owner's own identity (for the owner's other devices). The server checks only who may receive
//! an envelope and that it is well formed; it cannot open or make one.

use crate::groups::{envelope_bytes, followers_scope};
use crate::routes::{authenticate, decode, ApiError, ApiResult, Shared};
use crate::social::Relation;
use crate::{lock, now_ms};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;

/// Envelopes per request; a large audience is sent in several requests.
const MAX_ENVELOPES: usize = 500;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/audience", get(status))
        .route("/v1/audience/epochs", post(start_epoch))
        .route("/v1/audience/epochs/{epoch}/keys", put(add_keys))
        .route("/v1/people/{username}/audience-keys", get(my_keys_from))
}

#[derive(Serialize)]
struct Status {
    /// 0 before the first epoch.
    epoch: i64,
    /// Someone left since the current epoch started: make a new one.
    needs_rotation: bool,
    /// Approved followers (and you) who have no envelope for the current epoch yet.
    missing: Vec<String>,
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "not found")
}

async fn status(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Status> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let scope = followers_scope(&c.account_id);
    let st = db.scope_state(&scope)?;
    let epoch = st.as_ref().map(|x| x.epoch).unwrap_or(0);
    let have = db.members_with_keys(&scope, epoch)?;
    let mut missing = Vec::new();
    if !have.contains(&c.account_id) {
        missing.push(c.username.clone());
    }
    for f in db.follower_ids(&c.account_id)? {
        if !have.contains(&f.0) {
            missing.push(f.1);
        }
    }
    Ok(Json(Status {
        epoch,
        needs_rotation: st.map(|x| x.needs_rotation).unwrap_or(false),
        missing,
    }))
}

#[derive(Deserialize)]
struct EnvelopeIn {
    username: String,
    /// The sealed key (base64).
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

/// Turns names into account ids, refusing anyone who is not the owner or an approved follower,
/// and any envelope that is not well formed.
fn recipients(
    s: &Shared,
    owner_id: &str,
    owner_name: &str,
    list: &[EnvelopeIn],
) -> Result<Vec<(String, Vec<u8>)>, ApiError> {
    if list.len() > MAX_ENVELOPES {
        return Err(ApiError::new(
            StatusCode::PAYLOAD_TOO_LARGE,
            "too many envelopes at once",
        ));
    }
    let db = lock(&s.db);
    let mut out = Vec::with_capacity(list.len());
    for e in list {
        let name = normalize(&e.username)
            .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "bad username"))?;
        let bytes = decode(&e.envelope)?;
        if !waypoint_core::envelope::well_formed(&bytes) {
            return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad envelope"));
        }
        let id = if name == owner_name {
            owner_id.to_string()
        } else {
            let p = db
                .person_by_name(&name)?
                .ok_or_else(|| ApiError::new(StatusCode::BAD_REQUEST, "not a follower"))?;
            if db.relation(&p.account_id, owner_id)? != Relation::Following {
                return Err(ApiError::new(StatusCode::BAD_REQUEST, "not a follower"));
            }
            p.account_id
        };
        out.push((id, bytes));
    }
    Ok(out)
}

async fn start_epoch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<StartEpoch>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let list = recipients(&s, &c.account_id, &c.username, &req.envelopes)?;
    if !list.iter().any(|(id, _)| *id == c.account_id) {
        // Without one for the owner, the owner's other devices could not read their own posts.
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "include an envelope for yourself",
        ));
    }
    let db = lock(&s.db);
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    let ok = db.start_epoch(
        &followers_scope(&c.account_id),
        &c.account_id,
        &c.account_id,
        req.epoch,
        &list,
        now_ms() as i64,
    )?;
    if ok {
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
    Path(epoch): Path<i64>,
    Json(req): Json<AddKeys>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let scope = followers_scope(&c.account_id);
    let current = lock(&s.db)
        .scope_state(&scope)?
        .map(|x| x.epoch)
        .unwrap_or(0);
    if epoch != current || current == 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "keys go to the current epoch only",
        ));
    }
    let list = recipients(&s, &c.account_id, &c.username, &req.envelopes)?;
    let db = lock(&s.db);
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    db.add_envelopes(&scope, &c.account_id, epoch, &list, now_ms() as i64)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct EnvelopeOut {
    epoch: i64,
    envelope: String,
}

#[derive(Serialize)]
struct Keys {
    /// The owner's account id, for checking the envelopes' signatures.
    owner_account_id: String,
    keys: Vec<EnvelopeOut>,
}

/// The envelopes someone has made for you: yours if you follow them (or they are you).
async fn my_keys_from(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(username): Path<String>,
) -> ApiResult<Keys> {
    let c = authenticate(&s, &headers)?;
    let name = normalize(&username).ok_or_else(not_found)?;
    let db = lock(&s.db);
    let p = db.person_by_name(&name)?.ok_or_else(not_found)?;
    let own = p.account_id == c.account_id;
    if !own
        && (db.is_blocked_either_way(&c.account_id, &p.account_id)?
            || db.relation(&c.account_id, &p.account_id)? != Relation::Following)
    {
        return Err(not_found());
    }
    let keys = db
        .envelopes_for(&followers_scope(&p.account_id), &c.account_id)?
        .into_iter()
        .map(|e| EnvelopeOut {
            epoch: e.epoch,
            envelope: B64.encode(e.envelope),
        })
        .collect();
    Ok(Json(Keys {
        owner_account_id: p.account_id,
        keys,
    }))
}
