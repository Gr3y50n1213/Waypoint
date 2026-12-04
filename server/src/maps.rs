//! Map squares for the app's automatic downloads (docs/maps.md).
//!
//! The server cuts one-degree squares out of a public Protomaps build (or a file on this
//! computer) and keeps them. A phone asks for the squares it needs, `GET /v1/maps/{square}`,
//! without saying who it is: no account is needed or looked at (docs/adr/0013-open-maps.md). A
//! square that exists is sent at once; one that does not is cut in the background and the phone
//! is told to ask again shortly. Phones never contact the map provider.
//!
//! What is kept says little about where anyone goes. When a square is asked for, the rest of its
//! block of 5 by 5 squares (about 500 km across) is cut too, after anything a phone is waiting
//! for, so the folder holds whole blocks rather than the places people asked for. Every square is
//! cut again from the newest public build once it is 30 days behind (`upkeep`), and a phone gets
//! the newer copy the next time it checks (`X-Map-Have`, answered with `304` when it is current).
//! Tiles are copied unchanged, with the source's attribution in the file's metadata
//! (OpenStreetMap, ODbL).

use crate::routes::{ApiError, Shared};
use crate::{lock, now_ms};
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, HeaderName, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use bytes::Bytes;
use futures_util::StreamExt;
use pmtiles::{
    AsyncBackend, AsyncPmTilesReader, BackendResponse, HashMapCache, PmTilesWriter, PmtError,
    PmtResult, TileCoord, TileId,
};
use serde_json::json;
use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::io::{BufWriter, Read, Seek, SeekFrom};
use std::path::{Path as FsPath, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, UNIX_EPOCH};

/// A file bigger than this is never sent (a one-degree square to zoom 14 is a few tens of MB).
const MAX_FILE_BYTES: u64 = 250 << 20;
/// More tiles than this in one square means a mistake in the settings, not a real map.
const MAX_TILES: usize = 200_000;
/// Tiles read from the source at the same time while cutting a square.
const PARALLEL_READS: usize = 16;
/// How long a failed square waits before the server tries it again.
const RETRY_FAILED_MS: u64 = 10 * 60_000;
/// How long a found "latest build" is trusted.
const BUILD_TTL_MS: u64 = 12 * 3_600_000;
/// Where `auto` finds the public builds: one file per day, named by its date.
const BUILDS: &str = "https://build.protomaps.com";
/// Squares are kept in blocks of this many degrees each way, lined up on multiples of it (the
/// same blocks as the path data, routing.rs).
pub(crate) const BLOCK: i32 = 5;
/// A square cut from a build this many days older than the newest is cut again.
const REFRESH_DAYS: i64 = 30;
/// How often the upkeep runs.
const UPKEEP_EVERY: Duration = Duration::from_secs(6 * 3600);
/// Most squares waiting to be cut; past it a new square is "busy, ask later".
const MAX_QUEUE: usize = 400;
/// No square is cut with less than this free on the disk, which the database shares.
const MIN_FREE_BYTES: u64 = 2 << 30;
/// The version a phone says its copy is (`YYYYMMDD`); the answer carries the server's.
const HAVE: &str = "x-map-have";
const VERSION: HeaderName = HeaderName::from_static("x-map-version");

pub fn routes() -> Router<Shared> {
    Router::new().route("/v1/maps/{square}", get(square))
}

/// What the server knows about the squares it is cutting.
pub(crate) struct Maps {
    jobs: Mutex<HashMap<String, Job>>,
    /// Squares waiting to be cut, the ones a phone is waiting for first. One is cut at a time:
    /// each reads many small ranges from the source.
    queue: Mutex<VecDeque<(String, i32, i32)>>,
    wake: tokio::sync::Notify,
    worker: AtomicBool,
    /// The latest public build found, and when.
    build: Mutex<Option<(u64, String)>>,
    /// The open world map the standard tiles are read from, and which source it is.
    pub(crate) world: tokio::sync::Mutex<Option<(String, std::sync::Arc<crate::tiles::World>)>>,
    /// Tiles closer than the world view, held in memory for a while (tiles.rs).
    pub(crate) recent: Mutex<crate::tiles::Recent>,
    /// Work that reaches a map source or draws terrain, at most this many at once for everyone.
    pub(crate) busy: tokio::sync::Semaphore,
    /// Kept squares opened for reading standard tiles, with the file's time when opened.
    pub(crate) open: tokio::sync::Mutex<
        HashMap<String, (std::time::SystemTime, std::sync::Arc<crate::tiles::Square>)>,
    >,
}

impl Maps {
    pub(crate) fn new() -> Self {
        Maps {
            jobs: Mutex::new(HashMap::new()),
            queue: Mutex::new(VecDeque::new()),
            wake: tokio::sync::Notify::new(),
            worker: AtomicBool::new(false),
            build: Mutex::new(None),
            world: tokio::sync::Mutex::new(None),
            recent: Mutex::new(crate::tiles::Recent::default()),
            busy: tokio::sync::Semaphore::new(24),
            open: tokio::sync::Mutex::new(HashMap::new()),
        }
    }
}

enum Job {
    /// In line or being cut.
    Cutting,
    Failed(u64),
}

pub(crate) fn maps_dir(s: &Shared) -> PathBuf {
    s.config.data_dir.join("maps")
}

/// A square's name: where its south-west corner is, like `n48e002` (48 N, 2 E).
pub(crate) fn square_name(lat: i32, lon: i32) -> String {
    format!(
        "{}{:02}{}{:03}",
        if lat < 0 { 's' } else { 'n' },
        lat.abs(),
        if lon < 0 { 'w' } else { 'e' },
        lon.abs()
    )
}

/// The corner a square name stands for, or none when it is not exactly in the form
/// `square_name` writes (so every square has one name and one file).
pub(crate) fn parse_square(name: &str) -> Option<(i32, i32)> {
    let b = name.as_bytes();
    if b.len() != 7 || !b.iter().all(u8::is_ascii) {
        return None;
    }
    let digits = |s: &[u8]| -> Option<i32> {
        if s.iter().all(u8::is_ascii_digit) {
            std::str::from_utf8(s).ok()?.parse().ok()
        } else {
            None
        }
    };
    let lat = digits(&b[1..3])?
        * if b[0] == b's' {
            -1
        } else if b[0] == b'n' {
            1
        } else {
            return None;
        };
    let lon = digits(&b[4..7])?
        * if b[3] == b'w' {
            -1
        } else if b[3] == b'e' {
            1
        } else {
            return None;
        };
    // The web-mercator world ends at about 85 degrees; a square must lie inside it.
    if !(-85..=84).contains(&lat) || !(-180..=179).contains(&lon) {
        return None;
    }
    (square_name(lat, lon) == name).then_some((lat, lon))
}

fn tile_x(lon: f64, z: u8) -> u32 {
    let n = f64::from(1u32 << z);
    (((lon + 180.0) / 360.0 * n).floor().max(0.0) as u32).min((1u32 << z) - 1)
}

fn tile_y(lat: f64, z: u8) -> u32 {
    let n = f64::from(1u32 << z);
    let r = lat.to_radians();
    let y = (1.0 - (r.tan() + 1.0 / r.cos()).ln() / std::f64::consts::PI) / 2.0 * n;
    (y.floor().max(0.0) as u32).min((1u32 << z) - 1)
}

/// Year, month and day (UTC) of a day count since 1970-01-01.
pub(crate) fn civil(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let y = yoe + era * 400 + i64::from(m <= 2);
    (y, m, d)
}

/// Reads ranges of a remote PMTiles file over HTTPS, retrying failures with a growing pause.
pub(crate) struct Remote {
    pub(crate) client: reqwest::Client,
    pub(crate) url: String,
}

impl AsyncBackend for Remote {
    async fn read(&self, offset: u64, length: usize) -> PmtResult<BackendResponse> {
        let last = offset + length as u64 - 1;
        let mut attempt = 0u32;
        loop {
            let reply = self
                .client
                .get(&self.url)
                .header(reqwest::header::RANGE, format!("bytes={offset}-{last}"))
                .send()
                .await;
            let failure = match reply {
                Ok(r) if r.status() == StatusCode::PARTIAL_CONTENT => match r.bytes().await {
                    Ok(bytes) => return Ok(BackendResponse::new(bytes)),
                    Err(e) => e.to_string(),
                },
                Ok(r) if r.status().is_server_error() => format!("source answered {}", r.status()),
                // The source ignored the range or refused: retrying will not change that.
                Ok(r) => {
                    return Err(PmtError::Reading(std::io::Error::other(format!(
                        "source answered {}",
                        r.status()
                    ))))
                }
                Err(e) => e.to_string(),
            };
            if attempt >= 6 {
                return Err(PmtError::Reading(std::io::Error::other(failure)));
            }
            attempt += 1;
            tokio::time::sleep(Duration::from_secs(1 << attempt)).await;
        }
    }
}

/// Reads ranges of a PMTiles file on this computer (a source the host keeps, and the tests).
pub(crate) struct Local(pub(crate) PathBuf);

impl AsyncBackend for Local {
    async fn read(&self, offset: u64, length: usize) -> PmtResult<BackendResponse> {
        let mut file = File::open(&self.0)?;
        file.seek(SeekFrom::Start(offset))?;
        let mut buf = vec![0u8; length];
        let mut got = 0;
        while got < length {
            let n = file.read(&mut buf[got..])?;
            if n == 0 {
                break;
            }
            got += n;
        }
        buf.truncate(got);
        Ok(BackendResponse::new(Bytes::from(buf)))
    }
}

/// Cuts the square at `lat`, `lon` (south-west corner) out of `backend` into `out`, up to
/// `max_zoom`. Returns how many tiles it holds.
async fn cut<B: AsyncBackend + Sync + Send>(
    backend: B,
    out: &FsPath,
    lat: i32,
    lon: i32,
    max_zoom: u8,
) -> Result<u64, String> {
    let e = |x: PmtError| x.to_string();
    let reader = AsyncPmTilesReader::try_from_cached_source(backend, HashMapCache::default())
        .await
        .map_err(e)?;
    let header = reader.get_header();
    let (tile_type, compression) = (header.tile_type, header.tile_compression);
    let max_zoom = max_zoom.min(header.max_zoom);
    let metadata = reader.get_metadata().await.map_err(e)?;
    let (min_lon, min_lat) = (f64::from(lon), f64::from(lat));
    let (max_lon, max_lat) = (min_lon + 1.0, min_lat + 1.0);

    let mut ids: Vec<(u64, u8, u32, u32)> = Vec::new();
    for z in 0..=max_zoom {
        let (x0, x1) = (tile_x(min_lon, z), tile_x(max_lon, z));
        let (y0, y1) = (tile_y(max_lat, z), tile_y(min_lat, z));
        for x in x0..=x1 {
            for y in y0..=y1 {
                let id: TileId = TileCoord::new(z, x, y).map_err(e)?.into();
                ids.push((id.value(), z, x, y));
            }
        }
        if ids.len() > MAX_TILES {
            return Err("too many tiles".into());
        }
    }
    ids.sort_unstable();

    let writer = PmTilesWriter::new(tile_type)
        .precompressed(compression)
        .min_zoom(0)
        .max_zoom(max_zoom)
        .bounds(min_lon, min_lat, max_lon, max_lat)
        .center((min_lon + max_lon) / 2.0, (min_lat + max_lat) / 2.0)
        .center_zoom(max_zoom.min(12))
        .metadata(metadata);
    let file = File::create(out).map_err(|x| x.to_string())?;
    let mut w = writer.create(BufWriter::new(file)).map_err(e)?;
    // Several tiles are read at once (most of the time is waiting on the source), and written in
    // the order the format requires.
    let reader = &reader;
    let mut tiles = futures_util::stream::iter(ids)
        .map(|(id, z, x, y)| async move {
            let data = reader
                .get_tile(TileId::new(id).map_err(e)?)
                .await
                .map_err(e)?;
            Ok::<_, String>((z, x, y, data))
        })
        .buffered(PARALLEL_READS);
    let mut found = 0u64;
    while let Some(tile) = tiles.next().await {
        let (z, x, y, data) = tile?;
        if let Some(data) = data {
            w.add_tile(TileCoord::new(z, x, y).map_err(e)?, &data)
                .map_err(e)?;
            found += 1;
        }
    }
    w.finalize().map_err(e)?;
    Ok(found)
}

/// The newest public build, found by asking for today's file and then the days before it.
pub(crate) async fn latest_build(s: &Shared) -> Result<String, &'static str> {
    if let Some((when, url)) = lock(&s.maps.build).clone() {
        if now_ms().saturating_sub(when) < BUILD_TTL_MS {
            return Ok(url);
        }
    }
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .user_agent("waypoint-server")
        .build()
        .map_err(|_| "no http client")?;
    let today = (now_ms() / 86_400_000) as i64;
    for back in 0..=7 {
        let (y, m, d) = civil(today - back);
        let url = format!("{BUILDS}/{y:04}{m:02}{d:02}.pmtiles");
        if client
            .head(&url)
            .send()
            .await
            .is_ok_and(|r| r.status().is_success())
        {
            *lock(&s.maps.build) = Some((now_ms(), url.clone()));
            return Ok(url);
        }
    }
    Err("no recent map build found")
}

/// A date as the number `YYYYMMDD` (UTC), the form versions are given in.
pub(crate) fn day_number(ms: u64) -> u32 {
    let (y, m, d) = civil((ms / 86_400_000) as i64);
    y as u32 * 10_000 + m * 100 + d
}

/// Days since 1970-01-01 of a `YYYYMMDD` number.
pub(crate) fn days_since_epoch(v: u32) -> i64 {
    days_of(v)
}

/// Days since 1970-01-01 of a `YYYYMMDD` number (the reverse of `civil`).
fn days_of(v: u32) -> i64 {
    let (y, m, d) = (
        i64::from(v / 10_000),
        i64::from(v / 100 % 100),
        i64::from(v % 100),
    );
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// The date of a public build from its address (`.../20261101.pmtiles`).
fn build_date(url: &str) -> Option<u32> {
    let stem = url.rsplit('/').next()?.strip_suffix(".pmtiles")?;
    if stem.len() == 8 && stem.bytes().all(|b| b.is_ascii_digit()) {
        stem.parse().ok()
    } else {
        None
    }
}

/// Which build a kept square was cut from (`YYYYMMDD`): from the note kept beside it, or, for a
/// square cut before notes were kept, the day the file was written (never earlier than its build).
pub(crate) fn version_of(dir: &FsPath, name: &str) -> Option<u32> {
    if let Ok(t) = std::fs::read_to_string(dir.join(format!("{name}.build"))) {
        if let Ok(v) = t.trim().parse() {
            return Some(v);
        }
    }
    let written = std::fs::metadata(dir.join(format!("{name}.pmtiles")))
        .ok()?
        .modified()
        .ok()?;
    Some(day_number(
        written.duration_since(UNIX_EPOCH).ok()?.as_millis() as u64,
    ))
}

/// The squares of the block a square is in, inside the map.
pub(crate) fn block_of(lat: i32, lon: i32) -> Vec<(i32, i32)> {
    let (la0, lo0) = (lat.div_euclid(BLOCK) * BLOCK, lon.div_euclid(BLOCK) * BLOCK);
    let mut out = Vec::new();
    for la in la0..la0 + BLOCK {
        for lo in lo0..lo0 + BLOCK {
            if (-85..=84).contains(&la) && (-180..=179).contains(&lo) {
                out.push((la, lo));
            }
        }
    }
    out
}

/// Puts a square in line to be cut: at the front when a phone is waiting for it, at the back
/// otherwise (the rest of a block, a refresh).
fn enqueue(s: &Shared, name: String, lat: i32, lon: i32, urgent: bool) {
    {
        let mut jobs = lock(&s.maps.jobs);
        match jobs.get(&name) {
            Some(Job::Cutting) => {
                if urgent {
                    let mut q = lock(&s.maps.queue);
                    if let Some(i) = q.iter().position(|(n, _, _)| *n == name) {
                        if let Some(item) = q.remove(i) {
                            q.push_front(item);
                        }
                    }
                }
                return;
            }
            Some(Job::Failed(at)) if !urgent && now_ms().saturating_sub(*at) < RETRY_FAILED_MS => {
                return
            }
            _ => {}
        }
        if !urgent && lock(&s.maps.queue).len() >= MAX_QUEUE {
            return;
        }
        jobs.insert(name.clone(), Job::Cutting);
    }
    {
        let mut q = lock(&s.maps.queue);
        if urgent {
            q.push_front((name, lat, lon));
        } else {
            q.push_back((name, lat, lon));
        }
    }
    s.maps.wake.notify_one();
    if !s.maps.worker.swap(true, Ordering::SeqCst) {
        tokio::spawn(worker(s.clone()));
    }
}

/// Cuts the squares in line, one at a time, for as long as the server runs.
async fn worker(s: Shared) {
    loop {
        let next = lock(&s.maps.queue).pop_front();
        match next {
            Some((name, lat, lon)) => cut_square(&s, &name, lat, lon).await,
            None => s.maps.wake.notified().await,
        }
    }
}

/// Bytes kept in the maps folder.
fn stored_bytes(dir: &FsPath) -> u64 {
    std::fs::read_dir(dir)
        .map(|it| {
            it.flatten()
                .filter_map(|e| e.metadata().ok())
                .map(|m| m.len())
                .sum()
        })
        .unwrap_or(0)
}

/// Whether one more square may be put on the disk. Anyone may ask for one with no account, so
/// it ends: at twice the storage setting (a setting of 0 only turns block filling off), and
/// when the disk is nearly full.
fn room_to_cut(stored: u64, setting: u64, free: Option<u64>) -> bool {
    free.is_none_or(|f| f >= MIN_FREE_BYTES) && (setting == 0 || stored < setting.saturating_mul(2))
}

fn has_room(s: &Shared) -> bool {
    room_to_cut(
        stored_bytes(&maps_dir(s)),
        s.config.map_storage_bytes,
        crate::ops::disk_space(&s.config.data_dir).map(|(free, _)| free),
    )
}

/// Puts the rest of a square's block in line, so what is kept is whole blocks and not the
/// squares people asked for. Stops at the storage limit (`WAYPOINT_MAP_STORAGE_GB`); squares a
/// phone asks for are still cut then, as far as `room_to_cut` allows.
fn fill_block(s: &Shared, lat: i32, lon: i32) {
    let dir = maps_dir(s);
    let missing: Vec<(String, i32, i32)> = block_of(lat, lon)
        .into_iter()
        .map(|(la, lo)| (square_name(la, lo), la, lo))
        .filter(|(n, _, _)| !dir.join(format!("{n}.pmtiles")).exists())
        .collect();
    if missing.is_empty() || stored_bytes(&dir) >= s.config.map_storage_bytes {
        return;
    }
    for (n, la, lo) in missing {
        enqueue(s, n, la, lo, false);
    }
}

/// Cuts one square and keeps it with a note of the build it came from; records why if it fails.
async fn cut_square(s: &Shared, name: &str, lat: i32, lon: i32) {
    // A square already kept is only replaced, so the storage ceiling is not asked about it.
    let kept = maps_dir(s).join(format!("{name}.pmtiles")).exists();
    if !kept && !has_room(s) {
        // The next request for it is told the server is full.
        lock(&s.maps.jobs).remove(name);
        return;
    }
    let result = async {
        let dir = maps_dir(s);
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let tmp = dir.join(format!("{name}.part"));
        let source = s.config.map_source.clone().ok_or("no map source")?;
        let zoom = s.config.map_max_zoom;
        let client = || {
            reqwest::Client::builder()
                .timeout(Duration::from_secs(60))
                .user_agent("waypoint-server")
                .build()
                .map_err(|e| e.to_string())
        };
        let today = day_number(now_ms());
        let (done, build) = if source.starts_with("http://") || source.starts_with("https://") {
            (
                cut(
                    Remote {
                        client: client()?,
                        url: source,
                    },
                    &tmp,
                    lat,
                    lon,
                    zoom,
                )
                .await,
                today,
            )
        } else if source == "auto" {
            let url = latest_build(s).await?;
            let build = build_date(&url).unwrap_or(today);
            (
                cut(
                    Remote {
                        client: client()?,
                        url,
                    },
                    &tmp,
                    lat,
                    lon,
                    zoom,
                )
                .await,
                build,
            )
        } else {
            (
                cut(Local(PathBuf::from(source)), &tmp, lat, lon, zoom).await,
                today,
            )
        };
        match done {
            Ok(_) => {
                std::fs::rename(&tmp, dir.join(format!("{name}.pmtiles")))
                    .map_err(|e| e.to_string())?;
                std::fs::write(dir.join(format!("{name}.build")), build.to_string())
                    .map_err(|e| e.to_string())
            }
            Err(e) => {
                let _ = std::fs::remove_file(&tmp);
                Err(e)
            }
        }
    }
    .await;
    match result {
        Ok(()) => {
            lock(&s.maps.jobs).remove(name);
        }
        Err(why) => {
            // Which square is left out: it says roughly where someone wanted a map.
            eprintln!("waypoint-server: a map square failed: {why}");
            lock(&s.maps.jobs).insert(name.to_string(), Job::Failed(now_ms()));
        }
    }
}

/// Starts the map upkeep: a minute after start and then every six hours (see `upkeep`).
pub fn start_upkeep(s: Shared) {
    if s.config.map_source.is_none() && s.config.tile_upstream.is_none() {
        return;
    }
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(60)).await;
        loop {
            upkeep(&s).await;
            tokio::time::sleep(UPKEEP_EVERY).await;
        }
    });
}

/// One round of upkeep. Tiles kept on disk from before the closer zooms were held in memory only
/// are removed, and every square cut from a build 30 days or more older than the newest (for
/// `auto`; today for other sources) is put in line to be cut again. Returns how many were.
pub async fn upkeep(s: &Shared) -> usize {
    crate::tiles::forget_close_tiles(s);
    let Some(source) = s.config.map_source.clone() else {
        return 0;
    };
    let newest = if source == "auto" {
        match latest_build(s).await {
            Ok(url) => build_date(&url).unwrap_or_else(|| day_number(now_ms())),
            Err(_) => return 0,
        }
    } else {
        day_number(now_ms())
    };
    let dir = maps_dir(s);
    let Ok(entries) = std::fs::read_dir(&dir) else {
        return 0;
    };
    let mut queued = 0;
    for e in entries.flatten() {
        let file = e.file_name().to_string_lossy().into_owned();
        let Some(name) = file.strip_suffix(".pmtiles") else {
            continue;
        };
        let Some((lat, lon)) = parse_square(name) else {
            continue;
        };
        let Some(v) = version_of(&dir, name) else {
            continue;
        };
        if days_of(newest) - days_of(v) >= REFRESH_DAYS {
            enqueue(s, name.to_string(), lat, lon, false);
            queued += 1;
        }
    }
    queued
}

/// Sends a kept square a piece at a time: it is never held whole in memory, however many ask
/// at once (anyone may, with no account).
async fn send_square(path: &FsPath, version: u32) -> Result<Response, ApiError> {
    let file = tokio::fs::File::open(path)
        .await
        .map_err(|_| ApiError::internal())?;
    // The length of the file that was opened: a square cut again meanwhile is another file.
    let length = file
        .metadata()
        .await
        .map_err(|_| ApiError::internal())?
        .len();
    let stream = tokio_util::io::ReaderStream::with_capacity(file, 256 * 1024);
    Ok((
        [
            (header::CONTENT_TYPE, "application/octet-stream".to_string()),
            (header::CONTENT_LENGTH, length.to_string()),
            (VERSION, version.to_string()),
        ],
        Body::from_stream(stream),
    )
        .into_response())
}

async fn square(
    State(s): State<Shared>,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    headers: HeaderMap,
    Path(name): Path<String>,
) -> Result<Response, ApiError> {
    let Some((lat, lon)) = parse_square(&name) else {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "bad map square"));
    };
    let dir = maps_dir(&s);
    let path = dir.join(format!("{name}.pmtiles"));
    if let Ok(meta) = std::fs::metadata(&path) {
        if s.config.map_source.is_some() {
            fill_block(&s, lat, lon);
        }
        let version = version_of(&dir, &name).unwrap_or(0);
        let have = headers
            .get(HAVE)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.trim().parse::<u32>().ok());
        if have.is_some_and(|h| h >= version) {
            return Ok((StatusCode::NOT_MODIFIED, [(VERSION, version.to_string())]).into_response());
        }
        if meta.len() > MAX_FILE_BYTES {
            return Err(ApiError::internal());
        }
        return send_square(&path, version).await;
    }
    if s.config.map_source.is_none() {
        return Err(ApiError::new(
            StatusCode::NOT_FOUND,
            "this server has no map source",
        ));
    }
    if let Some(Job::Failed(at)) = lock(&s.maps.jobs).get(&name) {
        if now_ms().saturating_sub(*at) < RETRY_FAILED_MS {
            return Ok((
                StatusCode::SERVICE_UNAVAILABLE,
                [(header::RETRY_AFTER, "600")],
                Json(json!({"state": "failed"})),
            )
                .into_response());
        }
    }
    let waiting = matches!(lock(&s.maps.jobs).get(&name), Some(Job::Cutting));
    if !waiting {
        // A new square to cut: each address may start only so many an hour, and the line of
        // squares waiting is not allowed to grow without end.
        crate::ratelimit::costly(
            &s,
            addr.as_ref().map(|a| &a.0),
            "squares",
            s.config.new_squares_per_hour,
        )?;
        let full = !has_room(&s);
        if full || lock(&s.maps.queue).len() >= MAX_QUEUE {
            return Ok((
                StatusCode::SERVICE_UNAVAILABLE,
                [(header::RETRY_AFTER, "600")],
                Json(json!({"state": if full { "full" } else { "busy" }})),
            )
                .into_response());
        }
    }
    enqueue(&s, name, lat, lon, true);
    fill_block(&s, lat, lon);
    Ok((
        StatusCode::ACCEPTED,
        [(header::RETRY_AFTER, "20")],
        Json(json!({"state": "preparing"})),
    )
        .into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn squares_stop_at_twice_the_setting_and_on_a_nearly_full_disk() {
        let enough = Some(MIN_FREE_BYTES);
        assert!(room_to_cut(0, 100, enough));
        assert!(room_to_cut(199, 100, enough));
        assert!(!room_to_cut(200, 100, enough));
        assert!(
            room_to_cut(1_000, 0, enough),
            "0 turns block filling off only"
        );
        assert!(!room_to_cut(0, 100, Some(MIN_FREE_BYTES - 1)));
        assert!(room_to_cut(0, 100, None), "where the disk cannot be asked");
    }

    #[test]
    fn square_names_round_trip_and_nothing_else_is_accepted() {
        assert_eq!(square_name(48, 2), "n48e002");
        assert_eq!(square_name(-34, 151), "s34e151");
        assert_eq!(square_name(0, 0), "n00e000");
        assert_eq!(parse_square("n48e002"), Some((48, 2)));
        assert_eq!(parse_square("s34e151"), Some((-34, 151)));
        for bad in [
            "",
            "n48e02",
            "N48e002",
            "n48e0020",
            "x48e002",
            "n4ae002",
            "n48e002 ",
            "n85e000",
            "s86e000",
            "n48e180",
            "n48w181",
            "../etc/passwd",
            "n48e00\u{e9}",
        ] {
            assert_eq!(parse_square(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn dates_come_out_right() {
        assert_eq!(civil(0), (1970, 1, 1));
        assert_eq!(civil(20_453), (2025, 12, 31));
        assert_eq!(civil(20_512), (2026, 2, 28));
        assert_eq!(civil(19_782), (2024, 2, 29), "a leap day");
        // 2026-11-04 is day 20_761 since the epoch.
        assert_eq!(civil(20_761), (2026, 11, 4));
    }

    #[test]
    fn dates_go_both_ways() {
        for days in [0i64, 19_782, 20_453, 20_512, 20_761, 40_000] {
            let (y, m, d) = civil(days);
            assert_eq!(
                days_of(y as u32 * 10_000 + m * 100 + d),
                days,
                "{y}-{m}-{d}"
            );
        }
        assert_eq!(day_number(0), 19_700_101);
        assert_eq!(days_of(20_261_201) - days_of(20_261_101), 30);
        assert_eq!(
            days_of(20_270_101) - days_of(20_261_231),
            1,
            "over the new year"
        );
        assert_eq!(
            build_date("https://build.protomaps.com/20261101.pmtiles"),
            Some(20_261_101)
        );
        assert_eq!(build_date("https://example.org/world.pmtiles"), None);
    }

    #[test]
    fn a_block_is_the_five_by_five_squares_it_lines_up_on() {
        let b = block_of(48, 2);
        assert_eq!(b.len(), 25);
        assert!(b.contains(&(45, 0)) && b.contains(&(49, 4)));
        assert!(!b.contains(&(50, 2)) && !b.contains(&(48, 5)));
        assert!(
            block_of(-1, -1).contains(&(-5, -5)),
            "south and west line up the same way"
        );
        assert_eq!(block_of(-1, -1), block_of(-5, -5));
        assert!(block_of(84, 179)
            .iter()
            .all(|&(la, lo)| parse_square(&square_name(la, lo)).is_some()));
    }

    #[test]
    fn tiles_of_a_square_are_where_they_should_be() {
        // At zoom 0 there is one tile; at zoom 1 the eastern half is x = 1.
        assert_eq!((tile_x(2.0, 0), tile_y(48.0, 0)), (0, 0));
        assert_eq!(tile_x(2.0, 1), 1);
        assert_eq!(tile_y(48.0, 1), 0);
        assert!(tile_x(3.0, 10) >= tile_x(2.0, 10));
        assert!(tile_y(48.0, 10) >= tile_y(49.0, 10), "north is smaller y");
    }
}
