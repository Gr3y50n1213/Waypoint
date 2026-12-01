//! ADR 0032 through the bridge: the places list, the circles the app and files use, deleting,
//! the move of the zones the app kept in its settings, and the backup. The bridge keeps whether
//! the list has been pulled per process, so the steps that depend on it run in one test.

use serde_json::{json, Value};
use waypoint_core::stats::haversine_m;
use waypoint_core::store::{Store, PLACES_ID};
use waypoint_core::sync::Kind;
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

struct Db {
    dir: std::path::PathBuf,
    db: String,
}

impl Db {
    fn new(name: &str) -> Self {
        let dir =
            std::env::temp_dir().join(format!("waypoint-places-{}-{name}", std::process::id()));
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
    fn store(&self) -> Store {
        let mut k = [0u8; 32];
        for (i, b) in k.iter_mut().enumerate() {
            *b = u8::from_str_radix(&KEY[2 * i..2 * i + 2], 16).unwrap();
        }
        Store::open(
            std::path::Path::new(&self.db),
            waypoint_core::crypto::SecretKey::from_bytes(k),
        )
        .unwrap()
    }
    fn ends(&self, id: &str) -> ((f64, f64), (f64, f64)) {
        let out = self.dir.join("whole.gpx");
        ok(
            "store_export",
            self.args(json!({"id": id, "format": "gpx", "out": out.to_str().unwrap()})),
        );
        let pts = waypoint_core::gpx::parse(&std::fs::read_to_string(&out).unwrap())
            .unwrap()
            .points;
        (pts[0].pos.unwrap(), pts.last().unwrap().pos.unwrap())
    }
    fn circles(&self, item: &str, start: (f64, f64), finish: (f64, f64)) -> Value {
        ok(
            "places_circles",
            self.args(
                json!({"item": item, "start": [start.0, start.1], "finish": [finish.0, finish.1]}),
            ),
        )
    }
}

impl Drop for Db {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn the_places_list_from_zones_to_pins_to_backup() {
    let d = Db::new("flow");
    let id = d.import("run_10k.gpx");
    let (first, last) = d.ends(&id);

    // The zones the app kept in its settings come in once, with their ids and centres.
    let prefs = json!({"privacy.zones": json!([{"id": "z1", "lat": 48.70, "lon": 2.10, "r": 300, "name": "Work"}]).to_string(), "privacy.ends": "200.0"});
    ok(
        "store_secret_set",
        d.args(json!({"value": prefs.to_string()})),
    );
    let list = ok("places_list", d.args(json!({})));
    assert_eq!(list["zones"][0]["id"], "z1");
    assert_eq!(list["zones"][0]["lat"], 48.70);
    assert_eq!(list["hide_m"], 200.0);
    ok("places_list", d.args(json!({})));
    assert_eq!(
        ok("places_list", d.args(json!({})))["zones"]
            .as_array()
            .unwrap()
            .len(),
        1
    );

    // Before the pull: an area is made, but provisional, and nothing goes into the backup yet.
    let c = d.circles(&id, first, last);
    let areas = ok("places_list", d.args(json!({})))["areas"]
        .as_array()
        .unwrap()
        .len();
    assert!(areas >= 1);
    let backup = d.store().plain_of(Kind::Places, &PLACES_ID).unwrap();
    assert!(
        !String::from_utf8(backup).unwrap().contains("area"),
        "provisional stays here"
    );

    // Every end lies inside its circle with the margin (0.7 of the hide distance).
    let circles = c["circles"].as_array().unwrap();
    for p in [first, last] {
        assert!(
            circles.iter().any(|k| {
                let r = k["r"].as_f64().unwrap();
                r - haversine_m((k["lat"].as_f64().unwrap(), k["lon"].as_f64().unwrap()), p)
                    >= 140.0 - 1e-6
            }),
            "an end not covered"
        );
    }

    // After the pull the provisional area becomes an ordinary one, and the next use pins.
    ok("places_pulled", d.args(json!({})));
    let again = d.circles(&id, first, last);
    assert_eq!(
        again["places"], c["places"],
        "the same place after settling"
    );
    let backup = String::from_utf8(d.store().plain_of(Kind::Places, &PLACES_ID).unwrap()).unwrap();
    assert!(backup.contains("area") && backup.contains(&format!("{id}|e")));

    // A file for the share sheet is kept out of those circles, at the larger size for files.
    let out = d.dir.join("shared.gpx");
    ok(
        "store_export",
        d.args(json!({"id": id, "format": "gpx", "out": out.to_str().unwrap(), "share": true})),
    );
    let shared = waypoint_core::gpx::parse(&std::fs::read_to_string(&out).unwrap())
        .unwrap()
        .points;
    for p in &shared {
        let q = p.pos.unwrap();
        for k in circles {
            let centre = (k["lat"].as_f64().unwrap(), k["lon"].as_f64().unwrap());
            assert!(haversine_m(q, centre) > k["r"].as_f64().unwrap());
        }
    }

    // The backup: with health backup off the places list stays on the phone; on, it goes up,
    // and again with every run that sends an activity even when it has not changed.
    let pending = |health: bool| ok("sync_pending", d.args(json!({"health": health})));
    let has_places = |v: &Value| {
        v["uploads"]
            .as_array()
            .unwrap()
            .iter()
            .any(|u| u["kind"] == "places")
    };
    assert!(!has_places(&pending(false)));
    assert!(has_places(&pending(true)));
    let s = d.store();
    let hash: String =
        waypoint_core::sync::fingerprint(&s.plain_of(Kind::Places, &PLACES_ID).unwrap())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
    ok(
        "sync_uploaded",
        d.args(json!({"kind": "places", "id": PLACES_ID.to_string(), "seq": 1, "hash": hash, "counter": 1})),
    );
    assert!(has_places(&pending(true)), "goes with the unsent activity");
    let aid = waypoint_core::store::ActivityId::from_hex(&id).unwrap();
    let ahash: String =
        waypoint_core::sync::fingerprint(&s.plain_of(Kind::Activity, &aid).unwrap())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
    ok(
        "sync_uploaded",
        d.args(json!({"kind": "activity", "id": id, "seq": 1, "hash": ahash, "counter": 1})),
    );
    assert!(
        !has_places(&pending(true)),
        "unchanged, and no activity going up"
    );

    // Deleting the activity removes its pins, and the area nothing else uses.
    ok("store_delete", d.args(json!({"id": id})));
    let list = ok("places_list", d.args(json!({})));
    assert!(list["areas"].as_array().unwrap().is_empty());
    assert_eq!(list["zones"].as_array().unwrap().len(), 1, "zones stay");

    // Review M3: signing in to an account counts as not pulled, even the first time on this
    // phone, so an area made before that account's list arrives stays provisional (its other
    // phones may already have one there).
    ok("sync_begin", d.args(json!({"account_id": "acc-first"})));
    let id2 = d.import("run_10k.gpx");
    let (f2, l2) = d.ends(&id2);
    d.circles(&id2, f2, l2);
    let backup = String::from_utf8(d.store().plain_of(Kind::Places, &PLACES_ID).unwrap()).unwrap();
    assert!(
        !backup.contains("area"),
        "provisional until this account's list is pulled"
    );
    ok("places_pulled", d.args(json!({})));
    d.circles(&id2, f2, l2);
    let backup = String::from_utf8(d.store().plain_of(Kind::Places, &PLACES_ID).unwrap()).unwrap();
    assert!(backup.contains("area"), "settled once pulled for it");
}

#[test]
fn zones_are_added_changed_and_removed_through_the_bridge() {
    let d = Db::new("zones");
    let z = ok(
        "places_add_zone",
        d.args(json!({"pin": [48.6059, 2.0167], "r": 400.0, "name": "Home"})),
    )["id"]
        .as_str()
        .unwrap()
        .to_string();
    let list = ok("places_list", d.args(json!({})));
    let saved = &list["zones"][0];
    assert_eq!(saved["id"], z.as_str());
    assert!(
        haversine_m(
            (
                saved["lat"].as_f64().unwrap(),
                saved["lon"].as_f64().unwrap()
            ),
            (48.6059, 2.0167)
        ) <= 100.0 + 1e-6,
        "moved at most a quarter of the radius"
    );
    ok(
        "places_update_zone",
        d.args(json!({"id": z, "r": 600.0, "name": "Home"})),
    );
    assert_eq!(ok("places_list", d.args(json!({})))["zones"][0]["r"], 600.0);
    ok("places_remove_zone", d.args(json!({"id": z})));
    let list = ok("places_list", d.args(json!({})));
    assert!(list["zones"].as_array().unwrap().is_empty());
    assert!(
        list["areas"].as_array().unwrap().is_empty(),
        "nothing was pinned to it"
    );
    assert!(err("places_forget", d.args(json!({"id": z}))).contains("places_not_found"));
    assert!(err(
        "places_add_zone",
        d.args(json!({"pin": [91.0, 0.0], "r": 400.0}))
    )
    .contains("out_of_range"));
}

#[test]
fn a_list_that_does_not_read_shares_nothing() {
    let d = Db::new("unreadable");
    let id = d.import("run_10k.gpx");
    d.store().set_sealed_note("places", b"{damaged").unwrap();
    let out = d.dir.join("shared.gpx");
    let e = err(
        "store_export",
        d.args(json!({"id": id, "format": "gpx", "out": out.to_str().unwrap(), "share": true})),
    );
    assert!(e.contains("places_unreadable"), "{e}");
    assert!(!out.exists(), "no file written");
    assert!(err(
        "places_circles",
        d.args(json!({"item": "x", "start": [48.6, 2.1], "finish": [48.6, 2.1]}))
    )
    .contains("places_unreadable"));
}

#[test]
fn old_zones_move_once_and_then_leave_the_settings() {
    // Review L5: settings that do not read stop the move rather than mark it done with no zones.
    let d = Db::new("move");
    ok("store_secret_set", d.args(json!({"value": "{damaged"})));
    assert!(err("places_list", d.args(json!({}))).contains("prefs_unreadable"));
    let zones = json!([{"id": "z1", "lat": 48.70, "lon": 2.10, "r": 300, "name": "Work"}]);
    let prefs = json!({"privacy.zones": zones.to_string(), "units": "km"});
    ok(
        "store_secret_set",
        d.args(json!({"value": prefs.to_string()})),
    );
    assert_eq!(ok("places_list", d.args(json!({})))["zones"][0]["id"], "z1");
    // Review L6: once moved, the old copy goes from the settings, and stays gone when the app
    // writes back a map it read before.
    let kept = |d: &Db| -> Value {
        let v = ok("store_secret_get", d.args(json!({})));
        serde_json::from_str(v["value"].as_str().unwrap()).unwrap()
    };
    assert!(kept(&d).get("privacy.zones").is_none());
    assert_eq!(kept(&d)["units"], "km", "the rest stays");
    ok(
        "store_secret_set",
        d.args(json!({"value": prefs.to_string()})),
    );
    assert!(kept(&d).get("privacy.zones").is_none());
    assert_eq!(
        ok("places_list", d.args(json!({})))["zones"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn bad_input_is_refused() {
    let d = Db::new("bad-input");
    for args in [
        json!({"item": "", "start": [48.6, 2.1], "finish": [48.6, 2.1]}),
        json!({"item": "a|e", "start": [48.6, 2.1], "finish": [48.6, 2.1]}),
        json!({"item": "a", "start": [48.6], "finish": [48.6, 2.1]}),
        json!({"item": "a", "start": [f64::MAX, 2.1], "finish": [48.6, 2.1]}),
        json!({"item": "a", "start": [48.6, 2.1], "finish": [48.6, 2.1], "use": "public"}),
        json!({"item": "a", "start": [48.6, 2.1], "finish": [48.6, 2.1], "use": "other"}),
    ] {
        err("places_circles", d.args(args));
    }
}

#[test]
fn the_draw_stamp_follows_where_the_circles_are_and_shows_none_of_it() {
    // Review of a380b70 (1): a zone moved to another spot at the same size changed no stamp, so
    // a map picture drawn before it still went out. The stamp now follows every circle's place,
    // the places chosen and the route's ends, and holds no coordinate. Simulated Paris.
    let d = Db::new("stamp");
    let (start, finish) = ((48.6059, 2.0167), (48.6258, 2.0167));
    let stamp = |d: &Db| {
        d.circles("act-stamp", start, finish)["stamp"]
            .as_str()
            .unwrap()
            .to_string()
    };
    let away = ok(
        "places_add_zone",
        d.args(json!({"pin": [48.7, 2.2], "r": 400.0, "name": ""})),
    )["id"]
        .as_str()
        .unwrap()
        .to_string();
    let first = stamp(&d);
    assert!(first.starts_with("v4|") && !first.contains("48.") && !first.contains("2.0"));
    assert_eq!(stamp(&d), first, "the same circles give the same stamp");
    ok("places_remove_zone", d.args(json!({"id": away})));
    ok(
        "places_add_zone",
        d.args(json!({"pin": [48.615, 2.0167], "r": 400.0, "name": ""})),
    );
    assert_ne!(stamp(&d), first, "a zone at the same size elsewhere");
    // A trimmed route (other ends) is another stamp too.
    let other = d.circles("act-stamp", start, (48.62, 2.0167))["stamp"]
        .as_str()
        .unwrap()
        .to_string();
    assert_ne!(other, stamp(&d));
}

fn route_points(d: &Db, route: &str) -> Vec<(f64, f64)> {
    ok("route_get", d.args(json!({"id": route})))["points"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| (p[0].as_f64().unwrap(), p[1].as_f64().unwrap()))
        .collect()
}

/// The points of the route file the app would share.
fn route_file(d: &Db, route: &str, name: &str) -> Vec<(f64, f64)> {
    let out = d.dir.join(name);
    ok(
        "route_export",
        d.args(json!({"id": route, "out": out.to_str().unwrap()})),
    );
    waypoint_core::gpx::parse(&std::fs::read_to_string(&out).unwrap())
        .unwrap()
        .points
        .iter()
        .map(|p| p.pos.unwrap())
        .collect()
}

#[test]
fn a_route_file_from_a_recording_or_a_file_hides_its_ends() {
    // Review 2026-12-01: "Share route file" wrote every point, the start and end included.
    let d = Db::new("route-file");
    let act = d.import("run_10k.gpx");
    let made = ok(
        "route_from_activity",
        d.args(json!({"id": act, "name": "My loop", "now_ms": 1})),
    );
    let fixture = format!(
        "{}/../tests/fixtures/run_10k.gpx",
        env!("CARGO_MANIFEST_DIR")
    );
    let read = ok(
        "route_import",
        d.args(json!({"path": fixture, "now_ms": 2})),
    );
    for route in [made, read] {
        let route = route["id"].as_str().unwrap();
        let whole = route_points(&d, route);
        let (first, last) = (whole[0], *whole.last().unwrap());
        let shared = route_file(&d, route, "route.gpx");
        assert!(!shared.is_empty() && shared.len() < whole.len());
        for p in &shared {
            assert!(
                haversine_m(*p, first) > 140.0 && haversine_m(*p, last) > 140.0,
                "near an end"
            );
        }
        let ends = d.args(json!({
            "item": route, "start": [first.0, first.1], "finish": [last.0, last.1], "use": "file"
        }));
        for k in ok("places_circles", ends)["circles"].as_array().unwrap() {
            let centre = (k["lat"].as_f64().unwrap(), k["lon"].as_f64().unwrap());
            let r = k["r"].as_f64().unwrap();
            assert!(shared.iter().all(|p| haversine_m(*p, centre) > r));
        }
    }
}

#[test]
fn a_drawn_route_file_keeps_clear_of_zones_and_an_unreadable_list_writes_nothing() {
    let d = Db::new("route-zones");
    // Simulated Paris: due north, a point every ~11 m for ~5.5 km.
    let line: Vec<Value> = (0..501i32)
        .map(|i| json!([48.6059 + f64::from(i) * 1e-4, 2.0167]))
        .collect();
    let route = ok(
        "route_save",
        d.args(json!({"name": "North", "sport": 0, "now_ms": 1, "points": line})),
    )["id"]
        .as_str()
        .unwrap()
        .to_string();
    let areas = |d: &Db| {
        ok("places_list", d.args(json!({})))["areas"]
            .as_array()
            .unwrap()
            .len()
    };
    // With no zone a drawn route goes out as drawn, and no area is made for it.
    assert_eq!(route_file(&d, &route, "plain.gpx").len(), 501);
    assert_eq!(areas(&d), 0);

    // A zone at its start, and one half way.
    let home = (48.6059, 2.0167);
    for pin in [home, (48.6309, 2.0167)] {
        ok(
            "places_add_zone",
            d.args(json!({"pin": [pin.0, pin.1], "r": 300.0, "name": ""})),
        );
    }
    let shared = route_file(&d, &route, "zoned.gpx");
    let text = std::fs::read_to_string(d.dir.join("zoned.gpx")).unwrap();
    assert_eq!(text.matches("<rte>").count(), 2, "no line across a zone");
    let list = ok("places_list", d.args(json!({})));
    for z in list["zones"].as_array().unwrap() {
        let centre = (z["lat"].as_f64().unwrap(), z["lon"].as_f64().unwrap());
        // The zone the route starts in is cut at the larger size for an end in a file.
        let r = if haversine_m(centre, home) < 300.0 {
            600.0
        } else {
            300.0
        };
        assert!(shared.iter().all(|p| haversine_m(*p, centre) > r));
    }
    // The far end is in no zone: drawn, it stays.
    assert!(haversine_m(*shared.last().unwrap(), (48.6559, 2.0167)) < 1.0);
    assert_eq!(areas(&d), 0);

    d.store().set_sealed_note("places", b"{damaged").unwrap();
    let out = d.dir.join("none.gpx");
    let e = err(
        "route_export",
        d.args(json!({"id": route, "out": out.to_str().unwrap()})),
    );
    assert!(e.contains("places_unreadable"), "{e}");
    assert!(!out.exists(), "no file written");
}
