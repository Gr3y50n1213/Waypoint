//! FIT reading (via the `fitparser` crate) and a minimal FIT activity writer.
//!
//! The writer emits file_id, record, session and activity messages. The activity name is
//! not stored in FIT, so it is lost on a round trip.

use crate::model::{Activity, Sport, TrackPoint};
use fitparser::profile::MesgNum;
use fitparser::Value;

#[derive(Debug, thiserror::Error)]
pub enum FitError {
    #[error("invalid FIT file: {0}")]
    Decode(String),
    #[error("activity has no samples to write")]
    Empty,
}

/// Seconds between the Unix epoch and the FIT epoch (1989-12-31 00:00:00 UTC).
const FIT_EPOCH_OFFSET_S: i64 = 631_065_600;
const SEMICIRCLE_PER_DEG: f64 = 2_147_483_648.0 / 180.0;

fn num(v: &Value) -> Option<f64> {
    Some(match v {
        Value::Byte(x) | Value::Enum(x) | Value::UInt8(x) | Value::UInt8z(x) => f64::from(*x),
        Value::SInt8(x) => f64::from(*x),
        Value::SInt16(x) => f64::from(*x),
        Value::UInt16(x) | Value::UInt16z(x) => f64::from(*x),
        Value::SInt32(x) => f64::from(*x),
        Value::UInt32(x) | Value::UInt32z(x) => f64::from(*x),
        Value::Float32(x) => f64::from(*x),
        Value::Float64(x) => *x,
        Value::SInt64(x) => *x as f64,
        Value::UInt64(x) | Value::UInt64z(x) => *x as f64,
        _ => return None,
    })
}

/// The sport for a session's FIT sport and sub-sport names (the sport table maps the numbers).
fn sport_from(sport: Option<&str>, sub: Option<&str>) -> Sport {
    use fitparser::profile::field_types::{Sport as FitSport, SubSport};
    let s = sport.map(|x| FitSport::from(x).as_u8()).unwrap_or(0);
    let b = sub.map(|x| SubSport::from(x).as_u8()).unwrap_or(0);
    crate::sports::from_fit(s, b).0
}

/// Parses record messages (time, position, altitude, HR, cadence, distance, power).
pub fn parse(bytes: &[u8]) -> Result<Activity, FitError> {
    parse_with_workout(bytes).map(|(act, _)| act)
}

/// A name for a FIT exercise category ("bench_press" is "Bench press"). Watches name the
/// category, not the exact exercise, so that is all an imported set can honestly say.
fn category_name(cat: &str) -> String {
    match cat {
        "pull_up" => "Pull-up".into(),
        "push_up" => "Push-up".into(),
        "sit_up" => "Sit-up".into(),
        "flye" => "Fly".into(),
        "warm_up" => "Warm-up".into(),
        "unknown" | "" => "Exercise".into(),
        _ => {
            let words = cat.replace('_', " ");
            let mut c = words.chars();
            match c.next() {
                Some(f) => f.to_uppercase().chain(c).collect(),
                None => "Exercise".into(),
            }
        }
    }
}

/// One set from a FIT `set` message (global 225), as a watch logged it.
struct FitSet {
    active: bool,
    end_ms: Option<i64>,
    start_ms: Option<i64>,
    secs: Option<f64>,
    reps: Option<u32>,
    kg: Option<f64>,
    category: String,
}

/// The sets a watch logged (Garmin and others write `set` messages for strength), as a
/// workout: active sets in the order done, one exercise per run of the same category; the rest
/// after each comes from the rest sets. None when there are no active sets.
fn workout_from_sets(sets: &[FitSet]) -> Option<crate::workout::WorkoutLog> {
    use crate::workout::{ExerciseEntry, SetKind, WorkoutLog, WorkoutSet};
    let mut log = WorkoutLog::default();
    for s in sets {
        if !s.active {
            // A rest set: how long the rest was, for the exercise before it.
            if let (Some(e), Some(secs)) = (log.exercises.last_mut(), s.secs) {
                if e.rest_s == 0 && (5.0..=900.0).contains(&secs) {
                    e.rest_s = secs.round() as u32;
                }
            }
            continue;
        }
        let reps = s.reps.filter(|r| (1..=1000).contains(r));
        // No weight, or 0: a bodyweight set. More than any lift on record is not believed.
        let kg = s.kg.filter(|w| w.is_finite() && *w > 0.0 && *w <= 600.0);
        let secs = s
            .secs
            .filter(|x| x.is_finite() && *x > 0.0 && *x <= 86_400.0);
        let done = s
            .end_ms
            .or_else(|| s.start_ms.zip(secs).map(|(t, d)| t + (d * 1000.0) as i64));
        let set = WorkoutSet {
            kind: SetKind::default(),
            weight_kg: kg,
            reps,
            // A set with no reps was held for time (a plank): its length is what was done.
            duration_s: if reps.is_none() {
                secs.map(|x| x.round() as u32)
            } else {
                None
            },
            distance_m: None,
            done_ms: Some(done.unwrap_or(0)),
        };
        if reps.is_none() && set.duration_s.is_none() {
            continue; // nothing was recorded for it
        }
        let id = format!(
            "fit:{}",
            if s.category.is_empty() {
                "unknown"
            } else {
                &s.category
            }
        );
        match log.exercises.last_mut() {
            Some(e) if e.exercise == id => e.sets.push(set),
            _ => log.exercises.push(ExerciseEntry {
                exercise: id,
                name: category_name(&s.category),
                sets: vec![set],
                rest_s: 0,
                note: String::new(),
            }),
        }
    }
    if log.exercises.len() > 200 {
        log.exercises.truncate(200);
    }
    (!log.is_empty()).then_some(log)
}

/// Like [parse], also giving the strength sets the file holds, as a workout.
pub fn parse_with_workout(
    bytes: &[u8],
) -> Result<(Activity, Option<crate::workout::WorkoutLog>), FitError> {
    let records = fitparser::from_bytes(bytes).map_err(|e| FitError::Decode(e.to_string()))?;
    if records.is_empty() {
        return Err(FitError::Decode("no messages in file".into()));
    }
    let mut act = Activity {
        name: String::new(),
        sport: Sport::Other,
        points: Vec::new(),
    };
    let (mut sport, mut sub): (Option<String>, Option<String>) = (None, None);
    let mut sets: Vec<FitSet> = Vec::new();
    for r in &records {
        match r.kind() {
            MesgNum::Set if sets.len() < 5000 => {
                let mut x = FitSet {
                    active: true,
                    end_ms: None,
                    start_ms: None,
                    secs: None,
                    reps: None,
                    kg: None,
                    category: String::new(),
                };
                for f in r.fields() {
                    match (f.name(), f.value()) {
                        ("timestamp", Value::Timestamp(t)) => x.end_ms = Some(t.timestamp_millis()),
                        ("start_time", Value::Timestamp(t)) => {
                            x.start_ms = Some(t.timestamp_millis())
                        }
                        ("duration", v) => x.secs = num(v),
                        ("repetitions", v) => x.reps = num(v).map(|r| r as u32),
                        ("weight", v) => x.kg = num(v),
                        ("set_type", Value::String(t)) => x.active = t != "rest",
                        ("set_type", v) => x.active = num(v) != Some(0.0),
                        ("category", Value::String(c)) => x.category = c.clone(),
                        ("category", Value::Array(a)) => {
                            if let Some(Value::String(c)) = a.first() {
                                x.category = c.clone();
                            }
                        }
                        _ => {}
                    }
                }
                // Only names made of letters and underscores, as the FIT profile has them.
                if !x
                    .category
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c == '_')
                    || x.category.len() > 40
                {
                    x.category = String::new();
                }
                sets.push(x);
            }
            MesgNum::Session => {
                for f in r.fields() {
                    match (f.name(), f.value()) {
                        ("sport", Value::String(s)) => sport = Some(s.clone()),
                        ("sub_sport", Value::String(s)) => sub = Some(s.clone()),
                        _ => {}
                    }
                }
            }
            MesgNum::Record => {
                let mut p = TrackPoint::without_position(0);
                let (mut lat, mut lon) = (None, None);
                let mut have_time = false;
                for f in r.fields() {
                    match (f.name(), f.value()) {
                        ("timestamp", Value::Timestamp(t)) => {
                            p.time_ms = t.timestamp_millis();
                            have_time = true;
                        }
                        ("position_lat", v) => lat = num(v).map(|x| x / SEMICIRCLE_PER_DEG),
                        ("position_long", v) => lon = num(v).map(|x| x / SEMICIRCLE_PER_DEG),
                        ("altitude" | "enhanced_altitude", v) => {
                            p.ele_m = num(v).and_then(crate::model::real_height)
                        }
                        ("heart_rate", v) => {
                            p.hr_bpm = num(v).and_then(crate::model::real_heart_rate)
                        }
                        ("cadence", v) => p.cadence = num(v).and_then(crate::model::real_cadence),
                        ("power", v) => p.power_w = num(v).and_then(crate::model::real_power),
                        ("distance", v) => p.dist_m = num(v).and_then(crate::model::real_distance),
                        _ => {}
                    }
                }
                if !have_time {
                    continue;
                }
                if let (Some(la), Some(lo)) = (lat, lon) {
                    if (-90.0..=90.0).contains(&la) && (-180.0..=180.0).contains(&lo) {
                        p.pos = Some((la, lo));
                    }
                }
                act.points.push(p);
            }
            _ => {}
        }
    }
    act.sport = sport_from(sport.as_deref(), sub.as_deref());
    Ok((act, workout_from_sets(&sets)))
}

fn crc16(mut crc: u16, bytes: &[u8]) -> u16 {
    const T: [u16; 16] = [
        0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401, 0xA001, 0x6C00, 0x7800,
        0xB401, 0x5000, 0x9C01, 0x8801, 0x4400,
    ];
    for &b in bytes {
        let mut tmp = T[(crc & 0xF) as usize];
        crc = (crc >> 4) & 0x0FFF;
        crc = crc ^ tmp ^ T[(b & 0xF) as usize];
        tmp = T[(crc & 0xF) as usize];
        crc = (crc >> 4) & 0x0FFF;
        crc = crc ^ tmp ^ T[((b >> 4) & 0xF) as usize];
    }
    crc
}

fn definition(out: &mut Vec<u8>, local: u8, global: u16, fields: &[(u8, u8, u8)]) {
    out.push(0x40 | local);
    out.push(0); // reserved
    out.push(0); // little endian
    out.extend_from_slice(&global.to_le_bytes());
    out.push(fields.len() as u8);
    for &(num, size, base) in fields {
        out.extend_from_slice(&[num, size, base]);
    }
}

fn fit_time(ms: i64) -> u32 {
    ((ms.div_euclid(1000)) - FIT_EPOCH_OFFSET_S).clamp(0, i64::from(u32::MAX - 1)) as u32
}

fn sport_codes(s: Sport) -> (u8, u8) {
    crate::sports::def(s).fit
}

/// The FIT exercise category (profile type `exercise_category`) for a library exercise id, or
/// None when no category fits (the set is still written, without one).
pub fn exercise_category(id: &str) -> Option<u16> {
    let x = id.trim_start_matches("own:");
    let has = |w: &str| x.contains(w);
    Some(match () {
        _ if has("bench_press") || has("chest_press") || has("floor_press") => 0,
        _ if has("calf_raise") => 1,
        _ if has("carry") => 3,
        _ if has("woodchop") => 4,
        _ if has("crunch") => 6,
        _ if has("deadlift") || x == "rack_pull" || x == "good_morning" => 8,
        _ if has("_fly") || x == "pec_deck" || x == "reverse_pec_deck" => 9,
        _ if has("glute_bridge") || has("hip_thrust") => 10,
        _ if x == "kettlebell_swing" => 12,
        _ if x == "back_extension" || x == "superman" => 13,
        _ if has("lateral_raise") || has("front_raise") => 14,
        _ if has("leg_curl") || x == "nordic_hamstring_curl" => 15,
        _ if has("leg_raise") || has("knee_raise") => 16,
        _ if has("lunge") || has("split_squat") || x == "step_up" => 17,
        _ if has("clean") || has("snatch") || x == "push_press" || x == "barbell_thruster" => 18,
        _ if has("plank") => 19,
        _ if x == "box_jump" || x == "jump_squat" || x == "burpee" => 20,
        _ if has("pull_up") || x == "chin_up" || has("lat_pulldown") => 21,
        _ if has("push_up") => 22,
        _ if has("_row") || x == "inverted_row" || x == "face_pull" => 23,
        _ if has("shoulder_press") || has("overhead_press") || x == "arnold_press" => 24,
        _ if has("shrug") => 26,
        _ if x == "sit_up" || x == "v_up" => 27,
        _ if has("squat") && !has("hold") => 28,
        _ if has("triceps") || has("pushdown") || x == "skull_crusher" => 30,
        _ if has("curl") && !has("wrist") => 7,
        _ => return None,
    })
}

/// Writes a FIT activity file.
pub fn write(act: &Activity) -> Result<Vec<u8>, FitError> {
    write_with_workout(act, None)
}

/// Writes a FIT activity file, with a strength workout's ticked sets as FIT `set` messages
/// (repetitions, weight, time, and the exercise category where one fits).
pub fn write_with_workout(
    act: &Activity,
    workout: Option<&crate::workout::WorkoutLog>,
) -> Result<Vec<u8>, FitError> {
    let (first, last) = match (act.points.first(), act.points.last()) {
        (Some(a), Some(b)) => (a, b),
        _ => return Err(FitError::Empty),
    };
    let start = fit_time(first.time_ms);
    let end = fit_time(last.time_ms);
    let elapsed_ms = (last.time_ms - first.time_ms).max(0) as u32;
    let dist_cm = (crate::stats::distance_m(&act.points) * 100.0).round() as u32;
    let (sport, sub_sport) = sport_codes(act.sport);

    let mut d: Vec<u8> = Vec::new();
    // file_id (global 0), local 0.
    definition(
        &mut d,
        0,
        0,
        &[(0, 1, 0x00), (1, 2, 0x84), (2, 2, 0x84), (4, 4, 0x86)],
    );
    d.push(0x00);
    d.push(4); // type = activity
    d.extend_from_slice(&255u16.to_le_bytes()); // manufacturer = development
    d.extend_from_slice(&0u16.to_le_bytes());
    d.extend_from_slice(&start.to_le_bytes());
    // record (global 20), local 1.
    definition(
        &mut d,
        1,
        20,
        &[
            (253, 4, 0x86),
            (0, 4, 0x85),
            (1, 4, 0x85),
            (2, 2, 0x84),
            (3, 1, 0x02),
            (4, 1, 0x02),
            (5, 4, 0x86),
            (7, 2, 0x84),
        ],
    );
    for p in &act.points {
        d.push(0x01);
        d.extend_from_slice(&fit_time(p.time_ms).to_le_bytes());
        match p.pos {
            Some((la, lo)) => {
                d.extend_from_slice(&((la * SEMICIRCLE_PER_DEG).round() as i32).to_le_bytes());
                d.extend_from_slice(&((lo * SEMICIRCLE_PER_DEG).round() as i32).to_le_bytes());
            }
            None => {
                d.extend_from_slice(&0x7FFF_FFFFi32.to_le_bytes());
                d.extend_from_slice(&0x7FFF_FFFFi32.to_le_bytes());
            }
        }
        let alt = p
            .ele_m
            .map(|e| (((e + 500.0) * 5.0).round().clamp(0.0, 65534.0)) as u16)
            .unwrap_or(0xFFFF);
        d.extend_from_slice(&alt.to_le_bytes());
        d.push(p.hr_bpm.map(|x| x.min(254) as u8).unwrap_or(0xFF));
        d.push(p.cadence.map(|x| x.min(254) as u8).unwrap_or(0xFF));
        let dist = p
            .dist_m
            .map(|x| (x * 100.0).round().clamp(0.0, 4_294_967_294.0) as u32)
            .unwrap_or(0xFFFF_FFFF);
        d.extend_from_slice(&dist.to_le_bytes());
        d.extend_from_slice(
            &p.power_w
                .map(|x| x.min(65534))
                .unwrap_or(0xFFFF)
                .to_le_bytes(),
        );
    }
    // session (global 18), local 2.
    definition(
        &mut d,
        2,
        18,
        &[
            (253, 4, 0x86),
            (2, 4, 0x86),
            (7, 4, 0x86),
            (8, 4, 0x86),
            (9, 4, 0x86),
            (5, 1, 0x00),
            (6, 1, 0x00),
            (0, 1, 0x00),
            (1, 1, 0x00),
        ],
    );
    d.push(0x02);
    d.extend_from_slice(&end.to_le_bytes());
    d.extend_from_slice(&start.to_le_bytes());
    d.extend_from_slice(&elapsed_ms.to_le_bytes());
    d.extend_from_slice(&elapsed_ms.to_le_bytes());
    d.extend_from_slice(&dist_cm.to_le_bytes());
    d.extend_from_slice(&[sport, sub_sport, 8, 1]); // sport, sub_sport, event=session, type=stop
                                                    // set (global 225), local 4: one per ticked set, in the order they were done.
    if let Some(w) = workout {
        let mut sets: Vec<(&crate::workout::ExerciseEntry, &crate::workout::WorkoutSet)> = w
            .exercises
            .iter()
            .flat_map(|e| e.sets.iter().map(move |s| (e, s)))
            .filter(|(_, s)| s.done_ms.is_some())
            .collect();
        sets.sort_by_key(|(_, s)| s.done_ms);
        if !sets.is_empty() {
            definition(
                &mut d,
                4,
                225,
                &[
                    (254, 4, 0x86), // timestamp: when it ended
                    (0, 4, 0x86),   // duration, ms
                    (3, 2, 0x84),   // repetitions
                    (4, 2, 0x84),   // weight, kg x 16
                    (5, 1, 0x00),   // set type: active
                    (6, 4, 0x86),   // start time
                    (7, 2, 0x84),   // exercise category
                    (9, 2, 0x84),   // weight display unit: kilogram
                    (10, 2, 0x84),  // message index
                ],
            );
            for (i, (e, s)) in sets.iter().enumerate() {
                let done = s.done_ms.unwrap_or(first.time_ms);
                let secs = s
                    .duration_s
                    .map(i64::from)
                    .unwrap_or_else(|| (i64::from(s.reps.unwrap_or(0)) * 4).max(20));
                d.push(0x04);
                d.extend_from_slice(&fit_time(done).to_le_bytes());
                d.extend_from_slice(&((secs.clamp(0, 86_400) * 1000) as u32).to_le_bytes());
                d.extend_from_slice(
                    &s.reps
                        .map(|r| r.min(65_534) as u16)
                        .unwrap_or(0xFFFF)
                        .to_le_bytes(),
                );
                let wt = s
                    .weight_kg
                    .filter(|w| w.is_finite() && *w >= 0.0)
                    .map(|w| (w * 16.0).round().min(65_534.0) as u16)
                    .unwrap_or(0xFFFF);
                d.extend_from_slice(&wt.to_le_bytes());
                d.push(1);
                d.extend_from_slice(&fit_time(done - secs * 1000).to_le_bytes());
                d.extend_from_slice(
                    &exercise_category(&e.exercise)
                        .unwrap_or(0xFFFF)
                        .to_le_bytes(),
                );
                d.extend_from_slice(&1u16.to_le_bytes());
                d.extend_from_slice(&(i.min(65_534) as u16).to_le_bytes());
            }
        }
    }
    // activity (global 34), local 3.
    definition(
        &mut d,
        3,
        34,
        &[
            (253, 4, 0x86),
            (0, 4, 0x86),
            (1, 2, 0x84),
            (2, 1, 0x00),
            (3, 1, 0x00),
            (4, 1, 0x00),
        ],
    );
    d.push(0x03);
    d.extend_from_slice(&end.to_le_bytes());
    d.extend_from_slice(&elapsed_ms.to_le_bytes());
    d.extend_from_slice(&1u16.to_le_bytes());
    d.extend_from_slice(&[0, 26, 1]); // type=manual, event=activity, type=stop

    let mut out: Vec<u8> = Vec::with_capacity(d.len() + 16);
    out.push(14);
    out.push(0x20); // protocol 2.0
    out.extend_from_slice(&2140u16.to_le_bytes()); // profile version
    out.extend_from_slice(&(d.len() as u32).to_le_bytes());
    out.extend_from_slice(b".FIT");
    let hcrc = crc16(0, &out);
    out.extend_from_slice(&hcrc.to_le_bytes());
    out.extend_from_slice(&d);
    let fcrc = crc16(0, &out);
    out.extend_from_slice(&fcrc.to_le_bytes());
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(sport: Sport) -> Activity {
        let pts = (0..30)
            .map(|i| {
                let mut p = TrackPoint::new(
                    1_767_254_400_000 + i * 1000,
                    47.0 + i as f64 * 1e-4,
                    8.0 - i as f64 * 1e-4,
                );
                p.ele_m = Some(400.0 + i as f64 * 0.4);
                p.hr_bpm = Some(130 + i as u16);
                p.cadence = Some(88);
                p.power_w = Some(210);
                p.dist_m = Some(i as f64 * 11.12);
                p
            })
            .collect();
        Activity {
            name: String::new(),
            sport,
            points: pts,
        }
    }

    #[test]
    fn a_workout_writes_its_ticked_sets_as_set_messages() {
        use crate::workout::{ExerciseEntry, SetKind, WorkoutLog, WorkoutSet};
        let mut a = sample(Sport::Strength);
        for p in &mut a.points {
            p.pos = None;
        }
        let t0 = a.points[0].time_ms;
        let set = |w: f64, r: u32, done: Option<i64>| WorkoutSet {
            kind: SetKind::Normal,
            weight_kg: Some(w),
            reps: Some(r),
            duration_s: None,
            distance_m: None,
            done_ms: done,
        };
        let w = WorkoutLog {
            exercises: vec![ExerciseEntry {
                exercise: "barbell_bench_press".into(),
                name: "Bench".into(),
                sets: vec![
                    set(60.0, 8, Some(t0 + 10_000)),
                    set(62.5, 6, Some(t0 + 25_000)),
                    set(65.0, 5, None),
                ],
                rest_s: 120,
                note: String::new(),
            }],
            routine: String::new(),
        };
        let bytes = write_with_workout(&a, Some(&w)).unwrap();
        // Still a valid activity for our reader...
        assert_eq!(parse(&bytes).unwrap().sport, Sport::Strength);
        // ...and an independent decoder finds two sets: the third was never ticked.
        let recs = fitparser::from_bytes(&bytes).unwrap();
        let sets: Vec<_> = recs
            .iter()
            .filter(|r| r.kind() == fitparser::profile::MesgNum::Set)
            .collect();
        assert_eq!(sets.len(), 2);
        let field = |r: &fitparser::FitDataRecord, n: &str| {
            r.fields()
                .iter()
                .find(|f| f.name() == n)
                .map(|f| f.value().to_string())
        };
        assert_eq!(field(sets[1], "repetitions").as_deref(), Some("6"));
        assert!(field(sets[1], "weight").unwrap().starts_with("62.5"));
        assert_eq!(field(sets[0], "category").as_deref(), Some("bench_press"));
        assert_eq!(exercise_category("barbell_back_squat"), Some(28));
        assert_eq!(exercise_category("childs_pose"), None);
    }

    #[test]
    fn sets_in_a_fit_file_come_back_as_a_workout_named_by_category() {
        use crate::workout::{ExerciseEntry, SetKind, WorkoutLog, WorkoutSet};
        let mut a = sample(Sport::Strength);
        for p in &mut a.points {
            p.pos = None;
        }
        let t0 = a.points[0].time_ms;
        let set = |w: Option<f64>, r: u32, at: i64| WorkoutSet {
            kind: SetKind::Normal,
            weight_kg: w,
            reps: Some(r),
            duration_s: None,
            distance_m: None,
            done_ms: Some(t0 + at),
        };
        let entry = |id: &str, sets: Vec<WorkoutSet>| ExerciseEntry {
            exercise: id.into(),
            name: id.into(),
            sets,
            rest_s: 90,
            note: String::new(),
        };
        let w = WorkoutLog {
            exercises: vec![
                entry(
                    "dumbbell_bench_press",
                    vec![set(Some(60.0), 8, 10_000), set(Some(62.5), 6, 25_000)],
                ),
                entry("pull_up", vec![set(None, 10, 40_000)]),
            ],
            routine: String::new(),
        };
        let bytes = write_with_workout(&a, Some(&w)).unwrap();
        let (act, got) = parse_with_workout(&bytes).unwrap();
        assert_eq!(act.sport, Sport::Strength);
        let got = got.expect("the sets come back");
        assert_eq!(got.exercises.len(), 2);
        // The watch names the category, not which bench press: that is all we claim.
        assert_eq!(got.exercises[0].exercise, "fit:bench_press");
        assert_eq!(got.exercises[0].name, "Bench press");
        let s = &got.exercises[0].sets;
        assert_eq!((s[0].weight_kg, s[0].reps), (Some(60.0), Some(8)));
        assert_eq!((s[1].weight_kg, s[1].reps), (Some(62.5), Some(6)));
        assert_eq!(s[1].done_ms, Some(t0 + 25_000));
        assert_eq!(got.exercises[1].name, "Pull-up");
        assert_eq!(got.exercises[1].sets[0].weight_kg, None, "bodyweight");
        assert!((got.volume_kg() - (60.0 * 8.0 + 62.5 * 6.0)).abs() < 1e-9);
        // A file with no sets has no workout.
        assert!(parse_with_workout(&write(&a).unwrap()).unwrap().1.is_none());
    }

    #[test]
    fn crc_known_value() {
        // Empty input keeps the seed; a single zero byte from seed 0 stays 0.
        assert_eq!(crc16(0, &[]), 0);
        assert_eq!(crc16(0, &[0]), 0);
        assert_ne!(crc16(0, b"123456789"), 0);
    }

    #[test]
    fn round_trip_through_independent_decoder() {
        // Every sport survives a FIT file, read back by an independent decoder.
        for &sport in Sport::all().iter().filter(|s| **s != Sport::Other) {
            let a = sample(sport);
            let bytes = write(&a).unwrap();
            let b = parse(&bytes).expect("fitparser must accept our file (CRC and structure)");
            assert_eq!(b.sport, sport);
            assert_eq!(b.points.len(), a.points.len());
            for (x, y) in a.points.iter().zip(&b.points) {
                assert_eq!(x.time_ms, y.time_ms);
                let (xa, xo) = x.pos.unwrap();
                let (ya, yo) = y.pos.expect("position");
                assert!(
                    (xa - ya).abs() < 1e-6 && (xo - yo).abs() < 1e-6,
                    "{xa} {ya}"
                );
                assert!((x.ele_m.unwrap() - y.ele_m.unwrap()).abs() < 0.2);
                assert_eq!(x.hr_bpm, y.hr_bpm);
                assert_eq!(x.cadence, y.cadence);
                assert_eq!(x.power_w, y.power_w);
                assert!((x.dist_m.unwrap() - y.dist_m.unwrap()).abs() < 0.01);
            }
        }
    }

    #[test]
    fn positionless_points_round_trip() {
        let mut a = sample(Sport::Ride);
        for p in &mut a.points {
            p.pos = None;
        }
        let b = parse(&write(&a).unwrap()).unwrap();
        assert!(b.points.iter().all(|p| p.pos.is_none()));
    }

    #[test]
    fn corrupt_files_are_rejected() {
        let mut bytes = write(&sample(Sport::Run)).unwrap();
        let n = bytes.len();
        bytes[n / 2] ^= 0xFF; // flip a byte in the body
        assert!(parse(&bytes).is_err(), "CRC must catch corruption");
        assert!(parse(&[]).is_err());
        assert!(parse(b"not a fit file at all").is_err());
        assert!(matches!(
            write(&Activity {
                name: String::new(),
                sport: Sport::Run,
                points: vec![]
            }),
            Err(FitError::Empty)
        ));
    }
}
