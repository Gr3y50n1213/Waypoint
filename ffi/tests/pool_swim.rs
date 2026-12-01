//! A pool swim typed in afterwards: the distance is the laps times the pool, and nonsense is
//! refused.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn call(method: &str, args: Value) -> Value {
    serde_json::from_str(&dispatch(method, &args.to_string())).unwrap()
}

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

#[test]
fn a_pool_swim_is_laps_times_the_pool() {
    let dir = std::env::temp_dir().join(format!("waypoint-ffi-{}-pool", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("w.db").to_string_lossy().to_string();
    let base = json!({"db": db, "key_hex": KEY, "name": "Pool", "sport": 4,
        "start_ms": 1_767_254_400_000_i64, "duration_s": 1800, "notes": ""});
    let mut args = base.clone();
    args["pool"] = json!({"length_m": 25.0, "laps": 40, "stroke": "freestyle"});
    // A typed distance is ignored: the laps decide it.
    args["distance_m"] = json!(5000.0);
    let r = call("manual_add", args);
    let id = r["ok"]["id"].as_str().expect("saved").to_string();
    let s = call("store_get", json!({"db": db, "key_hex": KEY, "id": id}))["ok"].clone();
    assert_eq!(s["distance_m"], 1000.0);
    assert_eq!(s["pool"]["laps"], 40);
    assert_eq!(s["pool"]["stroke"], "freestyle");
    assert_eq!(s["variant"], "pool");
    // Refused: a pool of 2 m, no laps, an unknown stroke, or a pool for a run.
    for bad in [
        json!({"length_m": 2.0, "laps": 4, "stroke": ""}),
        json!({"length_m": 25.0, "laps": 0, "stroke": ""}),
        json!({"length_m": 25.0, "laps": 4, "stroke": "doggy"}),
    ] {
        let mut x = base.clone();
        x["pool"] = bad;
        assert!(call("manual_add", x).get("err").is_some());
    }
    let mut run = base.clone();
    run["sport"] = json!(0);
    run["pool"] = json!({"length_m": 25.0, "laps": 4, "stroke": ""});
    assert!(call("manual_add", run).get("err").is_some());
    let _ = std::fs::remove_dir_all(&dir);
}
