//! Developer tool: print the analysis of a journal file pulled off a phone.
//! usage: cargo run -p waypoint-ffi --example analyze -- <journal> [--points]
use waypoint_core::recorder::{recover, Entry};

fn main() {
    let path = std::env::args().nth(1).expect("journal path");
    let show = std::env::args().any(|a| a == "--points");
    let rec = recover(std::path::Path::new(&path)).expect("recover");
    println!(
        "sport={:?} start={} entries={} dropped={}",
        rec.sport,
        rec.start_ms,
        rec.entries.len(),
        rec.dropped_bytes
    );
    let mut prev: Option<(i64, f64)> = None;
    for e in &rec.entries {
        match e {
            Entry::Point(p) if show => {
                let (la, _) = p.pos.unwrap();
                let dt = prev.map(|(t, _)| (p.time_ms - t) as f64 / 1000.0);
                let dm = prev.map(|(_, l)| (la - l) * 111195.0);
                println!(
                    "point t={} lat={:.6} dt={:?}s dist={:?}m",
                    p.time_ms % 1_000_000,
                    la,
                    dt,
                    dm.map(|d| (d * 10.0).round() / 10.0)
                );
                prev = Some((p.time_ms, la));
            }
            Entry::Point(_) => {}
            other => println!("{other:?}"),
        }
    }
    let act = rec.to_activity("x");
    let s = waypoint_core::summary::ActivitySummary::of(&act);
    println!(
        "points={} distance={:.1} m moving={:.0}s elapsed={:.0}s quality={:?}",
        s.point_count, s.distance_m, s.moving_s, s.elapsed_s, s.quality
    );
}
