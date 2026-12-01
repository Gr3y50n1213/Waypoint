//! A strength workout from a watch's FIT file: its sets come in with it, named by the FIT
//! exercise category, and count in the totals and the exercise's records.

use serde_json::{json, Value};
use waypoint_core::model::{Activity, Sport, TrackPoint};
use waypoint_core::workout::{ExerciseEntry, SetKind, WorkoutLog, WorkoutSet};
use waypoint_ffi::api::dispatch;

fn ok(method: &str, args: Value) -> Value {
    let r: Value = serde_json::from_str(&dispatch(method, &args.to_string())).unwrap();
    assert!(r.get("err").is_none(), "{method} failed: {r}");
    r["ok"].clone()
}

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";
const T0: i64 = 1_767_254_400_000;

#[test]
fn a_fit_file_from_a_watch_brings_its_sets() {
    let dir = std::env::temp_dir().join(format!("wp-fit-sets-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = |n: &str| dir.join(n).to_string_lossy().to_string();

    let act = Activity {
        name: String::new(),
        sport: Sport::Strength,
        points: (0..900)
            .map(|i| {
                let mut p = TrackPoint::without_position(T0 + i * 1000);
                p.hr_bpm = Some(110);
                p
            })
            .collect(),
    };
    let set = |w: f64, r: u32, at: i64| WorkoutSet {
        kind: SetKind::Normal,
        weight_kg: Some(w),
        reps: Some(r),
        duration_s: None,
        distance_m: None,
        done_ms: Some(T0 + at),
    };
    let log = WorkoutLog {
        exercises: vec![ExerciseEntry {
            exercise: "barbell_squat".into(),
            name: "Squat".into(),
            sets: vec![set(80.0, 5, 120_000), set(85.0, 5, 300_000)],
            rest_s: 150,
            note: String::new(),
        }],
        routine: String::new(),
    };
    let fit = path("garmin-strength.fit");
    std::fs::write(
        &fit,
        waypoint_core::fit::write_with_workout(&act, Some(&log)).unwrap(),
    )
    .unwrap();

    let db = path("log.db");
    let id = ok(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": fit}),
    );
    let got = ok(
        "store_get",
        json!({"db": db, "key_hex": KEY, "id": id["id"]}),
    );
    let ex = &got["workout"]["exercises"][0];
    assert_eq!(ex["exercise"], "fit:squat");
    assert_eq!(ex["name"], "Squat");
    assert_eq!(ex["sets"].as_array().unwrap().len(), 2);
    assert_eq!(got["sets_done"], 2);
    assert_eq!(got["volume_kg"], json!(80.0 * 5.0 + 85.0 * 5.0));

    // It shows in the exercise list with its best.
    let summary = ok("exercise_summary", json!({"db": db, "key_hex": KEY}));
    let squat = summary
        .as_array()
        .unwrap()
        .iter()
        .find(|x| x["exercise"] == "fit:squat")
        .expect("listed");
    assert_eq!(squat["name"], "Squat");
    assert_eq!(squat["bests"]["heaviest_kg"], json!(85.0));

    std::fs::remove_dir_all(dir).ok();
}
