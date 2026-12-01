//! End-to-end tests through the same JSON interface the phone uses.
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
fn err(method: &str, args: Value) -> String {
    let r = call(method, args);
    r["err"]
        .as_str()
        .unwrap_or_else(|| panic!("{method} should fail: {r}"))
        .to_string()
}

fn dir(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("waypoint-ffi-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn p(d: &std::path::Path, f: &str) -> String {
    d.join(f).to_string_lossy().to_string()
}

const T0: i64 = 1_767_254_400_000;
const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

fn fix(i: i64) -> Value {
    json!({
        "time_ms": T0 + i * 1000,
        "lat": 47.0 + 3.0 * i as f64 / 111_195.0,
        "lon": 8.0,
        "ele": 400.0 + (i % 7) as f64,
        "accuracy": 6.0,
        "hr": 150,
    })
}

#[test]
fn full_recording_lifecycle_through_the_json_interface() {
    let d = dir("life");
    let journal = p(&d, "active.wpj");
    let db = p(&d, "log.db");

    // A fix without a recording is an error, not a crash.
    assert!(err("fix", fix(1)).contains("no recording"));

    ok(
        "start",
        json!({"path": journal, "sport": 0, "start_ms": T0}),
    );
    assert!(err(
        "start",
        json!({"path": journal, "sport": 0, "start_ms": T0})
    )
    .contains("already"));
    for i in 0..300 {
        assert_eq!(ok("fix", fix(i))["outcome"], "recorded");
    }
    // Bad accuracy is reported, not recorded.
    let mut bad = fix(301);
    bad["accuracy"] = json!(300.0);
    assert_eq!(ok("fix", bad)["outcome"], "bad_accuracy");
    let st = ok("status", json!({"now_ms": T0 + 300_000}));
    assert_eq!(st["running"], true);
    assert_eq!(st["status"]["points"], 300);
    assert_eq!(st["status"]["state"], "moving");

    // App killed: in-memory session gone, journal file remains.
    ok("detach", json!({}));
    assert_eq!(ok("status", json!({"now_ms": 0}))["running"], false);
    let info = ok("journal_info", json!({"path": journal}));
    assert_eq!(info["points"], 300);
    assert_eq!(info["dropped_bytes"], 0);
    assert_eq!(info["sport"], 0);

    // Restart and recover.
    let r = ok("resume", json!({"path": journal, "now_ms": T0 + 400_000}));
    assert_eq!(r["status"]["points"], 300);
    for i in 400..500 {
        assert_eq!(ok("fix", fix(i))["outcome"], "recorded");
    }
    ok("lap", json!({"time_ms": T0 + 500_000}));
    ok("pause", json!({"paused": true, "time_ms": T0 + 501_000}));
    assert_eq!(ok("fix", fix(502))["outcome"], "paused");
    ok("pause", json!({"paused": false, "time_ms": T0 + 503_000}));
    ok("finish", json!({}));
    assert!(err("finish", json!({})).contains("no recording"));

    // Analysis.
    let s = ok(
        "analyze_journal",
        json!({"path": journal, "name": "Morning run"}),
    );
    assert_eq!(s["point_count"], 400);
    assert_eq!(s["sport"], "run");
    assert_eq!(s["distance_source"], "gps");
    let dist = s["distance_m"].as_f64().unwrap();
    // 299 s + 99 s of linked movement at 3 m/s; the 100 s crash gap is not bridged.
    assert!((dist - 3.0 * (299.0 + 99.0)).abs() < 5.0, "distance {dist}");

    // Exports open again in our own parsers.
    for fmt in ["gpx", "tcx", "fit"] {
        let out = p(&d, &format!("out.{fmt}"));
        ok(
            "export_journal",
            json!({"path": journal, "format": fmt, "out": out, "name": "x"}),
        );
        // Each into a log of its own: in one log the second and third would be the same
        // workout as the first, and join it (core same.rs).
        let rt = p(&d, &format!("roundtrip-{fmt}.db"));
        let id = ok(
            "import_file",
            json!({"db": rt, "key_hex": KEY, "path": out}),
        );
        let got = ok(
            "store_get",
            json!({"db": rt, "key_hex": KEY, "id": id["id"]}),
        );
        assert_eq!(got["point_count"], 400, "{fmt}");
    }
    let e = err(
        "export_journal",
        json!({"path": journal, "format": "doc", "out": "x"}),
    );
    assert!(e.contains("unknown format"));

    // Save to the encrypted store, list, get, export, delete.
    let saved = ok(
        "store_save_journal",
        json!({"db": db, "key_hex": KEY, "journal": journal, "name": "Morning run"}),
    );
    let id = saved["id"].as_str().unwrap().to_string();
    let list = ok("store_list", json!({"db": db, "key_hex": KEY}));
    let list = list.as_array().unwrap();
    assert_eq!(list.len(), 1);
    assert!(
        list.iter()
            .all(|i| i["summary"]["track"].as_array().unwrap().len() <= 80),
        "the list carries only a thin track"
    );
    assert!(
        list.iter().all(|i| i["summary"]["charts"]["elapsed_s"]
            .as_array()
            .is_none_or(|c| c.is_empty())),
        "the list carries no charts"
    );
    assert!(list.iter().any(|i| i["id"] == id.as_str()));
    let got = ok("store_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert_eq!(got["name"], "Morning run");
    assert!(!got["track"].as_array().unwrap().is_empty());
    ok("store_delete", json!({"db": db, "key_hex": KEY, "id": id}));
    assert!(err("store_get", json!({"db": db, "key_hex": KEY, "id": id})).contains("not found"));

    // The database file holds no readable name.
    let raw = std::fs::read(&db).unwrap();
    assert!(!String::from_utf8_lossy(&raw).contains("Morning run"));
    std::fs::remove_dir_all(d).ok();
}

#[test]
fn errors_are_reported_cleanly() {
    let v = serde_json::from_str::<Value>(&dispatch("version", "{}")).unwrap();
    assert!(v["ok"]["core"].is_string());
    assert!(err("nope", json!({})).contains("unknown method"));
    assert!(dispatch("start", "this is not json").contains("not valid JSON"));
    assert!(err("analyze_journal", json!({})).contains("missing"));
    assert!(err("analyze_journal", json!({"path": "/no/such/file"})).len() > 3);

    let d = dir("errs");
    let db = p(&d, "log.db");
    assert!(err("store_list", json!({"db": db, "key_hex": "abcd"})).contains("64 hex"));
    assert!(err("store_list", json!({"db": db, "key_hex": "zz".repeat(32)})).contains("not hex"));
    ok("store_list", json!({"db": db, "key_hex": KEY}));
    let other = "11".repeat(32);
    assert!(err("store_list", json!({"db": db, "key_hex": other})).contains("wrong key"));
    let e = err(
        "store_get",
        json!({"db": db, "key_hex": KEY, "id": "short"}),
    );
    assert!(e.contains("bad activity id"));

    // Import rejects unknown types and empty files without panicking.
    let junk = p(&d, "a.txt");
    std::fs::write(&junk, "hello").unwrap();
    assert!(err(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": junk})
    )
    .contains("unsupported"));
    let empty_gpx = p(&d, "e.gpx");
    std::fs::write(&empty_gpx, "<gpx></gpx>").unwrap();
    let e = err(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": empty_gpx}),
    );
    assert!(e.contains("no recorded samples"));
    let bad_fit = p(&d, "b.fit");
    std::fs::write(&bad_fit, b"garbage").unwrap();
    assert!(
        err(
            "import_file",
            json!({"db": db, "key_hex": KEY, "path": bad_fit})
        )
        .len()
            > 3
    );
    std::fs::remove_dir_all(d).ok();
}

#[test]
fn imports_the_run_fixture_and_flags_cheats() {
    let d = dir("fixtures");
    let db = p(&d, "log.db");
    let fx = |n: &str| format!("{}/../tests/fixtures/{n}", env!("CARGO_MANIFEST_DIR"));
    let run = ok(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": fx("run_10k.gpx")}),
    );
    let s = ok(
        "store_get",
        json!({"db": db, "key_hex": KEY, "id": run["id"]}),
    );
    assert!((s["distance_m"].as_f64().unwrap() - 10_000.0).abs() < 100.0);
    assert!(s["quality"].as_array().unwrap().is_empty());
    assert!(s["records"]
        .as_array()
        .unwrap()
        .iter()
        .any(|r| r["label"] == "10 km"));
    let cheat = ok(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": fx("cheat_teleport.gpx")}),
    );
    let c = ok(
        "store_get",
        json!({"db": db, "key_hex": KEY, "id": cheat["id"]}),
    );
    assert!(c["quality"]
        .as_array()
        .unwrap()
        .iter()
        .any(|q| q == "gps_jump"));
    assert!(c["records"].as_array().unwrap().is_empty());
    std::fs::remove_dir_all(d).ok();
}

/// A GPX of `loops` circuits of a 300 m square at 3 m/s, or a straight run when `loops` is 0.
fn square_gpx(loops: usize) -> String {
    let mut out = String::from(
        "<?xml version=\"1.0\"?><gpx version=\"1.1\" creator=\"t\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk><type>running</type><trkseg>",
    );
    let k = 111_195.0_f64;
    let c = (48.6_f64).to_radians().cos();
    let side = 300.0;
    let total_m = if loops == 0 {
        3000.0
    } else {
        4.0 * side * loops as f64 + 20.0
    };
    let mut s = 0.0;
    let mut t = 0;
    while s <= total_m {
        let (e, n) = if loops == 0 {
            (0.0, s)
        } else {
            let u = s % (4.0 * side);
            match (u / side) as usize {
                0 => (u, 0.0),
                1 => (side, u - side),
                2 => (side - (u - 2.0 * side), side),
                _ => (0.0, side - (u - 3.0 * side)),
            }
        };
        let secs = t * 5;
        out.push_str(&format!(
            "<trkpt lat=\"{:.6}\" lon=\"{:.6}\"><time>2026-01-01T{:02}:{:02}:{:02}Z</time></trkpt>",
            48.6 + n / k,
            2.02 + e / (k * c),
            8 + secs / 3600,
            secs / 60 % 60,
            secs % 60
        ));
        s += 15.0;
        t += 1;
    }
    out.push_str("</trkseg></trk></gpx>");
    out
}

#[test]
fn laps_appear_only_when_the_track_is_a_loop_course() {
    let d = dir("laps");
    let db = p(&d, "log.db");
    for (name, loops, expect) in [("loop.gpx", 3usize, 3usize), ("straight.gpx", 0, 0)] {
        std::fs::write(d.join(name), square_gpx(loops)).unwrap();
        let imp = ok(
            "import_file",
            json!({"db": db, "key_hex": KEY, "path": p(&d, name)}),
        );
        let s = ok(
            "store_get",
            json!({"db": db, "key_hex": KEY, "id": imp["id"]}),
        );
        let laps = s["laps"].as_array().expect("laps field");
        let complete = laps.iter().filter(|l| l["complete"] == true).count();
        assert_eq!(complete, expect, "{name}: {laps:?}");
        if expect > 0 {
            for l in laps.iter().filter(|l| l["complete"] == true) {
                assert!((l["distance_m"].as_f64().unwrap() - 1200.0).abs() < 60.0);
            }
        }
    }
}
