//! Map squares for automatic downloads: cut from a source, kept in whole blocks, cut again when
//! the source is newer, and sent to any copy of the app (no account, ADR 0013).

mod common;

use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use common::*;
use http_body_util::BodyExt;
use pmtiles::{AsyncPmTilesReader, Compression, PmTilesWriter, TileCoord, TileId, TileType};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tower::ServiceExt;

/// A tiny world map: every tile down to zoom 4, each holding its own address.
fn source(dir: &Path) -> PathBuf {
    let path = dir.join("world.pmtiles");
    std::fs::create_dir_all(dir).unwrap();
    let writer = PmTilesWriter::new(TileType::Mvt)
        .precompressed(Compression::None)
        .min_zoom(0)
        .max_zoom(4)
        .metadata(r#"{"attribution":"OpenStreetMap contributors"}"#.to_string());
    let mut w = writer
        .create(std::io::BufWriter::new(
            std::fs::File::create(&path).unwrap(),
        ))
        .unwrap();
    let mut ids = Vec::new();
    for z in 0..=4u8 {
        for x in 0..(1u32 << z) {
            for y in 0..(1u32 << z) {
                let id: TileId = TileCoord::new(z, x, y).unwrap().into();
                ids.push((id.value(), z, x, y));
            }
        }
    }
    ids.sort_unstable();
    for (_, z, x, y) in ids {
        w.add_tile(
            TileCoord::new(z, x, y).unwrap(),
            format!("tile {z}/{x}/{y}").as_bytes(),
        )
        .unwrap();
    }
    w.finalize().unwrap();
    path
}

/// A tiny map of one square only, every tile down to `max_zoom`, each holding its own address.
fn source_near(dir: &Path, lat: i32, lon: i32, max_zoom: u8) -> PathBuf {
    let path = dir.join("near.pmtiles");
    std::fs::create_dir_all(dir).unwrap();
    let writer = PmTilesWriter::new(TileType::Mvt)
        .precompressed(Compression::None)
        .min_zoom(0)
        .max_zoom(max_zoom)
        .metadata(r#"{"attribution":"OpenStreetMap contributors"}"#.to_string());
    let mut w = writer
        .create(std::io::BufWriter::new(
            std::fs::File::create(&path).unwrap(),
        ))
        .unwrap();
    let mut ids = Vec::new();
    for z in 0..=max_zoom {
        let (_, x0, y1) = tile_at(f64::from(lat), f64::from(lon), z);
        let (_, x1, y0) = tile_at(f64::from(lat + 1), f64::from(lon + 1), z);
        for x in x0..=x1 {
            for y in y0..=y1 {
                let id: TileId = TileCoord::new(z, x, y).unwrap().into();
                ids.push((id.value(), z, x, y));
            }
        }
    }
    ids.sort_unstable();
    ids.dedup();
    for (_, z, x, y) in ids {
        w.add_tile(
            TileCoord::new(z, x, y).unwrap(),
            format!("near {z}/{x}/{y}").as_bytes(),
        )
        .unwrap();
    }
    w.finalize().unwrap();
    path
}

/// Asks with no account, saying which version the phone has; the status, the server's version
/// and the body.
async fn ask(
    s: &Server,
    square: &str,
    have: Option<&str>,
) -> (StatusCode, Option<String>, Vec<u8>) {
    let mut req = Request::builder().uri(format!("/v1/maps/{square}"));
    if let Some(h) = have {
        req = req.header("x-map-have", h);
    }
    let resp = s
        .app
        .clone()
        .oneshot(req.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = resp.status();
    let version = resp
        .headers()
        .get("x-map-version")
        .map(|v| v.to_str().unwrap().to_string());
    (
        status,
        version,
        resp.into_body()
            .collect()
            .await
            .unwrap()
            .to_bytes()
            .to_vec(),
    )
}

/// Waits (a few seconds at most) until `done` is true.
async fn soon(what: &str, mut done: impl FnMut() -> bool) {
    for _ in 0..400 {
        if done() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("never happened: {what}");
}

async fn fetch(
    s: &Server,
    token: Option<&str>,
    square: &str,
) -> (StatusCode, Option<String>, Vec<u8>) {
    let mut req = Request::builder().uri(format!("/v1/maps/{square}"));
    if let Some(t) = token {
        req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
    }
    let resp = s
        .app
        .clone()
        .oneshot(req.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = resp.status();
    let retry = resp
        .headers()
        .get(header::RETRY_AFTER)
        .map(|v| v.to_str().unwrap().to_string());
    (
        status,
        retry,
        resp.into_body()
            .collect()
            .await
            .unwrap()
            .to_bytes()
            .to_vec(),
    )
}

/// Asks again (with no account), as the phone does, until the square is sent or the server
/// gives up.
async fn until_sent(s: &Server, square: &str) -> (StatusCode, Vec<u8>) {
    for _ in 0..200 {
        let (status, _, body) = fetch(s, None, square).await;
        if status != StatusCode::ACCEPTED {
            return (status, body);
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the square was never ready");
}

#[tokio::test]
async fn a_server_without_a_map_source_says_so_and_bad_requests_are_refused() {
    let s = Server::new("maps-off");
    let a = s.person("ana").await;
    assert_eq!(
        fetch(&s, Some(&a.token), "n48e002").await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        fetch(&s, None, "n48e002").await.0,
        StatusCode::NOT_FOUND,
        "the same with no account"
    );
    for bad in ["n48e02", "N48e002", "..%2Fetc", "n99e002", "x48e002"] {
        assert_eq!(
            fetch(&s, None, bad).await.0,
            StatusCode::BAD_REQUEST,
            "{bad}"
        );
    }
}

#[tokio::test]
async fn a_square_is_cut_once_kept_and_then_sent_from_the_server_alone() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-src-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("maps-cut", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 4;
        c
    });
    // No account anywhere: any copy of the app may ask.
    let (status, retry, body) = fetch(&s, None, "n48e002").await;
    assert_eq!(status, StatusCode::ACCEPTED, "not ready on the first ask");
    assert_eq!(retry.as_deref(), Some("20"));
    assert!(String::from_utf8_lossy(&body).contains("preparing"));

    let (status, file) = until_sent(&s, "n48e002").await;
    assert_eq!(status, StatusCode::OK);
    assert!(file.starts_with(b"PMTiles"), "a PMTiles file");

    // What came out is a real map of just that square: the world tile, the square's own tiles,
    // and nothing from the other side of the world. The attribution is carried over.
    let kept = s.dir.join("maps").join("n48e002.pmtiles");
    assert_eq!(std::fs::read(&kept).unwrap(), file);
    let reader = AsyncPmTilesReader::new_with_path(&kept).await.unwrap();
    let get = |z: u8, x: u32, y: u32| {
        let reader = &reader;
        async move {
            reader
                .get_tile(TileCoord::new(z, x, y).unwrap())
                .await
                .unwrap()
        }
    };
    assert_eq!(get(0, 0, 0).await.as_deref(), Some(&b"tile 0/0/0"[..]));
    assert_eq!(
        get(4, 8, 5).await.as_deref(),
        Some(&b"tile 4/8/5"[..]),
        "the square itself"
    );
    assert!(
        get(4, 14, 3).await.is_none(),
        "a tile far from the square is not included"
    );
    assert!(reader
        .get_metadata()
        .await
        .unwrap()
        .contains("OpenStreetMap"));

    // Its version is the day it was cut (a file source has no build date). A phone that has that
    // copy is told so, without the file; one with an older copy gets the file.
    let (_, version, _) = ask(&s, "n48e002", None).await;
    let version = version.expect("a version");
    assert_eq!(version.len(), 8, "YYYYMMDD");
    assert_eq!(
        std::fs::read_to_string(s.dir.join("maps").join("n48e002.build")).unwrap(),
        version
    );
    let (st, v, body) = ask(&s, "n48e002", Some(&version)).await;
    assert_eq!(
        (st, v.as_deref(), body.len()),
        (StatusCode::NOT_MODIFIED, Some(version.as_str()), 0)
    );
    let (st, _, body) = ask(&s, "n48e002", Some("20000101")).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(body, file);

    // The rest of its block (45 to 49 N, 0 to 4 E) is cut too, so what is kept is not just the
    // square that was asked for.
    let maps = s.dir.join("maps");
    soon("the whole block is cut", || {
        (45..50).all(|la| (0..5).all(|lo| maps.join(format!("n{la}e00{lo}.pmtiles")).exists()))
    })
    .await;
    assert!(
        !maps.join("n50e002.pmtiles").exists(),
        "nothing outside the block"
    );

    // Kept: it is sent again even when the source is gone.
    std::fs::remove_file(&src).unwrap();
    let (status, _, again) = fetch(&s, None, "n48e002").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(again, file);
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn a_square_that_cannot_be_cut_is_reported_and_not_retried_at_once() {
    let s = Server::with("maps-fail", |mut c| {
        c.map_source = Some(s_missing());
        c
    });
    let (status, _) = until_sent(&s, "n10e010").await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    let (again, retry, _) = fetch(&s, None, "n10e010").await;
    assert_eq!(
        again,
        StatusCode::SERVICE_UNAVAILABLE,
        "waits before trying again"
    );
    assert_eq!(retry.as_deref(), Some("600"));
    assert!(
        !s.dir.join("maps").join("n10e010.part").exists(),
        "no half-made file is left"
    );
    assert!(!s.dir.join("maps").join("n10e010.pmtiles").exists());
}

#[tokio::test]
async fn a_square_is_cut_again_once_it_is_30_days_behind() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-again-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("maps-again", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 4;
        c
    });
    assert_eq!(until_sent(&s, "n10e010").await.0, StatusCode::OK);
    let note = s.dir.join("maps").join("n10e010.build");
    let today = std::fs::read_to_string(&note).unwrap();
    let maps = s.dir.join("maps");
    soon("the block is cut", || {
        (10..15).all(|la| (10..15).all(|lo| maps.join(format!("n{la}e0{lo}.pmtiles")).exists()))
    })
    .await;
    assert_eq!(
        waypoint_server::maps::upkeep(&s.state).await,
        0,
        "nothing is old yet"
    );

    // A square from an old build is put in line and cut again from the current source.
    std::fs::write(&note, "20200101").unwrap();
    assert_eq!(waypoint_server::maps::upkeep(&s.state).await, 1);
    soon("cut again", || {
        std::fs::read_to_string(&note).is_ok_and(|v| v == today)
    })
    .await;
    // A phone with a copy from before the new cut is given it; one from today has it.
    assert_eq!(ask(&s, "n10e010", Some("20200102")).await.0, StatusCode::OK);
    assert_eq!(
        ask(&s, "n10e010", Some(&today)).await.0,
        StatusCode::NOT_MODIFIED
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn each_address_may_fetch_only_so_many_whole_squares_an_hour() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-limit-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("maps-limit", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 4;
        c.map_files_per_hour = 2;
        c
    });
    // "Being prepared" does not count; files sent do.
    assert_eq!(until_sent(&s, "n10e010").await.0, StatusCode::OK);
    assert_eq!(fetch(&s, None, "n10e010").await.0, StatusCode::OK);
    let (st, retry, _) = fetch(&s, None, "n10e010").await;
    assert_eq!(st, StatusCode::TOO_MANY_REQUESTS);
    assert!(
        retry.is_some_and(|r| r.parse::<u64>().unwrap() > 3_000),
        "about an hour"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn standard_tiles_close_in_come_from_a_kept_square_and_are_not_written_down() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-near-{}", std::process::id()));
    let src = source_near(&dir, 10, 10, 8);
    let s = Server::with("maps-near", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 8;
        c
    });
    assert_eq!(until_sent(&s, "n10e010").await.0, StatusCode::OK);
    // With the source gone, a close tile in the square still comes: from the kept square.
    std::fs::remove_file(&src).unwrap();
    let (z, x, y) = tile_at(10.5, 10.5, 8);
    let req = Request::builder()
        .uri(format!("/v1/tiles/standard/{z}/{x}/{y}"))
        .body(Body::empty())
        .unwrap();
    let resp = s.app.clone().oneshot(req).await.unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let body = resp
        .into_body()
        .collect()
        .await
        .unwrap()
        .to_bytes()
        .to_vec();
    assert_eq!(body, format!("near {z}/{x}/{y}").as_bytes());
    assert!(
        !s.dir.join("tiles").join("standard").join("8").exists(),
        "close tiles are not written down"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn a_burst_of_map_tiles_does_not_use_up_the_allowance_for_everything_else() {
    let (base, _) = upstream().await;
    let s = Server::with("tiles-burst", |mut c| {
        c.tile_upstream = Some(base);
        c.requests_per_minute = 3;
        c.tiles_per_minute = 5;
        c
    });
    let get = |path: String| {
        let app = s.app.clone();
        async move {
            app.oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
                .await
                .unwrap()
                .status()
        }
    };
    for i in 0..5 {
        assert_eq!(
            get(format!("/v1/tiles/topo/12/1060/{}", 1600 + i)).await,
            StatusCode::OK
        );
    }
    assert_eq!(
        get("/v1/tiles/topo/12/1060/1700".into()).await,
        StatusCode::TOO_MANY_REQUESTS,
        "tiles have their own limit"
    );
    // Everything else still has its whole allowance.
    for _ in 0..3 {
        assert_eq!(get("/v1/manifest".into()).await, StatusCode::OK);
    }
    assert_eq!(
        get("/v1/manifest".into()).await,
        StatusCode::TOO_MANY_REQUESTS
    );
}

#[tokio::test]
async fn each_address_may_start_only_so_many_new_squares_an_hour() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-new-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("maps-new", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 4;
        c.new_squares_per_hour = 2;
        c
    });
    // Two new squares far apart; asking again about one being cut is not another new square.
    assert_eq!(fetch(&s, None, "n10e010").await.0, StatusCode::ACCEPTED);
    assert_eq!(fetch(&s, None, "s40w070").await.0, StatusCode::ACCEPTED);
    let third = fetch(&s, None, "n60e100").await;
    assert_eq!(
        third.0,
        StatusCode::TOO_MANY_REQUESTS,
        "a third new square in the hour is refused"
    );
    assert!(third.1.is_some(), "with when to try again");
    let _ = std::fs::remove_dir_all(&dir);
}

fn s_missing() -> String {
    std::env::temp_dir()
        .join("waypoint-no-such-map.pmtiles")
        .to_string_lossy()
        .into_owned()
}

/// Needs the internet: finds today's public Protomaps build and cuts a real square from it, to
/// check the range-request reader and the build lookup. Run with `--ignored`.
#[tokio::test]
#[ignore]
async fn a_real_square_from_the_public_build() {
    let s = Server::with("maps-real", |mut c| {
        c.map_source = Some("auto".into());
        c.map_max_zoom = 12;
        c
    });
    // A square of open countryside, kept small by the lower zoom.
    let mut status = StatusCode::ACCEPTED;
    let mut file = Vec::new();
    for _ in 0..600 {
        let (st, _, body) = fetch(&s, None, "n48e002").await;
        status = st;
        if st != StatusCode::ACCEPTED {
            file = body;
            break;
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    assert_eq!(status, StatusCode::OK);
    assert!(file.starts_with(b"PMTiles"));
    println!("real square: {} bytes", file.len());
    assert!(file.len() > 100_000, "a real map is not tiny");
}

/// A stand-in for the USGS tile services: counts what it is asked and answers with a tiny JPEG.
async fn upstream() -> (String, Arc<AtomicUsize>) {
    use axum::routing::get;
    let hits = Arc::new(AtomicUsize::new(0));
    let h = hits.clone();
    let app = axum::Router::new().route(
        "/{service}/MapServer/tile/{z}/{y}/{x}",
        get(
            move |axum::extract::Path((service, z, y, x)): axum::extract::Path<(
                String,
                u8,
                u32,
                u32,
            )>| {
                let h = h.clone();
                async move {
                    h.fetch_add(1, Ordering::SeqCst);
                    if x == 0 && y == 0 && z == 3 {
                        return (StatusCode::NOT_FOUND, Vec::new());
                    }
                    let mut jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0];
                    jpeg.extend_from_slice(format!("{service} {z}/{x}/{y}").as_bytes());
                    (StatusCode::OK, jpeg)
                }
            },
        ),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (format!("http://{addr}"), hits)
}

#[tokio::test]
async fn topo_and_satellite_tiles_come_through_the_server_far_out_on_disk_close_in_memory() {
    let (base, hits) = upstream().await;
    let s = Server::with("tiles", |mut c| {
        c.tile_upstream = Some(base);
        c
    });
    let a = s.person("ana").await;
    let get = |path: &'static str, token: Option<String>| {
        let app = s.app.clone();
        async move {
            let mut req = Request::builder().uri(path);
            if let Some(t) = token {
                req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
            }
            let resp = app.oneshot(req.body(Body::empty()).unwrap()).await.unwrap();
            let status = resp.status();
            let kind = resp
                .headers()
                .get(header::CONTENT_TYPE)
                .map(|v| v.to_str().unwrap().to_string());
            (
                status,
                kind,
                resp.into_body()
                    .collect()
                    .await
                    .unwrap()
                    .to_bytes()
                    .to_vec(),
            )
        }
    };
    let t = || Some(a.token.clone());

    let (st, kind, body) = get("/v1/tiles/topo/12/1060/1631", t()).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(kind.as_deref(), Some("image/jpeg"));
    assert!(
        body.ends_with(b"USGSTopo 12/1060/1631"),
        "the row and column reach the source in its order"
    );
    let (_, _, sat) = get("/v1/tiles/satellite/12/1060/1631", t()).await;
    assert!(sat.ends_with(b"USGSImageryOnly 12/1060/1631"));
    assert_eq!(hits.load(Ordering::SeqCst), 2);

    // Kept: asked again, the source is not. Close in (zoom 12) the copy is in memory only.
    let (_, _, again) = get("/v1/tiles/topo/12/1060/1631", None).await;
    assert_eq!(again, body);
    assert_eq!(hits.load(Ordering::SeqCst), 2);
    assert!(
        !s.dir.join("tiles").join("topo").join("12").exists(),
        "not written down"
    );
    // Far out (zoom 5, the world view) it is kept on disk.
    assert_eq!(get("/v1/tiles/topo/5/8/12", None).await.0, StatusCode::OK);
    assert!(s
        .dir
        .join("tiles")
        .join("topo")
        .join("5")
        .join("8")
        .join("12")
        .exists());
    // Close tiles an older server wrote down are removed by the upkeep; far-out ones stay.
    let old = s
        .dir
        .join("tiles")
        .join("satellite")
        .join("14")
        .join("4242");
    std::fs::create_dir_all(&old).unwrap();
    std::fs::write(old.join("6464"), b"old").unwrap();
    waypoint_server::maps::upkeep(&s.state).await;
    assert!(!s.dir.join("tiles").join("satellite").join("14").exists());
    assert!(s.dir.join("tiles").join("topo").join("5").exists());

    assert_eq!(
        get("/v1/tiles/topo/3/0/0", t()).await.0,
        StatusCode::NOT_FOUND,
        "no map there"
    );
    assert_eq!(
        get("/v1/tiles/topo/17/0/0", t()).await.0,
        StatusCode::BAD_REQUEST,
        "too detailed"
    );
    assert_eq!(
        get("/v1/tiles/topo/2/4/0", t()).await.0,
        StatusCode::BAD_REQUEST,
        "off the world"
    );
    assert_eq!(
        get("/v1/tiles/streets/2/0/0", t()).await.0,
        StatusCode::NOT_FOUND,
        "no such layer"
    );
    assert_eq!(
        get("/v1/tiles/topo/2/0/0", None).await.0,
        StatusCode::OK,
        "no account is needed"
    );

    let off = Server::new("tiles-off");
    let b = off.person("bob").await;
    let req = Request::builder()
        .uri("/v1/tiles/topo/2/0/0")
        .header(header::AUTHORIZATION, format!("Bearer {}", b.token))
        .body(Body::empty())
        .unwrap();
    assert_eq!(
        off.app.clone().oneshot(req).await.unwrap().status(),
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn the_standard_map_is_served_for_the_whole_world_from_the_map_source() {
    let dir = std::env::temp_dir().join(format!("waypoint-world-src-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("world", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c
    });
    let a = s.person("ana").await;
    let ask = |path: String| {
        let app = s.app.clone();
        let token = a.token.clone();
        async move {
            let req = Request::builder()
                .uri(path)
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap();
            let resp = app.oneshot(req).await.unwrap();
            (
                resp.status(),
                resp.into_body()
                    .collect()
                    .await
                    .unwrap()
                    .to_bytes()
                    .to_vec(),
            )
        }
    };
    // Two places on opposite sides of the world, both served.
    let (st, body) = ask("/v1/tiles/standard/4/4/6".into()).await;
    assert_eq!((st, body.as_slice()), (StatusCode::OK, &b"tile 4/4/6"[..]));
    let (st, body) = ask("/v1/tiles/standard/4/14/3".into()).await;
    assert_eq!((st, body.as_slice()), (StatusCode::OK, &b"tile 4/14/3"[..]));
    // Kept: served again with the source gone.
    std::fs::remove_file(&src).unwrap();
    assert_eq!(
        ask("/v1/tiles/standard/4/4/6".into()).await.0,
        StatusCode::OK
    );
    assert_eq!(
        ask("/v1/tiles/standard/16/0/0".into()).await.0,
        StatusCode::BAD_REQUEST
    );
    let _ = std::fs::remove_dir_all(&dir);
}

/// Needs the internet: real USGS topo and satellite tiles and a real world-map tile through the
/// server. Run with `--ignored`.
#[tokio::test]
#[ignore]
async fn real_topo_satellite_and_world_tiles() {
    let s = Server::with("tiles-real", |mut c| {
        c.tile_upstream = Some("https://basemap.nationalmap.gov/arcgis/rest/services".into());
        c.map_source = Some("auto".into());
        c.world_imagery = Some(
            "https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless_3857/default/g/{z}/{y}/{x}.jpg"
                .into(),
        );
        c.world_elevation =
            Some("https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png".into());
        c
    });
    let a = s.person("ana").await;
    for (path, kind) in [
        ("/v1/tiles/topo/12/1060/1631", "image/jpeg"),
        ("/v1/tiles/satellite/12/1060/1631", "image/jpeg"),
        (
            "/v1/tiles/standard/10/536/360",
            "application/vnd.mapbox-vector-tile",
        ),
        // The Bernese Alps near Grindelwald (outside the United States).
        ("/v1/tiles/satellite/13/4276/2896", "image/jpeg"),
        ("/v1/tiles/topo/13/4276/2896", "image/png"),
        ("/v1/tiles/topo/15/17105/11585", "image/png"),
    ] {
        let req = Request::builder()
            .uri(path)
            .header(header::AUTHORIZATION, format!("Bearer {}", a.token))
            .body(Body::empty())
            .unwrap();
        let resp = s.app.clone().oneshot(req).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK, "{path}");
        assert_eq!(resp.headers().get(header::CONTENT_TYPE).unwrap(), kind);
        let body = resp.into_body().collect().await.unwrap().to_bytes();
        let n = body.len();
        println!("{path}: {n} bytes");
        if let Ok(dir) = std::env::var("WAYPOINT_TILE_SAMPLES") {
            let name = path.trim_start_matches("/v1/tiles/").replace('/', "_");
            std::fs::write(std::path::Path::new(&dir).join(name), &body).unwrap();
        }
        assert!(n > 1000, "{path} is a real tile");
    }
}

/// The tile at a place, as (z, x, y).
fn tile_at(lat: f64, lon: f64, z: u8) -> (u8, u32, u32) {
    let n = f64::from(1u32 << z);
    let x = ((lon + 180.0) / 360.0 * n) as u32;
    let y = ((1.0 - lat.to_radians().tan().asinh() / std::f64::consts::PI) / 2.0 * n) as u32;
    (z, x, y)
}

/// A Terrarium elevation tile: a slope rising to the north-west.
fn terrarium_slope() -> Vec<u8> {
    let mut px = Vec::with_capacity(256 * 256 * 3);
    for r in 0..256u32 {
        for c in 0..256u32 {
            let v = 1000.0 - f64::from(c) * 3.0 - f64::from(r) * 3.0 + 32768.0;
            px.extend_from_slice(&[(v / 256.0) as u8, (v % 256.0) as u8, 0]);
        }
    }
    let mut out = Vec::new();
    {
        let mut e = png::Encoder::new(&mut out, 256, 256);
        e.set_color(png::ColorType::Rgb);
        e.set_depth(png::BitDepth::Eight);
        let mut w = e.write_header().unwrap();
        w.write_image_data(&px).unwrap();
    }
    out
}

#[tokio::test]
async fn outside_the_united_states_terrain_and_satellite_come_from_the_world_sources() {
    use axum::routing::get;
    let elevation_hits = Arc::new(AtomicUsize::new(0));
    let eh = elevation_hits.clone();
    let slope = terrarium_slope();
    let (toronto_z, toronto_x, toronto_y) = tile_at(43.65, -79.38, 12);
    let app = axum::Router::new()
        .route(
            "/usgs/{service}/MapServer/tile/{z}/{y}/{x}",
            get(
                |axum::extract::Path((service, z, y, x)): axum::extract::Path<(
                    String,
                    u8,
                    u32,
                    u32,
                )>| async move {
                    // USGS has nothing at one place inside the rough US outline.
                    if (z, x, y) == (12, 1060, 1631) && service == "USGSImageryOnly" {
                        return (StatusCode::NOT_FOUND, Vec::new());
                    }
                    let mut jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0];
                    jpeg.extend_from_slice(format!("USGS {service} {z}/{x}/{y}").as_bytes());
                    (StatusCode::OK, jpeg)
                },
            ),
        )
        .route(
            "/sat/{z}/{y}/{x}",
            get(
                |axum::extract::Path((z, y, x)): axum::extract::Path<(u8, u32, u32)>| async move {
                    let mut jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0];
                    jpeg.extend_from_slice(format!("EOX {z}/{x}/{y}").as_bytes());
                    jpeg
                },
            ),
        )
        .route(
            "/elev/{z}/{x}/{y}",
            get(
                move |axum::extract::Path((z, _x, _y)): axum::extract::Path<(u8, u32, u32)>| {
                    let eh = eh.clone();
                    let slope = slope.clone();
                    async move {
                        eh.fetch_add(1, Ordering::SeqCst);
                        assert!(z <= 15, "the elevation data stops at zoom 15");
                        slope
                    }
                },
            ),
        );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let base = format!("http://{addr}");
    let s = Server::with("world-tiles", |mut c| {
        c.tile_upstream = Some(format!("{base}/usgs"));
        c.world_imagery = Some(format!("{base}/sat/{{z}}/{{y}}/{{x}}"));
        c.world_elevation = Some(format!("{base}/elev/{{z}}/{{x}}/{{y}}"));
        c
    });
    let a = s.person("ana").await;
    let get = |path: String| {
        let app = s.app.clone();
        let token = a.token.clone();
        async move {
            let req = Request::builder()
                .uri(path)
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap();
            let resp = app.oneshot(req).await.unwrap();
            let status = resp.status();
            let kind = resp
                .headers()
                .get(header::CONTENT_TYPE)
                .map(|v| v.to_str().unwrap().to_string());
            (
                status,
                kind,
                resp.into_body()
                    .collect()
                    .await
                    .unwrap()
                    .to_bytes()
                    .to_vec(),
            )
        }
    };

    // Inside the United States: USGS.
    let (_, _, body) = get("/v1/tiles/topo/12/1060/1630".into()).await;
    assert!(body.ends_with(b"USGS USGSTopo 12/1060/1630"));
    // Where USGS has nothing, the world source fills in.
    let (st, _, body) = get("/v1/tiles/satellite/12/1060/1631".into()).await;
    assert_eq!(st, StatusCode::OK);
    assert!(body.ends_with(b"EOX 12/1060/1631"));

    // Toronto: Sentinel-2 for Satellite, the drawn terrain for Terrain.
    let (_, kind, body) = get(format!(
        "/v1/tiles/satellite/{toronto_z}/{toronto_x}/{toronto_y}"
    ))
    .await;
    assert_eq!(kind.as_deref(), Some("image/jpeg"));
    assert!(body.ends_with(format!("EOX 12/{toronto_x}/{toronto_y}").as_bytes()));
    let (st, kind, terrain) = get(format!(
        "/v1/tiles/topo/{toronto_z}/{toronto_x}/{toronto_y}"
    ))
    .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(kind.as_deref(), Some("image/png"));
    let mut d = png::Decoder::new(std::io::Cursor::new(&terrain))
        .read_info()
        .unwrap();
    let mut px = vec![0; d.output_buffer_size()];
    let info = d.next_frame(&mut px).unwrap();
    assert_eq!(
        (info.width, info.height, info.color_type),
        (256, 256, png::ColorType::Rgba)
    );
    assert!(
        px.chunks_exact(4).filter(|p| p[3] > 0).count() > 256 * 256 / 2,
        "the slope is shaded"
    );
    assert_eq!(elevation_hits.load(Ordering::SeqCst), 1);
    // Kept: asked again, nothing is fetched.
    assert_eq!(
        get(format!(
            "/v1/tiles/topo/{toronto_z}/{toronto_x}/{toronto_y}"
        ))
        .await
        .2,
        terrain
    );
    assert_eq!(elevation_hits.load(Ordering::SeqCst), 1);

    // Zoom 16 enlarges zoom 15: the four zoom-16 tiles of one zoom-15 tile fetch it once.
    let (_, x15, y15) = tile_at(43.65, -79.38, 15);
    for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
        let (st, kind, _) = get(format!(
            "/v1/tiles/topo/16/{}/{}",
            x15 * 2 + dx,
            y15 * 2 + dy
        ))
        .await;
        assert_eq!((st, kind.as_deref()), (StatusCode::OK, Some("image/png")));
    }
    assert_eq!(elevation_hits.load(Ordering::SeqCst), 2);
}

/// Anyone may ask for a square with no account, so what asking can put on the disk has an end:
/// past twice the storage setting no new square is cut. Kept squares are still sent.
#[tokio::test]
async fn new_squares_stop_at_twice_the_storage_setting() {
    let dir = std::env::temp_dir().join(format!("waypoint-maps-full-{}", std::process::id()));
    let src = source(&dir);
    let s = Server::with("maps-full", |mut c| {
        c.map_source = Some(src.to_string_lossy().into_owned());
        c.map_max_zoom = 4;
        c.map_storage_bytes = 10;
        c
    });
    let kept = s.dir.join("maps");
    std::fs::create_dir_all(&kept).unwrap();
    std::fs::write(kept.join("n01e001.pmtiles"), [0u8; 100]).unwrap();
    let (status, retry, body) = fetch(&s, None, "n48e002").await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert!(retry.is_some(), "with when to try again");
    assert!(String::from_utf8_lossy(&body).contains("full"));
    assert!(!kept.join("n48e002.pmtiles").exists());
    assert_eq!(fetch(&s, None, "n01e001").await.0, StatusCode::OK);
    let _ = std::fs::remove_dir_all(&dir);
}
