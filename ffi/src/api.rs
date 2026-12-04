//! JSON-in / JSON-out API over waypoint-core. Platform glue (Android JNI today, iOS later)
//! calls [`dispatch`] with a method name and a JSON object of arguments and gets a JSON
//! object back: `{"ok": ...}` or `{"err": "message"}`. Keeping the boundary this narrow
//! means all behaviour is testable on a desktop without a phone.

use crate::places_api::Ends;
use serde_json::{json, Value};
use std::path::Path;
use std::sync::{Mutex, MutexGuard};
use waypoint_core::ble;
use waypoint_core::crypto::SecretKey;
use waypoint_core::edit;
use waypoint_core::fit;
use waypoint_core::gpx;
use waypoint_core::live::{Fix, FixOutcome, LiveRecorder};
use waypoint_core::logbook::{self, Entry, Period};
use waypoint_core::recorder::recover;
use waypoint_core::route::{Route, RoutePoint, RouteSource};
use waypoint_core::store::{ActivityId, Store};
use waypoint_core::summary::ActivitySummary;
use waypoint_core::tcx;
use waypoint_core::{Activity, ActivityMeta, Sport, TrackPoint};

static RECORDER: Mutex<Option<LiveRecorder>> = Mutex::new(None);

fn recorder() -> MutexGuard<'static, Option<LiveRecorder>> {
    // A panic elsewhere must not permanently brick recording.
    RECORDER.lock().unwrap_or_else(|e| e.into_inner())
}

type R = Result<Value, String>;

fn s_arg<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing text argument '{k}'"))
}
fn i_arg(a: &Value, k: &str) -> Result<i64, String> {
    a.get(k)
        .and_then(Value::as_i64)
        .ok_or_else(|| format!("missing integer argument '{k}'"))
}
fn f_arg(a: &Value, k: &str) -> Result<f64, String> {
    a.get(k)
        .and_then(Value::as_f64)
        .ok_or_else(|| format!("missing number argument '{k}'"))
}
fn opt_f(a: &Value, k: &str) -> Option<f64> {
    a.get(k).and_then(Value::as_f64).filter(|v| v.is_finite())
}
fn opt_u16(a: &Value, k: &str) -> Option<u16> {
    a.get(k)
        .and_then(Value::as_i64)
        .and_then(|v| u16::try_from(v).ok())
}

fn sport_from_code(c: i64) -> Sport {
    u16::try_from(c)
        .ok()
        .and_then(Sport::from_code)
        .unwrap_or(Sport::Other)
}

fn e<T: std::fmt::Display>(err: T) -> String {
    err.to_string()
}

fn key_from_hex(a: &Value) -> Result<SecretKey, String> {
    let h = s_arg(a, "key_hex")?;
    if h.len() != 64 || !h.is_ascii() {
        return Err("key must be 64 hex characters".into());
    }
    let mut k = [0u8; 32];
    for (i, b) in k.iter_mut().enumerate() {
        *b = u8::from_str_radix(&h[i * 2..i * 2 + 2], 16).map_err(|_| "key is not hex")?;
    }
    Ok(SecretKey::from_bytes(k))
}

pub(crate) fn open_store(a: &Value) -> Result<Store, String> {
    Store::open(Path::new(s_arg(a, "db")?), key_from_hex(a)?).map_err(e)
}

fn activity_id(a: &Value) -> Result<ActivityId, String> {
    ActivityId::from_hex(s_arg(a, "id")?).ok_or_else(|| "bad activity id".to_string())
}

/// The recording in a journal, with what goes in its extras (a strength workout).
fn journal_with_extra(
    path: &str,
    name: &str,
) -> Result<(Activity, waypoint_core::model::MetaExtra), String> {
    let rec = recover(Path::new(path)).map_err(e)?;
    let extra = waypoint_core::model::MetaExtra {
        workout: rec.workout(),
        ..Default::default()
    };
    Ok((rec.to_activity(name), extra))
}

/// Every saved workout before [before_ms] (start time), newest first, as (start ms, log).
fn workouts_before(
    store: &Store,
    before_ms: i64,
) -> Result<Vec<(i64, waypoint_core::workout::WorkoutLog)>, String> {
    let mut out: Vec<(i64, waypoint_core::workout::WorkoutLog)> = Vec::new();
    store
        .each_with_meta(
            |_, act, meta| -> Result<(), waypoint_core::store::StoreError> {
                if let (Some(start), Some(w)) =
                    (act.points.first().map(|p| p.time_ms), meta.extra.workout)
                {
                    if start < before_ms {
                        out.push((start, w));
                    }
                }
                Ok(())
            },
        )
        .map_err(e)?;
    out.sort_by_key(|x| std::cmp::Reverse(x.0));
    Ok(out)
}

fn write_export(
    act: &Activity,
    workout: Option<&waypoint_core::workout::WorkoutLog>,
    format: &str,
    out: &str,
) -> Result<(), String> {
    let bytes = match format {
        "gpx" => gpx::write(act).into_bytes(),
        "tcx" => tcx::write(act).into_bytes(),
        // A strength workout's sets go in the FIT file as set messages.
        "fit" => fit::write_with_workout(act, workout).map_err(e)?,
        other => return Err(format!("unknown format '{other}'")),
    };
    std::fs::write(out, bytes).map_err(e)
}

/// An activity handed over as samples by another app on the phone (Health Connect): a name, a
/// sport, where it came from and its id there, and samples as [time ms, lat, lon, elevation m,
/// heart rate, distance m so far], any but the time may be null. Values are stored as received
/// (PLAN 7A). The same source id is never imported twice, and a workout that overlaps one already
/// in the log by most of its time, in the same sport, is left out: the one recorded here is the
/// richer copy (docs/health-sync-plan.md, rule 1).
fn import_samples(a: &Value) -> R {
    let name = s_arg(a, "name")?.trim();
    let sport = Sport::from_type_str(s_arg(a, "sport")?);
    let source: String = s_arg(a, "source")?.trim().chars().take(60).collect();
    let source_id = s_arg(a, "source_id")?.trim();
    if source_id.is_empty() || source_id.len() > 200 {
        return Err("bad source_id".into());
    }
    let raw = a
        .get("points")
        .and_then(Value::as_array)
        .ok_or("missing 'points'")?;
    if raw.is_empty() || raw.len() > 200_000 {
        return Err("no samples, or too many".into());
    }
    let mut points = Vec::with_capacity(raw.len());
    for p in raw {
        let arr = p.as_array().ok_or("each sample must be an array")?;
        let t = arr
            .first()
            .and_then(Value::as_i64)
            .ok_or("bad sample time")?;
        let num = |i: usize| arr.get(i).and_then(Value::as_f64).filter(|v| v.is_finite());
        let mut tp = TrackPoint::without_position(t);
        if let (Some(la), Some(lo)) = (num(1), num(2)) {
            if !(-90.0..=90.0).contains(&la) || !(-180.0..=180.0).contains(&lo) {
                return Err("coordinate out of range".into());
            }
            tp.pos = Some((la, lo));
        }
        tp.ele_m = num(3);
        tp.hr_bpm = num(4)
            .filter(|h| (20.0..=260.0).contains(h))
            .map(|h| h.round() as u16);
        tp.dist_m = num(5).filter(|d| *d >= 0.0);
        points.push(tp);
    }
    points.sort_by_key(|p| p.time_ms);
    let store = open_store(a)?;
    let act = Activity {
        name: if name.is_empty() {
            "Imported activity".into()
        } else {
            name.chars().take(120).collect()
        },
        sport,
        points,
    };
    let meta = ActivityMeta {
        source,
        source_id: source_id.into(),
        ..Default::default()
    };
    crate::archive::Existing::load(&store)?.add(&store, &act, &meta)
}

/// The largest activity or route file read on its own (as for one inside an archive), and the
/// most points kept from one: a bigger file is refused before it is read, so a wrong or hostile
/// file cannot run the phone out of memory.
const MAX_IMPORT_BYTES: u64 = 128 << 20;
pub(crate) const MAX_IMPORT_POINTS: usize = 2_000_000;

/// Reads a file to import, refusing it unread when it is larger than [MAX_IMPORT_BYTES].
fn read_import(path: &str) -> Result<Vec<u8>, String> {
    let len = std::fs::metadata(path).map_err(e)?.len();
    if len > MAX_IMPORT_BYTES {
        return Err("that file is too large to import (over 128 MB)".into());
    }
    std::fs::read(path).map_err(e)
}

/// A file's activity and, from a FIT file, the strength sets it holds.
fn import_bytes(
    path: &str,
) -> Result<(Activity, Option<waypoint_core::workout::WorkoutLog>), String> {
    let lower = path.to_ascii_lowercase();
    if !(lower.ends_with(".fit") || lower.ends_with(".tcx") || lower.ends_with(".gpx")) {
        return Err("unsupported file type (use .gpx, .tcx or .fit)".into());
    }
    let bytes = read_import(path)?;
    let name = Path::new(path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Imported activity")
        .to_string();
    let mut workout = None;
    let mut act = if lower.ends_with(".fit") {
        let (act, w) = fit::parse_with_workout(&bytes).map_err(e)?;
        workout = w;
        act
    } else {
        let text = String::from_utf8(bytes).map_err(|_| "file is not valid text".to_string())?;
        if lower.ends_with(".tcx") {
            tcx::parse(&text).map_err(e)?
        } else if lower.ends_with(".gpx") {
            gpx::parse(&text).map_err(e)?
        } else {
            return Err("unsupported file type (use .gpx, .tcx or .fit)".into());
        }
    };
    if act.points.is_empty() {
        return Err("file contains no recorded samples".into());
    }
    if act.points.len() > MAX_IMPORT_POINTS {
        return Err("that file has more points than any real activity".into());
    }
    if act.name.is_empty() {
        act.name = name;
    }
    // A plain name: no control or invisible characters, at most 120 characters (as in archives).
    act.name = plain_name(&act.name);
    Ok((act, workout))
}

/// A name from a file, made safe to show: control and invisible characters removed, line
/// breaks turned into spaces, at most 120 characters.
pub(crate) fn plain_name(raw: &str) -> String {
    let s: String = raw
        .chars()
        .map(|c| {
            if c == '\n' || c == '\r' || c == '\t' {
                ' '
            } else {
                c
            }
        })
        .filter(|c| {
            !c.is_control()
                && !matches!(
                    u32::from(*c),
                    0x00AD | 0x200B..=0x200F | 0x2028..=0x202E | 0x2060..=0x206F | 0xFEFF
                )
        })
        .collect();
    let s: String = s.trim().chars().take(120).collect();
    if s.is_empty() {
        "Imported activity".into()
    } else {
        s
    }
}

/// The longest notes kept from a file.
const MAX_IMPORTED_NOTES: usize = 20_000;

/// Notes from a file, made safe to show: line breaks and tabs stay, other control characters
/// and the characters that flip the direction of text go, and the length is bounded.
pub(crate) fn plain_notes(raw: &str) -> String {
    let s: String = raw
        .chars()
        .filter(|c| {
            (!c.is_control() || matches!(u32::from(*c), 0x09 | 0x0A))
                && !matches!(
                    u32::from(*c),
                    0x061C | 0x200E | 0x200F | 0x202A..=0x202E | 0x2066..=0x2069
                )
        })
        .collect();
    s.trim().chars().take(MAX_IMPORTED_NOTES).collect()
}

/// Most points kept of a track in the list view: enough to draw a thumbnail and to tell
/// where an activity started and ended, without sending every point of every activity.
const LIST_TRACK_POINTS: usize = 80;

/// Evenly spaced points of `track`, at most `max`, always including the first and the last.
fn downsample(track: &[(f64, f64)], max: usize) -> Vec<(f64, f64)> {
    if track.len() <= max || max < 2 {
        return track.to_vec();
    }
    let last = track.len() - 1;
    (0..max).map(|i| track[i * last / (max - 1)]).collect()
}

/// A summary for the list: charts removed, track thinned out.
fn without_track(mut s: ActivitySummary) -> ActivitySummary {
    s.track = downsample(&s.track, LIST_TRACK_POINTS);
    s.charts = Default::default();
    s
}

fn handle(method: &str, a: &Value) -> R {
    match method {
        "start" => {
            let mut g = recorder();
            if g.is_some() {
                return Err("a recording is already running".into());
            }
            let r = LiveRecorder::start(
                Path::new(s_arg(a, "path")?),
                sport_from_code(i_arg(a, "sport")?),
                i_arg(a, "start_ms")?,
            )
            .map_err(e)?;
            *g = Some(r);
            Ok(json!({}))
        }
        "resume" => {
            let mut g = recorder();
            if g.is_some() {
                return Err("a recording is already running".into());
            }
            let (r, rec) = LiveRecorder::resume(Path::new(s_arg(a, "path")?)).map_err(e)?;
            let status = serde_json::to_value(r.status(i_arg(a, "now_ms")?)).map_err(e)?;
            *g = Some(r);
            Ok(json!({"status": status, "dropped_bytes": rec.dropped_bytes}))
        }
        "fix" => {
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            let outcome = r
                .add_fix(&Fix {
                    time_ms: i_arg(a, "time_ms")?,
                    lat: f_arg(a, "lat")?,
                    lon: f_arg(a, "lon")?,
                    ele_m: opt_f(a, "ele"),
                    accuracy_m: opt_f(a, "accuracy").map(|v| v as f32),
                    hr_bpm: opt_u16(a, "hr"),
                    cadence: opt_u16(a, "cadence"),
                    power_w: opt_u16(a, "power"),
                })
                .map_err(e)?;
            let label = match outcome {
                FixOutcome::Recorded => "recorded",
                FixOutcome::Paused => "paused",
                FixOutcome::BadAccuracy => "bad_accuracy",
                FixOutcome::BadPosition => "bad_position",
                FixOutcome::OutOfOrder => "out_of_order",
                FixOutcome::ImplausibleJump => "implausible_jump",
            };
            Ok(json!({ "outcome": label }))
        }
        // One indoor sample (no position): treadmill, footpod, trainer or the phone's steps.
        "indoor" => {
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            let outcome = r
                .add_indoor(&waypoint_core::indoor::IndoorSample {
                    time_ms: i_arg(a, "time_ms")?,
                    source: a
                        .get("source")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    total_m: opt_f(a, "total_m"),
                    speed_ms: opt_f(a, "speed_ms"),
                    incline_pct: opt_f(a, "incline_pct"),
                    climb_total_m: opt_f(a, "climb_total_m"),
                    floors_total: opt_u16(a, "floors").map(u32::from),
                    hr_bpm: opt_u16(a, "hr"),
                    cadence: opt_u16(a, "cadence"),
                    power_w: opt_u16(a, "power"),
                })
                .map_err(e)?;
            let label = match outcome {
                FixOutcome::Recorded => "recorded",
                FixOutcome::Paused => "paused",
                FixOutcome::OutOfOrder => "out_of_order",
                _ => "rejected",
            };
            Ok(json!({ "outcome": label }))
        }
        "pause" => {
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            let paused = a
                .get("paused")
                .and_then(Value::as_bool)
                .ok_or("missing 'paused'")?;
            r.set_manual_pause(paused, i_arg(a, "time_ms")?)
                .map_err(e)?;
            Ok(json!({}))
        }
        // The sport's options for the running recording (set after start and after a resume).
        "options" => {
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            if let Some(on) = a.get("auto_pause").and_then(Value::as_bool) {
                r.set_auto_pause(on);
            }
            if let Some(on) = a.get("indoor").and_then(Value::as_bool) {
                r.set_indoor(on);
            }
            Ok(json!({}))
        }
        "lap" => {
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            r.lap(i_arg(a, "time_ms")?).map_err(e)?;
            Ok(json!({}))
        }
        // The strength workout so far, journaled at once (crash-safe).
        "workout_set" => {
            let log: waypoint_core::workout::WorkoutLog =
                serde_json::from_value(a.get("workout").cloned().ok_or("missing 'workout'")?)
                    .map_err(e)?;
            let mut g = recorder();
            let r = g.as_mut().ok_or("no recording is running")?;
            r.set_workout(log).map_err(e)?;
            Ok(json!({}))
        }
        // The workout of the running recording (after the app was closed and opened again).
        "workout_current" => {
            let g = recorder();
            let w = g.as_ref().and_then(|r| r.workout().cloned());
            serde_json::to_value(w).map_err(e)
        }
        // The last time each asked-for exercise was done: its sets, for faint "last time"
        // numbers. {"exercises": [...ids]} -> {id: [sets]}.
        "workout_last" => {
            let store = open_store(a)?;
            let ids: Vec<String> = a
                .get("exercises")
                .and_then(Value::as_array)
                .map(|v| {
                    v.iter()
                        .filter_map(|x| x.as_str().map(String::from))
                        .collect()
                })
                .unwrap_or_default();
            let mut out = serde_json::Map::new();
            for (_, w) in workouts_before(&store, i64::MAX)? {
                for x in &w.exercises {
                    if ids.contains(&x.exercise) && !out.contains_key(&x.exercise) {
                        let done: Vec<_> = x.sets.iter().filter(|s| s.done()).cloned().collect();
                        if !done.is_empty() {
                            out.insert(x.exercise.clone(), serde_json::to_value(done).map_err(e)?);
                        }
                    }
                }
            }
            Ok(Value::Object(out))
        }
        // One exercise across every workout: each session (newest first) and the bests.
        "exercise_history" => {
            let store = open_store(a)?;
            let id = s_arg(a, "exercise")?;
            let mut bests = waypoint_core::workout::ExerciseBests::default();
            let mut sessions = Vec::new();
            for (start, w) in workouts_before(&store, i64::MAX)? {
                for x in w.exercises.iter().filter(|x| x.exercise == id) {
                    bests.add(x);
                    let best_e1rm = x
                        .sets
                        .iter()
                        .filter_map(|s| s.e1rm_kg())
                        .fold(None, |m: Option<f64>, v| Some(m.map_or(v, |m| m.max(v))));
                    sessions.push(json!({
                        "start_ms": start,
                        "sets": x.sets,
                        "best_e1rm_kg": best_e1rm,
                        "volume_kg": x.sets.iter().map(|s| s.volume_kg()).sum::<f64>(),
                    }));
                }
            }
            Ok(json!({"bests": bests, "sessions": sessions}))
        }
        // Every exercise you have done, most recent first: its name, sessions, last time and
        // bests, for the Records section of the Log.
        "exercise_summary" => {
            let store = open_store(a)?;
            let mut order: Vec<String> = Vec::new();
            let mut by: std::collections::HashMap<
                String,
                (String, i64, waypoint_core::workout::ExerciseBests),
            > = std::collections::HashMap::new();
            for (start, w) in workouts_before(&store, i64::MAX)? {
                for x in &w.exercises {
                    if !x.sets.iter().any(|s| s.done_ms.is_some()) {
                        continue;
                    }
                    let entry = by.entry(x.exercise.clone()).or_insert_with(|| {
                        order.push(x.exercise.clone());
                        (x.name.clone(), start, Default::default())
                    });
                    entry.2.add(x);
                }
            }
            let out: Vec<Value> = order
                .iter()
                .map(|id| {
                    let (name, last, bests) = &by[id];
                    json!({"exercise": id, "name": name, "last_ms": last, "bests": bests})
                })
                .collect();
            Ok(json!(out))
        }
        // The records a saved workout set against the workouts before it.
        "workout_records" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (act, meta) = store.get_with_meta(&id).map_err(e)?;
            let Some(w) = meta.extra.workout else {
                return Ok(json!([]));
            };
            let start = act.points.first().map(|p| p.time_ms).unwrap_or(0);
            let before = workouts_before(&store, start)?;
            let refs: Vec<&waypoint_core::workout::WorkoutLog> =
                before.iter().map(|x| &x.1).collect();
            serde_json::to_value(waypoint_core::workout::new_records(&w, &refs)).map_err(e)
        }
        "status" => {
            let g = recorder();
            match g.as_ref() {
                Some(r) => Ok(json!({"running": true, "status": r.status(i_arg(a, "now_ms")?)})),
                None => Ok(json!({"running": false})),
            }
        }
        "finish" => {
            let mut g = recorder();
            match g.take() {
                Some(r) => r.finish().map_err(e)?,
                None => return Err("no recording is running".into()),
            }
            Ok(json!({}))
        }
        // Drops the in-memory session without finishing it, exactly like the process dying.
        // Used by tests and for discarding; the journal file is left untouched.
        "detach" => {
            *recorder() = None;
            Ok(json!({}))
        }
        "journal_info" => {
            let rec = recover(Path::new(s_arg(a, "path")?)).map_err(e)?;
            let act = rec.to_activity("");
            Ok(json!({
                "start_ms": rec.start_ms,
                "sport": sport_code(rec.sport),
                "points": act.points.len(),
                "dropped_bytes": rec.dropped_bytes,
            }))
        }
        "analyze_journal" => {
            // With its workout, so the Save screen shows the sets and totals.
            let (act, extra) =
                journal_with_extra(s_arg(a, "path")?, s_arg(a, "name").unwrap_or(""))?;
            let meta = ActivityMeta {
                extra,
                ..Default::default()
            };
            serde_json::to_value(ActivitySummary::of_with_meta(&act, &meta)).map_err(e)
        }
        "export_journal" => {
            let (act, extra) =
                journal_with_extra(s_arg(a, "path")?, s_arg(a, "name").unwrap_or(""))?;
            write_export(
                &act,
                extra.workout.as_ref(),
                s_arg(a, "format")?,
                s_arg(a, "out")?,
            )?;
            Ok(json!({}))
        }
        "store_save_journal" => {
            let (act, extra) = journal_with_extra(s_arg(a, "journal")?, s_arg(a, "name")?)?;
            if act.points.is_empty() {
                return Err("recording has no samples".into());
            }
            // Copies of this workout brought in earlier are joined into it (core same.rs).
            let store = open_store(a)?;
            crate::archive::Existing::load(&store)?.save_recording(&store, act, extra)
        }
        "import_file" => {
            let (act, workout) = import_bytes(s_arg(a, "path")?)?;
            let store = open_store(a)?;
            let meta = ActivityMeta {
                source: "a file".into(),
                extra: waypoint_core::model::MetaExtra {
                    workout,
                    ..Default::default()
                },
                ..Default::default()
            };
            crate::archive::Existing::load(&store)?.add(&store, &act, &meta)
        }
        "import_samples" => import_samples(a),
        "archive_scan" => crate::archive::scan(a),
        "archive_import" => crate::archive::import(a),
        "store_source_ids" => {
            let mut ids: Vec<String> = Vec::new();
            open_store(a)?
                .each_with_meta(
                    |_, _, meta| -> Result<(), waypoint_core::store::StoreError> {
                        if !meta.source_id.is_empty() {
                            ids.push(meta.source_id);
                        }
                        Ok(())
                    },
                )
                .map_err(e)?;
            Ok(json!({"ids": ids}))
        }
        "store_list" => {
            let store = open_store(a)?;
            let mut items: Vec<(i64, Value)> = Vec::new();
            // One activity open at a time; only its summary is kept.
            store.each_with_meta(|id, act, meta| -> Result<(), String> {
                let s = without_track(ActivitySummary::of_with_meta(&act, &meta));
                items.push((
                    s.start_ms,
                    json!({"id": id.to_string(), "summary": serde_json::to_value(s).map_err(e)?}),
                ));
                Ok(())
            })?;
            items.sort_by_key(|x| std::cmp::Reverse(x.0));
            Ok(Value::Array(items.into_iter().map(|x| x.1).collect()))
        }
        // Medals worked out from the whole log on this phone (core/src/medals.rs): earned ones with
        // the activity that earned each, and the next one of each ladder still ahead.
        "store_medals" => {
            let store = open_store(a)?;
            let all = store.load_all_with_meta().map_err(e)?;
            let book: Vec<waypoint_core::logbook::Entry> = all
                .iter()
                .map(|(id, act, meta)| waypoint_core::logbook::Entry {
                    id: id.to_string(),
                    act,
                    meta,
                })
                .collect();
            let records = waypoint_core::logbook::records_set(&book);
            let mut entries = Vec::new();
            for (id, act, meta) in &all {
                let s = ActivitySummary::of_with_meta(act, meta);
                let id = id.to_string();
                entries.push(waypoint_core::medals::Entry {
                    records: records.get(&id).copied().unwrap_or(0),
                    id,
                    start_ms: s.start_ms,
                    family: s.sport.clone(),
                    distance_m: s.distance_m,
                    moving_s: s.moving_s,
                });
            }
            let goal = a.get("goal").and_then(Value::as_u64).unwrap_or(0) as u32;
            let offset = a.get("offset_ms").and_then(Value::as_i64).unwrap_or(0);
            let monday = a.get("monday").and_then(Value::as_bool).unwrap_or(true);
            // The phone's clock changes, [[from_ms, offset_ms], ...] oldest first, so each
            // activity's week is on the clock as it was then. Anything malformed: none.
            let mut changes: Vec<(i64, i64)> = a
                .get("offsets")
                .and_then(Value::as_array)
                .filter(|l| l.len() <= 4_000)
                .map(|l| {
                    l.iter()
                        .filter_map(|p| Some((p.get(0)?.as_i64()?, p.get(1)?.as_i64()?)))
                        .filter(|(_, o)| o.abs() <= 18 * 3_600_000)
                        .collect()
                })
                .unwrap_or_default();
            if !changes.windows(2).all(|w| w[0].0 < w[1].0) {
                changes.clear();
            }
            let clock = waypoint_core::medals::Offsets {
                fallback: offset,
                changes,
            };
            let earned = waypoint_core::medals::earned_local(&entries, goal, &clock, monday);
            let mut families: Vec<&str> = entries.iter().map(|e| e.family.as_str()).collect();
            families.sort_unstable();
            families.dedup();
            let ahead = waypoint_core::medals::ahead(&earned, &families);
            Ok(json!({
                "earned": earned.iter().map(|m| json!({"key": m.key, "earned_ms": m.earned_ms, "activity_id": m.activity_id})).collect::<Vec<_>>(),
                "ahead": ahead,
            }))
        }
        "store_get" => {
            let (act, meta) = open_store(a)?.get_with_meta(&activity_id(a)?).map_err(e)?;
            serde_json::to_value(ActivitySummary::of_with_meta(&act, &meta)).map_err(e)
        }
        // Settings that say where you live or about your body, and posts not yet sent, kept
        // sealed under this database's key instead of in the plain settings file (full review
        // 2026-11-17): one JSON map of text values, read and written whole.
        "store_secret_get" => {
            let v = open_store(a)?.sealed_note(SECRET_PREFS).map_err(e)?;
            Ok(json!({"value": v.map(|b| String::from_utf8_lossy(&b).into_owned())}))
        }
        "store_secret_set" => {
            let value = s_arg(a, "value")?;
            if value.len() > 4 * 1024 * 1024 {
                return Err("too large".into());
            }
            let store = open_store(a)?;
            let value = crate::places_api::without_moved_zones(&store, value)?;
            store
                .set_sealed_note(SECRET_PREFS, value.as_bytes())
                .map_err(e)?;
            Ok(json!({}))
        }
        "store_delete" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            // (Its pins in the places list go with it, in the store.)
            store.delete(&id).map_err(e)?;
            Ok(json!({}))
        }
        "store_export" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (mut act, meta) = store.get_with_meta(&id).map_err(e)?;
            // A file for the share sheet leaves out the privacy zones and the start and end,
            // as every shared route does (full review 2026-11-17). "Export all" is the member's
            // own complete copy of their data and keeps everything.
            if a.get("share").and_then(Value::as_bool) == Some(true) {
                act.points = shared_points(&store, &id, &act.points, Ends::Recorded)?;
            }
            write_export(
                &act,
                meta.extra.workout.as_ref(),
                s_arg(a, "format")?,
                s_arg(a, "out")?,
            )?;
            Ok(json!({}))
        }
        "route_save" => {
            let pts = a
                .get("points")
                .and_then(Value::as_array)
                .ok_or("missing 'points'")?;
            let points: Vec<RoutePoint> = pts
                .iter()
                .map(|p| {
                    let arr = p
                        .as_array()
                        .ok_or("each point must be [lat, lon] or [lat, lon, ele]")?;
                    let lat = arr.first().and_then(Value::as_f64).ok_or("bad latitude")?;
                    let lon = arr.get(1).and_then(Value::as_f64).ok_or("bad longitude")?;
                    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) {
                        return Err("coordinate out of range");
                    }
                    Ok(RoutePoint {
                        lat,
                        lon,
                        ele_m: arr.get(2).and_then(Value::as_f64),
                    })
                })
                .collect::<Result<_, &str>>()?;
            if points.len() < 2 {
                return Err("a route needs at least two points".into());
            }
            let name = s_arg(a, "name")?.trim();
            if name.is_empty() {
                return Err("a route needs a name".into());
            }
            let route = Route::new(
                name,
                sport_from_code(i_arg(a, "sport")?),
                RouteSource::Drawn,
                i_arg(a, "now_ms")?,
                points,
            );
            let id = open_store(a)?.insert_route(&route).map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "route_from_activity" => {
            let store = open_store(a)?;
            let act = store.get(&activity_id(a)?).map_err(e)?;
            let route = Route::from_activity(&act, s_arg(a, "name")?, i_arg(a, "now_ms")?);
            if route.points.len() < 2 {
                return Err("this activity has no GPS track to make a route from".into());
            }
            let id = store.insert_route(&route).map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "route_import" => {
            let path = s_arg(a, "path")?;
            if !path.to_ascii_lowercase().ends_with(".gpx") {
                return Err("routes can be imported from .gpx files".into());
            }
            let text = String::from_utf8(read_import(path)?)
                .map_err(|_| "file is not valid text".to_string())?;
            let act = gpx::parse(&text).map_err(e)?;
            if act.points.len() > MAX_IMPORT_POINTS {
                return Err("that file has more points than any real route".into());
            }
            let stem = Path::new(path)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("Imported route");
            let name = if act.name.is_empty() {
                stem.to_string()
            } else {
                act.name.clone()
            };
            let name = plain_name(&name);
            let mut route = Route::from_activity(&act, &name, i_arg(a, "now_ms")?);
            route.source = RouteSource::Imported;
            if route.points.len() < 2 {
                return Err("file contains no route or track points".into());
            }
            let id = open_store(a)?.insert_route(&route).map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "route_list" => {
            let mut items: Vec<(i64, Value)> = Vec::new();
            for (id, r) in open_store(a)?.load_all_routes().map_err(e)? {
                items.push((r.created_ms, json!({"id": id.to_string(), "summary": serde_json::to_value(r.summary()).map_err(e)?})));
            }
            items.sort_by_key(|x| std::cmp::Reverse(x.0));
            Ok(Value::Array(items.into_iter().map(|x| x.1).collect()))
        }
        "route_get" => {
            let r = open_store(a)?.get_route(&activity_id(a)?).map_err(e)?;
            let pts: Vec<Value> = r
                .points
                .iter()
                .map(|p| json!([p.lat, p.lon, p.ele_m]))
                .collect();
            Ok(json!({"summary": serde_json::to_value(r.summary()).map_err(e)?, "points": pts}))
        }
        // Strength routines and your own exercises (Stage 5): one sealed item each, synced and
        // backed up like activities. The app's JSON is kept as given.
        "strength_list" => {
            let mut items = Vec::new();
            for (id, plain) in open_store(a)?.strength_items().map_err(e)? {
                let item: Value = serde_json::from_slice(&plain).map_err(e)?;
                items.push(json!({"id": id.to_string(), "item": item}));
            }
            Ok(json!(items))
        }
        "strength_put" => {
            let store = open_store(a)?;
            let item = a.get("item").ok_or("missing 'item'")?;
            let plain = serde_json::to_vec(item).map_err(e)?;
            if !waypoint_core::store::is_strength_item(&plain) {
                return Err("not a routine, an exercise or a session plan".into());
            }
            let id = match a.get("id").and_then(Value::as_str) {
                Some(_) => activity_id(a)?,
                None => ActivityId::random().map_err(e)?,
            };
            store
                .put_plain(waypoint_core::sync::Kind::Strength, &id, &plain)
                .map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "strength_delete" => {
            open_store(a)?
                .remove_item(waypoint_core::sync::Kind::Strength, &activity_id(a)?)
                .map_err(e)?;
            Ok(json!({}))
        }
        "route_delete" => {
            open_store(a)?.delete_route(&activity_id(a)?).map_err(e)?;
            Ok(json!({}))
        }
        // A route file is made to be handed on: it keeps out of the places as a shared
        // activity file does (review 2026-12-01). A route made from an activity, or read from
        // a file (which may be a recording; the two cannot be told apart), has its ends hidden
        // too; one drawn on the map only where a zone takes them.
        "route_export" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let r = store.get_route(&id).map_err(e)?;
            let ends = match r.source {
                RouteSource::Drawn => Ends::Drawn,
                RouteSource::FromActivity | RouteSource::Imported => Ends::Recorded,
            };
            let shown = shared_points(&store, &id, &r.track(), ends)?;
            std::fs::write(s_arg(a, "out")?, r.gpx_of(&shown)).map_err(e)?;
            Ok(json!({}))
        }
        "manual_add" => {
            let sport = sport_from_code(i_arg(a, "sport")?);
            // A pool swim: its distance is the laps times the pool, nothing else.
            let pool: Option<waypoint_core::model::PoolSwim> = match a.get("pool") {
                Some(p) if !p.is_null() => {
                    let p: waypoint_core::model::PoolSwim =
                        serde_json::from_value(p.clone()).map_err(e)?;
                    if sport != Sport::Swim || !p.is_valid() {
                        return Err("a pool swim needs a pool of 10 to 100 m and its laps".into());
                    }
                    Some(p)
                }
                _ => None,
            };
            let (act, meta) = edit::manual_activity(
                s_arg(a, "name")?,
                sport,
                i_arg(a, "start_ms")?,
                i_arg(a, "duration_s")?,
                pool.as_ref()
                    .map(|p| p.distance_m())
                    .or(opt_f(a, "distance_m")),
                s_arg(a, "notes").unwrap_or(""),
            )
            .map_err(e)?;
            if act.name.is_empty() {
                return Err("an activity needs a name".into());
            }
            let mut meta = meta;
            apply_sport_words(a, &act, &mut meta)?;
            if let Some(p) = pool {
                meta.extra.variant = "pool".into();
                meta.extra.pool = Some(p);
            }
            // The workout's sets, edited after the fact.
            if let Some(w) = a.get("workout") {
                meta.extra.workout = if w.is_null() {
                    None
                } else {
                    Some(serde_json::from_value(w.clone()).map_err(e)?)
                };
            }
            let id = open_store(a)?.insert_with_meta(&act, &meta).map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "activity_edit" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (mut act, mut meta) = store.get_with_meta(&id).map_err(e)?;
            if let Some(n) = a.get("name").and_then(Value::as_str) {
                let n = n.trim();
                if n.is_empty() {
                    return Err("an activity needs a name".into());
                }
                act.name = n.to_string();
            }
            if let Some(n) = a.get("notes").and_then(Value::as_str) {
                meta.notes = n.trim().to_string();
            }
            if let Some(s) = a.get("sport").and_then(Value::as_i64) {
                let s = sport_from_code(s);
                if s != act.sport {
                    // A variant belongs to its sport (a trail run is not a trail swim).
                    act.sport = s;
                    meta.extra.variant.clear();
                }
            }
            apply_sport_words(a, &act, &mut meta)?;
            // The workout's sets, edited after the fact.
            if let Some(w) = a.get("workout") {
                meta.extra.workout = if w.is_null() {
                    None
                } else {
                    Some(serde_json::from_value(w.clone()).map_err(e)?)
                };
            }
            // How hard it felt: 1 to 10; 0 clears it.
            if let Some(v) = a.get("effort").and_then(Value::as_i64) {
                meta.effort = match v {
                    0 => None,
                    1..=10 => Some(v as u8),
                    _ => return Err("effort is 1 to 10".into()),
                };
            }
            // A typed-in activity's start, length and distance can be changed too (a recording's
            // come from its samples and cannot). Checked like a new one; "distance_m" < 0 clears it.
            let start = a.get("start_ms").and_then(Value::as_i64);
            let length = a.get("duration_s").and_then(Value::as_i64);
            let dist = a.get("distance_m").and_then(Value::as_f64);
            if start.is_some() || length.is_some() || dist.is_some() {
                if !meta.manual {
                    return Err(
                        "only activities typed in by hand can change their time or distance".into(),
                    );
                }
                let (first, last) = match (act.points.first(), act.points.last()) {
                    (Some(f), Some(l)) => (f.clone(), l.clone()),
                    _ => return Err("this activity has no time to change".into()),
                };
                let start = start.unwrap_or(first.time_ms);
                let length = length.unwrap_or((last.time_ms - first.time_ms) / 1000);
                let dist = match dist {
                    Some(d) if d < 0.0 => None,
                    Some(d) => Some(d),
                    None => last.dist_m,
                };
                let (fresh, _) =
                    edit::manual_activity(&act.name, act.sport, start, length, dist, "")
                        .map_err(e)?;
                act.points = fresh.points;
            }
            store.write_with_meta(&id, &act, &meta).map_err(e)?;
            Ok(json!({}))
        }
        // A recording made here, as samples, for writing it to Health Connect (off unless chosen).
        // Activities brought in from elsewhere and ones typed in by hand are refused: they belong
        // to the app they came from. Each sample: [time_ms, lat, lon, ele_m, hr, metres so far].
        "activity_samples" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (mut act, meta) = store.get_with_meta(&id).map_err(e)?;
            if !meta.source.is_empty() || meta.manual {
                return Err("only recordings made in Waypoint are written".into());
            }
            // Other apps read what goes to Health Connect: its route leaves out the privacy zones
            // and the start and end, as every shared route does (full review 2026-11-17).
            act.points = shared_points(&store, &id, &act.points, Ends::Recorded)?;
            let (Some(first), Some(last)) = (act.points.first(), act.points.last()) else {
                return Err("recording has no samples".into());
            };
            let dist = waypoint_core::stats::cumulative_m(&act.points);
            let points: Vec<Value> = act
                .points
                .iter()
                .zip(&dist)
                .map(|(p, d)| {
                    json!([
                        p.time_ms,
                        p.pos.map(|q| q.0),
                        p.pos.map(|q| q.1),
                        p.ele_m,
                        p.hr_bpm,
                        d
                    ])
                })
                .collect();
            let indoor = act.points.iter().all(|p| p.pos.is_none());
            Ok(json!({
                "name": act.name, "sport": act.sport.as_str(), "key": act.sport.key(),
                "indoor": indoor, "workout": meta.extra.workout,
                "start_ms": first.time_ms, "end_ms": last.time_ms,
                "distance_m": dist.last().copied().unwrap_or(0.0), "points": points,
            }))
        }
        // Indoors: sets the distance to what the treadmill or trainer said, keeping its shape.
        "activity_set_distance" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (mut act, meta) = store.get_with_meta(&id).map_err(e)?;
            let f = waypoint_core::indoor::scale_distance(&mut act.points, f_arg(a, "distance_m")?)
                .ok_or("That distance is too far from the recorded one to be the same workout")?;
            store.write_with_meta(&id, &act, &meta).map_err(e)?;
            Ok(json!({"factor": f}))
        }
        // Shows what a trim would give, without saving anything.
        "activity_trim_preview" => {
            let (act, meta) = open_store(a)?.get_with_meta(&activity_id(a)?).map_err(e)?;
            let t = edit::trim(&act, i_arg(a, "start_ms")?, i_arg(a, "end_ms")?).map_err(e)?;
            serde_json::to_value(without_track(ActivitySummary::of_with_meta(&t, &meta))).map_err(e)
        }
        "activity_trim" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (act, meta) = store.get_with_meta(&id).map_err(e)?;
            let t = edit::trim(&act, i_arg(a, "start_ms")?, i_arg(a, "end_ms")?).map_err(e)?;
            store.write_with_meta(&id, &t, &meta).map_err(e)?;
            Ok(json!({}))
        }
        "activity_split" => {
            let store = open_store(a)?;
            let id = activity_id(a)?;
            let (act, meta) = store.get_with_meta(&id).map_err(e)?;
            let (x, y) = edit::split(&act, i_arg(a, "at_ms")?).map_err(e)?;
            // Save both parts first; only then remove the original, so a failure never loses data.
            let ix = store.insert_with_meta(&x, &meta).map_err(e)?;
            let iy = store.insert_with_meta(&y, &meta).map_err(e)?;
            crate::sync_api::carry_owner(&store, &[&id], &ix)?;
            crate::sync_api::carry_owner(&store, &[&id], &iy)?;
            // The first part starts, and the last part finishes, where the original was shared
            // from: the same circles (second review of ADR 0032, M4).
            store.carry_pins(Some(&id), None, &ix).map_err(e)?;
            store.carry_pins(None, Some(&id), &iy).map_err(e)?;
            store.delete(&id).map_err(e)?;
            Ok(json!({"ids": [ix.to_string(), iy.to_string()]}))
        }
        "activity_merge" => {
            let store = open_store(a)?;
            let ia = ActivityId::from_hex(s_arg(a, "a")?).ok_or("bad activity id")?;
            let ib = ActivityId::from_hex(s_arg(a, "b")?).ok_or("bad activity id")?;
            if ia == ib {
                return Err("choose two different activities".into());
            }
            let (xa, ma) = store.get_with_meta(&ia).map_err(e)?;
            let (xb, mb) = store.get_with_meta(&ib).map_err(e)?;
            if ma.manual || mb.manual {
                return Err("activities entered by hand cannot be merged".into());
            }
            let merged = edit::merge(&xa, &xb).map_err(e)?;
            let notes = [ma.notes.trim(), mb.notes.trim()]
                .iter()
                .filter(|n| !n.is_empty())
                .copied()
                .collect::<Vec<_>>()
                .join("\n");
            let id = store
                .insert_with_meta(
                    &merged,
                    &ActivityMeta {
                        manual: false,
                        notes,
                        // The first one's variant, name and kept extras go with the merge.
                        extra: ma.extra.clone(),
                        ..Default::default()
                    },
                )
                .map_err(e)?;
            crate::sync_api::carry_owner(&store, &[&ia, &ib], &id)?;
            // It starts where the earlier one did and finishes where the later one did.
            let a_first = match (xa.points.first(), xb.points.first()) {
                (Some(x), Some(y)) => x.time_ms <= y.time_ms,
                _ => false,
            };
            let (first, second) = if a_first { (&ia, &ib) } else { (&ib, &ia) };
            store
                .carry_pins(Some(first), Some(second), &id)
                .map_err(e)?;
            store
                .carry_pins(Some(second), Some(first), &id)
                .map_err(e)?;
            store.delete(&ia).map_err(e)?;
            store.delete(&ib).map_err(e)?;
            Ok(json!({"id": id.to_string()}))
        }
        "log_totals" => {
            let store = open_store(a)?;
            let all = store.load_all_with_meta().map_err(e)?;
            let entries = log_entries(&all);
            let period = match s_arg(a, "period")? {
                "week" => Period::Week,
                "month" => Period::Month,
                "year" => Period::Year,
                _ => return Err("period must be week, month or year".into()),
            };
            let sport = a.get("sport").and_then(Value::as_i64).map(sport_from_code);
            serde_json::to_value(logbook::totals(
                &entries,
                period,
                i_arg(a, "offset_s")? as i32,
                sport,
            ))
            .map_err(e)
        }
        "log_calendar" => {
            let store = open_store(a)?;
            let all = store.load_all_with_meta().map_err(e)?;
            let month = i_arg(a, "month")?;
            if !(1..=12).contains(&month) {
                return Err("month must be 1 to 12".into());
            }
            serde_json::to_value(logbook::calendar(
                &log_entries(&all),
                i_arg(a, "year")? as i32,
                month as u8,
                i_arg(a, "offset_s")? as i32,
            ))
            .map_err(e)
        }
        "log_records" => {
            let store = open_store(a)?;
            let all = store.load_all_with_meta().map_err(e)?;
            serde_json::to_value(logbook::records(
                &log_entries(&all),
                sport_from_code(i_arg(a, "sport")?),
            ))
            .map_err(e)
        }
        "sensor_parse" => crate::sensors_api::parse(a),
        "hr_parse" => {
            let hex = s_arg(a, "hex")?;
            if hex.len() % 2 != 0 || !hex.is_ascii() {
                return Err("hex must have an even number of characters".into());
            }
            let bytes: Vec<u8> = (0..hex.len() / 2)
                .map(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16))
                .collect::<Result<_, _>>()
                .map_err(|_| "not valid hex")?;
            let s = ble::parse_heart_rate(&bytes).ok_or("not a heart rate measurement")?;
            Ok(
                json!({"bpm": s.bpm, "contact": s.contact, "rr_ms": s.rr_ms, "usable": s.is_usable()}),
            )
        }
        "version" => Ok(json!({"core": env!("CARGO_PKG_VERSION")})),
        // The exercise library (core/data/exercises.json, CC0), built into the app.
        "exercise_library" => {
            serde_json::from_str::<Value>(waypoint_core::exercises::library_json()).map_err(e)
        }
        // The sport table (ADR 0026): one row per sport, by number.
        "sport_table" => {
            serde_json::from_str::<Value>(&waypoint_core::sports::table_json()).map_err(e)
        }
        m if m.starts_with("account_") => crate::account_api::handle(m, a),
        m if m.starts_with("content_") => crate::content_api::handle(m, a),
        m if m.starts_with("places_") => crate::places_api::handle(m, a),
        m if m.starts_with("sync_follows_") => crate::follows_api::handle(m, a),
        m if m.starts_with("sync_") => crate::sync_api::handle(m, a),
        other => Err(format!("unknown method '{other}'")),
    }
}

/// Entry point for all platform glue.
pub fn dispatch(method: &str, args_json: &str) -> String {
    let result = serde_json::from_str::<Value>(args_json)
        .map_err(|_| "arguments are not valid JSON".to_string())
        .and_then(|a| {
            // A panic in core must become an error, never cross the FFI boundary.
            std::panic::catch_unwind(|| handle(method, &a))
                .unwrap_or_else(|_| Err("internal error".to_string()))
        });
    match result {
        Ok(v) => json!({ "ok": v }).to_string(),
        Err(m) => json!({ "err": m }).to_string(),
    }
}

/// "variant" (a key of the sport's variants; "" clears it) and "own_name" (the name of an
/// Other activity, up to 40 characters; "" clears it), when given.
fn apply_sport_words(a: &Value, act: &Activity, meta: &mut ActivityMeta) -> Result<(), String> {
    if let Some(v) = a.get("variant").and_then(Value::as_str) {
        let v = v.trim();
        let known = waypoint_core::sports::def(act.sport)
            .variants
            .iter()
            .any(|x| x.key == v);
        if !v.is_empty() && !known {
            return Err("that sport has no such kind".into());
        }
        meta.extra.variant = v.to_string();
    }
    if let Some(n) = a.get("own_name").and_then(Value::as_str) {
        let n: String = n.chars().filter(|c| !c.is_control()).collect();
        let n = n.trim();
        if n.chars().count() > 40 {
            return Err("a sport's name is at most 40 characters".into());
        }
        meta.extra.own_name = if act.sport == Sport::Other {
            n.to_string()
        } else {
            String::new()
        };
    }
    Ok(())
}

fn sport_code(s: Sport) -> i64 {
    i64::from(s.code())
}

/// The sealed note holding the private settings (`store_secret_get`).
const SECRET_PREFS: &str = "prefs";

/// An activity's or route's points as they may leave the phone in a file or to Health Connect:
/// kept out of every privacy zone, and out of the places that hide its start and end (`ends`),
/// at the larger size for files (ADR 0032; core places). Fails closed when the places list
/// cannot be read.
fn shared_points(
    store: &waypoint_core::store::Store,
    id: &ActivityId,
    points: &[waypoint_core::model::TrackPoint],
    ends: Ends,
) -> Result<Vec<waypoint_core::model::TrackPoint>, String> {
    let placed: Vec<(f64, f64)> = points.iter().filter_map(|p| p.pos).collect();
    let (Some(first), Some(last)) = (placed.first(), placed.last()) else {
        return Ok(points.to_vec());
    };
    let (circles, _, _) = crate::places_api::circles_for(
        store,
        &id.to_string(),
        *first,
        *last,
        waypoint_core::places::Use::File,
        ends,
    )?;
    Ok(waypoint_core::shared_track::hide_by(points, &circles))
}

fn log_entries(all: &[(ActivityId, Activity, ActivityMeta)]) -> Vec<Entry<'_>> {
    all.iter()
        .map(|(id, act, meta)| Entry {
            id: id.to_string(),
            act,
            meta,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(n: usize) -> Vec<(f64, f64)> {
        (0..n).map(|i| (i as f64, -(i as f64))).collect()
    }

    #[test]
    fn short_tracks_are_kept_whole() {
        assert_eq!(downsample(&line(80), 80), line(80));
        assert_eq!(downsample(&line(3), 80), line(3));
        assert!(downsample(&[], 80).is_empty());
    }

    #[test]
    fn long_tracks_keep_exactly_the_limit_with_both_ends() {
        let t = line(10_000);
        let d = downsample(&t, 80);
        assert_eq!(d.len(), 80);
        assert_eq!(d.first(), t.first());
        assert_eq!(d.last(), t.last());
        assert!(
            d.windows(2).all(|w| w[0].0 < w[1].0),
            "order is preserved, no repeats"
        );
    }

    #[test]
    fn one_more_than_the_limit_still_ends_correctly() {
        let t = line(81);
        let d = downsample(&t, 80);
        assert_eq!(d.len(), 80);
        assert_eq!(d.last(), t.last());
    }

    #[test]
    fn the_list_summary_keeps_a_thin_track_and_drops_charts() {
        let (act, _) = waypoint_core::edit::manual_activity(
            "x",
            waypoint_core::model::Sport::Run,
            1_700_000_000_000,
            600,
            None,
            "",
        )
        .unwrap();
        let s = without_track(ActivitySummary::of(&act));
        assert!(s.charts.elapsed_s.is_empty());
        assert!(s.track.len() <= LIST_TRACK_POINTS);
    }
}
