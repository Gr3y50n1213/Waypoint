//! Path data for drawing routes that follow paths (docs/adr/0010-routing-engine.md). Phones work
//! routes out themselves with BRouter; they need its data files, one per 5 by 5 degree square
//! (`E5_N45.rd5`, named by the south-west corner). The server fetches each file once from the
//! public BRouter build (`WAYPOINT_ROUTING_SOURCE`, brouter.de by default, rebuilt weekly from
//! OpenStreetMap, ODbL), keeps it in `data/routing`, refreshes it after a week, and hands it to
//! any copy of the app, with no account (docs/adr/0013-open-maps.md). Phones never ask anyone but
//! this server. A phone that has a copy says when it got it (`X-Map-Have`, `YYYYMMDD`) and is
//! told `304` when the server's is not newer.
//!
//! Answers: 200 with the file; 202 (come back in a while) while it is being fetched; 410 when
//! the public build has nothing for that square (open sea); 404 when this server has no source.

use crate::lock;
use crate::routes::{ApiError, Shared};
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, HeaderName, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use futures_util::StreamExt;
use serde_json::json;
use std::collections::HashMap;
use std::io::Write;
use std::path::{Path as FsPath, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime};

/// The biggest file accepted from the source (dense parts of Europe are a few hundred MB).
const MAX_FILE_BYTES: u64 = 900 << 20;
/// After this, a kept file is fetched again in the background (the public build is weekly).
const STALE: Duration = Duration::from_secs(8 * 24 * 3600);
/// How long a failed fetch waits before it is tried again.
const RETRY_FAILED: Duration = Duration::from_secs(10 * 60);
/// New squares fetched at once. The storage limit counts only what is on disk, so without this
/// many fetches started together (each up to `MAX_FILE_BYTES`) could pass it far (full review
/// 2026-11-17). Phones are told to come back later.
const MAX_FETCHING: usize = 2;
pub const DEFAULT_SOURCE: &str = "https://brouter.de/brouter/segments4";

pub fn routes() -> Router<Shared> {
    Router::new().route("/v1/routing/{file}", get(file))
}

enum Job {
    Fetching,
    Failed(SystemTime),
    /// The source has no file for this square.
    None,
}

/// Fetches in progress and their outcomes, by the file's path (several servers in one process
/// in tests each have their own folder).
fn jobs() -> &'static Mutex<HashMap<PathBuf, Job>> {
    static JOBS: OnceLock<Mutex<HashMap<PathBuf, Job>>> = OnceLock::new();
    JOBS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// How many files of this folder are being fetched.
fn fetching_in(jobs: &HashMap<PathBuf, Job>, dir: Option<&FsPath>) -> usize {
    jobs.iter()
        .filter(|(p, job)| matches!(job, Job::Fetching) && p.parent() == dir)
        .count()
}

/// "E5_N45.rd5" -> true when it names a real square (multiples of 5, inside the world).
pub fn valid_name(name: &str) -> bool {
    let Some(stem) = name.strip_suffix(".rd5") else {
        return false;
    };
    let Some((lon, lat)) = stem.split_once('_') else {
        return false;
    };
    let part = |s: &str, pos: char, neg: char, max: i32| -> Option<i32> {
        let (sign, digits) = match s.chars().next()? {
            c if c == pos => (1, &s[1..]),
            c if c == neg => (-1, &s[1..]),
            _ => return None,
        };
        if digits.is_empty() || digits.len() > 3 || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let v: i32 = digits.parse().ok()?;
        (v % 5 == 0 && v <= max).then_some(sign * v)
    };
    let (Some(lo), Some(la)) = (part(lon, 'E', 'W', 180), part(lat, 'N', 'S', 90)) else {
        return false;
    };
    // Written one way only (no leading zeros, zero is E0 and N0), so a square is one file.
    let written = format!(
        "{}{}_{}{}",
        if lo < 0 { 'W' } else { 'E' },
        lo.abs(),
        if la < 0 { 'S' } else { 'N' },
        la.abs()
    );
    (-180..180).contains(&lo) && (-90..90).contains(&la) && written == stem
}

/// Fetches one square into `dest` by way of `tmp`; `false` where the source has no such square.
async fn download(source: &str, name: &str, dest: &FsPath, tmp: &FsPath) -> Result<bool, String> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(30 * 60))
        .connect_timeout(Duration::from_secs(20))
        .user_agent("waypoint-server")
        .build()
        .map_err(|e| e.to_string())?;
    let r = client
        .get(format!("{}/{name}", source.trim_end_matches('/')))
        .send()
        .await
        // Without the address: it names the square, and so roughly where someone wants a route.
        .map_err(|e| e.without_url().to_string())?;
    if r.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(false);
    }
    if !r.status().is_success() {
        return Err(format!("the source answered {}", r.status()));
    }
    if let Some(dir) = dest.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    let mut out = std::fs::File::create(tmp).map_err(|e| e.to_string())?;
    let mut n: u64 = 0;
    let mut body = r.bytes_stream();
    while let Some(chunk) = body.next().await {
        let chunk = chunk.map_err(|e| e.without_url().to_string())?;
        n += chunk.len() as u64;
        if n > MAX_FILE_BYTES {
            return Err("the file is too big".into());
        }
        out.write_all(&chunk).map_err(|e| e.to_string())?;
    }
    out.sync_all().map_err(|e| e.to_string())?;
    if n == 0 {
        return Err("the file was empty".into());
    }
    std::fs::rename(tmp, dest).map_err(|e| e.to_string())?;
    Ok(true)
}

async fn fetch(source: String, name: String, dest: PathBuf) {
    let tmp = dest.with_extension("rd5.part");
    let result = download(&source, &name, &dest, &tmp).await;
    let mut j = lock(jobs());
    match result {
        Ok(true) => {
            j.remove(&dest);
        }
        Ok(false) => {
            j.insert(dest, Job::None);
        }
        Err(why) => {
            let _ = std::fs::remove_file(&tmp);
            eprintln!("waypoint-server: a path data file failed: {why}");
            j.insert(dest, Job::Failed(SystemTime::now()));
        }
    }
}

/// Bytes of path data kept.
fn stored(dir: &std::path::Path) -> u64 {
    std::fs::read_dir(dir)
        .map(|it| {
            it.flatten()
                .filter_map(|e| e.metadata().ok())
                .map(|m| m.len())
                .sum()
        })
        .unwrap_or(0)
}

async fn file(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    headers: HeaderMap,
    Path(name): Path<String>,
) -> Result<Response, ApiError> {
    if !valid_name(&name) {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "bad path data square",
        ));
    }
    let Some(source) = s.config.routing_source.clone() else {
        return Err(ApiError::new(
            StatusCode::NOT_FOUND,
            "this server does not offer path data",
        ));
    };
    let dest = s.config.data_dir.join("routing").join(&name);
    if let Ok(meta) = std::fs::metadata(&dest) {
        // Old: fetch a fresh copy in the background and send this one now.
        let stale = meta
            .modified()
            .ok()
            .and_then(|m| m.elapsed().ok())
            .is_some_and(|age| age > STALE);
        if stale {
            let mut j = lock(jobs());
            let due = match j.get(&dest) {
                None => true,
                Some(Job::Failed(at)) => at.elapsed().is_ok_and(|e| e >= RETRY_FAILED),
                Some(Job::Fetching | Job::None) => false,
            };
            // No more at once than new squares: each may be hundreds of megabytes.
            if due && fetching_in(&j, dest.parent()) < MAX_FETCHING {
                j.insert(dest.clone(), Job::Fetching);
                tokio::spawn(fetch(source.clone(), name.clone(), dest.clone()));
            }
        }
        // The day this copy was fetched: a phone with a copy from that day or later has it.
        let version = meta
            .modified()
            .ok()
            .and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| crate::maps::day_number(d.as_millis() as u64));
        let have = headers
            .get("x-map-have")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.trim().parse::<u32>().ok());
        let tag = HeaderName::from_static("x-map-version");
        if have.is_some_and(|h| h >= version) {
            return Ok((StatusCode::NOT_MODIFIED, [(tag, version.to_string())]).into_response());
        }
        let f = tokio::fs::File::open(&dest)
            .await
            .map_err(|_| ApiError::internal())?;
        let stream = tokio_util::io::ReaderStream::with_capacity(f, 256 * 1024);
        return Ok((
            [
                (header::CONTENT_TYPE, "application/octet-stream".to_string()),
                (header::CONTENT_LENGTH, meta.len().to_string()),
                (tag, version.to_string()),
            ],
            Body::from_stream(stream),
        )
            .into_response());
    }
    let start = {
        let mut j = lock(jobs());
        match j.get(&dest) {
            Some(Job::Fetching) => false,
            Some(Job::None) => {
                return Ok((
                    StatusCode::GONE,
                    Json(json!({"state": "no path data here"})),
                )
                    .into_response());
            }
            Some(Job::Failed(at)) if at.elapsed().is_ok_and(|e| e < RETRY_FAILED) => {
                return Ok((
                    StatusCode::SERVICE_UNAVAILABLE,
                    [(header::RETRY_AFTER, "600")],
                    Json(json!({"state": "failed"})),
                )
                    .into_response());
            }
            _ => {
                // A new file to fetch (up to hundreds of MB): each address may start only so many
                // an hour, and the folder has a size limit.
                let dir = dest.parent();
                if fetching_in(&j, dir) >= MAX_FETCHING {
                    return Ok((
                        StatusCode::SERVICE_UNAVAILABLE,
                        [(header::RETRY_AFTER, "60")],
                        Json(json!({"state": "busy"})),
                    )
                        .into_response());
                }
                crate::ratelimit::costly(
                    &s,
                    addr.as_ref().map(|a| &a.0),
                    "paths",
                    s.config.new_paths_per_hour,
                )?;
                if dir.is_some_and(|d| stored(d) >= s.config.routing_storage_bytes) {
                    return Err(ApiError::new(
                        StatusCode::INSUFFICIENT_STORAGE,
                        "this server keeps no more path data",
                    ));
                }
                j.insert(dest.clone(), Job::Fetching);
                true
            }
        }
    };
    if start {
        tokio::spawn(fetch(source, name, dest));
    }
    Ok((
        StatusCode::ACCEPTED,
        [(header::RETRY_AFTER, "30")],
        Json(json!({"state": "preparing"})),
    )
        .into_response())
}

#[cfg(test)]
mod tests {
    use super::{download, valid_name};

    #[tokio::test]
    async fn a_failed_download_does_not_say_which_square() {
        // The square says roughly where someone wanted a route, and the reason goes into the logs.
        let dest = std::env::temp_dir().join(format!("waypoint-rd5-{}", std::process::id()));
        let tmp = dest.with_extension("part");
        let said = download("http://127.0.0.1:1/segments", "E0_N45.rd5", &dest, &tmp)
            .await
            .unwrap_err();
        assert!(!said.is_empty());
        for part in ["E0_N45", "127.0.0.1", "segments"] {
            assert!(!said.contains(part), "{said}");
        }
    }

    #[test]
    fn square_names_are_checked() {
        for ok in [
            "E5_N45.rd5",
            "E0_N45.rd5",
            "W180_S90.rd5",
            "E175_N85.rd5",
            "E0_N0.rd5",
        ] {
            assert!(valid_name(ok), "{ok}");
        }
        for bad in [
            "E3_N45.rd5",
            "E5_N45",
            "E180_N0.rd5",
            "E5_N90.rd5",
            "X5_N45.rd5",
            "../E5_N45.rd5",
            "E5_N45.rd5.part",
            "E_N45.rd5",
            "E0005_N45.rd5",
            "E05_N45.rd5",
            "E005_N45.rd5",
            "W0_N45.rd5",
            "E5_S0.rd5",
        ] {
            assert!(!valid_name(bad), "{bad}");
        }
    }
}
