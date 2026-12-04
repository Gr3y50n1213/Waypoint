//! Map tiles for the app (docs/maps.md, "Terrain and Satellite").
//!
//! `GET /v1/tiles/{layer}/{z}/{x}/{y}`, with no account (docs/adr/0013-open-maps.md): the server
//! fetches the tile from the map source and sends it. Phones never contact the map source, so it
//! never learns who looks where. Tiles out to zoom 6 (about 600 km across, the world view) are
//! kept in `data/tiles`; closer ones are held in memory only, for a while, so the disk keeps no
//! record of where people looked closely. Standard tiles inside a map square this server keeps
//! are read from the square. The default source is the US Geological Survey's The National
//! Map (topographic maps and aerial imagery, public domain, United States only). Elsewhere,
//! Satellite is EOX's Sentinel-2 cloudless mosaic of 2016 (10 m, CC BY 4.0) and Terrain is
//! hill shading with contour lines drawn here from the open Terrain Tiles on AWS (terrain.rs).

use crate::dircache::Directories;
use crate::lock;
use crate::routes::{ApiError, Shared};
use axum::extract::{Path, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use pmtiles::{AsyncPmTilesReader, PmtResult, TileCoord};
use std::collections::{HashMap, VecDeque};
use std::sync::Arc;
use std::sync::OnceLock;
use std::time::Duration;

/// Tiles this far out (zoom 6 and below) are kept on disk: they show the world, not where anyone
/// looks. Closer ones are held in memory only.
pub(crate) const DISK_UP_TO: u8 = 6;
/// Memory for the closer tiles, shared by everyone; the oldest go first.
const RECENT_BYTES: usize = 64 << 20;

/// Tiles closer than the world view, held in memory (never written down) so a map being looked
/// at does not ask the source again for every tile.
#[derive(Default)]
pub(crate) struct Recent {
    tiles: HashMap<(String, u8, u32, u32), Vec<u8>>,
    order: VecDeque<(String, u8, u32, u32)>,
    bytes: usize,
}

impl Recent {
    fn get(&self, layer: &str, z: u8, x: u32, y: u32) -> Option<Vec<u8>> {
        self.tiles.get(&(layer.to_string(), z, x, y)).cloned()
    }

    fn put(&mut self, layer: &str, z: u8, x: u32, y: u32, bytes: &[u8]) {
        let key = (layer.to_string(), z, x, y);
        if bytes.len() > RECENT_BYTES / 16 || self.tiles.contains_key(&key) {
            return;
        }
        while self.bytes + bytes.len() > RECENT_BYTES {
            let Some(old) = self.order.pop_front() else {
                break;
            };
            if let Some(b) = self.tiles.remove(&old) {
                self.bytes -= b.len();
            }
        }
        self.bytes += bytes.len();
        self.order.push_back(key.clone());
        self.tiles.insert(key, bytes.to_vec());
    }
}

/// A turn for work that reaches a map source or draws terrain. Everyone shares 24 at once; a
/// flood waits up to ten seconds and is then told the server is busy, instead of piling up.
async fn turn(s: &Shared) -> Result<tokio::sync::SemaphorePermit<'_>, ApiError> {
    tokio::time::timeout(Duration::from_secs(10), s.maps.busy.acquire())
        .await
        .ok()
        .and_then(|r| r.ok())
        .ok_or_else(|| {
            ApiError::new(
                StatusCode::SERVICE_UNAVAILABLE,
                "the map server is busy, try again shortly",
            )
        })
}

/// A tile kept from before: on disk out to zoom 6, in memory closer in.
fn read_kept(s: &Shared, layer: &str, z: u8, x: u32, y: u32) -> Option<Vec<u8>> {
    if z <= DISK_UP_TO {
        std::fs::read(tile_path(s, layer, z, x, y).1).ok()
    } else {
        lock(&s.maps.recent).get(layer, z, x, y)
    }
}

fn put_kept(s: &Shared, layer: &str, z: u8, x: u32, y: u32, bytes: &[u8]) {
    if z <= DISK_UP_TO {
        let (dir, path) = tile_path(s, layer, z, x, y);
        keep(&dir, y, &path, bytes);
    } else {
        lock(&s.maps.recent).put(layer, z, x, y, bytes);
    }
}

/// Removes tiles kept on disk closer than zoom 6 (earlier versions of the server kept every
/// tile), so the disk holds no record of where people looked closely.
pub(crate) fn forget_close_tiles(s: &Shared) {
    let Ok(layers) = std::fs::read_dir(s.config.data_dir.join("tiles")) else {
        return;
    };
    for layer in layers.flatten() {
        let Ok(zooms) = std::fs::read_dir(layer.path()) else {
            continue;
        };
        for z in zooms.flatten() {
            let close = z
                .file_name()
                .to_str()
                .and_then(|n| n.parse::<u8>().ok())
                .is_some_and(|n| n > DISK_UP_TO);
            if close {
                let _ = std::fs::remove_dir_all(z.path());
            }
        }
    }
}

/// The layers the app can show, and the service each one comes from.
const LAYERS: &[(&str, &str)] = &[("topo", "USGSTopo"), ("satellite", "USGSImageryOnly")];
/// The most detailed zoom the sources serve.
pub(crate) const MAX_ZOOM: u8 = 16;
/// A tile bigger than this is not a map tile.
const MAX_TILE_BYTES: usize = 2 << 20;
/// The public USGS map services (`WAYPOINT_TILE_SOURCE=usgs`).
pub(crate) const USGS: &str = "https://basemap.nationalmap.gov/arcgis/rest/services";
/// Satellite outside the United States: Sentinel-2 cloudless 2016 by EOX IT Services GmbH,
/// "Contains modified Copernicus Sentinel data 2016", CC BY 4.0 (later years are non-commercial).
pub(crate) const WORLD_IMAGERY: &str =
    "https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless_3857/default/g/{z}/{y}/{x}.jpg";
/// Elevation outside the United States: Terrain Tiles on AWS (Mapzen; SRTM, GMTED2010, ETOPO1
/// and national data, with the credits listed in docs/maps.md), Terrarium encoding.
pub(crate) const WORLD_ELEVATION: &str =
    "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png";

/// A rough outline of where the USGS maps have data: the lower 48 states (offshore at sea, along
/// the borders with Canada and Mexico), Alaska, Hawaii and Puerto Rico. Longitude, latitude.
const US: &[&[(f64, f64)]] = &[
    &[
        (-124.9, 48.4),
        (-123.3, 48.3),
        (-123.2, 49.0),
        (-95.15, 49.0),
        (-95.15, 49.38),
        (-94.8, 49.3),
        (-94.6, 48.7),
        (-93.2, 48.6),
        (-91.4, 48.05),
        (-89.6, 48.0),
        (-88.4, 48.3),
        (-84.8, 46.9),
        (-84.1, 46.5),
        (-83.5, 45.9),
        (-82.5, 45.3),
        (-82.4, 43.0),
        (-82.5, 42.6),
        (-83.1, 42.3),
        (-83.1, 42.0),
        (-82.4, 41.7),
        (-81.0, 42.2),
        (-79.8, 42.5),
        (-78.9, 42.9),
        (-79.05, 43.3),
        (-77.5, 43.6),
        (-76.4, 44.1),
        (-75.8, 44.4),
        (-74.7, 45.0),
        (-71.5, 45.0),
        (-71.1, 45.3),
        (-70.3, 45.9),
        (-70.0, 46.7),
        (-69.2, 47.45),
        (-68.2, 47.35),
        (-67.8, 47.07),
        (-67.8, 45.7),
        (-67.4, 45.2),
        (-66.9, 44.8),
        (-65.5, 43.5),
        (-69.0, 40.5),
        (-74.5, 38.0),
        (-75.0, 35.0),
        (-79.5, 31.0),
        (-79.8, 26.5),
        (-80.0, 24.3),
        (-82.8, 24.4),
        (-85.5, 28.6),
        (-90.0, 28.4),
        (-94.0, 28.6),
        (-97.0, 25.9),
        (-97.14, 25.95),
        (-97.7, 26.05),
        (-99.1, 26.4),
        (-99.5, 27.5),
        (-100.3, 28.3),
        (-101.4, 29.75),
        (-102.4, 29.8),
        (-103.1, 29.0),
        (-104.5, 29.6),
        (-104.7, 30.2),
        (-106.5, 31.75),
        (-108.2, 31.78),
        (-108.2, 31.33),
        (-111.07, 31.33),
        (-114.8, 32.5),
        (-114.72, 32.72),
        (-117.12, 32.53),
        (-119.0, 32.5),
        (-121.0, 34.0),
        (-123.5, 37.5),
        (-124.6, 40.3),
        (-124.8, 43.0),
        (-125.0, 46.0),
    ],
    &[
        (-141.0, 71.5),
        (-141.0, 60.3),
        (-139.0, 60.0),
        (-137.5, 59.0),
        (-135.5, 59.8),
        (-133.4, 58.4),
        (-131.8, 56.6),
        (-130.0, 55.9),
        (-130.0, 54.4),
        (-134.0, 54.0),
        (-150.0, 55.0),
        (-165.0, 51.0),
        (-180.0, 51.0),
        (-180.0, 58.0),
        (-168.5, 64.0),
        (-168.9, 66.0),
        (-169.0, 71.5),
    ],
    &[
        (-160.6, 18.7),
        (-154.6, 18.7),
        (-154.6, 22.4),
        (-160.6, 22.4),
    ],
    &[(-67.4, 17.8), (-64.5, 17.6), (-64.5, 18.6), (-67.4, 18.6)],
];

fn inside(poly: &[(f64, f64)], lon: f64, lat: f64) -> bool {
    let mut odd = false;
    let mut j = poly.len() - 1;
    for i in 0..poly.len() {
        let (xi, yi) = poly[i];
        let (xj, yj) = poly[j];
        if (yi > lat) != (yj > lat) && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi {
            odd = !odd;
        }
        j = i;
    }
    odd
}

/// Whether the middle of tile (z, x, y) is in the United States. Far out (below zoom 5) a tile
/// covers whole continents, so the world sources are used there.
pub(crate) fn in_us(z: u8, x: u32, y: u32) -> bool {
    if z < 5 {
        return false;
    }
    let n = f64::from(1u32 << z);
    let lon = (f64::from(x) + 0.5) / n * 360.0 - 180.0;
    let lat = (std::f64::consts::PI * (1.0 - 2.0 * (f64::from(y) + 0.5) / n))
        .sinh()
        .atan()
        .to_degrees();
    US.iter().any(|p| inside(p, lon, lat))
}

pub fn routes() -> Router<Shared> {
    Router::new().route("/v1/tiles/{layer}/{z}/{x}/{y}", get(tile))
}

fn client() -> &'static reqwest::Client {
    static C: OnceLock<reqwest::Client> = OnceLock::new();
    C.get_or_init(|| {
        reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .user_agent("waypoint-server")
            .build()
            .expect("http client")
    })
}

/// The image type from the first bytes: the sources send JPEG or PNG.
fn image_type(b: &[u8]) -> Option<&'static str> {
    if b.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if b.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else {
        None
    }
}

fn send(bytes: Vec<u8>, kind: &'static str) -> Response {
    (
        [
            (header::CONTENT_TYPE, kind),
            // The phone may keep a tile a month; the server keeps its copy longer.
            (header::CACHE_CONTROL, "private, max-age=2592000"),
        ],
        bytes,
    )
        .into_response()
}

async fn tile(
    State(s): State<Shared>,
    Path((layer, z, x, y)): Path<(String, u8, u32, u32)>,
) -> Result<Response, ApiError> {
    if layer == "standard" {
        return standard(&s, z, x, y).await;
    }
    let Some(&(name, service)) = LAYERS.iter().find(|(n, _)| *n == layer) else {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no such map layer"));
    };
    let world_source = match name {
        "topo" => s.config.world_elevation.clone(),
        _ => s.config.world_imagery.clone(),
    };
    let usgs = s.config.tile_upstream.clone();
    if usgs.is_none() && world_source.is_none() {
        return Err(ApiError::new(
            StatusCode::NOT_FOUND,
            "this server has no topographic or satellite maps",
        ));
    }
    if z > MAX_ZOOM || x >= 1u32 << z || y >= 1u32 << z {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "no such tile"));
    }
    if let Some(base) = usgs.filter(|_| world_source.is_none() || in_us(z, x, y)) {
        // ArcGIS tile services order the address zoom / row / column.
        let url = format!("{base}/{service}/MapServer/tile/{z}/{y}/{x}");
        match kept(&s, name, z, x, y, &url).await {
            // The border is drawn roughly: where USGS has nothing, the world source does.
            Err(e) if e.status() == StatusCode::NOT_FOUND && world_source.is_some() => {}
            other => return other.map(|(bytes, kind)| send(bytes, kind)),
        }
    }
    let Some(template) = world_source else {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no map here"));
    };
    if name == "satellite" {
        let url = fill(&template, z, x, y);
        let (bytes, kind) = kept(&s, "satellite-world", z, x, y, &url).await?;
        return Ok(send(bytes, kind));
    }
    world_terrain(&s, &template, z, x, y).await
}

fn fill(template: &str, z: u8, x: u32, y: u32) -> String {
    template
        .replace("{z}", &z.to_string())
        .replace("{x}", &x.to_string())
        .replace("{y}", &y.to_string())
}

fn tile_path(
    s: &Shared,
    layer: &str,
    z: u8,
    x: u32,
    y: u32,
) -> (std::path::PathBuf, std::path::PathBuf) {
    let dir = s
        .config
        .data_dir
        .join("tiles")
        .join(layer)
        .join(z.to_string())
        .join(x.to_string());
    let path = dir.join(y.to_string());
    (dir, path)
}

fn keep(dir: &std::path::Path, y: u32, path: &std::path::Path, bytes: &[u8]) {
    // Kept for next time; a failure to keep it only means fetching it again.
    if std::fs::create_dir_all(dir).is_ok() {
        let tmp = dir.join(format!("{y}.part"));
        if std::fs::write(&tmp, bytes).is_ok() && std::fs::rename(&tmp, path).is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
    }
}

/// A picture tile from `url`, kept once fetched (`read_kept`).
async fn kept(
    s: &Shared,
    layer: &str,
    z: u8,
    x: u32,
    y: u32,
    url: &str,
) -> Result<(Vec<u8>, &'static str), ApiError> {
    if let Some(bytes) = read_kept(s, layer, z, x, y) {
        if let Some(kind) = image_type(&bytes) {
            return Ok((bytes, kind));
        }
    }
    let bytes = {
        let _turn = turn(s).await?;
        fetch(url).await?
    };
    let Some(kind) = image_type(&bytes) else {
        return Err(ApiError::new(
            StatusCode::BAD_GATEWAY,
            "the map source sent something else",
        ));
    };
    put_kept(s, layer, z, x, y, &bytes);
    Ok((bytes, kind))
}

async fn fetch(url: &str) -> Result<Vec<u8>, ApiError> {
    let reply = client()
        .get(url)
        .send()
        .await
        .map_err(|_| ApiError::new(StatusCode::BAD_GATEWAY, "the map source did not answer"))?;
    if reply.status() == StatusCode::NOT_FOUND {
        return Err(ApiError::new(StatusCode::NOT_FOUND, "no map here"));
    }
    if !reply.status().is_success() {
        return Err(ApiError::new(
            StatusCode::BAD_GATEWAY,
            "the map source refused",
        ));
    }
    let bytes = reply
        .bytes()
        .await
        .map_err(|_| ApiError::new(StatusCode::BAD_GATEWAY, "the map source broke off"))?;
    if bytes.len() > MAX_TILE_BYTES {
        return Err(ApiError::new(
            StatusCode::BAD_GATEWAY,
            "the map source sent something else",
        ));
    }
    Ok(bytes.to_vec())
}

/// Terrain outside the United States: hill shading and contours drawn from open elevation data.
async fn world_terrain(
    s: &Shared,
    template: &str,
    z: u8,
    x: u32,
    y: u32,
) -> Result<Response, ApiError> {
    if let Some(bytes) = read_kept(s, "topo-world", z, x, y) {
        if image_type(&bytes).is_some() {
            return Ok(send(bytes, "image/png"));
        }
    }
    let _turn = turn(s).await?;
    // Closer than the data goes, a part of the most detailed tile is enlarged.
    let up = z.saturating_sub(crate::terrain::ELEVATION_MAX_ZOOM);
    let (ez, ex, ey) = (z - up, x >> up, y >> up);
    let raw = match read_kept(s, "elevation", ez, ex, ey) {
        Some(b) if image_type(&b) == Some("image/png") => b,
        _ => {
            let b = fetch(&fill(template, ez, ex, ey)).await?;
            if image_type(&b) != Some("image/png") {
                return Err(ApiError::new(
                    StatusCode::BAD_GATEWAY,
                    "the elevation source sent something else",
                ));
            }
            put_kept(s, "elevation", ez, ex, ey, &b);
            b
        }
    };
    let png = tokio::task::spawn_blocking(move || {
        let elev = crate::terrain::decode_terrarium(&raw)?;
        let elev = crate::terrain::enlarge(&elev, up, x, y);
        crate::terrain::encode(&crate::terrain::draw(&elev, z, y))
    })
    .await
    .ok()
    .flatten()
    .ok_or_else(|| ApiError::new(StatusCode::BAD_GATEWAY, "the elevation could not be read"))?;
    put_kept(s, "topo-world", z, x, y, &png);
    Ok(send(png, "image/png"))
}

/// Memory for the world map's directories, and for each kept square's (64 may be open).
const WORLD_DIRS: usize = 48 << 20;
const SQUARE_DIRS: usize = 2 << 20;

/// The world map the standard tiles come from: the same source as the map squares.
pub(crate) enum World {
    Remote(AsyncPmTilesReader<crate::maps::Remote, Directories>),
    Local(AsyncPmTilesReader<crate::maps::Local, Directories>),
}

impl World {
    async fn tile(&self, z: u8, x: u32, y: u32) -> PmtResult<Option<bytes::Bytes>> {
        let id = TileCoord::new(z, x, y)?;
        match self {
            World::Remote(r) => r.get_tile_decompressed(id).await,
            World::Local(r) => r.get_tile_decompressed(id).await,
        }
    }
}

/// The open world map, opened once per source (a newer public build is picked up when
/// `latest_build` finds one).
async fn world(s: &Shared) -> Result<Arc<World>, ApiError> {
    let none = || ApiError::new(StatusCode::NOT_FOUND, "this server has no world map");
    let source = s.config.map_source.clone().ok_or_else(none)?;
    let key = if source == "auto" {
        crate::maps::latest_build(s)
            .await
            .map_err(|_| ApiError::new(StatusCode::BAD_GATEWAY, "no map build found"))?
    } else {
        source
    };
    let mut held = s.maps.world.lock().await;
    if let Some((k, w)) = held.as_ref() {
        if *k == key {
            return Ok(w.clone());
        }
    }
    let failed = |_| ApiError::new(StatusCode::BAD_GATEWAY, "the world map could not be opened");
    let w = if key.starts_with("http://") || key.starts_with("https://") {
        let backend = crate::maps::Remote {
            client: client().clone(),
            url: key.clone(),
        };
        World::Remote(
            AsyncPmTilesReader::try_from_cached_source(backend, Directories::new(WORLD_DIRS))
                .await
                .map_err(failed)?,
        )
    } else {
        let backend = crate::maps::Local(std::path::PathBuf::from(&key));
        World::Local(
            AsyncPmTilesReader::try_from_cached_source(backend, Directories::new(WORLD_DIRS))
                .await
                .map_err(failed)?,
        )
    };
    let w = Arc::new(w);
    *held = Some((key, w.clone()));
    Ok(w)
}

/// The most detailed zoom of the world map (the public builds stop at 15).
pub(crate) const STANDARD_MAX_ZOOM: u8 = 15;

/// A kept map square opened for reading standard tiles.
pub(crate) type Square = AsyncPmTilesReader<crate::maps::Local, Directories>;

/// The standard tile from a map square this server keeps, when one covers it (zoom 7 up to the
/// square's own zoom); none otherwise. A square cut again is opened again.
async fn from_square(s: &Shared, z: u8, x: u32, y: u32) -> Option<Vec<u8>> {
    if z <= DISK_UP_TO {
        return None;
    }
    let n = f64::from(1u32 << z);
    let lon = (f64::from(x) + 0.5) / n * 360.0 - 180.0;
    let lat = (std::f64::consts::PI * (1.0 - 2.0 * (f64::from(y) + 0.5) / n))
        .sinh()
        .atan()
        .to_degrees();
    let name = crate::maps::square_name(lat.floor() as i32, lon.floor() as i32);
    let path = crate::maps::maps_dir(s).join(format!("{name}.pmtiles"));
    let written = std::fs::metadata(&path).ok()?.modified().ok()?;
    let reader = {
        let mut open = s.maps.open.lock().await;
        match open.get(&name) {
            Some((t, r)) if *t == written => r.clone(),
            _ => {
                let backend = crate::maps::Local(path);
                let r = Arc::new(
                    AsyncPmTilesReader::try_from_cached_source(
                        backend,
                        Directories::new(SQUARE_DIRS),
                    )
                    .await
                    .ok()?,
                );
                if open.len() >= 64 {
                    open.clear();
                }
                open.insert(name, (written, r.clone()));
                r
            }
        }
    };
    if z > reader.get_header().max_zoom {
        return None;
    }
    let id = TileCoord::new(z, x, y).ok()?;
    reader
        .get_tile_decompressed(id)
        .await
        .ok()
        .flatten()
        .map(|b| b.to_vec())
}

/// A tile of the standard map, anywhere in the world: plain vector tile data.
async fn standard(s: &Shared, z: u8, x: u32, y: u32) -> Result<Response, ApiError> {
    if z > STANDARD_MAX_ZOOM || x >= 1u32 << z || y >= 1u32 << z {
        return Err(ApiError::new(StatusCode::BAD_REQUEST, "no such tile"));
    }
    let kind = "application/vnd.mapbox-vector-tile";
    if let Some(bytes) = read_kept(s, "standard", z, x, y) {
        return Ok(send(bytes, kind));
    }
    let data = match from_square(s, z, x, y).await {
        Some(d) => d,
        None => {
            let _turn = turn(s).await?;
            world(s)
                .await?
                .tile(z, x, y)
                .await
                .map_err(|_| {
                    ApiError::new(StatusCode::BAD_GATEWAY, "the map source did not answer")
                })?
                .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no map here"))?
                .to_vec()
        }
    };
    put_kept(s, "standard", z, x, y, &data);
    Ok(send(data, kind))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_usgs_maps_are_used_inside_the_united_states_only() {
        let tile = |lat: f64, lon: f64, z: u8| {
            let n = f64::from(1u32 << z);
            let x = ((lon + 180.0) / 360.0 * n) as u32;
            let y =
                ((1.0 - lat.to_radians().tan().asinh() / std::f64::consts::PI) / 2.0 * n) as u32;
            in_us(z, x, y)
        };
        for (place, lat, lon) in [
            ("Denver", 39.74, -104.99),
            ("Seattle", 47.61, -122.33),
            ("Detroit", 42.33, -83.05),
            ("Buffalo", 42.89, -78.88),
            ("Miami", 25.76, -80.19),
            ("San Diego", 32.72, -117.16),
            ("Anchorage", 61.22, -149.9),
            ("Juneau", 58.3, -134.42),
            ("Honolulu", 21.31, -157.86),
            ("San Juan", 18.47, -66.11),
            ("Duluth", 46.79, -92.1),
        ] {
            assert!(tile(lat, lon, 14), "{place} is in the United States");
        }
        for (place, lat, lon) in [
            ("Toronto", 43.65, -79.38),
            ("Ottawa", 45.42, -75.69),
            ("Vancouver", 49.28, -123.12),
            ("Winnipeg", 49.9, -97.14),
            ("Monterrey", 25.67, -100.31),
            ("Ensenada", 31.87, -116.6),
            ("Whitehorse", 60.72, -135.06),
            ("London", 51.5, -0.12),
            ("Havana", 23.11, -82.37),
        ] {
            assert!(!tile(lat, lon, 14), "{place} is not");
        }
        assert!(
            !tile(39.74, -104.99, 3),
            "far out the world sources are used"
        );
    }

    #[test]
    fn the_memory_for_close_tiles_lets_the_oldest_go() {
        let mut r = Recent::default();
        let big = vec![1u8; RECENT_BYTES / 20];
        for i in 0..40u32 {
            r.put("satellite", 12, i, 0, &big);
        }
        assert!(r.bytes <= RECENT_BYTES);
        assert!(
            r.get("satellite", 12, 0, 0).is_none(),
            "the oldest went first"
        );
        assert!(
            r.get("satellite", 12, 39, 0).is_some(),
            "the newest is there"
        );
        r.put("satellite", 12, 50, 0, &vec![0u8; RECENT_BYTES]);
        assert!(
            r.get("satellite", 12, 50, 0).is_none(),
            "one huge tile is not held"
        );
    }

    #[test]
    fn only_images_are_accepted() {
        assert_eq!(image_type(&[0xFF, 0xD8, 0xFF, 0xE0]), Some("image/jpeg"));
        assert_eq!(image_type(b"\x89PNG\r\n\x1a\n...."), Some("image/png"));
        assert_eq!(image_type(b"<html>"), None);
        assert_eq!(image_type(b""), None);
    }
}
