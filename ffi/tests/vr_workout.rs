//! A VR workout keeps the kind of game it was saved with, Edit can change it, a kind from
//! another sport is refused, and a new sport drops it (docs/plan-vr-fitness.md).

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn call(method: &str, args: Value) -> Value {
    serde_json::from_str(&dispatch(method, &args.to_string())).unwrap()
}

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

#[test]
fn the_kind_of_game_is_kept_changed_and_checked() {
    let dir = std::env::temp_dir().join(format!("waypoint-ffi-{}-vr", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("w.db").to_string_lossy().to_string();
    let store = json!({"db": db, "key_hex": KEY});
    let r = call(
        "manual_add",
        json!({"db": db, "key_hex": KEY, "name": "Beat Saber", "sport": 39,
            "start_ms": 1_767_254_400_000_i64, "duration_s": 2400, "notes": "",
            "variant": "rhythm"}),
    );
    let id = r["ok"]["id"].as_str().expect("saved").to_string();
    let get = || call("store_get", json!({"db": db, "key_hex": KEY, "id": id}))["ok"].clone();
    let s = get();
    assert_eq!(s["sport"], "vr");
    assert_eq!(s["variant"], "rhythm");

    let mut edit = store.clone();
    edit["id"] = json!(id);
    edit["variant"] = json!("fitness_app");
    assert!(call("activity_edit", edit.clone()).get("ok").is_some());
    assert_eq!(get()["variant"], "fitness_app");

    // A pool is not a kind of game: refused, and nothing changes.
    edit["variant"] = json!("pool");
    assert!(call("activity_edit", edit.clone()).get("err").is_some());
    assert_eq!(get()["variant"], "fitness_app");

    // A new sport drops the kind (a boxing app is not a kind of run).
    let mut to_run = store.clone();
    to_run["id"] = json!(id);
    to_run["sport"] = json!(0);
    assert!(call("activity_edit", to_run).get("ok").is_some());
    let s = get();
    assert_eq!(s["sport"], "run");
    assert_eq!(s["variant"], "");
    let _ = std::fs::remove_dir_all(&dir);
}
