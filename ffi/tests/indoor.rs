//! Indoor recording end to end, through the same interface the phone uses: a treadmill run with a
//! warm-up already on its display, a Bluetooth dropout filled by the phone's steps, a stop with
//! the belt standing still, an incline, then the distance set to what the treadmill said.
//! The recorder is process-global, so everything that touches it lives in one test.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn call(method: &str, args: Value) -> Value {
    serde_json::from_str(&dispatch(method, &args.to_string())).unwrap()
}
fn ok(method: &str, args: Value) -> Value {
    let r = call(method, args);
    assert!(r.get("err").is_none(), "{method} failed: {r}");
    r["ok"].clone()
}

const T0: i64 = 1_767_254_400_000;
const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

fn tread(t: i64, total: f64, speed: f64) -> Value {
    json!({"time_ms": T0 + t * 1000, "source": "treadmill", "total_m": total, "speed_ms": speed,
           "incline_pct": 2.0, "hr": 150, "cadence": 85})
}

#[test]
fn a_treadmill_run_from_start_to_corrected_distance() {
    let d = std::env::temp_dir().join(format!("waypoint-ffi-{}-indoor", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    let journal = d.join("active.wpj").to_string_lossy().to_string();
    let db = d.join("log.db").to_string_lossy().to_string();

    ok(
        "start",
        json!({"path": journal, "sport": 0, "start_ms": T0}),
    );
    ok("options", json!({"auto_pause": true, "indoor": true}));
    let s = ok("status", json!({"now_ms": T0}))["status"].clone();
    assert_eq!(s["indoor"], true, "known indoors before the first sample");
    // The display already shows a 500 m warm-up: the recording starts from 0 regardless.
    let mut total = 500.0;
    for t in 0..600 {
        match t {
            // Bluetooth drops for 30 s: the phone's steps fill in.
            200..230 => {
                total += 3.0;
                let r = ok(
                    "indoor",
                    json!({"time_ms": T0 + t * 1000, "source": "steps", "speed_ms": 2.9, "cadence": 85}),
                );
                assert_eq!(r["outcome"], "recorded");
            }
            // A minute standing on a stopped belt.
            400..460 => {
                ok("indoor", tread(t, total, 0.0));
            }
            _ => {
                if t > 0 {
                    total += 3.0;
                }
                ok("indoor", tread(t, total, 3.0));
            }
        }
        if t == 300 {
            let s = ok("status", json!({"now_ms": T0 + t * 1000}))["status"].clone();
            assert_eq!(s["distance_from"], "treadmill");
            assert_eq!(s["speed_ms"], 3.0);
            assert_eq!(s["incline_pct"], 2.0);
            assert!(s["last_lat"].is_null(), "no position indoors");
            let dist = s["distance_m"].as_f64().unwrap();
            assert!(
                (dist - 900.0).abs() < 1.0,
                "the treadmill's 900 m, got {dist}"
            );
        }
        if t == 430 {
            let s = ok("status", json!({"now_ms": T0 + t * 1000}))["status"].clone();
            assert_eq!(s["state"], "auto_paused", "the belt stopped: {s}");
        }
    }
    ok("finish", json!({}));

    let saved = ok(
        "store_save_journal",
        json!({"db": db, "key_hex": KEY, "journal": journal, "name": "Treadmill run"}),
    );
    let id = saved["id"].as_str().unwrap().to_string();
    let got = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    let dist = got["distance_m"].as_f64().unwrap();
    // 540 s of running at 3 m/s on the treadmill's own count; the second after the stop is not
    // joined (as outdoors after a pause).
    assert!((1610.0..=1620.0).contains(&dist), "distance {dist}");
    assert_eq!(got["distance_source"], "device");
    let moving = got["moving_s"].as_f64().unwrap();
    assert!((525.0..=545.0).contains(&moving), "moving {moving}");
    let climb = got["elevation_gain_m"].as_f64().unwrap();
    // 2 % along the belt, except the 30 s on steps (no incline reading), counted in whole steps
    // of the climb filter's 3 m (stats::elevation_gain_loss_m).
    let on_belt = (dist - 87.0) * 0.02;
    assert!(
        climb <= on_belt + 0.1 && climb >= on_belt - 3.1,
        "climb {climb} for {dist} m at 2 %"
    );
    assert!(
        got["track"].as_array().unwrap().is_empty(),
        "no route indoors"
    );
    assert_eq!(got["avg_hr"], 150.0);

    // As handed to Health Connect when writing is on: every sample, indoors, its distance so far.
    let w = ok(
        "activity_samples",
        json!({"db": db, "key_hex": KEY, "id": id}),
    );
    assert_eq!(w["indoor"], true);
    assert_eq!(w["sport"], "running");
    assert!((w["distance_m"].as_f64().unwrap() - dist).abs() < 0.5);
    let pts = w["points"].as_array().unwrap();
    assert!(pts.len() > 500);
    assert!(pts[10][1].is_null() && pts[10][4] == 150);
    assert!(
        pts.windows(2).all(|p| p[1][5].as_f64() >= p[0][5].as_f64()),
        "distance never goes back"
    );

    // How hard it felt: set, shown, cleared; out of range refused.
    ok(
        "activity_edit",
        json!({"db": db, "key_hex": KEY, "id": id, "effort": 6}),
    );
    assert_eq!(
        ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}))["effort"],
        6
    );
    assert!(call(
        "activity_edit",
        json!({"db": db, "key_hex": KEY, "id": id, "effort": 11})
    )["err"]
        .is_string());
    ok(
        "activity_edit",
        json!({"db": db, "key_hex": KEY, "id": id, "effort": 0}),
    );
    assert!(ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}))["effort"].is_null());

    // The treadmill said 1.65 km: set it, keeping the shape.
    let r = ok(
        "activity_set_distance",
        json!({"db": db, "key_hex": KEY, "id": id, "distance_m": 1650.0}),
    );
    assert!(r["factor"].as_f64().unwrap() > 1.0);
    let got = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert!((got["distance_m"].as_f64().unwrap() - 1650.0).abs() < 0.5);
    // A number nothing like the recording is refused, not applied.
    let bad = call(
        "activity_set_distance",
        json!({"db": db, "key_hex": KEY, "id": id, "distance_m": 9000.0}),
    );
    assert!(bad["err"].as_str().unwrap().contains("too far"));
    let got = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert!((got["distance_m"].as_f64().unwrap() - 1650.0).abs() < 0.5);
    let _ = std::fs::remove_dir_all(&d);
}
