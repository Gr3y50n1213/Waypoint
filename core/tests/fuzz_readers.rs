//! Fuzzing of every reader of outside data (PLAN.md 15, AGENT-GUARDRAILS 4.4, review wave 4):
//! GPX, TCX, FIT, the Strava archive index, the MP4 scrubber, the Bluetooth sensor parsers and
//! the sealed-content and envelope readers. Each gets random bytes and mutations of real files
//! (bytes flipped, cut short, spliced, repeated) and must answer with a value or an error, never
//! a panic, and the stats over whatever it read must not panic either.
//!
//! Deterministic (a fixed seed), so a failure reproduces. `WAYPOINT_FUZZ_ITERS` raises the
//! number of rounds per reader (default 1500) for a longer run.

use std::panic::{catch_unwind, AssertUnwindSafe};
use waypoint_core::{envelope, fit, gpx, media, sensors, stats, strava, tcx, Activity};

/// xorshift64*: small, fast and the same on every machine.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    fn below(&mut self, n: usize) -> usize {
        if n == 0 {
            0
        } else {
            (self.next() % n as u64) as usize
        }
    }
    fn bytes(&mut self, n: usize) -> Vec<u8> {
        (0..n).map(|_| self.next() as u8).collect()
    }
}

fn rounds() -> usize {
    std::env::var("WAYPOINT_FUZZ_ITERS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1500)
}

/// One mutation of `seed`: flips, a cut, a splice of random bytes, a repeated slice, or a
/// number-looking run (for text formats).
fn mutate(rng: &mut Rng, seed: &[u8]) -> Vec<u8> {
    let mut v = seed.to_vec();
    for _ in 0..=rng.below(4) {
        if v.is_empty() {
            let n = rng.below(64);
            v = rng.bytes(n);
            continue;
        }
        let at = rng.below(v.len());
        match rng.below(6) {
            0 => v[at] ^= 1 << rng.below(8),
            1 => v.truncate(at),
            2 => {
                let n = 1 + rng.below(16);
                let junk = rng.bytes(n);
                v.splice(at..at, junk);
            }
            3 => {
                let end = (at + 1 + rng.below(64)).min(v.len());
                let piece = v[at..end].to_vec();
                for _ in 0..1 + rng.below(8) {
                    v.splice(at..at, piece.iter().copied());
                }
            }
            4 => {
                let n = [
                    "65535",
                    "-1",
                    "1e308",
                    "NaN",
                    "inf",
                    "99999999999999999999",
                    "0",
                ][rng.below(7)];
                let end = (at + rng.below(8)).min(v.len());
                v.splice(at..end, n.bytes());
            }
            _ => v[at] = rng.next() as u8,
        }
    }
    v
}

/// Runs `read` on random inputs and mutations of the seeds; any panic fails with the input.
fn fuzz(name: &str, seeds: &[Vec<u8>], seed: u64, read: impl Fn(&[u8])) {
    let mut rng = Rng(seed);
    for round in 0..rounds() {
        let input = if seeds.is_empty() || round % 4 == 0 {
            let n = rng.below(512);
            rng.bytes(n)
        } else {
            let pick = rng.below(seeds.len());
            mutate(&mut rng, &seeds[pick])
        };
        if catch_unwind(AssertUnwindSafe(|| read(&input))).is_err() {
            panic!(
                "{name} panicked on round {round} ({} bytes): {:?}",
                input.len(),
                String::from_utf8_lossy(&input[..input.len().min(400)])
            );
        }
    }
}

/// What the app does with an activity it read: the summary numbers must not panic either.
fn use_activity(a: &Activity) {
    let _ = stats::distance_m(&a.points);
    let _ = stats::elapsed_s(&a.points);
    let _ = stats::quality_flags(a);
}

fn fixtures() -> Vec<(String, Vec<u8>)> {
    let dir = format!("{}/../tests/fixtures", env!("CARGO_MANIFEST_DIR"));
    let mut out = Vec::new();
    for e in std::fs::read_dir(dir).expect("fixtures") {
        let p = e.unwrap().path();
        out.push((
            p.file_name().unwrap().to_string_lossy().into_owned(),
            std::fs::read(&p).unwrap(),
        ));
    }
    out
}

fn activities() -> Vec<Activity> {
    fixtures()
        .iter()
        .filter(|(n, _)| n.ends_with(".gpx"))
        .filter_map(|(_, b)| gpx::parse(std::str::from_utf8(b).ok()?).ok())
        .collect()
}

#[test]
fn gpx_never_panics() {
    let seeds: Vec<Vec<u8>> = fixtures().into_iter().map(|(_, b)| b).collect();
    fuzz("gpx", &seeds, 1, |b| {
        if let Ok(a) = gpx::parse(&String::from_utf8_lossy(b)) {
            use_activity(&a);
        }
    });
}

#[test]
fn tcx_never_panics() {
    let seeds: Vec<Vec<u8>> = activities()
        .iter()
        .map(|a| tcx::write(a).into_bytes())
        .collect();
    assert!(!seeds.is_empty());
    fuzz("tcx", &seeds, 2, |b| {
        if let Ok(a) = tcx::parse(&String::from_utf8_lossy(b)) {
            use_activity(&a);
        }
    });
}

#[test]
fn fit_never_panics() {
    let seeds: Vec<Vec<u8>> = activities()
        .iter()
        .filter_map(|a| fit::write(a).ok())
        .collect();
    assert!(!seeds.is_empty());
    fuzz("fit", &seeds, 3, |b| {
        if let Ok((a, _)) = fit::parse_with_workout(b) {
            use_activity(&a);
        }
    });
}

#[test]
fn strava_index_never_panics() {
    let seeds = vec![
        b"Activity ID,Activity Date,Activity Name,Activity Type,Elapsed Time,Distance,Filename\n\
          1,\"Jan 2, 2026, 7:00:00 AM\",Morning Run,Run,1800,5.0,activities/1.gpx\n\
          2,\"Feb 3, 2026, 6:30:00 PM\",\"Ride, with a comma\",Ride,3600,20.5,activities/2.fit.gz\n"
            .to_vec(),
    ];
    fuzz("strava index", &seeds, 4, |b| {
        let _ = strava::read_index(&String::from_utf8_lossy(b));
    });
}

/// A small MP4: ftyp, then moov with mvhd and udta (with a location), then mdat.
fn small_mp4() -> Vec<u8> {
    fn boxed(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
        let mut v = ((body.len() + 8) as u32).to_be_bytes().to_vec();
        v.extend_from_slice(kind);
        v.extend_from_slice(body);
        v
    }
    let mut mvhd = vec![0u8; 100];
    mvhd[4..8].copy_from_slice(&1_000_000u32.to_be_bytes());
    let udta = boxed(b"udta", &boxed(b"\xa9xyz", b"+48.6059+002.0167/"));
    let moov = boxed(b"moov", &[boxed(b"mvhd", &mvhd), udta].concat());
    [
        boxed(b"ftyp", b"isom\0\0\x02\0isomiso2mp41"),
        moov,
        boxed(b"mdat", &[7u8; 64]),
    ]
    .concat()
}

#[test]
fn mp4_scrubber_never_panics() {
    let seed = small_mp4();
    assert!(
        media::scrub_mp4(&mut seed.clone()).is_ok(),
        "the seed is a file it understands"
    );
    fuzz("mp4", &[seed], 5, |b| {
        let mut buf = b.to_vec();
        let _ = media::scrub_mp4(&mut buf);
        // Scrubbing never changes the length (offsets must stay valid).
        assert_eq!(buf.len(), b.len());
    });
}

#[test]
fn sensor_parsers_never_panic() {
    fuzz("sensors", &[], 6, |b| {
        let _ = waypoint_core::ble::parse_heart_rate(b);
        let _ = sensors::parse_treadmill(b);
        let _ = sensors::parse_rower(b);
        let _ = sensors::parse_cross_trainer(b);
        let _ = sensors::parse_stair_climber(b);
        let _ = sensors::parse_indoor_bike(b);
        let _ = sensors::parse_footpod(b);
        let _ = sensors::parse_cadence_speed(b);
        let _ = sensors::parse_power(b);
    });
}

#[test]
fn sealed_readers_never_panic() {
    let key = envelope::new_group_key().unwrap();
    let sealed = envelope::seal_content(&key, "posts", 3, "item", b"hello").unwrap();
    fuzz("sealed content", &[sealed], 7, |b| {
        let _ = envelope::well_formed_content(b);
        let _ = envelope::open_content(&key, "posts", 3, "item", b);
        let _ = envelope::well_formed(b);
    });
}
