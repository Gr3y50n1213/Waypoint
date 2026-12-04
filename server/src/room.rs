//! Room on the server: the whole disk budget (`WAYPOINT_STORAGE_GB`) and how many of some things
//! one account may keep. Adding up everything kept reads every stored row, so it is done at most
//! once a minute, and each write let in since is added to it (what was deleted meanwhile is
//! noticed at the next adding up).

use crate::db::Db;
use crate::routes::ApiError;
use crate::{lock, now_ms, AppState};
use axum::http::StatusCode;

/// How long a total is used before everything is added up again.
const FRESH_MS: u64 = 60_000;

/// Whether `adding` more bytes fit in the server's budget; when they do, they are counted at once.
pub(crate) fn server_fits(s: &AppState, db: &Db, adding: usize) -> Result<bool, ApiError> {
    let now = now_ms();
    let mut total = lock(&s.total);
    let (at, kept) = match *total {
        Some((at, kept)) if now.saturating_sub(at) < FRESH_MS => (at, kept),
        _ => (now, db.stored_total()?),
    };
    let after = kept.saturating_add(adding as u64);
    let fits = after <= s.config.storage_total_bytes;
    *total = Some((at, if fits { after } else { kept }));
    Ok(fits)
}

/// Takes back what was counted for a write that was then turned down.
pub(crate) fn give_back(s: &AppState, bytes: usize) {
    if let Some((_, kept)) = lock(&s.total).as_mut() {
        *kept = kept.saturating_sub(bytes as u64);
    }
}

/// Refuses one more of something an account may keep only so many of. `count` is a query that
/// counts those it has, with its parameters in `of`.
pub(crate) fn check_count<P: rusqlite::Params>(
    db: &Db,
    count: &str,
    of: P,
    most: i64,
) -> Result<(), ApiError> {
    let have: i64 = db.0.query_row(count, of, |r| r.get(0))?;
    if have >= most {
        return Err(ApiError::new(
            StatusCode::INSUFFICIENT_STORAGE,
            "this account keeps as many of these as this server allows",
        ));
    }
    Ok(())
}
