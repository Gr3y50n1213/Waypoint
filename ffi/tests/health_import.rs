//! Workouts handed over by Health Connect (import_samples): stored as received, labelled with
//! where they came from, never twice.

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
fn err(method: &str, args: Value) -> String {
    let r = call(method, args);
    r["err"]
        .as_str()
        .unwrap_or_else(|| panic!("{method} should fail: {r}"))
        .to_string()
}

const T0: i64 = 1_767_254_400_000;
const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

fn db(name: &str) -> String {
    let d = std::env::temp_dir().join(format!("waypoint-hc-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d.join("log.db").to_string_lossy().to_string()
}

/// A 30-minute run: a sample every second (as Health Connect routes have) with heart rate and
/// distance, the route where given.
fn run(db: &str, id: &str, start: i64, route: bool) -> Value {
    let points: Vec<Value> = (0..=1800)
        .map(|i| {
            let (lat, lon) = if route {
                (json!(47.0 + i as f64 * 0.002 / 60.0), json!(8.0))
            } else {
                (Value::Null, Value::Null)
            };
            json!([
                start + i * 1000,
                lat,
                lon,
                null,
                140 + i / 60,
                i as f64 * 200.0 / 60.0
            ])
        })
        .collect();
    json!({
        "db": db, "key_hex": KEY,
        "name": "Morning run", "sport": "running",
        "source": "Samsung Health", "source_id": id,
        "points": points,
    })
}

#[test]
fn a_workout_from_health_connect_is_stored_labelled_and_only_once() {
    let db = db("once");
    let first = ok("import_samples", run(&db, "hc:one", T0, true));
    assert!(first["duplicate"].is_null());
    let id = first["id"].as_str().unwrap().to_string();

    let s = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert_eq!(s["source"], "Samsung Health");
    assert_eq!(s["sport"], "run");
    assert!(
        (s["distance_m"].as_f64().unwrap() - 6000.0).abs() < 400.0,
        "{}",
        s["distance_m"]
    );
    assert_eq!(s["max_hr"], 170);
    // Never written back to Health Connect: it belongs to the app it came from.
    assert!(err(
        "activity_samples",
        json!({"db": db, "key_hex": KEY, "id": id})
    )
    .contains("only recordings"));

    // The same record again, even renamed: the one already there.
    let again = ok("import_samples", run(&db, "hc:one", T0, true));
    assert_eq!(again["duplicate"], "same");
    assert_eq!(again["id"], id.as_str());
    // A different record of the same run (the watch and the phone both recorded it): left out.
    let twin = ok("import_samples", run(&db, "hc:two", T0 + 60_000, false));
    assert_eq!(twin["duplicate"], "overlap");
    // A different run later that day comes in.
    assert!(ok(
        "import_samples",
        run(&db, "hc:three", T0 + 4 * 3_600_000, false)
    )["duplicate"]
        .is_null());

    let ids = ok("store_source_ids", json!({"db": db, "key_hex": KEY}));
    let mut got: Vec<String> = ids["ids"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_string())
        .collect();
    got.sort();
    assert_eq!(got, ["hc:one", "hc:three"]);
}

#[test]
fn a_treadmill_run_without_a_route_keeps_its_distance_from_the_device() {
    let db = db("indoor");
    let r = ok("import_samples", run(&db, "hc:tread", T0, false));
    let s = ok(
        "store_get",
        json!({"db": db, "key_hex": KEY, "id": r["id"]}),
    );
    assert_eq!(s["distance_source"], "device");
    assert!(s["track"].as_array().unwrap().is_empty());
}

#[test]
fn bad_samples_are_refused() {
    let db = db("bad");
    let mut a = run(&db, "hc:x", T0, true);
    a["points"] = json!([]);
    assert!(err("import_samples", a.clone()).contains("no samples"));
    a["points"] = json!([[T0, 95.0, 8.0, null, null, null]]);
    assert!(err("import_samples", a.clone()).contains("out of range"));
    a["points"] = json!([[T0, null, null, null, 140, 0.0]]);
    a["source_id"] = json!("");
    assert!(err("import_samples", a).contains("source_id"));
}
