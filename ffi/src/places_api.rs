//! The places list for the app (ADR 0032): the privacy zones and the automatic start areas, and
//! the circles that hide each end of what the app shows or shares. The list itself is kept and
//! merged in the core (`core/src/places`, `core/src/store_places.rs`); nothing here is logged.

use crate::api::open_store;
use serde_json::{json, Value};
use std::sync::Mutex;
use waypoint_core::places::{Chosen, Circle, Place, PlaceError, Places, Shape, Use};
use waypoint_core::store::{Store, StoreError};
use waypoint_core::sync::Kind;

type R = Result<Value, String>;

fn e(err: impl std::fmt::Display) -> String {
    err.to_string()
}

/// The account whose list has been pulled since the app started (`Some(None)`: signed out, so
/// nothing to pull). Until the list of the account this phone now syncs for has been pulled, new
/// areas are provisional and nothing is pinned (review M3: an account signed in for the first
/// time here counts as not pulled too).
static PULLED: Mutex<Option<Option<String>>> = Mutex::new(None);

fn pulled_lock() -> std::sync::MutexGuard<'static, Option<Option<String>>> {
    PULLED.lock().unwrap_or_else(|p| p.into_inner())
}

/// Another account signed in: its list has not been pulled yet.
pub(crate) fn not_pulled() {
    *pulled_lock() = None;
}

/// The account this phone syncs for now (none: signed out or never synced).
fn sync_account(store: &Store) -> Result<Option<String>, String> {
    Ok(store
        .note("sync_account")
        .map_err(e)?
        .filter(|a| !a.is_empty()))
}

fn is_pulled(store: &Store) -> Result<bool, String> {
    let now = sync_account(store)?;
    Ok(pulled_lock().as_ref() == Some(&now))
}

/// The sealed settings map, where the app keeps how far the ends are hidden.
const SECRET_PREFS: &str = "prefs";
/// Set once the zones the app kept in its settings are in the places list.
const ZONES_MOVED: &str = "places_zones_moved";
/// Where the app kept the zones before the places list.
const ZONES_PREF: &str = "privacy.zones";

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

/// The sealed settings; settings that do not read are an error, not empty (review L5), so the
/// zones in them are never taken as none.
fn prefs(store: &Store) -> Result<serde_json::Map<String, Value>, String> {
    match store.sealed_note(SECRET_PREFS).map_err(e)? {
        None => Ok(Default::default()),
        Some(b) => serde_json::from_slice(&b).map_err(|_| "prefs_unreadable".to_string()),
    }
}

/// The settings the app writes, without the zones once they are in the places list (review
/// L6): the app writes back the whole map it read, which may still hold the old copy.
pub(crate) fn without_moved_zones(store: &Store, value: &str) -> Result<String, String> {
    if store.note(ZONES_MOVED).map_err(e)?.as_deref() != Some("1") {
        return Ok(value.to_string());
    }
    match serde_json::from_str::<serde_json::Map<String, Value>>(value) {
        Ok(mut m) if m.contains_key(ZONES_PREF) => {
            m.remove(ZONES_PREF);
            Ok(Value::Object(m).to_string())
        }
        _ => Ok(value.to_string()),
    }
}

/// How far the start and end are hidden, as the person set it (200 m when not set).
pub(crate) fn hide_m(store: &Store) -> Result<f64, String> {
    let p = prefs(store)?;
    Ok(waypoint_core::shared_track::hide_distance(
        p.get("privacy.ends").and_then(Value::as_str),
    ))
}

fn place_err(err: PlaceError) -> String {
    match err {
        PlaceError::OutOfRange => "places_out_of_range",
        PlaceError::NotCovered => "places_not_covered",
        PlaceError::Full => "places_full",
        PlaceError::NotFound => "places_not_found",
    }
    .to_string()
}

/// Changes the list in one transaction; an unreadable list is an error (fail closed).
fn update<T>(
    store: &Store,
    f: impl FnOnce(&mut Places) -> Result<T, PlaceError>,
) -> Result<T, String> {
    match store.update_places(f) {
        Ok(r) => r.map_err(place_err),
        Err(StoreError::Decode) => Err("places_unreadable".into()),
        Err(err) => Err(e(err)),
    }
}

/// The zones the app kept in its sealed settings before the places list come in once, with
/// their ids and saved centres. A zone that does not read stops the move (fail closed), so it
/// is tried again next time rather than lost.
pub(crate) fn move_zones(store: &Store) -> Result<(), String> {
    if store.note(ZONES_MOVED).map_err(e)?.as_deref() == Some("1") {
        return Ok(());
    }
    let mut p = prefs(store)?;
    let zones: Vec<Value> = match p.get(ZONES_PREF).and_then(Value::as_str) {
        Some(raw) => serde_json::from_str(raw).map_err(|_| "places_unreadable".to_string())?,
        None => Vec::new(),
    };
    let now = now_ms();
    update(store, |list| {
        for z in &zones {
            let f = |k: &str| z.get(k).and_then(Value::as_f64);
            let (Some(id), Some(lat), Some(lon), Some(r)) = (
                z.get("id").and_then(Value::as_str),
                f("lat"),
                f("lon"),
                f("r"),
            ) else {
                return Err(PlaceError::OutOfRange);
            };
            let name = z.get("name").and_then(Value::as_str).unwrap_or("");
            list.import_zone(id, (lat, lon), r, name, now)?;
        }
        Ok(())
    })?;
    // The old copy leaves the settings (review L6), read and written in one exclusive
    // transaction: a setting the app saves at this moment is not lost (ADR 0032 follow-up).
    if p.remove(ZONES_PREF).is_some() {
        store
            .update_sealed_note(SECRET_PREFS, |now| {
                let mut m: serde_json::Map<String, Value> = now
                    .and_then(|b| serde_json::from_slice(b).ok())
                    .unwrap_or_default();
                if m.remove(ZONES_PREF).is_none() {
                    return Ok((None, ()));
                }
                Ok((Some(Value::Object(m).to_string().into_bytes()), ()))
            })
            .map_err(e)?;
    }
    // The key ADR 0031 moved circles by is not used any more (ADR 0032, point 14).
    store.remove_sealed_note("share_offsets_key").map_err(e)?;
    store.set_note(ZONES_MOVED, "1").map_err(e)
}

fn circle_json(c: &Circle) -> Value {
    json!({"lat": c.lat, "lon": c.lon, "r": c.radius_m})
}

/// What a map picture drawn with these circles was drawn with: a fingerprint of the exact
/// circles (centres and sizes), the places chosen and the route's ends, so a zone moved to
/// another spot at the same size, or a trimmed route, never matches a picture drawn before
/// (review of a380b70, 1). Kept only on the phone; it tells nothing of where the places are.
fn draw_stamp(circles: &[Circle], ids: &[&str], start: (f64, f64), finish: (f64, f64)) -> String {
    let mut b = Vec::new();
    for c in circles {
        for v in [c.lat, c.lon, c.radius_m] {
            b.extend(v.to_le_bytes());
        }
    }
    for id in ids {
        b.extend(id.as_bytes());
        b.push(0);
    }
    for v in [start.0, start.1, finish.0, finish.1] {
        b.extend(v.to_le_bytes());
    }
    let h = waypoint_core::sync::fingerprint(&b);
    format!(
        "v4|{}",
        h.iter().map(|x| format!("{x:02x}")).collect::<String>()
    )
}

fn place_json(id: &str, p: &Place, hide: f64) -> Value {
    let c = p.circle(Use::App, hide, 0);
    match &p.shape {
        Shape::Zone { r, name } => json!({
            "id": id, "kind": "zone", "lat": p.lat, "lon": p.lon, "r": r, "name": name,
            "made_ms": p.made_ms,
        }),
        Shape::Area { .. } => json!({
            "id": id, "kind": "area", "lat": p.lat, "lon": p.lon, "r": c.radius_m,
            "made_ms": p.made_ms,
        }),
    }
}

fn point(a: &Value, k: &str) -> Result<(f64, f64), String> {
    let v = a.get(k).and_then(Value::as_array).ok_or("bad point")?;
    match (
        v.first().and_then(Value::as_f64),
        v.get(1).and_then(Value::as_f64),
        v.len(),
    ) {
        (Some(lat), Some(lon), 2) => Ok((lat, lon)),
        _ => Err("bad point".into()),
    }
}

fn item(a: &Value) -> Result<&str, String> {
    let i = a.get("item").and_then(Value::as_str).ok_or("bad item")?;
    if i.is_empty() || i.len() > 128 || i.contains('|') {
        return Err("bad item".into());
    }
    Ok(i)
}

fn usage(a: &Value) -> Result<Use, String> {
    match a.get("use").and_then(Value::as_str) {
        Some("app") | None => Ok(Use::App),
        Some("file") => Ok(Use::File),
        Some("public") => {
            let min_m = a.get("min_m").and_then(Value::as_f64).ok_or("bad min_m")?;
            if !min_m.is_finite() || !(0.0..=10_000.0).contains(&min_m) {
                return Err("bad min_m".into());
            }
            Ok(Use::Public { min_m })
        }
        _ => Err("bad use".into()),
    }
}

/// Which places may hide the ends of an item.
#[derive(Clone, Copy, PartialEq)]
pub(crate) enum Ends {
    /// Something recorded: each end is hidden by a place, one made for it where none is.
    Recorded,
    /// A route drawn on the map: an end is hidden only where a zone takes it. No area is made
    /// for it and nothing is kept.
    Drawn,
}

/// The circles hiding one item: every zone at its own size (a route passing through), and the
/// place of each end for `usage`, as [Ends] allows. Pins the ends of something recorded once
/// the list has been pulled. Also says whether the list changed (an area made, a pin set), so
/// the app sends it before the share goes out.
pub(crate) fn circles_for(
    store: &Store,
    item: &str,
    start: (f64, f64),
    finish: (f64, f64),
    usage: Use,
    ends: Ends,
) -> Result<(Vec<Circle>, Chosen, bool), String> {
    move_zones(store)?;
    // Another account's item left on a shared phone is not this list's to pin (review M8).
    let me = sync_account(store)?;
    for k in [Kind::Activity, Kind::Route, Kind::Strength] {
        let owner = store
            .note(&crate::sync_api::owner_note(k, item))
            .map_err(e)?;
        if owner.is_some_and(|o| Some(o) != me) {
            return Err("places_other_account".into());
        }
    }
    // Public items always hide their ends, even with the hide distance Off.
    let hide = match usage {
        Use::Public { .. } => hide_m(store)?.max(waypoint_core::places::DEFAULT_HIDE_M),
        _ => hide_m(store)?,
    };
    let pulled = is_pulled(store)?;
    let now = now_ms();
    update(store, |list| {
        let before = list.clone();
        // A drawn route's ends are chosen on a copy that is thrown away.
        let mut scratch = None;
        let (from, pin) = match ends {
            Ends::Recorded => (&mut *list, pulled),
            Ends::Drawn => (scratch.insert(before.clone()), false),
        };
        let chosen = from.choose(item, start, finish, hide, pin, now, &mut rand_core::OsRng)?;
        let mut circles: Vec<Circle> = from
            .zones()
            .into_iter()
            .map(|(_, z)| z.circle(Use::App, 0.0, 0))
            .collect();
        for pick in [&chosen.start, &chosen.finish].into_iter().flatten() {
            let zone = from
                .get(&pick.id)
                .is_some_and(|p| matches!(p.shape, Shape::Zone { .. }));
            if zone || ends == Ends::Recorded {
                circles.push(
                    from.circle_of(pick, usage, hide)
                        .ok_or(PlaceError::NotFound)?,
                );
            }
        }
        let changed = *list != before;
        Ok((circles, chosen, changed))
    })
}

pub fn handle(method: &str, a: &Value) -> R {
    let store = open_store(a)?;
    match method {
        // The list has been pulled (or there is nothing to pull): provisional areas are
        // settled, and from now on ends are pinned.
        "places_pulled" => {
            move_zones(&store)?;
            update(&store, |l| {
                l.settle(now_ms());
                Ok(())
            })?;
            *pulled_lock() = Some(sync_account(&store)?);
            Ok(json!({}))
        }
        // The zones and the areas made for the person, for the zones page.
        "places_list" => {
            move_zones(&store)?;
            let hide = hide_m(&store)?;
            let list = store
                .places()
                .map_err(|_| "places_unreadable".to_string())?;
            let zones: Vec<Value> = list
                .zones()
                .into_iter()
                .map(|(id, p)| place_json(id, p, hide))
                .collect();
            let areas: Vec<Value> = list
                .areas()
                .into_iter()
                .map(|(id, p)| place_json(id, p, hide))
                .collect();
            Ok(json!({"zones": zones, "areas": areas, "hide_m": hide}))
        }
        // The circles hiding one item the app shows or shares: its real first and last
        // positions in, every circle to keep it out of back.
        "places_circles" => {
            let (start, finish) = (point(a, "start")?, point(a, "finish")?);
            let (circles, chosen, changed) =
                circles_for(&store, item(a)?, start, finish, usage(a)?, Ends::Recorded)?;
            let ids: Vec<&str> = [&chosen.start, &chosen.finish]
                .into_iter()
                .flatten()
                .map(|p| p.id.as_str())
                .collect();
            let stamp = draw_stamp(&circles, &ids, start, finish);
            let circles: Vec<Value> = circles.iter().map(circle_json).collect();
            Ok(json!({"circles": circles, "places": ids, "changed": changed, "stamp": stamp}))
        }
        // Live share hides every point inside any place's widest circle.
        "places_live_circles" => {
            move_zones(&store)?;
            let hide = hide_m(&store)?;
            let list = store
                .places()
                .map_err(|_| "places_unreadable".to_string())?;
            Ok(
                json!({"circles": list.all_circles(Use::App, hide).iter().map(circle_json).collect::<Vec<_>>()}),
            )
        }
        "places_add_zone" => {
            move_zones(&store)?;
            let (pin, r) = (
                point(a, "pin")?,
                a.get("r").and_then(Value::as_f64).ok_or("bad r")?,
            );
            let name = a.get("name").and_then(Value::as_str).unwrap_or("");
            let id = update(&store, |l| {
                l.add_zone(pin, r, name, now_ms(), &mut rand_core::OsRng)
            })?;
            Ok(json!({"id": id}))
        }
        "places_update_zone" => {
            move_zones(&store)?;
            let id = a.get("id").and_then(Value::as_str).ok_or("bad id")?;
            let r = a.get("r").and_then(Value::as_f64).ok_or("bad r")?;
            let name = a.get("name").and_then(Value::as_str).unwrap_or("");
            update(&store, |l| l.update_zone(id, r, name, now_ms()))?;
            Ok(json!({}))
        }
        "places_remove_zone" => {
            move_zones(&store)?;
            let id = a.get("id").and_then(Value::as_str).ok_or("bad id")?;
            let hide = hide_m(&store)?;
            update(&store, |l| {
                l.remove_zone(id, hide, now_ms(), &mut rand_core::OsRng)
            })?;
            Ok(json!({}))
        }
        "places_forget" => {
            let id = a.get("id").and_then(Value::as_str).ok_or("bad id")?;
            update(&store, |l| l.forget(id, now_ms()))?;
            Ok(json!({}))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}
