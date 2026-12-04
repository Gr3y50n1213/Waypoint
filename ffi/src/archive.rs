//! Bringing activities in from elsewhere: one duplicate check for every importer (Health Connect,
//! the Strava archive), and the Strava archive itself (a ZIP, read straight from the file the
//! person chose; nothing is unpacked to storage).
//!
//! The duplicate rule (docs/health-sync-plan.md, rule 1): an activity whose source id is already
//! in the log, or one that overlaps an activity already there by most of its time in the same
//! sport (the same workout recorded twice: on the watch and here), is not added.

use crate::api::{open_store, plain_name, plain_notes, MAX_IMPORT_POINTS};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::Read;
use waypoint_core::same;
use waypoint_core::store::{ActivityId, Store};
use waypoint_core::strava::{self, ArchiveEntry};
use waypoint_core::{edit, fit, gpx, tcx, Activity, ActivityMeta, Sport};

/// The biggest single activity file read from an archive, unpacked (a long ride is a few MB).
const MAX_FILE_BYTES: u64 = 128 << 20;

/// The log's index kept between the batches of one archive import, so each batch does not open
/// the whole log again (review 2026-11-25). Used only for the next batch of the same archive into
/// the same log, and only while the log holds exactly the activities it held after the last
/// batch; anything else reads the log again.
struct ImportIndex {
    key: String,
    next: usize,
    log: [u8; 32],
    existing: Existing,
}

static IMPORT_INDEX: std::sync::Mutex<Option<ImportIndex>> = std::sync::Mutex::new(None);

/// Drops the index kept between import batches (signing out forgets what is held in memory).
pub(crate) fn forget_import_index() {
    *IMPORT_INDEX.lock().unwrap_or_else(|p| p.into_inner()) = None;
}

/// A fingerprint of which activities the log holds (their ids only; nothing is opened).
fn log_ids(store: &Store) -> Result<[u8; 32], String> {
    let mut ids = store
        .item_ids(waypoint_core::sync::Kind::Activity)
        .map_err(|e| e.to_string())?;
    ids.sort_by_key(|i| i.0);
    let bytes: Vec<u8> = ids.iter().flat_map(|i| i.0).collect();
    Ok(waypoint_core::sync::fingerprint(&bytes))
}

/// What is already in the log, for the one-workout-one-entry rule (core same.rs).
pub(crate) struct Existing {
    /// Source ids (and the copies joined in) to the activity they are in.
    ids: HashMap<String, ActivityId>,
    /// Each activity's first and last moment, to find the few that could be the same workout.
    spans: Vec<(i64, i64, ActivityId)>,
}

impl Existing {
    pub(crate) fn load(store: &Store) -> Result<Self, String> {
        let mut ids = HashMap::new();
        let mut spans = Vec::new();
        // One activity open at a time: only its ids and first and last moments are kept.
        store
            .each_with_meta(
                |id, act, meta| -> Result<(), waypoint_core::store::StoreError> {
                    for s in std::iter::once(&meta.source_id).chain(meta.also_from.iter()) {
                        if !s.is_empty() {
                            ids.insert(s.clone(), id);
                        }
                    }
                    if let (Some(f), Some(l)) = (act.points.first(), act.points.last()) {
                        spans.push((f.time_ms, l.time_ms, id));
                    }
                    Ok(())
                },
            )
            .map_err(|e| e.to_string())?;
        Ok(Existing { ids, spans })
    }

    /// Activities whose time overlaps [act] at all: the only ones that could be the same.
    fn overlapping(&self, act: &Activity) -> Vec<ActivityId> {
        let (Some(f), Some(l)) = (act.points.first(), act.points.last()) else {
            return Vec::new();
        };
        self.spans
            .iter()
            .filter(|(s, e, _)| *s < l.time_ms && *e > f.time_ms)
            .map(|(_, _, id)| *id)
            .collect()
    }

    /// Adds [act] to the log, unless it is a workout already there: then the entry there keeps
    /// its place and gains what it lacked (heart rate, cadence, power; or, when it was typed in
    /// by hand, the recording itself), and this copy's id is remembered so it never comes twice.
    pub(crate) fn add(
        &mut self,
        store: &Store,
        act: &Activity,
        meta: &ActivityMeta,
    ) -> Result<Value, String> {
        if !meta.source_id.is_empty() {
            if let Some(id) = self.ids.get(&meta.source_id) {
                return Ok(json!({"id": id.to_string(), "duplicate": "same", "filled": []}));
            }
        }
        for id in self.overlapping(act) {
            let (mut old, mut old_meta) = store.get_with_meta(&id).map_err(|e| e.to_string())?;
            if !same::same_workout(&old, act) {
                continue;
            }
            let filled: Vec<&str> = if old_meta.manual && act.points.len() > 2 {
                // Typed in by hand there; recorded here: the recording takes its place, under the
                // name and notes already given.
                let name = std::mem::take(&mut old.name);
                old = act.clone();
                old.name = name;
                old_meta.manual = false;
                vec!["the recording"]
            } else {
                same::fill_in(&mut old, act)
            };
            // The sets a watch logged, when the entry here has none.
            let mut filled = filled;
            if old_meta.extra.workout.is_none() && meta.extra.workout.is_some() {
                old_meta.extra.workout = meta.extra.workout.clone();
                filled.push("the sets");
            }
            if !meta.source_id.is_empty() {
                old_meta.also_from.push(meta.source_id.clone());
                self.ids.insert(meta.source_id.clone(), id);
            }
            store
                .write_with_meta(&id, &old, &old_meta)
                .map_err(|e| e.to_string())?;
            return Ok(json!({"id": id.to_string(), "duplicate": "overlap", "filled": filled}));
        }
        let id = store
            .insert_with_meta(act, meta)
            .map_err(|e| e.to_string())?;
        if !meta.source_id.is_empty() {
            self.ids.insert(meta.source_id.clone(), id);
        }
        if let (Some(f), Some(l)) = (act.points.first(), act.points.last()) {
            self.spans.push((f.time_ms, l.time_ms, id));
        }
        Ok(json!({"id": id.to_string(), "duplicate": null, "filled": []}))
    }

    /// Saves a workout recorded here. Copies of it brought in earlier (from Health Connect, a
    /// Strava archive or a file) are joined into it, giving it what it lacked, and removed, so the
    /// log keeps one entry; their ids are remembered so they never come back. Returns the new
    /// activity's id and where the joined copies came from.
    pub(crate) fn save_recording(
        &mut self,
        store: &Store,
        mut act: Activity,
        extra: waypoint_core::model::MetaExtra,
    ) -> Result<Value, String> {
        let mut meta = ActivityMeta {
            extra,
            ..Default::default()
        };
        let mut joined = Vec::new();
        let mut olds = Vec::new();
        for id in self.overlapping(&act) {
            let (old, old_meta) = store.get_with_meta(&id).map_err(|e| e.to_string())?;
            if old_meta.source.is_empty() || !same::same_workout(&act, &old) {
                continue;
            }
            same::fill_in(&mut act, &old);
            meta.also_from
                .extend(std::iter::once(old_meta.source_id).filter(|s| !s.is_empty()));
            meta.also_from.extend(old_meta.also_from.iter().cloned());
            if !old_meta.notes.is_empty() && meta.notes.is_empty() {
                meta.notes = old_meta.notes.clone();
            }
            joined.push(old_meta.source.clone());
            olds.push(id);
        }
        let id = store
            .insert_with_meta(&act, &meta)
            .map_err(|e| e.to_string())?;
        // The copies go only once the recording is saved, and it keeps the places their ends
        // were shared with (second review of ADR 0032, M4).
        for old in olds {
            store
                .carry_pins(Some(&old), Some(&old), &id)
                .map_err(|e| e.to_string())?;
            store.delete(&old).map_err(|e| e.to_string())?;
            self.spans.retain(|(_, _, x)| *x != old);
        }
        for s in &meta.also_from {
            self.ids.insert(s.clone(), id);
        }
        Ok(json!({"id": id.to_string(), "joined": joined}))
    }
}

fn s_arg<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing '{k}'"))
}

fn open_zip(path: &str) -> Result<zip::ZipArchive<std::fs::File>, String> {
    let f = std::fs::File::open(path).map_err(|e| format!("could not open the archive: {e}"))?;
    zip::ZipArchive::new(f).map_err(|_| {
        "this file is not a ZIP archive (if it is on a cloud drive, save it to the phone first)"
            .to_string()
    })
}

/// Reads one file of the archive, unpacking a .gz, never more than [MAX_FILE_BYTES].
fn read_entry(z: &mut zip::ZipArchive<std::fs::File>, name: &str) -> Result<Vec<u8>, String> {
    let entry = z
        .by_name(name)
        .map_err(|_| format!("{name} is missing from the archive"))?;
    let mut raw = Vec::new();
    entry
        .take(MAX_FILE_BYTES + 1)
        .read_to_end(&mut raw)
        .map_err(|e| e.to_string())?;
    if raw.len() as u64 > MAX_FILE_BYTES {
        return Err(format!("{name} is too large"));
    }
    if !name.to_ascii_lowercase().ends_with(".gz") {
        return Ok(raw);
    }
    let mut out = Vec::new();
    flate2::read::GzDecoder::new(raw.as_slice())
        .take(MAX_FILE_BYTES + 1)
        .read_to_end(&mut out)
        .map_err(|_| format!("{name} could not be unpacked"))?;
    if out.len() as u64 > MAX_FILE_BYTES {
        return Err(format!("{name} is too large"));
    }
    Ok(out)
}

fn index(z: &mut zip::ZipArchive<std::fs::File>) -> Result<Vec<ArchiveEntry>, String> {
    let bytes = read_entry(z, "activities.csv")
        .map_err(|_| "this is not a Strava archive (activities.csv is missing)".to_string())?;
    let text = String::from_utf8(bytes).map_err(|_| "activities.csv is not text".to_string())?;
    strava::read_index(&text).map_err(|e| e.to_string())
}

/// What is in an archive: how many activities, how many with a recorded file.
pub(crate) fn scan(a: &Value) -> Result<Value, String> {
    let mut z = open_zip(s_arg(a, "path")?)?;
    let all = index(&mut z)?;
    let with_files = all.iter().filter(|e| e.file.is_some()).count();
    Ok(json!({"total": all.len(), "with_files": with_files}))
}

/// The activity for one index entry: its recorded file, or (typed in on Strava) a hand entry.
fn activity_of(
    z: &mut zip::ZipArchive<std::fs::File>,
    e: &ArchiveEntry,
) -> Result<(Activity, ActivityMeta), String> {
    // The archive is a file from outside: its words are cleaned as for any imported file.
    let notes = plain_notes(&e.description);
    let name = (!e.name.is_empty()).then(|| plain_name(&e.name));
    let mut meta = ActivityMeta {
        source: "Strava".into(),
        source_id: format!("strava:{}", e.id),
        notes: notes.clone(),
        ..Default::default()
    };
    let Some(file) = &e.file else {
        let (start, secs) = (e.start_ms.ok_or("no date")?, e.elapsed_s.ok_or("no time")?);
        let typed = name.as_deref().unwrap_or_default();
        let (act, hand) = edit::manual_activity(typed, e.sport, start, secs, e.distance_m, &notes)
            .map_err(|x| x.to_string())?;
        meta.manual = hand.manual;
        return Ok((act, meta));
    };
    let bytes = read_entry(z, file)?;
    let lower = file.to_ascii_lowercase();
    let inner = lower.strip_suffix(".gz").unwrap_or(&lower);
    let text = || String::from_utf8_lossy(&bytes).into_owned();
    let mut act = if inner.ends_with(".fit") {
        let (act, workout) = fit::parse_with_workout(&bytes).map_err(|x| x.to_string())?;
        meta.extra.workout = workout;
        act
    } else if inner.ends_with(".tcx") {
        // Strava's TCX files often start with spaces before the XML declaration.
        tcx::parse(text().trim_start()).map_err(|x| x.to_string())?
    } else if inner.ends_with(".gpx") {
        gpx::parse(&text()).map_err(|x| x.to_string())?
    } else {
        return Err(format!("{file}: not a GPX, TCX or FIT file"));
    };
    if act.points.is_empty() {
        return Err(format!("{file} has no recorded samples"));
    }
    if act.points.len() > MAX_IMPORT_POINTS {
        return Err(format!("{file} has more points than any real activity"));
    }
    // Strava's name and sport are the ones the person knows.
    act.name = name.unwrap_or_else(|| plain_name(&act.name));
    if e.sport != Sport::Other || act.sport == Sport::Other {
        act.sport = e.sport;
    }
    Ok((act, meta))
}

/// Imports the archive's activities [from, from + count) into the log, so the app can show
/// progress across calls: how many were added, already there, or could not be read.
pub(crate) fn import(a: &Value) -> Result<Value, String> {
    let path = s_arg(a, "path")?;
    let from = a.get("from").and_then(Value::as_u64).unwrap_or(0) as usize;
    let count = a
        .get("count")
        .and_then(Value::as_u64)
        .unwrap_or(25)
        .clamp(1, 200) as usize;
    let mut z = open_zip(path)?;
    let all = index(&mut z)?;
    let store = open_store(a)?;
    let key = format!(
        "{}|{path}",
        a.get("db").and_then(Value::as_str).unwrap_or("")
    );
    let log = log_ids(&store)?;
    let kept = IMPORT_INDEX
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .take()
        .filter(|k| from > 0 && k.key == key && k.next == from && k.log == log);
    let mut existing = match kept {
        Some(k) => k.existing,
        None => Existing::load(&store)?,
    };
    let (mut added, mut already, mut failed) = (0, 0, 0);
    let mut problems = Vec::new();
    for e in all.iter().skip(from).take(count) {
        match activity_of(&mut z, e).and_then(|(act, meta)| existing.add(&store, &act, &meta)) {
            Ok(r) if r["duplicate"].is_null() => added += 1,
            Ok(_) => already += 1,
            Err(why) => {
                failed += 1;
                if problems.len() < 5 {
                    let name = if e.name.is_empty() {
                        e.id.clone()
                    } else {
                        plain_name(&e.name)
                    };
                    problems.push(format!("{name}: {why}"));
                }
            }
        }
    }
    let next = (from + count).min(all.len());
    if next < all.len() {
        *IMPORT_INDEX.lock().unwrap_or_else(|p| p.into_inner()) = Some(ImportIndex {
            key,
            next,
            log: log_ids(&store)?,
            existing,
        });
    }
    Ok(json!({
        "added": added, "already": already, "failed": failed,
        "next": next, "total": all.len(), "problems": problems,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use waypoint_core::crypto::SecretKey;
    use waypoint_core::TrackPoint;

    const T0: i64 = 1_762_065_072_000;

    fn run(start: i64, secs: i64, hr: Option<u16>) -> Activity {
        Activity {
            name: "Morning run".into(),
            sport: Sport::Run,
            points: (0..=secs)
                .map(|i| {
                    let mut p = TrackPoint::new(start + i * 1000, 47.0 + i as f64 * 3e-5, 8.0);
                    p.hr_bpm = hr;
                    p
                })
                .collect(),
        }
    }

    #[test]
    fn a_recording_absorbs_the_copy_brought_in_before_and_it_never_comes_back() {
        let store = Store::open_in_memory(SecretKey::from_bytes([7; 32])).unwrap();
        let copy = ActivityMeta {
            source: "Samsung Health".into(),
            source_id: "hc:watch".into(),
            notes: "Felt good".into(),
            ..Default::default()
        };
        let mut log = Existing::load(&store).unwrap();
        log.add(&store, &run(T0 + 30_000, 1700, Some(150)), &copy)
            .unwrap();

        // The phone recorded the same run, without heart rate.
        let saved = Existing::load(&store)
            .unwrap()
            .save_recording(&store, run(T0, 1800, None), Default::default())
            .unwrap();
        assert_eq!(saved["joined"], json!(["Samsung Health"]));
        let all = store.load_all_with_meta().unwrap();
        assert_eq!(all.len(), 1, "one workout, one entry");
        let (_, act, meta) = &all[0];
        assert!(
            act.points.iter().filter(|p| p.hr_bpm == Some(150)).count() > 1600,
            "its heart rate came along"
        );
        assert!(meta.source.is_empty(), "recorded here");
        assert_eq!(meta.notes, "Felt good");
        assert_eq!(meta.also_from, ["hc:watch"]);
        // The activity says so.
        let summary = waypoint_core::summary::ActivitySummary::of_with_meta(act, meta);
        assert_eq!(summary.joined, ["Health Connect"]);

        // Bringing in the watch copy again finds it in the recording.
        let again = Existing::load(&store)
            .unwrap()
            .add(&store, &run(T0 + 30_000, 1700, Some(150)), &copy)
            .unwrap();
        assert_eq!(again["duplicate"], "same");
        assert_eq!(store.load_all_with_meta().unwrap().len(), 1);
    }

    #[test]
    fn a_workout_typed_in_by_hand_takes_the_recording_when_one_arrives() {
        let store = Store::open_in_memory(SecretKey::from_bytes([7; 32])).unwrap();
        let (hand, mut hand_meta) =
            edit::manual_activity("Long run", Sport::Run, T0, 1800, Some(5000.0), "typed in")
                .unwrap();
        hand_meta.source = "Strava".into();
        hand_meta.source_id = "strava:9".into();
        let mut log = Existing::load(&store).unwrap();
        log.add(&store, &hand, &hand_meta).unwrap();
        let r = log
            .add(
                &store,
                &run(T0, 1800, Some(140)),
                &ActivityMeta {
                    source: "Fitbit".into(),
                    source_id: "hc:f".into(),
                    ..Default::default()
                },
            )
            .unwrap();
        assert_eq!(r["filled"], json!(["the recording"]));
        let all = store.load_all_with_meta().unwrap();
        assert_eq!(all.len(), 1);
        let (_, act, meta) = &all[0];
        assert_eq!(act.name, "Long run", "the name given is kept");
        assert!(!meta.manual);
        assert!(act.points.len() > 1000);
    }
}
