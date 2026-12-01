//! Developer tool: cut a bounding box out of a (remote) PMTiles archive into a small local
//! PMTiles file, e.g. a regional map for offline use.
//!
//! usage: mapextract <source url> <out.pmtiles> <min_lon> <min_lat> <max_lon> <max_lat> <max_zoom>
//!
//! Only the byte ranges of the needed tiles are fetched over HTTP. Tiles are copied
//! byte-for-byte (still compressed) and the source metadata, including the attribution
//! required by the OpenStreetMap licence, is carried over unchanged.

use pmtiles::{AsyncPmTilesReader, HashMapCache, HttpBackend, PmTilesWriter, TileCoord, TileId};
use std::f64::consts::PI;
use std::fs::File;
use std::io::BufWriter;

fn tile_x(lon: f64, z: u8) -> u32 {
    let n = f64::from(1u32 << z);
    (((lon + 180.0) / 360.0 * n).floor().max(0.0) as u32).min((1u32 << z) - 1)
}

fn tile_y(lat: f64, z: u8) -> u32 {
    let n = f64::from(1u32 << z);
    let r = lat.to_radians();
    let y = (1.0 - (r.tan() + 1.0 / r.cos()).ln() / PI) / 2.0 * n;
    (y.floor().max(0.0) as u32).min((1u32 << z) - 1)
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let out = std::env::args().nth(2);
    let result = run().await;
    if result.is_err() {
        // Never leave a half-written map file behind.
        if let Some(o) = out {
            let _ = std::fs::remove_file(o);
        }
    }
    result
}

async fn run() -> Result<(), Box<dyn std::error::Error>> {
    let a: Vec<String> = std::env::args().collect();
    if a.len() != 8 {
        eprintln!(
            "usage: mapextract <url> <out.pmtiles> <min_lon> <min_lat> <max_lon> <max_lat> <max_zoom>"
        );
        std::process::exit(2);
    }
    let url = &a[1];
    let out = &a[2];
    let (min_lon, min_lat, max_lon, max_lat): (f64, f64, f64, f64) =
        (a[3].parse()?, a[4].parse()?, a[5].parse()?, a[6].parse()?);
    let want_max_zoom: u8 = a[7].parse()?;
    if min_lon >= max_lon || min_lat >= max_lat {
        return Err("bounding box is empty or inverted".into());
    }

    let client = pmtiles::reqwest::Client::builder()
        .user_agent("waypoint-mapextract/0.1")
        .build()?;
    let backend = HttpBackend::try_from(client, url.as_str())?;
    let reader =
        AsyncPmTilesReader::try_from_cached_source(backend, HashMapCache::default()).await?;
    let header = reader.get_header();
    let (tile_type, compression) = (header.tile_type, header.tile_compression);
    let max_zoom = want_max_zoom.min(header.max_zoom);
    let metadata = reader.get_metadata().await?;
    println!(
        "source: type {tile_type:?}, tiles {compression:?}, zoom {}..{}",
        header.min_zoom, header.max_zoom
    );

    // Every tile covering the box, in tile-id order (required for a well-formed archive).
    let mut ids: Vec<(u64, u8, u32, u32)> = Vec::new();
    for z in 0..=max_zoom {
        let (x0, x1) = (tile_x(min_lon, z), tile_x(max_lon, z));
        let (y0, y1) = (tile_y(max_lat, z), tile_y(min_lat, z));
        for x in x0..=x1 {
            for y in y0..=y1 {
                let id: TileId = TileCoord::new(z, x, y)?.into();
                ids.push((id.value(), z, x, y));
            }
        }
    }
    ids.sort_unstable();
    println!("{} candidate tiles up to zoom {max_zoom}", ids.len());

    let writer = PmTilesWriter::new(tile_type)
        .precompressed(compression)
        .min_zoom(0)
        .max_zoom(max_zoom)
        .bounds(min_lon, min_lat, max_lon, max_lat)
        .center((min_lon + max_lon) / 2.0, (min_lat + max_lat) / 2.0)
        .center_zoom(max_zoom.min(12))
        .metadata(metadata);
    let mut w = writer.create(BufWriter::new(File::create(out)?))?;

    let (mut found, mut bytes) = (0u64, 0u64);
    for (i, (id, z, x, y)) in ids.iter().enumerate() {
        let fetched = {
            // Transient server errors (for example HTTP 520) are retried with a growing pause.
            let mut attempt = 0u32;
            loop {
                match reader.get_tile(TileId::new(*id)?).await {
                    Ok(d) => break d,
                    Err(err) if attempt < 6 => {
                        attempt += 1;
                        eprintln!("  retry {attempt} after error: {err}");
                        tokio::time::sleep(std::time::Duration::from_secs(1u64 << attempt)).await;
                    }
                    Err(err) => return Err(err.into()),
                }
            }
        };
        if let Some(data) = fetched {
            bytes += data.len() as u64;
            found += 1;
            w.add_tile(TileCoord::new(*z, *x, *y)?, &data)?;
        }
        if i % 200 == 0 {
            println!("  {i}/{} tiles checked, {found} stored", ids.len());
        }
    }
    w.finalize()?;
    println!(
        "done: {found} tiles, {:.2} MB of tile data -> {out}",
        bytes as f64 / 1e6
    );
    Ok(())
}
