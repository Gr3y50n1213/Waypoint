//! Route features through the same JSON interface the phone uses.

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

fn dir(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("waypoint-routes-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn line(n: usize, step_m: f64) -> Vec<Value> {
    (0..n)
        .map(|i| json!([47.0 + step_m * i as f64 / 111_195.0, 8.0]))
        .collect()
}

#[test]
fn draw_save_list_get_export_delete() {
    let d = dir("life");
    let db = d.join("log.db").to_string_lossy().to_string();
    let saved = ok(
        "route_save",
        json!({"db": db, "key_hex": KEY, "name": "Lake loop", "sport": 0, "now_ms": 1000, "points": line(501, 10.0)}),
    );
    let id = saved["id"].as_str().unwrap().to_string();
    ok(
        "route_save",
        json!({"db": db, "key_hex": KEY, "name": "Newer ride", "sport": 1, "now_ms": 2000, "points": line(300, 50.0)}),
    );

    let list = ok("route_list", json!({"db": db, "key_hex": KEY}));
    let list = list.as_array().unwrap();
    assert_eq!(list.len(), 2);
    assert_eq!(list[0]["summary"]["name"], "Newer ride", "newest first");
    let first = &list[1]["summary"];
    assert_eq!(first["name"], "Lake loop");
    assert!((first["distance_m"].as_f64().unwrap() - 5000.0).abs() < 5.0);
    assert_eq!(first["difficulty"], "moderate");
    assert!(first["ascent_m"].is_null(), "drawn route has no elevation");
    assert!(first["shape"].as_array().unwrap().len() <= 80);
    assert_eq!(first["source"], "drawn");

    let got = ok("route_get", json!({"db": db, "key_hex": KEY, "id": id}));
    assert_eq!(got["points"].as_array().unwrap().len(), 501);

    let out = d.join("lake.gpx").to_string_lossy().to_string();
    ok(
        "route_export",
        json!({"db": db, "key_hex": KEY, "id": id, "out": out}),
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("<rte><name>Lake loop</name>"));
    assert_eq!(text.matches("<rtept").count(), 501);

    // The exported file can be imported again, as an imported route.
    let re = ok(
        "route_import",
        json!({"db": db, "key_hex": KEY, "path": out, "now_ms": 3000}),
    );
    let again = ok(
        "route_get",
        json!({"db": db, "key_hex": KEY, "id": re["id"]}),
    );
    assert_eq!(again["summary"]["source"], "imported");
    assert_eq!(again["summary"]["name"], "Lake loop");
    assert!((again["summary"]["distance_m"].as_f64().unwrap() - 5000.0).abs() < 10.0);

    ok("route_delete", json!({"db": db, "key_hex": KEY, "id": id}));
    assert!(err("route_get", json!({"db": db, "key_hex": KEY, "id": id})).contains("not found"));
    let raw = std::fs::read(&db).unwrap();
    assert!(
        !String::from_utf8_lossy(&raw).contains("Newer ride"),
        "names are encrypted on disk"
    );
    std::fs::remove_dir_all(d).ok();
}

#[test]
fn bad_routes_are_refused_with_plain_messages() {
    let d = dir("bad");
    let db = d.join("log.db").to_string_lossy().to_string();
    let base = |points: Value, name: &str| json!({"db": db, "key_hex": KEY, "name": name, "sport": 0, "now_ms": 1, "points": points});
    assert!(err("route_save", base(json!([[47.0, 8.0]]), "x")).contains("at least two points"));
    assert!(
        err("route_save", base(json!([[47.0, 8.0], [95.0, 8.0]]), "x")).contains("out of range")
    );
    assert!(
        err("route_save", base(json!([[47.0, 8.0], ["a", 8.0]]), "x")).contains("bad latitude")
    );
    assert!(
        err("route_save", base(json!([[47.0, 8.0], [47.1, 8.0]]), "  ")).contains("needs a name")
    );
    assert!(err(
        "route_save",
        json!({"db": db, "key_hex": KEY, "name": "x", "sport": 0, "now_ms": 1})
    )
    .contains("points"));

    let txt = d.join("r.txt");
    std::fs::write(&txt, "hi").unwrap();
    assert!(err(
        "route_import",
        json!({"db": db, "key_hex": KEY, "path": txt.to_string_lossy(), "now_ms": 1})
    )
    .contains(".gpx"));
    let empty = d.join("e.gpx");
    std::fs::write(&empty, "<gpx></gpx>").unwrap();
    assert!(err(
        "route_import",
        json!({"db": db, "key_hex": KEY, "path": empty.to_string_lossy(), "now_ms": 1})
    )
    .contains("no route or track points"));
    std::fs::remove_dir_all(d).ok();
}

#[test]
fn a_route_can_be_made_from_a_saved_activity() {
    let d = dir("fromact");
    let db = d.join("log.db").to_string_lossy().to_string();
    let fixture = format!(
        "{}/../tests/fixtures/run_10k.gpx",
        env!("CARGO_MANIFEST_DIR")
    );
    let act = ok(
        "import_file",
        json!({"db": db, "key_hex": KEY, "path": fixture}),
    );
    let r = ok(
        "route_from_activity",
        json!({"db": db, "key_hex": KEY, "id": act["id"], "name": "My usual 10k", "now_ms": 5}),
    );
    let got = ok(
        "route_get",
        json!({"db": db, "key_hex": KEY, "id": r["id"]}),
    );
    let s = &got["summary"];
    assert_eq!(s["source"], "from_activity");
    assert_eq!(s["sport"], "run");
    assert!((s["distance_m"].as_f64().unwrap() - 10_000.0).abs() < 120.0);
    // Effort is about 10 km plus a little climb: moderate (under 12), by the documented formula.
    assert_eq!(s["difficulty"], "moderate");
    assert!(
        s["ascent_m"].as_f64().is_some(),
        "the fixture has elevation, so a climb figure exists"
    );
    assert!(
        got["points"].as_array().unwrap().len() < 800,
        "thinned to a manageable size"
    );
    std::fs::remove_dir_all(d).ok();
}
