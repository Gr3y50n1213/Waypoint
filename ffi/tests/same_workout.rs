//! One workout, one entry, through the same interface the phone uses: copies of a workout from
//! Health Connect, a Strava archive or a file are joined into the entry already in the log, giving
//! it what it lacked, whatever each app called the sport.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn ok(method: &str, args: Value) -> Value {
    let r: Value = serde_json::from_str(&dispatch(method, &args.to_string())).unwrap();
    assert!(r.get("err").is_none(), "{method} failed: {r}");
    r["ok"].clone()
}

const T0: i64 = 1_762_065_072_000;
const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

fn db(name: &str) -> String {
    let d = std::env::temp_dir().join(format!("waypoint-same-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d.join("log.db").to_string_lossy().to_string()
}

/// A workout handed over by another app: a sample a second for [secs], with or without a route
/// and heart rate.
fn samples(db: &str, id: &str, sport: &str, start: i64, secs: i64, route: bool, hr: bool) -> Value {
    let points: Vec<Value> = (0..=secs)
        .map(|i| {
            let (lat, lon) = if route {
                (json!(47.0 + i as f64 * 3e-5), json!(8.0))
            } else {
                (Value::Null, Value::Null)
            };
            let bpm = if hr { json!(145) } else { Value::Null };
            json!([start + i * 1000, lat, lon, null, bpm, i as f64 * 3.0])
        })
        .collect();
    json!({"db": db, "key_hex": KEY, "name": "", "sport": sport, "source": "Samsung Health", "source_id": id, "points": points})
}

fn count(db: &str) -> usize {
    ok("store_list", json!({"db": db, "key_hex": KEY}))
        .as_array()
        .unwrap()
        .len()
}

#[test]
fn a_watch_that_called_the_run_a_walk_is_still_the_same_workout() {
    let db = db("label");
    ok(
        "import_samples",
        samples(&db, "hc:run", "run", T0, 1800, true, true),
    );
    let walk = ok(
        "import_samples",
        samples(&db, "hc:walk", "walk", T0 + 90_000, 1600, false, true),
    );
    assert_eq!(walk["duplicate"], "overlap");
    assert_eq!(count(&db), 1);
    // And it is remembered: the same copy again is "same", not a new check.
    assert_eq!(
        ok(
            "import_samples",
            samples(&db, "hc:walk", "walk", T0 + 90_000, 1600, false, true)
        )["duplicate"],
        "same"
    );
}

#[test]
fn a_copy_with_heart_rate_fills_in_the_entry_that_had_none() {
    let db = db("fill");
    let first = ok(
        "import_samples",
        samples(&db, "strava:1", "run", T0, 1800, true, false),
    );
    let id = first["id"].as_str().unwrap().to_string();
    assert!(ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}))["max_hr"].is_null());
    let copy = ok(
        "import_samples",
        samples(&db, "hc:1", "run", T0 + 3000, 1790, false, true),
    );
    assert_eq!(copy["filled"], json!(["heart rate"]));
    assert_eq!(copy["id"], id.as_str());
    let s = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert_eq!(s["max_hr"], 145);
    assert!(
        !s["track"].as_array().unwrap().is_empty(),
        "the route it had is kept"
    );
    assert_eq!(count(&db), 1);
}

#[test]
fn back_to_back_workouts_stay_two() {
    let db = db("two");
    ok(
        "import_samples",
        samples(&db, "hc:a", "run", T0, 1800, true, true),
    );
    let b = ok(
        "import_samples",
        samples(&db, "hc:b", "ride", T0 + 1_750_000, 3600, true, true),
    );
    assert!(b["duplicate"].is_null());
    assert_eq!(count(&db), 2);
}
