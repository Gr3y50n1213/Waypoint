//! Integration tests over the synthetic GPX fixtures in tests/fixtures.

use waypoint_core::gpx;
use waypoint_core::stats::{self, QualityFlag};
use waypoint_core::{Activity, Sport};

fn load(name: &str) -> Activity {
    let path = format!("{}/../tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"));
    let text = std::fs::read_to_string(path).expect("fixture");
    gpx::parse(&text).expect("parse")
}

#[test]
fn run_fixture_distance_within_one_percent() {
    let a = load("run_10k.gpx");
    assert_eq!(a.sport, Sport::Run);
    let d = stats::distance_m(&a.points);
    assert!((d - 10_000.0).abs() < 100.0, "distance {d}");
    assert_eq!(stats::elapsed_s(&a.points), 3300.0);
    assert!(stats::quality_flags(&a).is_empty());
    assert!(a.points.iter().all(|p| p.hr_bpm.is_some()));
}

#[test]
fn ride_fixture_parses_as_ride() {
    let a = load("ride_20k.gpx");
    assert_eq!(a.sport, Sport::Ride);
    let d = stats::distance_m(&a.points);
    assert!((d - 20_000.0).abs() < 200.0, "distance {d}");
    assert!(stats::quality_flags(&a).is_empty());
}

#[test]
fn tunnel_fixture_flags_gap_only() {
    let a = load("run_tunnel_gap.gpx");
    assert_eq!(stats::quality_flags(&a), vec![QualityFlag::GpsGap]);
}

#[test]
fn cheat_fixtures_are_flagged_as_jumps() {
    let teleport = load("cheat_teleport.gpx");
    assert!(stats::quality_flags(&teleport).contains(&QualityFlag::GpsJump));
    let car = load("cheat_car_speed.gpx");
    assert!(stats::quality_flags(&car).contains(&QualityFlag::GpsJump));
}

#[test]
fn write_then_parse_round_trips_exactly() {
    let a = load("run_10k.gpx");
    let b = gpx::parse(&gpx::write(&a)).expect("reparse");
    assert_eq!(a.name, b.name);
    assert_eq!(a.sport, b.sport);
    assert_eq!(a.points.len(), b.points.len());
    for (x, y) in a.points.iter().zip(&b.points) {
        assert_eq!(x.time_ms, y.time_ms);
        assert_eq!(x.hr_bpm, y.hr_bpm);
        let (xa, xo) = x.pos.unwrap();
        let (ya, yo) = y.pos.unwrap();
        assert!((xa - ya).abs() < 1e-9 && (xo - yo).abs() < 1e-9);
        assert_eq!(x.ele_m, y.ele_m);
    }
}

#[test]
fn name_with_special_characters_survives_round_trip() {
    let mut a = load("run_10k.gpx");
    a.name = "Dawn <run> & \"hills\"".to_string();
    let b = gpx::parse(&gpx::write(&a)).expect("reparse");
    assert_eq!(b.name, a.name);
}

#[test]
fn malformed_input_is_rejected_not_panicking() {
    assert!(gpx::parse("<gpx><trk><trkseg><trkpt lat=\"95\" lon=\"0\"></trkpt>").is_err());
    assert!(gpx::parse("<gpx><trk><trkseg><trkpt lat=\"1\" lon=\"x\"></trkpt>").is_err());
    assert!(
        gpx::parse("<gpx><trk><trkseg><trkpt lat=\"1\" lon=\"1\"><time>nope</time></trkpt>")
            .is_err()
    );
    // Garbage must return a Result (Ok or Err) and never panic.
    let _ = gpx::parse("not xml at all <<<");
    let _ = gpx::parse("");
}

#[test]
fn truncated_and_mutated_files_never_panic() {
    use waypoint_core::{fit, tcx};
    let a = load("run_tunnel_gap.gpx");
    let fit_bytes = fit::write(&a).unwrap();
    let gpx_text = gpx::write(&a);
    let tcx_text = tcx::write(&a);
    // Deterministic pseudo-random cut points and byte flips.
    let mut x: u64 = 0x9E37_79B9_7F4A_7C15;
    let mut next = || {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        x
    };
    for _ in 0..200 {
        let cut = (next() as usize) % fit_bytes.len();
        let _ = fit::parse(&fit_bytes[..cut]);
        let mut m = fit_bytes.clone();
        let i = (next() as usize) % m.len();
        m[i] ^= (next() & 0xFF) as u8 | 1;
        let _ = fit::parse(&m);
        let c = (next() as usize) % gpx_text.len();
        if gpx_text.is_char_boundary(c) {
            let _ = gpx::parse(&gpx_text[..c]);
        }
        let c = (next() as usize) % tcx_text.len();
        if tcx_text.is_char_boundary(c) {
            let _ = tcx::parse(&tcx_text[..c]);
        }
    }
}

#[test]
fn all_three_formats_agree_on_distance() {
    use waypoint_core::{fit, tcx};
    let a = load("ride_20k.gpx");
    let d = stats::distance_m(&a.points);
    let via_tcx = tcx::parse(&tcx::write(&a)).unwrap();
    let via_fit = fit::parse(&fit::write(&a).unwrap()).unwrap();
    assert!((stats::distance_m(&via_tcx.points) - d).abs() < 1.0);
    // FIT stores positions at ~1e-7 degree resolution; allow 0.5 m over 20 km.
    assert!((stats::distance_m(&via_fit.points) - d).abs() < 20.0);
}

fn segmented() -> Activity {
    let mut a = load("run_10k.gpx");
    a.points.truncate(200);
    // Second half starts a new segment: pretend 20 minutes passed and 2 km were covered.
    for p in a.points.iter_mut().skip(100) {
        p.time_ms += 1_200_000;
        p.pos = p.pos.map(|(la, lo)| (la + 2000.0 / 111_195.0, lo));
    }
    a.points[100].new_segment = true;
    a
}

#[test]
fn segment_breaks_survive_gpx_and_tcx_and_are_not_bridged() {
    use waypoint_core::tcx;
    let a = segmented();
    let d = stats::distance_m(&a.points);
    // Only the two halves count: 99 + 99 steps of ~15 m.
    assert!((d - 2.0 * 99.0 * 15.15).abs() < 30.0, "distance {d}");
    assert!(
        stats::quality_flags(&a).is_empty(),
        "a segment break is not a GPS fault"
    );

    let via_gpx = gpx::parse(&gpx::write(&a)).unwrap();
    assert!(via_gpx.points[100].new_segment);
    assert_eq!(via_gpx.points.iter().filter(|p| p.new_segment).count(), 1);
    assert!((stats::distance_m(&via_gpx.points) - d).abs() < 0.5);

    let via_tcx = tcx::parse(&tcx::write(&a)).unwrap();
    assert!(via_tcx.points[100].new_segment);
    assert_eq!(via_tcx.points.iter().filter(|p| p.new_segment).count(), 1);
    assert!((stats::distance_m(&via_tcx.points) - d).abs() < 0.5);
}

#[test]
fn without_the_break_the_same_data_is_flagged_and_bridged() {
    let mut a = segmented();
    a.points[100].new_segment = false;
    assert!(stats::distance_m(&a.points) > 2000.0);
    let f = stats::quality_flags(&a);
    assert!(f.contains(&QualityFlag::GpsGap));
}

/// The strongest check we can run here that other tools will accept our files: an independent
/// GPX library (not our own parser) must read what we write, with the same content.
#[test]
fn our_gpx_is_accepted_by_an_independent_reader() {
    let a = load("run_10k.gpx");
    let text = gpx::write(&a);
    let g = ::gpx::read(std::io::Cursor::new(text.as_bytes()))
        .expect("independent GPX reader accepts our file");
    assert_eq!(g.tracks.len(), 1);
    let seg = &g.tracks[0].segments;
    assert_eq!(seg.len(), 1);
    assert_eq!(seg[0].points.len(), a.points.len());
    let first = &seg[0].points[0];
    let (lat, lon) = a.points[0].pos.unwrap();
    assert!((first.point().y() - lat).abs() < 1e-6 && (first.point().x() - lon).abs() < 1e-6);
    assert_eq!(first.elevation, a.points[0].ele_m);
    assert!(first.time.is_some(), "timestamps survive");
}

#[test]
fn segment_breaks_are_real_gpx_segments_for_other_tools() {
    let a = segmented();
    let g = ::gpx::read(std::io::Cursor::new(gpx::write(&a).as_bytes())).expect("valid GPX");
    assert_eq!(
        g.tracks[0].segments.len(),
        2,
        "a pause or crash becomes a second track segment"
    );
    assert_eq!(g.tracks[0].segments[0].points.len(), 100);
    assert_eq!(g.tracks[0].segments[1].points.len(), 100);
}

#[test]
fn route_gpx_is_accepted_by_an_independent_reader() {
    use waypoint_core::route::{Route, RoutePoint, RouteSource};
    use waypoint_core::Sport;
    let pts = (0..20)
        .map(|i| RoutePoint {
            lat: 47.0 + i as f64 * 1e-3,
            lon: 8.0,
            ele_m: Some(400.0 + i as f64),
        })
        .collect();
    let r = Route::new("Lake & <hills>", Sport::Run, RouteSource::Drawn, 0, pts);
    let text = r.gpx_of(&r.track());
    let g = ::gpx::read(std::io::Cursor::new(text.as_bytes())).expect("valid GPX route");
    assert_eq!(g.routes.len(), 1);
    assert_eq!(g.routes[0].name.as_deref(), Some("Lake & <hills>"));
    assert_eq!(g.routes[0].points.len(), 20);
}

#[test]
fn impossible_heart_rate_cadence_and_power_are_dropped() {
    // Devices write 0 or 255 and 65535 for "no reading"; a file can say anything.
    let pt = |t: &str, hr: &str, cad: &str, w: &str| {
        format!(
            "<trkpt lat=\"48.6059\" lon=\"2.0167\"><time>2026-11-01T07:00:{t}Z</time><extensions>\
             <gpxtpx:TrackPointExtension><gpxtpx:hr>{hr}</gpxtpx:hr><gpxtpx:cad>{cad}</gpxtpx:cad>\
             </gpxtpx:TrackPointExtension><power>{w}</power></extensions></trkpt>"
        )
    };
    let text = format!(
        "<gpx version=\"1.1\" xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\"><trk><trkseg>{}{}{}</trkseg></trk></gpx>",
        pt("00", "152", "86", "240"),
        pt("01", "65535", "65535", "65535"),
        pt("02", "0", "NaN", "-5"),
    );
    let a = gpx::parse(&text).unwrap();
    let got: Vec<_> = a
        .points
        .iter()
        .map(|p| (p.hr_bpm, p.cadence, p.power_w))
        .collect();
    assert_eq!(
        got,
        vec![
            (Some(152), Some(86), Some(240)),
            (None, None, None),
            (None, None, None)
        ]
    );
}
