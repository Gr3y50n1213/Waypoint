//! A strength workout through the JSON interface: recorded indoors with its sets journaled,
//! saved with them, then read back with its totals, records and the exercise's history.
//! One test in this file: the recorder is one per process.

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

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";
const T0: i64 = 1_767_254_400_000;

fn set(w: f64, r: u32, done: Option<i64>) -> Value {
    json!({"kind": "normal", "weight_kg": w, "reps": r, "duration_s": null, "distance_m": null, "done_ms": done})
}

fn bench(sets: Vec<Value>) -> Value {
    json!({"exercises": [{"exercise": "barbell_bench_press", "name": "Bench press", "sets": sets,
            "rest_s": 120, "note": ""}], "routine": ""})
}

fn record(dir: &std::path::Path, db: &str, name: &str, t0: i64, workout: Value) -> String {
    let journal = dir
        .join(format!("{name}-{t0}.wpj"))
        .to_string_lossy()
        .to_string();
    ok(
        "start",
        json!({"path": journal, "sport": 5, "start_ms": t0}),
    );
    ok("options", json!({"auto_pause": false, "indoor": true}));
    for t in 1..=600 {
        ok(
            "indoor",
            json!({"time_ms": t0 + t * 1000, "source": "", "hr": 120}),
        );
        if t == 300 {
            ok("workout_set", json!({"workout": workout}));
        }
    }
    // The workout comes back while the recording runs (the app opened again).
    assert_eq!(
        ok("workout_current", json!({}))["exercises"][0]["name"],
        "Bench press"
    );
    let pending = ok("analyze_journal", json!({"path": journal}));
    assert!(
        pending["workout"]["exercises"].is_array(),
        "the Save screen sees the sets"
    );
    ok("finish", json!({}));
    ok(
        "store_save_journal",
        json!({"db": db, "key_hex": KEY, "journal": journal, "name": name}),
    )["id"]
        .as_str()
        .unwrap()
        .to_string()
}

#[test]
fn a_strength_workout_is_saved_with_its_sets_records_and_history() {
    let d = std::env::temp_dir().join(format!("waypoint-ffi-{}-strength", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    let db = d.join("log.db").to_string_lossy().to_string();

    let first = record(
        &d,
        &db,
        "Push day",
        T0,
        bench(vec![set(60.0, 8, Some(T0 + 1)), set(62.5, 6, Some(T0 + 2))]),
    );
    let s = ok("store_get", json!({"db": db, "key_hex": KEY, "id": first}));
    assert_eq!(s["sport"], "strength");
    assert_eq!(s["distance_m"], 0.0, "no distance in a gym");
    assert!(
        (s["moving_s"].as_f64().unwrap() - 599.0).abs() < 2.0,
        "the clock ran: {}",
        s["moving_s"]
    );
    assert_eq!(s["sets_done"], 2);
    assert!((s["volume_kg"].as_f64().unwrap() - (480.0 + 375.0)).abs() < 1e-6);
    // A first time sets no records.
    assert_eq!(
        ok(
            "workout_records",
            json!({"db": db, "key_hex": KEY, "id": first})
        ),
        json!([])
    );

    // A week later: heavier. A planned set never ticked does not count.
    let week = T0 + 7 * 86_400_000;
    let second = record(
        &d,
        &db,
        "Push day",
        week,
        bench(vec![
            set(60.0, 8, Some(week + 1)),
            set(65.0, 6, Some(week + 2)),
            set(80.0, 5, None),
        ]),
    );
    let recs = ok(
        "workout_records",
        json!({"db": db, "key_hex": KEY, "id": second}),
    );
    let kinds: Vec<&str> = recs
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["kind"].as_str().unwrap())
        .collect();
    assert!(
        kinds.contains(&"heaviest") && kinds.contains(&"e1rm"),
        "{recs}"
    );
    let heaviest = recs
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["kind"] == "heaviest")
        .unwrap();
    assert_eq!(heaviest["value"], 65.0, "the 80 kg set was never done");

    // Last time's sets, for the faint numbers next time.
    let last = ok(
        "workout_last",
        json!({"db": db, "key_hex": KEY, "exercises": ["barbell_bench_press"]}),
    );
    assert_eq!(last["barbell_bench_press"].as_array().unwrap().len(), 2);
    assert_eq!(last["barbell_bench_press"][1]["weight_kg"], 65.0);

    // The exercise's history: both sessions, newest first, and its bests.
    let h = ok(
        "exercise_history",
        json!({"db": db, "key_hex": KEY, "exercise": "barbell_bench_press"}),
    );
    assert_eq!(h["sessions"].as_array().unwrap().len(), 2);
    // Newest first; its start is its first sample, a second in.
    assert_eq!(h["sessions"][0]["start_ms"], week + 1000);
    assert_eq!(h["bests"]["heaviest_kg"], 65.0);
    assert!((h["bests"]["best_e1rm_kg"].as_f64().unwrap() - 78.0).abs() < 1e-9);
    // The Records list: each exercise once, with its bests and last time.
    let all = ok("exercise_summary", json!({"db": db, "key_hex": KEY}));
    let all = all.as_array().unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(all[0]["name"], "Bench press");
    assert_eq!(all[0]["last_ms"], week + 1000);
    assert_eq!(all[0]["bests"]["sessions"], 2);

    // Edited after the fact: the sets change, the rest stays.
    ok(
        "activity_edit",
        json!({"db": db, "key_hex": KEY, "id": first, "workout": bench(vec![set(60.0, 10, Some(T0 + 1))])}),
    );
    let s = ok("store_get", json!({"db": db, "key_hex": KEY, "id": first}));
    assert_eq!(s["sets_done"], 1);
    assert_eq!(s["sport"], "strength");
    std::fs::remove_dir_all(&d).unwrap();
}
