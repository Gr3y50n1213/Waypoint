//! Terrain for the rest of the world (docs/maps.md, "Terrain and Satellite outside the US").
//!
//! The US Geological Survey's topographic map covers the United States only. Everywhere else
//! the server draws Terrain itself from open elevation data (the Terrain Tiles on AWS, in the
//! Terrarium encoding): soft hill shading and contour lines on a transparent picture that the
//! app lays over the standard map, so roads, paths and names stay underneath.

use std::io::Cursor;

/// Tiles are 256 pixels square.
pub(crate) const SIZE: usize = 256;

/// The most detailed zoom of the elevation data; closer zooms enlarge a quarter of it.
pub(crate) const ELEVATION_MAX_ZOOM: u8 = 15;

/// Reads a Terrarium tile: elevation in metres for each pixel, row by row from the north.
pub(crate) fn decode_terrarium(png_bytes: &[u8]) -> Option<Vec<f32>> {
    let mut d = png::Decoder::new(Cursor::new(png_bytes));
    d.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut r = d.read_info().ok()?;
    let mut buf = vec![0; r.output_buffer_size()];
    let info = r.next_frame(&mut buf).ok()?;
    if info.width as usize != SIZE || info.height as usize != SIZE {
        return None;
    }
    let step = match info.color_type {
        png::ColorType::Rgb => 3,
        png::ColorType::Rgba => 4,
        _ => return None,
    };
    let px = &buf[..info.buffer_size()];
    Some(
        px.chunks_exact(step)
            .map(|p| f32::from(p[0]) * 256.0 + f32::from(p[1]) + f32::from(p[2]) / 256.0 - 32768.0)
            .collect(),
    )
}

/// One quarter (or smaller part) of a tile, enlarged to a whole tile: the part that tile
/// `(z, x, y)` covers inside its ancestor `levels` zooms up. Bilinear, so contours stay smooth.
pub(crate) fn enlarge(elev: &[f32], levels: u8, x: u32, y: u32) -> Vec<f32> {
    if levels == 0 {
        return elev.to_vec();
    }
    let parts = 1u32 << levels;
    let span = SIZE as f32 / parts as f32;
    let ox = (x % parts) as f32 * span;
    let oy = (y % parts) as f32 * span;
    let at = |c: usize, r: usize| elev[r.min(SIZE - 1) * SIZE + c.min(SIZE - 1)];
    let mut out = Vec::with_capacity(SIZE * SIZE);
    for r in 0..SIZE {
        let fy = (oy + (r as f32 + 0.5) * span / SIZE as f32 - 0.5).max(0.0);
        let (y0, ty) = (fy.floor() as usize, fy.fract());
        for c in 0..SIZE {
            let fx = (ox + (c as f32 + 0.5) * span / SIZE as f32 - 0.5).max(0.0);
            let (x0, tx) = (fx.floor() as usize, fx.fract());
            let top = at(x0, y0) * (1.0 - tx) + at(x0 + 1, y0) * tx;
            let bottom = at(x0, y0 + 1) * (1.0 - tx) + at(x0 + 1, y0 + 1) * tx;
            out.push(top * (1.0 - ty) + bottom * ty);
        }
    }
    out
}

/// Contour spacing in metres at a zoom (none when zoomed far out), and every how many metres a
/// line is drawn stronger.
pub(crate) fn contour_interval(z: u8) -> Option<(f32, f32)> {
    match z {
        0..=10 => None,
        11 => Some((100.0, 500.0)),
        12 => Some((50.0, 250.0)),
        13 | 14 => Some((20.0, 100.0)),
        _ => Some((10.0, 50.0)),
    }
}

/// Ground size of one pixel in metres at the middle of tile row `y`.
fn pixel_metres(z: u8, y: u32) -> f32 {
    let n = f64::from(1u32 << z);
    let lat = (std::f64::consts::PI * (1.0 - 2.0 * (f64::from(y) + 0.5) / n))
        .sinh()
        .atan();
    (40_075_016.686 * lat.cos() / (SIZE as f64 * n)) as f32
}

/// A 3 by 3 average: the open elevation data is coarse and noisy, and contour lines drawn
/// straight from it look like stitching.
fn smooth(e: &[f32]) -> Vec<f32> {
    let at = |c: isize, r: isize| {
        e[(r.clamp(0, SIZE as isize - 1) as usize) * SIZE + c.clamp(0, SIZE as isize - 1) as usize]
    };
    let mut out = Vec::with_capacity(e.len());
    for r in 0..SIZE as isize {
        for c in 0..SIZE as isize {
            let mut sum = 0.0;
            for dr in -1..=1 {
                for dc in -1..=1 {
                    sum += at(c + dc, r + dr);
                }
            }
            out.push(sum / 9.0);
        }
    }
    out
}

/// The picture: RGBA pixels, row by row. Shadow is dark and sunlit slopes light, both mostly
/// see-through; flat ground and the sea are left clear so the map underneath shows as it is.
pub(crate) fn draw(elev: &[f32], z: u8, y: u32) -> Vec<u8> {
    let e = smooth(elev);
    let cell = pixel_metres(z, y).max(0.01);
    // Hills are hard to see from far out; lift them a little there.
    let lift = if z < 12 {
        1.0 + f32::from(12 - z) * 0.4
    } else {
        1.0
    };
    let at = |c: isize, r: isize| {
        e[(r.clamp(0, SIZE as isize - 1) as usize) * SIZE + c.clamp(0, SIZE as isize - 1) as usize]
    };
    // Light from the north-west, 45 degrees up (the cartographic convention).
    let zenith = 45f32.to_radians();
    let azimuth = (360.0f32 - 315.0 + 90.0).to_radians();
    let flat = zenith.cos();
    let lines = contour_interval(z);
    let band = |v: f32, step: f32| (v / step).floor() as i32;

    let mut px = vec![0u8; SIZE * SIZE * 4];
    for r in 0..SIZE as isize {
        for c in 0..SIZE as isize {
            let i = (r as usize * SIZE + c as usize) * 4;
            let here = at(c, r);
            if here <= 0.0 {
                continue;
            }
            // Horn's method, rows from north to south.
            let (a, b, cc) = (at(c - 1, r - 1), at(c, r - 1), at(c + 1, r - 1));
            let (d, f) = (at(c - 1, r), at(c + 1, r));
            let (g, h, ii) = (at(c - 1, r + 1), at(c, r + 1), at(c + 1, r + 1));
            let gx = ((cc + 2.0 * f + ii) - (a + 2.0 * d + g)) / 8.0;
            let gy = ((g + 2.0 * h + ii) - (a + 2.0 * b + cc)) / 8.0;
            // Metres of climb per pixel: where lines would crowd closer than a few pixels, only
            // the stronger ones are drawn, and on cliffs none (as printed maps do).
            let climb = (gx * gx + gy * gy).sqrt();
            let dzdx = gx / cell * lift;
            let dzdy = gy / cell * lift;
            let slope = (dzdx * dzdx + dzdy * dzdy).sqrt().atan();
            let aspect = dzdy.atan2(-dzdx);
            let shade = (zenith.cos() * slope.cos()
                + zenith.sin() * slope.sin() * (azimuth - aspect).cos())
            .clamp(0.0, 1.0);
            // Few alpha steps keep the picture small.
            let quant = |v: f32| ((v * 16.0).round() / 16.0 * 255.0) as u8;
            let (mut rgb, mut alpha) = if shade < flat {
                ([20u8, 24, 28], quant((flat - shade) / flat * 0.7))
            } else {
                (
                    [255u8, 255, 255],
                    quant((shade - flat) / (1.0 - flat) * 0.35),
                )
            };
            let lines = lines.and_then(|(step, index)| {
                if climb * 5.0 <= step {
                    Some((step, index))
                } else if climb * 4.0 <= index {
                    Some((index, index))
                } else {
                    None
                }
            });
            if let Some((step, index)) = lines {
                let me = band(here, step);
                let right = band(at(c + 1, r), step);
                let down = band(at(c, r + 1), step);
                if me != right || me != down {
                    let crossed = me.max(right).max(down) as f32 * step;
                    let strong = (crossed % index).abs() < 0.5;
                    rgb = [122, 82, 48];
                    alpha = if strong { 200 } else { 110 };
                }
            }
            px[i..i + 3].copy_from_slice(&rgb);
            px[i + 3] = alpha;
        }
    }
    px
}

/// Encodes RGBA pixels as a PNG.
pub(crate) fn encode(px: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    {
        let mut e = png::Encoder::new(&mut out, SIZE as u32, SIZE as u32);
        e.set_color(png::ColorType::Rgba);
        e.set_depth(png::BitDepth::Eight);
        e.set_compression(png::Compression::Best);
        let mut w = e.write_header().ok()?;
        w.write_image_data(px).ok()?;
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A Terrarium PNG of the given elevations (metres, row by row).
    pub(crate) fn terrarium(elev: impl Fn(usize, usize) -> f32) -> Vec<u8> {
        let mut px = Vec::with_capacity(SIZE * SIZE * 3);
        for r in 0..SIZE {
            for c in 0..SIZE {
                let v = elev(c, r) + 32768.0;
                px.push((v / 256.0).floor() as u8);
                px.push((v % 256.0).floor() as u8);
                px.push(((v.fract()) * 256.0) as u8);
            }
        }
        let mut out = Vec::new();
        {
            let mut e = png::Encoder::new(&mut out, SIZE as u32, SIZE as u32);
            e.set_color(png::ColorType::Rgb);
            e.set_depth(png::BitDepth::Eight);
            let mut w = e.write_header().unwrap();
            w.write_image_data(&px).unwrap();
        }
        out
    }

    #[test]
    fn elevation_is_read_from_the_terrarium_colours() {
        let e = decode_terrarium(&terrarium(|c, r| c as f32 * 2.0 - r as f32)).unwrap();
        assert_eq!(e.len(), SIZE * SIZE);
        assert!((e[0] - 0.0).abs() < 0.01);
        assert!((e[10] - 20.0).abs() < 0.01);
        assert!(
            (e[SIZE * 100] + 100.0).abs() < 0.01,
            "below sea level reads negative"
        );
        assert!(decode_terrarium(b"not a png").is_none());
    }

    #[test]
    fn flat_ground_and_the_sea_stay_clear() {
        let flat = draw(&vec![120.0; SIZE * SIZE], 14, 6000);
        assert!(
            flat.chunks_exact(4).all(|p| p[3] == 0),
            "nothing drawn on flat land between lines"
        );
        let sea = draw(&vec![-40.0; SIZE * SIZE], 14, 6000);
        assert!(sea.chunks_exact(4).all(|p| p[3] == 0));
    }

    #[test]
    fn a_slope_facing_away_from_the_light_is_shaded_and_has_contours() {
        // Rising to the north-west: the slope faces south-east, away from the light.
        let e: Vec<f32> = (0..SIZE * SIZE)
            .map(|i| 1000.0 - (i % SIZE) as f32 * 3.0 - (i / SIZE) as f32 * 3.0)
            .collect();
        let px = draw(&e, 14, 6000);
        let middle = &px[(128 * SIZE + 128) * 4..][..4];
        assert!(middle[3] > 0, "something is drawn");
        let dark = px.chunks_exact(4).filter(|p| p[3] > 0 && p[0] < 60).count();
        let lines = px.chunks_exact(4).filter(|p| p[0] == 122).count();
        assert!(dark > SIZE * SIZE / 2, "mostly shadow");
        assert!(lines > SIZE, "contour lines every 20 m");
        // The same slope facing the light is lit, not shaded.
        let lit: Vec<f32> = (0..SIZE * SIZE)
            .map(|i| 200.0 + (i % SIZE) as f32 * 3.0 + (i / SIZE) as f32 * 3.0)
            .collect();
        let px = draw(&lit, 14, 6000);
        assert!(
            px.chunks_exact(4)
                .filter(|p| p[3] > 0 && p[0] == 255)
                .count()
                > SIZE * SIZE / 2
        );
    }

    #[test]
    fn far_out_there_are_no_contour_lines() {
        assert_eq!(contour_interval(9), None);
        assert_eq!(contour_interval(12), Some((50.0, 250.0)));
        assert_eq!(contour_interval(16), Some((10.0, 50.0)));
        let e: Vec<f32> = (0..SIZE * SIZE)
            .map(|i| 500.0 + (i % SIZE) as f32 * 40.0)
            .collect();
        assert!(draw(&e, 9, 200).chunks_exact(4).all(|p| p[0] != 122));
    }

    #[test]
    fn a_closer_zoom_enlarges_its_quarter() {
        let e: Vec<f32> = (0..SIZE * SIZE).map(|i| (i % SIZE) as f32).collect();
        // Tile x = 1 (odd) is the eastern half of its parent: values from about 128 to 255.
        let east = enlarge(&e, 1, 1, 0);
        assert!((east[0] - 127.75).abs() < 1.0, "{}", east[0]);
        assert!(east[SIZE - 1] > 250.0);
        let west = enlarge(&e, 1, 0, 0);
        assert!(west[SIZE - 1] < 130.0);
        assert_eq!(enlarge(&e, 0, 5, 5), e);
    }

    #[test]
    fn the_picture_is_a_png() {
        let png = encode(&vec![0u8; SIZE * SIZE * 4]).unwrap();
        assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert!(png.len() < 2000, "a clear tile is tiny");
    }
}
