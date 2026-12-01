//! Public, opt-in competitive features (PLAN.md 5; docs/api/social-api.md, "Segments"):
//! - **Segments**: a named stretch of road or trail. Its line is public data.
//! - **Efforts**: matched on the phone; the phone publishes only the time, the day and a chosen
//!   name, signed with the account's identity keys. Never the track.
//! - **Leaderboards**: each person's best effort, from efforts that pass a plausibility check and
//!   have not been flagged off.
//! - **Public routes**: routes their owners chose to publish, found by area.
//! - **Challenges**: a distance, time, climb or count goal with signed progress entries.
//!
//! Anti-cheat is best effort and said so: speed limits per sport, signatures, and community flags
//! (five flags hide an effort until an admin looks).

use crate::posts::valid_id;
use crate::routes::{
    authenticate, decode, kept_as_signed, owner_signature, ApiError, ApiResult, Shared,
};
use crate::{lock, now_ms};
use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::signed;

const MAX_POINTS: usize = 5000;
const MAX_ROUTE: usize = 512 * 1024;
const FLAGS_TO_HIDE: i64 = 5;
const MAX_NAME: usize = 80;
/// Most segments, challenges and efforts one account may have, and efforts on one segment (a
/// leaderboard reads every effort on its segment).
const MOST_SEGMENTS: i64 = 1_000;
const MOST_CHALLENGES: i64 = 500;
const MOST_EFFORTS: i64 = 20_000;
const MOST_EFFORTS_A_SEGMENT: i64 = 500;
/// About the most points one answer of segments carries.
const MOST_LISTED_POINTS: usize = 100_000;
/// How far ahead of now a challenge may end.
const CHALLENGE_AHEAD_MS: i64 = 10 * 366 * 86_400_000;
/// Others' public challenges the list shows of any one member, so one member cannot fill it.
const LISTED_PER_MEMBER: i64 = 10;
/// Challenges not ended: yours, those you joined and your clubs' come first, then others' public
/// ones (?3 of each member's at most); the 100 chosen are listed by their start.
const LISTED_CHALLENGES: &str = "SELECT challenge_id FROM (
    SELECT challenge_id, starts_ms FROM (
        SELECT c.challenge_id, c.starts_ms,
               (COALESCE(c.owner_id = ?1, 0) OR c.club_id IS NOT NULL OR EXISTS(
                    SELECT 1 FROM challenge_entries e
                    WHERE e.challenge_id = c.challenge_id AND e.account_id = ?1)) AS mine,
               ROW_NUMBER() OVER (PARTITION BY c.owner_id ORDER BY c.created_ms DESC) AS nth
        FROM challenges c
        WHERE c.hidden = 0 AND c.ends_ms >= ?2
          AND (c.club_id IS NULL OR c.club_id IN (
               SELECT club_id FROM club_members WHERE account_id = ?1 AND status = 'active'))
    )
    WHERE mine OR nth <= ?3
    ORDER BY mine DESC, starts_ms LIMIT 100
) ORDER BY starts_ms";

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/segments", get(find_segments).post(create_segment))
        .route("/v1/segments/{id}", get(segment).delete(delete_segment))
        .route(
            "/v1/segments/{id}/efforts/{effort}",
            put(publish_effort).delete(withdraw_effort),
        )
        .route("/v1/segments/{id}/leaderboard", get(leaderboard))
        .route("/v1/efforts/{effort}/flag", post(flag_effort))
        .route("/v1/routes", get(find_routes))
        .route(
            "/v1/routes/{id}",
            get(public_route).put(publish_route).delete(withdraw_route),
        )
        .route(
            "/v1/challenges",
            get(list_challenges).post(create_challenge),
        )
        .route("/v1/challenges/{id}", get(challenge))
        .route(
            "/v1/challenges/{id}/entry",
            put(enter_challenge).delete(leave_challenge),
        )
        .route("/v1/challenges/{id}/standings", get(standings))
        .layer(DefaultBodyLimit::max(MAX_ROUTE / 3 * 4 + 64 * 1024))
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

fn not_found(what: &'static str) -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, what)
}

/// A sport by its stable key, from the core's sport table (Stage 5: 39 sports), so the phone
/// and the server always agree. "other" has no fixed meaning and is not accepted.
fn known(s: &str) -> Result<&'static waypoint_core::sports::SportDef, ApiError> {
    waypoint_core::sports::by_key(s)
        .map(waypoint_core::sports::def)
        .filter(|d| d.key != "other")
        .ok_or_else(|| bad("unknown sport"))
}

/// Any known sport (challenges: a count or a time works for every sport).
fn sport(s: &str) -> Result<String, ApiError> {
    known(s).map(|d| d.key.to_string())
}

/// A sport that covers ground outdoors, for a public route.
fn route_sport(s: &str) -> Result<String, ApiError> {
    let d = known(s)?;
    if d.distance != waypoint_core::sports::Distance::Gps {
        return Err(bad("this sport has no route to follow"));
    }
    Ok(d.key.to_string())
}

/// A sport whose GPS efforts are fair to compare on a segment (the table says which).
fn segment_sport(s: &str) -> Result<String, ApiError> {
    let d = known(s)?;
    if !d.segments {
        return Err(bad("this sport has no segments"));
    }
    Ok(d.key.to_string())
}

/// Fastest believable average speed per sport, in metres per second.
fn max_speed(sport: &str) -> f64 {
    match sport {
        "run" => 7.0,
        "walk" | "hike" => 3.5,
        "ride" => 25.0,
        "swim" => 3.0,
        // The other sports: the table's fastest believable speed between two samples, which is
        // already generous for an average over a whole segment.
        other => waypoint_core::sports::by_key(other)
            .map(|s| waypoint_core::sports::def(s).jump_ms)
            .unwrap_or(10.0),
    }
}

fn haversine(a: (f64, f64), b: (f64, f64)) -> f64 {
    let r = 6_371_000.0_f64;
    let (la1, lo1, la2, lo2) = (
        a.0.to_radians(),
        a.1.to_radians(),
        b.0.to_radians(),
        b.1.to_radians(),
    );
    let h = ((la2 - la1) / 2.0).sin().powi(2)
        + la1.cos() * la2.cos() * ((lo2 - lo1) / 2.0).sin().powi(2);
    2.0 * r * h.sqrt().asin()
}

/// Checks a line of [lat, lon] points; returns its length and bounding box.
fn measure(points: &[[f64; 2]]) -> Result<(f64, [f64; 4]), ApiError> {
    if points.len() < 2 || points.len() > MAX_POINTS {
        return Err(bad("a line needs between 2 and 5000 points"));
    }
    let mut b = [f64::MAX, f64::MAX, f64::MIN, f64::MIN];
    let mut len = 0.0;
    for (i, p) in points.iter().enumerate() {
        let (lat, lon) = (p[0], p[1]);
        if !lat.is_finite()
            || !lon.is_finite()
            || !(-90.0..=90.0).contains(&lat)
            || !(-180.0..=180.0).contains(&lon)
        {
            return Err(bad("a point is outside the map"));
        }
        b = [b[0].min(lat), b[1].min(lon), b[2].max(lat), b[3].max(lon)];
        if i > 0 {
            len += haversine((points[i - 1][0], points[i - 1][1]), (lat, lon));
        }
    }
    Ok((len, b))
}

#[derive(Deserialize)]
struct BoxQ {
    /// min_lat,min_lon,max_lat,max_lon
    bbox: String,
}

fn parse_box(s: &str) -> Result<[f64; 4], ApiError> {
    let v: Vec<f64> = s
        .split(',')
        .map(|x| x.trim().parse::<f64>())
        .collect::<Result<_, _>>()
        .map_err(|_| bad("bbox is min_lat,min_lon,max_lat,max_lon"))?;
    if v.len() != 4 || v[0] > v[2] || v[1] > v[3] {
        return Err(bad("bbox is min_lat,min_lon,max_lat,max_lon"));
    }
    if (v[2] - v[0]) > 2.0 || (v[3] - v[1]) > 2.0 {
        return Err(bad("the area is too large; zoom in"));
    }
    Ok([v[0], v[1], v[2], v[3]])
}

// ---- segments ----

#[derive(Deserialize)]
struct NewSegment {
    id: String,
    name: String,
    sport: String,
    points: Vec<[f64; 2]>,
    /// The owner's signature (`core::signed::segment`); absent from older apps.
    #[serde(default)]
    signature: Option<String>,
    /// Version stamp (versions.rs); absent from older apps.
    #[serde(default)]
    version: Option<i64>,
    #[serde(default)]
    stamp: Option<String>,
}

#[derive(Serialize)]
struct SegmentOut {
    id: String,
    name: String,
    sport: String,
    points: Vec<[f64; 2]>,
    distance_m: f64,
    created_by: Option<String>,
    /// The owner's signature, on a single segment's page (not in lists); absent for one made
    /// before signatures.
    #[serde(skip_serializing_if = "Option::is_none")]
    signature: Option<String>,
}

async fn create_segment(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<NewSegment>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&req.id) {
        return Err(bad("bad segment id"));
    }
    let name = crate::profiles::clean_text(&req.name, MAX_NAME);
    if name.is_empty() {
        return Err(bad("a segment needs a name"));
    }
    let (len, b) = measure(&req.points)?;
    if !(100.0..=100_000.0).contains(&len) {
        return Err(bad("a segment is between 100 m and 100 km long"));
    }
    let geometry = serde_json::to_string(&req.points).map_err(|_| ApiError::internal())?;
    let sport = segment_sport(&req.sport)?;
    let db = lock(&s.db);
    let m = signed::segment(&req.id, &req.name, &req.sport, &req.points);
    let sig = owner_signature(
        &db,
        &c.account_id,
        signed::SEGMENT_LABEL,
        &m,
        req.signature.as_deref(),
    )?;
    kept_as_signed(sig.is_some(), &req.name, &name)?;
    crate::routes::check_room(&s, &db, &c.account_id, geometry.len())?;
    crate::room::check_count(
        &db,
        "SELECT COUNT(*) FROM segments WHERE owner_id = ?1",
        [&c.account_id],
        MOST_SEGMENTS,
    )?;
    let v = crate::versions::check_write(
        &db,
        &c.account_id,
        "segment",
        &req.id,
        "",
        &m,
        req.version,
        req.stamp.as_deref(),
    )?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    let n = db.0.execute(
        "INSERT OR IGNORE INTO segments (segment_id, owner_id, name, sport, geometry, distance_m, min_lat, min_lon, max_lat, max_lon, created_ms, signature)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        params![req.id, c.account_id, name, sport, geometry, len, b[0], b[1], b[2], b[3], now_ms() as i64, sig],
    )?;
    if n == 0 {
        return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
    }
    crate::versions::record_write(&db, "segment", &req.id, &c.account_id, v)?;
    tx.commit()?;
    Ok(StatusCode::CREATED)
}

fn segment_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<(SegmentOut, bool)> {
    let geometry: String = r.get(4)?;
    Ok((
        SegmentOut {
            id: r.get(0)?,
            name: r.get(1)?,
            sport: r.get(2)?,
            created_by: r.get(3)?,
            points: serde_json::from_str(&geometry).unwrap_or_default(),
            distance_m: r.get(5)?,
            signature: None,
        },
        r.get::<_, i64>(6)? != 0,
    ))
}

const SEGMENT_SQL: &str =
    "SELECT s.segment_id, s.name, s.sport, a.username, s.geometry, s.distance_m, s.hidden
    FROM segments s LEFT JOIN accounts a ON a.account_id = s.owner_id";

async fn segment(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<SegmentOut> {
    authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let (mut seg, hidden) =
        db.0.query_row(
            &format!("{SEGMENT_SQL} WHERE s.segment_id = ?1"),
            [&id],
            segment_row,
        )
        .optional()?
        .ok_or_else(|| not_found("no such segment"))?;
    if hidden {
        return Err(not_found("no such segment"));
    }
    let sig: Option<Vec<u8>> = db.0.query_row(
        "SELECT signature FROM segments WHERE segment_id = ?1",
        [&id],
        |r| r.get(0),
    )?;
    seg.signature = sig.map(|b| B64.encode(b));
    Ok(Json(seg))
}

#[derive(Serialize)]
struct SegmentList {
    segments: Vec<SegmentOut>,
}

async fn find_segments(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<BoxQ>,
) -> ApiResult<SegmentList> {
    authenticate(&s, &headers)?;
    let b = parse_box(&q.bbox)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(&format!(
        "{SEGMENT_SQL} WHERE s.hidden = 0 AND s.max_lat >= ?1 AND s.min_lat <= ?3 AND s.max_lon >= ?2 AND s.min_lon <= ?4 LIMIT 200"
    ))?;
    let mut segments = Vec::new();
    let mut points = 0;
    for row in stmt.query_map(params![b[0], b[1], b[2], b[3]], segment_row)? {
        let (segment, _) = row?;
        points += segment.points.len();
        segments.push(segment);
        if points >= MOST_LISTED_POINTS {
            break;
        }
    }
    Ok(Json(SegmentList { segments }))
}

/// Its creator may delete a segment only while nobody else has an effort on it.
async fn delete_segment(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let owner: Option<Option<String>> =
        db.0.query_row(
            "SELECT owner_id FROM segments WHERE segment_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    if owner.flatten().as_deref() != Some(c.account_id.as_str()) {
        return Err(not_found("no such segment"));
    }
    let others: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM efforts WHERE segment_id = ?1 AND account_id != ?2",
        params![id, c.account_id],
        |r| r.get(0),
    )?;
    if others > 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "others have efforts on this segment",
        ));
    }
    let d = crate::versions::check_deletion(&db, &c.account_id, "segment", &id, "", &body)?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute("DELETE FROM segments WHERE segment_id = ?1", [&id])?;
    crate::versions::record_deletion(&db, "segment", &id, &c.account_id, d)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

// ---- efforts ----

#[derive(Deserialize)]
struct Effort {
    elapsed_ms: i64,
    /// The day of the effort, YYYY-MM-DD (no time of day, no track).
    day: String,
    /// The name to show on the leaderboard; can differ from the profile name.
    display_name: String,
    signature: String,
    /// Version stamp (versions.rs); absent from older apps.
    #[serde(default)]
    version: Option<i64>,
    #[serde(default)]
    stamp: Option<String>,
}

fn valid_day(d: &str) -> bool {
    let b = d.as_bytes();
    b.len() == 10
        && b[4] == b'-'
        && b[7] == b'-'
        && d.bytes()
            .enumerate()
            .all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())
}

async fn publish_effort(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, effort)): Path<(String, String)>,
    Json(req): Json<Effort>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&effort) {
        return Err(bad("bad effort id"));
    }
    if !valid_day(&req.day) {
        return Err(bad("day is YYYY-MM-DD"));
    }
    let name = crate::profiles::clean_text(&req.display_name, 40);
    if name.is_empty() {
        return Err(bad("choose a name to show"));
    }
    let signature = crate::routes::decode_signature(&req.signature)?;
    let db = lock(&s.db);
    let (sport, len, hidden): (String, f64, i64) =
        db.0.query_row(
            "SELECT sport, distance_m, hidden FROM segments WHERE segment_id = ?1",
            [&id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?
        .ok_or_else(|| not_found("no such segment"))?;
    if hidden != 0 {
        return Err(not_found("no such segment"));
    }
    if req.elapsed_ms <= 0 || len / (req.elapsed_ms as f64 / 1000.0) > max_speed(&sport) {
        return Err(ApiError::new(
            StatusCode::UNPROCESSABLE_ENTITY,
            "that time is faster than is believable for this sport",
        ));
    }
    let keys = db
        .identity_keys(&c.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::CONFLICT, "publish identity keys first"))?;
    let m = waypoint_core::signed::effort(&effort, &id, req.elapsed_ms as u64, &req.day);
    keys.verify(waypoint_core::signed::EFFORT_LABEL, &m, &signature)
        .map_err(|_| bad("the signature does not match"))?;
    let existing: Option<(String, String)> =
        db.0.query_row(
            "SELECT account_id, segment_id FROM efforts WHERE effort_id = ?1",
            [&effort],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    match existing {
        // An effort stays on the segment it was timed on: its new time is checked against that
        // segment's line and no other.
        Some((owner, segment)) if owner != c.account_id || segment != id => {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        Some(_) => {}
        None => room_for_effort(&s, &db, &c.account_id, &id, signature.len())?,
    }
    let v = crate::versions::check_write(
        &db,
        &c.account_id,
        "effort",
        &effort,
        &id,
        &m,
        req.version,
        req.stamp.as_deref(),
    )?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute(
        "INSERT INTO efforts (effort_id, segment_id, account_id, elapsed_ms, day, display_name, signature, created_ms)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(effort_id) DO UPDATE SET elapsed_ms = ?4, day = ?5, display_name = ?6, signature = ?7",
        params![effort, id, c.account_id, req.elapsed_ms, req.day, name, signature, now_ms() as i64],
    )?;
    crate::versions::record_write(&db, "effort", &effort, &c.account_id, v)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

/// Room for one more effort: the account's written share, its efforts in all and on this segment.
fn room_for_effort(
    s: &Shared,
    db: &crate::db::Db,
    account_id: &str,
    segment: &str,
    adding: usize,
) -> Result<(), ApiError> {
    crate::routes::check_room(s, db, account_id, adding)?;
    crate::room::check_count(
        db,
        "SELECT COUNT(*) FROM efforts WHERE account_id = ?1",
        [account_id],
        MOST_EFFORTS,
    )?;
    crate::room::check_count(
        db,
        "SELECT COUNT(*) FROM efforts WHERE account_id = ?1 AND segment_id = ?2",
        [account_id, segment],
        MOST_EFFORTS_A_SEGMENT,
    )
}

async fn withdraw_effort(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, effort)): Path<(String, String)>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mine: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM efforts WHERE effort_id = ?1 AND account_id = ?2)",
        params![effort, c.account_id],
        |r| r.get::<_, i64>(0),
    )? != 0;
    if !mine {
        return Err(not_found("no such effort"));
    }
    let d = crate::versions::check_deletion(&db, &c.account_id, "effort", &effort, &id, &body)?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute(
        "DELETE FROM efforts WHERE effort_id = ?1 AND account_id = ?2",
        params![effort, c.account_id],
    )?;
    crate::versions::record_deletion(&db, "effort", &effort, &c.account_id, d)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Period {
    /// "all" (default), "year" or "month", counted back from now.
    period: Option<String>,
}

#[derive(Serialize)]
struct Row {
    rank: i64,
    effort_id: String,
    display_name: String,
    elapsed_ms: i64,
    day: String,
    mine: bool,
}

#[derive(Serialize)]
struct Board {
    rows: Vec<Row>,
}

/// Each person's best effort, fastest first, top 100 (plus your own place if lower).
async fn leaderboard(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<Period>,
) -> ApiResult<Board> {
    let c = authenticate(&s, &headers)?;
    let days = match q.period.as_deref() {
        Some("year") => 366,
        Some("month") => 31,
        _ => 100_000,
    };
    let from = chrono_day(now_ms() as i64 - days * 86_400_000);
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT e.effort_id, e.display_name, e.elapsed_ms, e.day, e.account_id FROM efforts e
         WHERE e.segment_id = ?1 AND e.hidden = 0 AND e.day >= ?2
           AND e.elapsed_ms = (SELECT MIN(e2.elapsed_ms) FROM efforts e2 WHERE e2.segment_id = e.segment_id AND e2.account_id = e.account_id AND e2.hidden = 0 AND e2.day >= ?2)
           AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?3 AND b.blocked_id = e.account_id) OR (b.blocker_id = e.account_id AND b.blocked_id = ?3))
         GROUP BY e.account_id ORDER BY e.elapsed_ms LIMIT 1000",
    )?;
    let all: Vec<(String, String, i64, String, String)> = stmt
        .query_map(params![id, from, c.account_id], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<Result<_, _>>()?;
    let rows = all
        .into_iter()
        .enumerate()
        .filter(|(i, r)| *i < 100 || r.4 == c.account_id)
        .map(|(i, r)| Row {
            rank: i as i64 + 1,
            effort_id: r.0,
            display_name: r.1,
            elapsed_ms: r.2,
            day: r.3,
            mine: r.4 == c.account_id,
        })
        .collect();
    Ok(Json(Board { rows }))
}

/// YYYY-MM-DD for a moment, in UTC (days since 1970, civil calendar).
fn chrono_day(ms: i64) -> String {
    let days = ms.div_euclid(86_400_000);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    format!("{:04}-{:02}-{:02}", if m <= 2 { y + 1 } else { y }, m, d)
}

/// One flag per person per effort; enough flags hide it from leaderboards for review.
async fn flag_effort(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(effort): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let owner: Option<String> =
        db.0.query_row(
            "SELECT account_id FROM efforts WHERE effort_id = ?1",
            [&effort],
            |r| r.get(0),
        )
        .optional()?;
    match owner {
        None => return Err(not_found("no such effort")),
        Some(o) if o == c.account_id => return Err(bad("you cannot flag your own effort")),
        _ => {}
    }
    db.0.execute(
        "INSERT OR IGNORE INTO effort_flags (effort_id, account_id) VALUES (?1, ?2)",
        params![effort, c.account_id],
    )?;
    let flags: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM effort_flags WHERE effort_id = ?1",
        [&effort],
        |r| r.get(0),
    )?;
    let hidden: i64 = db.0.query_row(
        "SELECT hidden FROM efforts WHERE effort_id = ?1",
        [&effort],
        |r| r.get(0),
    )?;
    if flags >= FLAGS_TO_HIDE && hidden == 0 {
        // Hidden with a verdict this node signs, like every other hide, so phones can check it.
        crate::safety::set_hidden(&db, &s.server_key, "effort", &effort, true).map_err(|_| {
            eprintln!("waypoint-server: an effort hide could not be signed");
            ApiError::internal()
        })?;
    }
    Ok(StatusCode::NO_CONTENT)
}

// ---- public routes ----

#[derive(Deserialize)]
struct PublishRoute {
    name: String,
    sport: String,
    /// The route as the app exports it (JSON or GPX text, base64). Public by the owner's choice.
    body: String,
    /// The line, for finding it by area and its length.
    points: Vec<[f64; 2]>,
    /// The owner's signature (`core::signed::public_route`); absent from older apps.
    #[serde(default)]
    signature: Option<String>,
    /// Version stamp (versions.rs); absent from older apps.
    #[serde(default)]
    version: Option<i64>,
    #[serde(default)]
    stamp: Option<String>,
}

#[derive(Serialize)]
struct RouteOut {
    id: String,
    owner: String,
    name: String,
    sport: String,
    distance_m: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    body: Option<String>,
    /// The area the shared line covers (min lat, min lon, max lat, max lon), in listings, so a
    /// phone can order them by how close they are to the map's middle. The line itself is public.
    #[serde(skip_serializing_if = "Option::is_none")]
    bbox: Option<[f64; 4]>,
    /// The owner's signature, on a single route's page; absent for one made before signatures.
    #[serde(skip_serializing_if = "Option::is_none")]
    signature: Option<String>,
}

async fn publish_route(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<PublishRoute>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&id) {
        return Err(bad("bad route id"));
    }
    let body = decode(&req.body)?;
    if body.is_empty() || body.len() > MAX_ROUTE {
        return Err(bad("route empty or too large"));
    }
    let name = crate::profiles::clean_text(&req.name, MAX_NAME);
    if name.is_empty() {
        return Err(bad("a route needs a name"));
    }
    let (len, b) = measure(&req.points)?;
    let db = lock(&s.db);
    let m = signed::public_route(&id, &req.name, &req.sport, &body, &req.points);
    let sig = owner_signature(
        &db,
        &c.account_id,
        signed::ROUTE_LABEL,
        &m,
        req.signature.as_deref(),
    )?;
    kept_as_signed(sig.is_some(), &req.name, &name)?;
    let v = crate::versions::check_write(
        &db,
        &c.account_id,
        "route",
        &id,
        "",
        &m,
        req.version,
        req.stamp.as_deref(),
    )?;
    crate::routes::check_room(&s, &db, &c.account_id, body.len())?;
    let owner: Option<String> =
        db.0.query_row(
            "SELECT owner_id FROM public_routes WHERE route_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    if owner.is_some_and(|o| o != c.account_id) {
        return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
    }
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute(
        "INSERT INTO public_routes (route_id, owner_id, name, sport, body, distance_m, min_lat, min_lon, max_lat, max_lon, created_ms, signature)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
         ON CONFLICT(route_id) DO UPDATE SET name = ?3, sport = ?4, body = ?5, distance_m = ?6, min_lat = ?7, min_lon = ?8, max_lat = ?9, max_lon = ?10, signature = ?12",
        params![id, c.account_id, name, route_sport(&req.sport)?, body, len, b[0], b[1], b[2], b[3], now_ms() as i64, sig],
    )?;
    crate::versions::record_write(&db, "route", &id, &c.account_id, v)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

async fn public_route(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<RouteOut> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let r = db
        .0
        .query_row(
            "SELECT r.route_id, a.username, r.name, r.sport, r.distance_m, r.body, r.owner_id, r.hidden, r.signature FROM public_routes r
             JOIN accounts a ON a.account_id = r.owner_id WHERE r.route_id = ?1",
            [&id],
            |r| {
                let signature: Option<Vec<u8>> = r.get(8)?;
                Ok((
                    RouteOut {
                        id: r.get(0)?,
                        owner: r.get(1)?,
                        name: r.get(2)?,
                        sport: r.get(3)?,
                        distance_m: r.get(4)?,
                        body: Some(B64.encode(r.get::<_, Vec<u8>>(5)?)),
                        bbox: None,
                        signature: signature.map(|s| B64.encode(s)),
                    },
                    r.get::<_, String>(6)?,
                    r.get::<_, i64>(7)?,
                ))
            },
        )
        .optional()?
        .ok_or_else(|| not_found("no such route"))?;
    if r.2 != 0 || db.is_blocked_either_way(&c.account_id, &r.1)? {
        return Err(not_found("no such route"));
    }
    Ok(Json(r.0))
}

#[derive(Serialize)]
struct RouteList {
    routes: Vec<RouteOut>,
}

async fn find_routes(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<BoxQ>,
) -> ApiResult<RouteList> {
    let c = authenticate(&s, &headers)?;
    let b = parse_box(&q.bbox)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT r.route_id, a.username, r.name, r.sport, r.distance_m, r.min_lat, r.min_lon, r.max_lat, r.max_lon FROM public_routes r JOIN accounts a ON a.account_id = r.owner_id
         WHERE r.hidden = 0 AND r.max_lat >= ?1 AND r.min_lat <= ?3 AND r.max_lon >= ?2 AND r.min_lon <= ?4
           AND NOT EXISTS (SELECT 1 FROM blocks bl WHERE (bl.blocker_id = ?5 AND bl.blocked_id = r.owner_id) OR (bl.blocker_id = r.owner_id AND bl.blocked_id = ?5))
         ORDER BY r.created_ms DESC
         LIMIT 200",
    )?;
    let routes = stmt
        .query_map(params![b[0], b[1], b[2], b[3], c.account_id], |r| {
            Ok(RouteOut {
                id: r.get(0)?,
                owner: r.get(1)?,
                name: r.get(2)?,
                sport: r.get(3)?,
                distance_m: r.get(4)?,
                body: None,
                bbox: Some([r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?]),
                signature: None,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(RouteList { routes }))
}

async fn withdraw_route(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mine: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM public_routes WHERE route_id = ?1 AND owner_id = ?2)",
        params![id, c.account_id],
        |r| r.get::<_, i64>(0),
    )? != 0;
    if !mine {
        return Err(not_found("no such route"));
    }
    let d = crate::versions::check_deletion(&db, &c.account_id, "route", &id, "", &body)?;
    // The change and its version are kept together or not at all.
    let tx = db.0.unchecked_transaction()?;
    db.0.execute(
        "DELETE FROM public_routes WHERE route_id = ?1 AND owner_id = ?2",
        params![id, c.account_id],
    )?;
    crate::versions::record_deletion(&db, "route", &id, &c.account_id, d)?;
    tx.commit()?;
    Ok(StatusCode::NO_CONTENT)
}

// ---- challenges ----

#[derive(Deserialize)]
struct NewChallenge {
    id: String,
    title: String,
    /// "distance" (metres), "time" (seconds), "climb" (metres) or "count" (activities).
    kind: String,
    #[serde(default)]
    sport: String,
    target: i64,
    starts_ms: i64,
    ends_ms: i64,
    /// A club's challenge (club admins only); otherwise public.
    club_id: Option<String>,
    /// For a private club: the title sealed with the club key of the current epoch; the server
    /// keeps no readable title then (security audit M6).
    #[serde(default)]
    title_sealed: Option<String>,
    #[serde(default)]
    title_epoch: Option<i64>,
    /// The owner's signature (`core::signed::challenge`); absent from older apps.
    #[serde(default)]
    signature: Option<String>,
}

#[derive(Serialize)]
struct ChallengeOut {
    id: String,
    title: String,
    kind: String,
    sport: String,
    target: i64,
    starts_ms: i64,
    ends_ms: i64,
    club_id: Option<String>,
    entrants: i64,
    joined: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    title_sealed: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    title_epoch: Option<i64>,
    /// The owner's signature; absent for one made before signatures.
    #[serde(skip_serializing_if = "Option::is_none")]
    signature: Option<String>,
}

async fn create_challenge(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<NewChallenge>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&req.id) {
        return Err(bad("bad challenge id"));
    }
    if !["distance", "time", "climb", "count"].contains(&req.kind.as_str()) {
        return Err(bad("unknown challenge kind"));
    }
    if !req.sport.is_empty() {
        sport(&req.sport)?;
    }
    if req.target <= 0 || req.ends_ms <= req.starts_ms {
        return Err(bad("a challenge needs a target and an end after its start"));
    }
    let latest = (now_ms() as i64).saturating_add(CHALLENGE_AHEAD_MS);
    if req.starts_ms < 0 || req.ends_ms > latest {
        return Err(bad("a challenge's dates are out of range"));
    }
    let db = lock(&s.db);
    crate::routes::check_room(&s, &db, &c.account_id, req.title.len())?;
    crate::room::check_count(
        &db,
        "SELECT COUNT(*) FROM challenges WHERE owner_id = ?1",
        [&c.account_id],
        MOST_CHALLENGES,
    )?;
    let sealed_sent = match req.title_sealed.as_deref() {
        Some(t) if !t.is_empty() => decode(t)?,
        _ => Vec::new(),
    };
    let m = signed::challenge(
        &req.id,
        &req.title,
        &sealed_sent,
        req.title_epoch.unwrap_or(0).max(0) as u64,
        &req.kind,
        &req.sport,
        req.target,
        req.starts_ms,
        req.ends_ms,
        req.club_id.as_deref().unwrap_or(""),
    );
    let sig = owner_signature(
        &db,
        &c.account_id,
        signed::CHALLENGE_LABEL,
        &m,
        req.signature.as_deref(),
    )?;
    let mut private_club = false;
    if let Some(club) = &req.club_id {
        let m = db.membership(club, &c.account_id)?;
        if !m
            .map(|m| m.status == "active" && m.role != "member")
            .unwrap_or(false)
        {
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "only the club's admins can do that",
            ));
        }
        private_club = db.club(club)?.is_some_and(|k| !k.is_public);
    }
    // A private club's challenge title arrives sealed with the club key; nothing readable is kept.
    let (title, sealed, epoch) = match (&req.club_id, private_club) {
        (Some(club), true) => {
            let sealed = decode(req.title_sealed.as_deref().unwrap_or(""))?;
            if sealed.is_empty() || sealed.len() > MAX_NAME * 4 + 256 {
                return Err(bad(
                    "a private club's challenge needs its title sealed with the club key",
                ));
            }
            let current = db
                .scope_state(&crate::clubs::club_scope(club))?
                .map(|x| x.epoch)
                .unwrap_or(0);
            if current == 0 || req.title_epoch != Some(current) {
                return Err(ApiError::new(
                    StatusCode::CONFLICT,
                    "seal it with the club's current key",
                ));
            }
            (String::new(), Some(sealed), current)
        }
        _ => {
            let title = crate::profiles::clean_text(&req.title, MAX_NAME);
            if title.is_empty() {
                return Err(bad("a challenge needs a title"));
            }
            kept_as_signed(sig.is_some(), &req.title, &title)?;
            (title, None, 0)
        }
    };
    let n = db.0.execute(
        "INSERT OR IGNORE INTO challenges (challenge_id, owner_id, club_id, title, kind, sport, target, starts_ms, ends_ms, created_ms, title_sealed, title_epoch, signature)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
        params![req.id, c.account_id, req.club_id, title, req.kind, req.sport, req.target, req.starts_ms, req.ends_ms, now_ms() as i64, sealed, epoch, sig],
    )?;
    if n == 0 {
        return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
    }
    Ok(StatusCode::CREATED)
}

fn challenge_out(db: &crate::db::Db, me: &str, id: &str) -> Result<Option<ChallengeOut>, ApiError> {
    let row = db
        .0
        .query_row(
            "SELECT challenge_id, title, kind, sport, target, starts_ms, ends_ms, club_id, hidden, title_sealed, title_epoch, signature FROM challenges WHERE challenge_id = ?1",
            [id],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, i64>(4)?,
                    r.get::<_, i64>(5)?,
                    r.get::<_, i64>(6)?,
                    r.get::<_, Option<String>>(7)?,
                    r.get::<_, i64>(8)?,
                    r.get::<_, Option<Vec<u8>>>(9)?,
                    r.get::<_, i64>(10)?,
                    r.get::<_, Option<Vec<u8>>>(11)?,
                ))
            },
        )
        .optional()?;
    let Some(r) = row else { return Ok(None) };
    if r.8 != 0 {
        return Ok(None);
    }
    if let Some(club) = &r.7 {
        if !db.is_club_member(club, me)? {
            return Ok(None);
        }
    }
    let entrants: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM challenge_entries WHERE challenge_id = ?1",
        [id],
        |x| x.get(0),
    )?;
    let joined: bool = db.0.query_row("SELECT EXISTS(SELECT 1 FROM challenge_entries WHERE challenge_id = ?1 AND account_id = ?2)", params![id, me], |x| x.get::<_, i64>(0))? != 0;
    let title_epoch = r.9.as_ref().map(|_| r.10);
    Ok(Some(ChallengeOut {
        id: r.0,
        title: r.1,
        kind: r.2,
        sport: r.3,
        target: r.4,
        starts_ms: r.5,
        ends_ms: r.6,
        club_id: r.7,
        entrants,
        joined,
        title_sealed: r.9.map(|b| B64.encode(b)),
        title_epoch,
        signature: r.11.map(|b| B64.encode(b)),
    }))
}

async fn challenge(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<ChallengeOut> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    Ok(Json(
        challenge_out(&db, &c.account_id, &id)?.ok_or_else(|| not_found("no such challenge"))?,
    ))
}

#[derive(Serialize)]
struct ChallengeList {
    challenges: Vec<ChallengeOut>,
}

/// Public challenges and those of your clubs that have not ended.
async fn list_challenges(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<ChallengeList> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(LISTED_CHALLENGES)?;
    let ids: Vec<String> = stmt
        .query_map(
            params![c.account_id, now_ms() as i64, LISTED_PER_MEMBER],
            |r| r.get(0),
        )?
        .collect::<Result<_, _>>()?;
    let mut challenges = Vec::new();
    for id in ids {
        if let Some(ch) = challenge_out(&db, &c.account_id, &id)? {
            challenges.push(ch);
        }
    }
    Ok(Json(ChallengeList { challenges }))
}

#[derive(Deserialize)]
struct Entry {
    display_name: String,
    value: i64,
    updated_ms: i64,
    signature: String,
}

async fn enter_challenge(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Entry>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let ch =
        challenge_out(&db, &c.account_id, &id)?.ok_or_else(|| not_found("no such challenge"))?;
    // A challenge made before dates were bounded may end at any number.
    if now_ms() as i64 > ch.ends_ms.saturating_add(86_400_000) {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "this challenge has ended",
        ));
    }
    if req.value < 0 {
        return Err(bad("progress cannot be negative"));
    }
    let name = crate::profiles::clean_text(&req.display_name, 40);
    if name.is_empty() {
        return Err(bad("choose a name to show"));
    }
    let signature = crate::routes::decode_signature(&req.signature)?;
    let keys = db
        .identity_keys(&c.account_id)?
        .ok_or_else(|| ApiError::new(StatusCode::CONFLICT, "publish identity keys first"))?;
    let m = waypoint_core::signed::challenge_entry(&id, req.value as u64, req.updated_ms as u64);
    keys.verify(waypoint_core::signed::ENTRY_LABEL, &m, &signature)
        .map_err(|_| bad("the signature does not match"))?;
    // Joining takes room; progress sent again replaces what is there.
    if !ch.joined {
        crate::routes::check_room(&s, &db, &c.account_id, signature.len())?;
    }
    db.0.execute(
        "INSERT INTO challenge_entries (challenge_id, account_id, display_name, value, updated_ms, signature) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT(challenge_id, account_id) DO UPDATE SET display_name = ?3, value = ?4, updated_ms = ?5, signature = ?6",
        params![id, c.account_id, name, req.value, req.updated_ms, signature],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn leave_challenge(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    lock(&s.db).0.execute(
        "DELETE FROM challenge_entries WHERE challenge_id = ?1 AND account_id = ?2",
        params![id, c.account_id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Standing {
    rank: i64,
    display_name: String,
    value: i64,
    done: bool,
    mine: bool,
}

#[derive(Serialize)]
struct Standings {
    rows: Vec<Standing>,
}

async fn standings(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Standings> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let ch =
        challenge_out(&db, &c.account_id, &id)?.ok_or_else(|| not_found("no such challenge"))?;
    let mut stmt = db.0.prepare(
        "SELECT display_name, value, account_id FROM challenge_entries e WHERE challenge_id = ?1
           AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = ?2 AND b.blocked_id = e.account_id) OR (b.blocker_id = e.account_id AND b.blocked_id = ?2))
         ORDER BY value DESC LIMIT 500",
    )?;
    let rows = stmt
        .query_map(params![id, c.account_id], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, i64>(1)?,
                r.get::<_, String>(2)?,
            ))
        })?
        .enumerate()
        .map(|(i, r)| {
            r.map(|(n, v, a)| Standing {
                rank: i as i64 + 1,
                display_name: n,
                value: v,
                done: v >= ch.target,
                mine: a == c.account_id,
            })
        })
        .collect::<Result<_, _>>()?;
    Ok(Json(Standings { rows }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_are_written_the_calendar_way() {
        assert_eq!(chrono_day(0), "1970-01-01");
        assert_eq!(chrono_day(1_767_225_600_000), "2026-01-01");
        assert_eq!(chrono_day(1_709_164_800_000), "2024-02-29");
    }

    #[test]
    fn lines_are_measured_and_checked() {
        let (len, b) = measure(&[[48.6059, 2.0167], [48.6159, 2.0167]]).unwrap();
        assert!((len - 1112.0).abs() < 5.0, "{len}");
        assert_eq!(b, [48.6059, 2.0167, 48.6159, 2.0167]);
        assert!(measure(&[[0.0, 0.0]]).is_err());
        assert!(measure(&[[91.0, 0.0], [0.0, 0.0]]).is_err());
        assert!(measure(&[[f64::NAN, 0.0], [0.0, 0.0]]).is_err());
    }

    #[test]
    fn days_are_checked() {
        assert!(valid_day("2026-11-03"));
        assert!(!valid_day("2026-11-3"));
        assert!(!valid_day("2026/11/03"));
    }
}
