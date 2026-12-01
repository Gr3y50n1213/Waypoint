//! Manual entry, editing, trim, split, merge and the logbook, through the JSON interface.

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

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";
// 2026-01-01T08:00:00Z, the start of the run fixtures.
const FIXTURE_START: i64 = 1_767_254_400_000;

struct Db {
    dir: std::path::PathBuf,
    db: String,
}

impl Db {
    fn new(name: &str) -> Self {
        let dir =
            std::env::temp_dir().join(format!("waypoint-logbook-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("log.db").to_string_lossy().to_string();
        Db { dir, db }
    }
    fn args(&self, extra: Value) -> Value {
        let mut v = json!({"db": self.db, "key_hex": KEY});
        for (k, val) in extra.as_object().unwrap() {
            v[k] = val.clone();
        }
        v
    }
    fn import(&self, fixture: &str) -> String {
        let p = format!("{}/../tests/fixtures/{fixture}", env!("CARGO_MANIFEST_DIR"));
        ok("import_file", self.args(json!({"path": p})))["id"]
            .as_str()
            .unwrap()
            .to_string()
    }
    /// Imports a fixture moved to another hour of the same day: the fixtures all start at 08:00,
    /// and workouts at the same moment are one workout (core same.rs).
    fn import_at(&self, fixture: &str, hour: &str) -> String {
        let src = format!("{}/../tests/fixtures/{fixture}", env!("CARGO_MANIFEST_DIR"));
        let text = std::fs::read_to_string(src)
            .unwrap()
            .replace("2026-01-01T08:", &format!("2026-01-01T{hour}:"));
        let out = std::env::temp_dir().join(format!(
            "waypoint-logbook-{}-{hour}-{fixture}",
            std::process::id()
        ));
        std::fs::write(&out, text).unwrap();
        let id = ok(
            "import_file",
            self.args(json!({"path": out.to_string_lossy()})),
        )["id"]
            .as_str()
            .unwrap()
            .to_string();
        let _ = std::fs::remove_file(out);
        id
    }
    fn get(&self, id: &str) -> Value {
        ok("store_get", self.args(json!({"id": id})))
    }
}

impl Drop for Db {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn manual_entries_are_marked_and_validated() {
    let d = Db::new("manual");
    let yoga = ok("manual_add", d.args(json!({"name": "Morning flow", "sport": 6, "start_ms": FIXTURE_START, "duration_s": 2700, "notes": "  stretch  "})));
    let s = d.get(yoga["id"].as_str().unwrap());
    assert_eq!(s["manual"], true);
    assert_eq!(s["notes"], "stretch");
    assert_eq!(s["sport"], "yoga");
    assert_eq!(s["elapsed_s"], 2700.0);
    assert_eq!(s["moving_s"], 2700.0, "typed duration counts as time");
    assert_eq!(s["distance_source"], "none");
    assert!(s["splits_km"].as_array().unwrap().is_empty());
    assert!(s["records"].as_array().unwrap().is_empty());
    assert!(s["quality"].as_array().unwrap().is_empty());

    let tm = ok("manual_add", d.args(json!({"name": "Treadmill 5k", "sport": 0, "start_ms": FIXTURE_START + 86_400_000, "duration_s": 1800, "distance_m": 5000.0})));
    let t = d.get(tm["id"].as_str().unwrap());
    assert_eq!(t["distance_source"], "manual");
    assert_eq!(t["distance_m"], 5000.0);
    assert!(
        t["records"].as_array().unwrap().is_empty(),
        "no records from typed numbers"
    );

    let bad =
        |extra: Value| {
            err("manual_add", d.args({
        let mut v = json!({"name": "x", "sport": 0, "start_ms": FIXTURE_START, "duration_s": 600});
        for (k, val) in extra.as_object().unwrap() { v[k] = val.clone(); }
        v
    }))
        };
    assert!(bad(json!({"duration_s": 5})).contains("duration"));
    assert!(bad(json!({"distance_m": -3.0})).contains("distance"));
    assert!(bad(json!({"start_ms": 5})).contains("start time"));
    assert!(bad(json!({"name": "   "})).contains("needs a name"));

    let list = ok("store_list", d.args(json!({})));
    assert_eq!(list.as_array().unwrap().len(), 2);
}

#[test]
fn rename_notes_and_sport_can_be_edited() {
    let d = Db::new("edit");
    let id = d.import("run_10k.gpx");
    ok(
        "activity_edit",
        d.args(json!({"id": id, "name": "  Lake run ", "notes": "windy", "sport": 3})),
    );
    let s = d.get(&id);
    assert_eq!(s["name"], "Lake run");
    assert_eq!(s["notes"], "windy");
    assert_eq!(s["sport"], "hike");
    assert!(err("activity_edit", d.args(json!({"id": id, "name": " "}))).contains("needs a name"));
    assert_eq!(
        d.get(&id)["name"],
        "Lake run",
        "a refused edit changes nothing"
    );
}

#[test]
fn trim_previews_then_applies_and_refuses_bad_ranges() {
    let d = Db::new("trim");
    let id = d.import("run_10k.gpx");
    let before = d.get(&id);
    let range =
        json!({"id": id, "start_ms": FIXTURE_START + 600_000, "end_ms": FIXTURE_START + 1_800_000});

    let preview = ok("activity_trim_preview", d.args(range.clone()));
    assert!((preview["elapsed_s"].as_f64().unwrap() - 1200.0).abs() < 1e-6);
    assert!((preview["distance_m"].as_f64().unwrap() - 3636.0).abs() < 60.0);
    assert_eq!(
        d.get(&id)["elapsed_s"],
        before["elapsed_s"],
        "a preview saves nothing"
    );

    ok("activity_trim", d.args(range));
    let after = d.get(&id);
    assert!((after["elapsed_s"].as_f64().unwrap() - 1200.0).abs() < 1e-6);
    assert!(after["distance_m"].as_f64().unwrap() < before["distance_m"].as_f64().unwrap());

    assert!(err("activity_trim", d.args(json!({"id": id, "start_ms": FIXTURE_START + 900_000, "end_ms": FIXTURE_START + 800_000}))).contains("after the start"));
    assert!(err(
        "activity_trim_preview",
        d.args(json!({"id": id, "start_ms": 0, "end_ms": 1}))
    )
    .contains("fewer than two"));
}

#[test]
fn split_keeps_every_sample_and_removes_only_the_original() {
    let d = Db::new("split");
    let id = d.import("run_10k.gpx");
    let total = d.get(&id)["point_count"].as_u64().unwrap();
    let r = ok(
        "activity_split",
        d.args(json!({"id": id, "at_ms": FIXTURE_START + 1_500_000})),
    );
    let ids: Vec<&str> = r["ids"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap())
        .collect();
    assert_eq!(ids.len(), 2);
    let sum: u64 = ids
        .iter()
        .map(|i| d.get(i)["point_count"].as_u64().unwrap())
        .sum();
    assert_eq!(sum, total);
    assert!(err("store_get", d.args(json!({"id": id}))).contains("not found"));
    assert_eq!(d.get(ids[0])["name"], "run_10k (part 1)");
    assert_eq!(
        ok("store_list", d.args(json!({})))
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert!(
        err("activity_split", d.args(json!({"id": ids[0], "at_ms": 5}))).contains("fewer than two")
    );
}

#[test]
fn merge_joins_two_runs_and_refuses_what_makes_no_sense() {
    let d = Db::new("merge");
    let a = d.import("run_10k.gpx"); // 08:00 for 55 min
    let (yoga, _) = (ok("manual_add", d.args(json!({"name": "Yoga", "sport": 6, "start_ms": FIXTURE_START + 7_200_000, "duration_s": 600}))), ());
    let yoga = yoga["id"].as_str().unwrap().to_string();

    // A second run, an hour later: the ride fixture is another sport, so first edit it to be a run.
    let b = d.import("ride_20k.gpx");
    assert!(err("activity_merge", d.args(json!({"a": a, "b": b}))).contains("different sports"));
    ok("activity_edit", d.args(json!({"id": b, "sport": 0})));
    // Both fixtures start at 08:00: they overlap.
    assert!(err("activity_merge", d.args(json!({"a": a, "b": b}))).contains("overlap"));
    assert!(err("activity_merge", d.args(json!({"a": a, "b": a}))).contains("two different"));
    assert!(err("activity_merge", d.args(json!({"a": a, "b": yoga}))).contains("by hand"));

    // Move the second run later by trimming nothing but splitting the first and merging the parts back.
    let parts = ok(
        "activity_split",
        d.args(json!({"id": a, "at_ms": FIXTURE_START + 1_500_000})),
    );
    let (p1, p2) = (
        parts["ids"][0].as_str().unwrap(),
        parts["ids"][1].as_str().unwrap(),
    );
    let merged = ok("activity_merge", d.args(json!({"a": p2, "b": p1}))); // wrong order on purpose
    let m = d.get(merged["id"].as_str().unwrap());
    assert_eq!(m["point_count"], 661);
    assert!(
        (m["distance_m"].as_f64().unwrap() - 10_000.0).abs() < 100.0,
        "nothing lost and the join is not counted twice"
    );
    assert!(err("store_get", d.args(json!({"id": p1}))).contains("not found"));
    assert!(err("store_get", d.args(json!({"id": p2}))).contains("not found"));
}

#[test]
fn logbook_totals_calendar_and_records() {
    let d = Db::new("log");
    let run = d.import("run_10k.gpx"); // Thu 1 Jan 2026 08:00 UTC, 10 km
    d.import_at("ride_20k.gpx", "10"); // same day, a ride
    d.import_at("cheat_teleport.gpx", "12"); // flagged: must not set records
    ok("manual_add", d.args(json!({"name": "Strength", "sport": 5, "start_ms": FIXTURE_START + 86_400_000, "duration_s": 3000})));

    let weeks = ok(
        "log_totals",
        d.args(json!({"period": "week", "offset_s": 0})),
    );
    let weeks = weeks.as_array().unwrap();
    assert_eq!(weeks.len(), 1);
    assert_eq!(weeks[0]["key"], "2026-W01");
    assert_eq!(weeks[0]["count"], 4);

    let runs_only = ok(
        "log_totals",
        d.args(json!({"period": "month", "offset_s": 0, "sport": 0})),
    );
    assert_eq!(runs_only[0]["count"], 2);
    assert!(err(
        "log_totals",
        d.args(json!({"period": "decade", "offset_s": 0}))
    )
    .contains("week, month or year"));

    // 08:00 UTC is 03:00 in UTC-5: still 1 January. At UTC-9 it is 23:00 on 31 December.
    assert_eq!(
        ok(
            "log_totals",
            d.args(json!({"period": "year", "offset_s": -5 * 3600}))
        )[0]["key"],
        "2026"
    );
    let years = ok(
        "log_totals",
        d.args(json!({"period": "year", "offset_s": -9 * 3600})),
    );
    assert!(
        years.as_array().unwrap().iter().any(|y| y["key"] == "2025"),
        "{years}"
    );

    let cal = ok(
        "log_calendar",
        d.args(json!({"year": 2026, "month": 1, "offset_s": 0})),
    );
    assert_eq!(
        cal.as_array()
            .unwrap()
            .iter()
            .map(|c| (c["day"].as_u64().unwrap(), c["count"].as_u64().unwrap()))
            .collect::<Vec<_>>(),
        vec![(1, 3), (2, 1)]
    );
    assert!(err(
        "log_calendar",
        d.args(json!({"year": 2026, "month": 13, "offset_s": 0}))
    )
    .contains("1 to 12"));

    let recs = ok("log_records", d.args(json!({"sport": 0})));
    let recs = recs.as_array().unwrap();
    // The fixture is almost exactly 10 km, so a 10 km record may or may not exist depending on
    // rounding; if it does, it must belong to the clean run.
    if let Some(ten) = recs.iter().find(|r| r["label"] == "10 km") {
        assert_eq!(ten["activity_id"], run.as_str());
    }
    let five = recs
        .iter()
        .find(|r| r["label"] == "5 km")
        .expect("a 5 km record");
    assert_eq!(five["activity_id"], run.as_str());
    assert_eq!(five["kind"], "time");
    assert!(
        recs.iter().all(|r| r["activity_id"] == run.as_str()),
        "the flagged teleport run never sets records"
    );
    assert!(ok("log_records", d.args(json!({"sport": 4})))
        .as_array()
        .unwrap()
        .is_empty());
}

#[test]
fn heart_rate_messages_are_parsed_through_the_interface() {
    let ok_hr = ok("hr_parse", json!({"hex": "0048"}));
    assert_eq!(ok_hr["bpm"], 72);
    assert_eq!(ok_hr["usable"], true);
    let with_rr = ok("hr_parse", json!({"hex": "163c00040002"}));
    assert_eq!(with_rr["bpm"], 60);
    assert_eq!(with_rr["contact"], true);
    assert_eq!(with_rr["rr_ms"], json!([1000.0, 500.0]));
    assert_eq!(
        ok("hr_parse", json!({"hex": "0400"}))["usable"],
        false,
        "bpm 0, contact lost"
    );
    assert_eq!(
        ok("hr_parse", json!({"hex": "0446"}))["usable"],
        false,
        "off the skin"
    );
    assert!(err("hr_parse", json!({"hex": "0"})).contains("even"));
    assert!(err("hr_parse", json!({"hex": "zz"})).contains("not valid hex"));
    assert!(err("hr_parse", json!({"hex": ""})).contains("not a heart rate"));
    assert!(err("hr_parse", json!({"hex": "01"})).contains("not a heart rate"));
}

#[test]
fn a_typed_in_activity_can_change_its_time_length_and_distance_but_a_recording_cannot() {
    let d = Db::new("manual-edit");
    let tm = ok("manual_add", d.args(json!({"name": "Treadmill", "sport": 0, "start_ms": FIXTURE_START, "duration_s": 1800, "distance_m": 5000.0})));
    let id = tm["id"].as_str().unwrap().to_string();
    ok(
        "activity_edit",
        d.args(json!({"id": id, "start_ms": FIXTURE_START + 3_600_000, "duration_s": 2100, "distance_m": 6000.0})),
    );
    let s = d.get(&id);
    assert_eq!(s["start_ms"], FIXTURE_START + 3_600_000);
    assert_eq!(s["elapsed_s"], 2100.0);
    assert_eq!(s["distance_m"], 6000.0);
    assert_eq!(s["manual"], true);
    // A negative distance clears it; a bad length is refused and changes nothing.
    ok(
        "activity_edit",
        d.args(json!({"id": id, "distance_m": -1.0})),
    );
    assert_eq!(d.get(&id)["distance_m"], 0.0);
    assert!(err("activity_edit", d.args(json!({"id": id, "duration_s": 5}))).contains("duration"));
    assert_eq!(d.get(&id)["elapsed_s"], 2100.0);
    // A recording's times come from its samples.
    let run = d.import("run_10k.gpx");
    assert!(err(
        "activity_edit",
        d.args(json!({"id": run, "duration_s": 600}))
    )
    .contains("typed in by hand"));
}

#[test]
fn a_file_for_the_share_sheet_leaves_out_the_privacy_zones_and_the_ends() {
    // Full review 2026-11-17: shared files and Health Connect routes had the whole track.
    let d = Db::new("shared-file");
    let id = d.import("run_10k.gpx");
    let read = |share: bool| {
        let out = d.dir.join(format!("out-{share}.gpx"));
        ok(
            "store_export",
            d.args(
                json!({"id": id, "format": "gpx", "out": out.to_str().unwrap(), "share": share}),
            ),
        );
        waypoint_core::gpx::parse(&std::fs::read_to_string(&out).unwrap())
            .unwrap()
            .points
    };
    let whole = read(false);
    let (first, last) = (whole[0].pos.unwrap(), whole.last().unwrap().pos.unwrap());
    let home = whole[whole.len() / 2].pos.unwrap();
    // The app keeps the zone sealed in the settings, as it saves it.
    let prefs = json!({"privacy.zones": json!([{"id": "z", "lat": home.0, "lon": home.1, "r": 300, "name": ""}]).to_string(), "privacy.ends": "200.0"});
    ok(
        "store_secret_set",
        d.args(json!({"value": prefs.to_string()})),
    );
    let shared = read(true);
    assert!(!shared.is_empty() && shared.len() < whole.len());
    for p in &shared {
        let q = p.pos.unwrap();
        assert!(waypoint_core::stats::haversine_m(q, home) > 300.0);
        assert!(waypoint_core::stats::haversine_m(q, first) > 250.0);
        assert!(waypoint_core::stats::haversine_m(q, last) > 250.0);
    }
    assert_eq!(
        read(false).len(),
        whole.len(),
        "the member's own full export keeps everything"
    );
}
