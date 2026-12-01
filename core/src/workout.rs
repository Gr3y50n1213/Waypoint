//! Strength workouts (Stage 5, ADR 0026, docs/plan-stage5.md section 5): the exercises and sets
//! of a workout, its numbers, and records per exercise.
//!
//! Stored in the activity's extras (tag 4) as postcard behind a version byte; never change a
//! stored struct's fields, add a new version and keep reading the old ones.
//!
//! Numbers (docs/metrics.md, "Strength"):
//! - Volume: weight times reps over done, non-warm-up sets.
//! - Estimated 1RM (Epley): weight times (1 + reps / 30) for 2 to 12 reps; a single is the weight
//!   itself; nothing beyond 12 reps (the formula is not reliable there). Always an estimate.
//! - Weights are kept in kilograms at full precision (pounds are shown by conversion).

use serde::{Deserialize, Serialize};

/// The version byte in front of a stored workout.
pub const WORKOUT_V1: u8 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum SetKind {
    #[default]
    Normal,
    /// Not counted in volume or records.
    Warmup,
    Drop,
    Failure,
}

/// One set. What it holds depends on the exercise: weight and reps, reps only, time, or
/// distance and time.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct WorkoutSet {
    pub kind: SetKind,
    pub weight_kg: Option<f64>,
    pub reps: Option<u32>,
    pub duration_s: Option<u32>,
    pub distance_m: Option<f64>,
    /// When it was ticked as done; a set never ticked is planned, not done.
    pub done_ms: Option<i64>,
}

impl WorkoutSet {
    pub fn done(&self) -> bool {
        self.done_ms.is_some()
    }

    /// Counts for volume and records: done and not a warm-up.
    pub fn counts(&self) -> bool {
        self.done() && self.kind != SetKind::Warmup
    }

    /// Weight times reps, for a counted set with both.
    pub fn volume_kg(&self) -> f64 {
        match (self.counts(), self.weight_kg, self.reps) {
            (true, Some(w), Some(r)) if w > 0.0 => w * f64::from(r),
            _ => 0.0,
        }
    }

    /// The estimated one-rep maximum of a counted set (see the module note), or None.
    pub fn e1rm_kg(&self) -> Option<f64> {
        if !self.counts() {
            return None;
        }
        epley(self.weight_kg?, self.reps?)
    }
}

/// Epley's estimate: a single is the weight; 2 to 12 reps, weight times (1 + reps / 30);
/// otherwise none.
pub fn epley(weight_kg: f64, reps: u32) -> Option<f64> {
    // Not a number, zero or less: no estimate.
    if weight_kg.is_nan() || weight_kg <= 0.0 {
        return None;
    }
    match reps {
        1 => Some(weight_kg),
        2..=12 => Some(weight_kg * (1.0 + f64::from(reps) / 30.0)),
        _ => None,
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct ExerciseEntry {
    /// The library id ("barbell_bench_press") or an own exercise ("own:<id>").
    pub exercise: String,
    /// Its name when the workout was done (kept even if the library changes).
    pub name: String,
    pub sets: Vec<WorkoutSet>,
    /// Rest after each set, seconds.
    pub rest_s: u32,
    pub note: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct WorkoutLog {
    pub exercises: Vec<ExerciseEntry>,
    /// The routine it was started from, if any.
    pub routine: String,
}

impl WorkoutLog {
    pub fn is_empty(&self) -> bool {
        self.exercises.is_empty()
    }

    /// Total volume in kilograms (see the module note).
    pub fn volume_kg(&self) -> f64 {
        self.exercises
            .iter()
            .flat_map(|e| &e.sets)
            .map(WorkoutSet::volume_kg)
            .sum()
    }

    /// Sets done (warm-ups included: they were done).
    pub fn sets_done(&self) -> usize {
        self.exercises
            .iter()
            .flat_map(|e| &e.sets)
            .filter(|s| s.done())
            .count()
    }

    pub fn reps_done(&self) -> u32 {
        self.exercises
            .iter()
            .flat_map(|e| &e.sets)
            .filter(|s| s.counts())
            .filter_map(|s| s.reps)
            .sum()
    }

    /// Stored form: a version byte, then the log.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = vec![WORKOUT_V1];
        out.extend(postcard::to_stdvec(self).unwrap_or_default());
        out
    }

    /// Reads a stored log; None for a version this app does not know (kept as an unknown
    /// extras tag by the store, so nothing is lost).
    pub fn decode(bytes: &[u8]) -> Option<WorkoutLog> {
        match bytes.split_first() {
            Some((&WORKOUT_V1, rest)) => postcard::from_bytes(rest).ok(),
            _ => None,
        }
    }
}

/// Bests for one exercise.
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct ExerciseBests {
    pub heaviest_kg: Option<f64>,
    pub best_e1rm_kg: Option<f64>,
    /// Most reps in one set, and the weight it was done at (None for bodyweight).
    pub most_reps: Option<(u32, Option<f64>)>,
    pub best_set_volume_kg: Option<f64>,
    pub best_session_volume_kg: Option<f64>,
    pub longest_s: Option<u32>,
    pub sessions: u32,
}

fn max_opt(a: Option<f64>, b: f64) -> Option<f64> {
    Some(a.map_or(b, |x| x.max(b)))
}

impl ExerciseBests {
    /// Adds one workout's sets of this exercise.
    pub fn add(&mut self, e: &ExerciseEntry) {
        let counted: Vec<&WorkoutSet> = e.sets.iter().filter(|s| s.counts()).collect();
        if counted.is_empty() {
            return;
        }
        self.sessions += 1;
        let mut session = 0.0;
        for s in counted {
            if let Some(w) = s.weight_kg.filter(|w| *w > 0.0) {
                self.heaviest_kg = max_opt(self.heaviest_kg, w);
            }
            if let Some(x) = s.e1rm_kg() {
                self.best_e1rm_kg = max_opt(self.best_e1rm_kg, x);
            }
            if let Some(r) = s.reps {
                let better = match self.most_reps {
                    None => true,
                    Some((best, _)) => r > best,
                };
                if better {
                    self.most_reps = Some((r, s.weight_kg.filter(|w| *w > 0.0)));
                }
            }
            let v = s.volume_kg();
            if v > 0.0 {
                self.best_set_volume_kg = max_opt(self.best_set_volume_kg, v);
            }
            session += v;
            if let Some(d) = s.duration_s {
                self.longest_s = Some(self.longest_s.map_or(d, |x| x.max(d)));
            }
        }
        if session > 0.0 {
            self.best_session_volume_kg = max_opt(self.best_session_volume_kg, session);
        }
    }
}

/// A new best set in a workout, against everything before it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct WorkoutRecord {
    pub exercise: String,
    pub name: String,
    /// "heaviest", "e1rm", "reps", "set_volume", "session_volume" or "longest".
    pub kind: String,
    pub value: f64,
    /// The best before this workout, if there was one.
    pub before: Option<f64>,
}

/// The records [log] sets against [history] (earlier workouts). An exercise done for the first
/// time sets no records: a first time is not a record.
pub fn new_records(log: &WorkoutLog, history: &[&WorkoutLog]) -> Vec<WorkoutRecord> {
    let mut out = Vec::new();
    for e in &log.exercises {
        let mut before = ExerciseBests::default();
        for h in history {
            for he in h.exercises.iter().filter(|x| x.exercise == e.exercise) {
                before.add(he);
            }
        }
        if before.sessions == 0 {
            continue;
        }
        let mut now = ExerciseBests::default();
        now.add(e);
        let mut push = |kind: &str, now: Option<f64>, was: Option<f64>| {
            if let (Some(n), Some(w)) = (now, was) {
                if n > w + 1e-9 {
                    out.push(WorkoutRecord {
                        exercise: e.exercise.clone(),
                        name: e.name.clone(),
                        kind: kind.into(),
                        value: n,
                        before: Some(w),
                    });
                }
            }
        };
        push("heaviest", now.heaviest_kg, before.heaviest_kg);
        push("e1rm", now.best_e1rm_kg, before.best_e1rm_kg);
        // Most reps is a record only for bodyweight work: more reps at a lighter weight is not
        // better than fewer at a heavier one.
        if now.heaviest_kg.is_none() && before.heaviest_kg.is_none() {
            push(
                "reps",
                now.most_reps.map(|r| f64::from(r.0)),
                before.most_reps.map(|r| f64::from(r.0)),
            );
        }
        push(
            "session_volume",
            now.best_session_volume_kg,
            before.best_session_volume_kg,
        );
        push(
            "longest",
            now.longest_s.map(f64::from),
            before.longest_s.map(f64::from),
        );
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(w: f64, r: u32) -> WorkoutSet {
        WorkoutSet {
            weight_kg: Some(w),
            reps: Some(r),
            done_ms: Some(1),
            ..Default::default()
        }
    }

    fn bench(sets: Vec<WorkoutSet>) -> WorkoutLog {
        WorkoutLog {
            exercises: vec![ExerciseEntry {
                exercise: "barbell_bench_press".into(),
                name: "Bench press".into(),
                sets,
                rest_s: 120,
                note: String::new(),
            }],
            routine: String::new(),
        }
    }

    #[test]
    fn epley_only_where_it_holds() {
        assert_eq!(epley(100.0, 1), Some(100.0));
        assert!((epley(65.0, 6).unwrap() - 78.0).abs() < 1e-9);
        assert!((epley(60.0, 12).unwrap() - 84.0).abs() < 1e-9);
        assert_eq!(epley(60.0, 13), None);
        assert_eq!(epley(0.0, 5), None);
        assert_eq!(epley(60.0, 0), None);
    }

    #[test]
    fn volume_counts_done_working_sets_only() {
        let mut warm = set(40.0, 10);
        warm.kind = SetKind::Warmup;
        let mut planned = set(70.0, 5);
        planned.done_ms = None;
        let log = bench(vec![warm, set(60.0, 8), set(65.0, 6), planned]);
        assert_eq!(log.volume_kg(), 60.0 * 8.0 + 65.0 * 6.0);
        assert_eq!(log.sets_done(), 3);
        assert_eq!(log.reps_done(), 14);
    }

    #[test]
    fn stored_form_round_trips_and_unknown_versions_read_as_none() {
        let log = bench(vec![set(60.0, 8)]);
        let bytes = log.encode();
        assert_eq!(bytes[0], WORKOUT_V1);
        assert_eq!(WorkoutLog::decode(&bytes), Some(log));
        assert_eq!(WorkoutLog::decode(&[9, 1, 2]), None);
        assert_eq!(WorkoutLog::decode(&[]), None);
    }

    #[test]
    fn records_against_history_and_never_on_a_first_time() {
        let before = bench(vec![set(60.0, 8), set(62.5, 6)]);
        // First time: no records.
        assert!(new_records(&before, &[]).is_empty());
        let today = bench(vec![set(60.0, 8), set(65.0, 6), set(65.0, 6)]);
        let recs = new_records(&today, &[&before]);
        let kinds: Vec<&str> = recs.iter().map(|r| r.kind.as_str()).collect();
        assert!(kinds.contains(&"heaviest"));
        assert!(kinds.contains(&"e1rm"));
        assert!(kinds.contains(&"session_volume"));
        assert!(!kinds.contains(&"reps"), "8 reps again is not a record");
        let e1 = recs.iter().find(|r| r.kind == "e1rm").unwrap();
        assert!((e1.value - 78.0).abs() < 1e-9);
        // The best before: 60 kg x 8 = 76.0 kg (62.5 x 6 = 75.0).
        assert!((e1.before.unwrap() - 76.0).abs() < 1e-9);
    }

    #[test]
    fn most_reps_is_a_record_only_without_weight() {
        let push_ups = |reps: u32| WorkoutLog {
            exercises: vec![ExerciseEntry {
                exercise: "push_up".into(),
                name: "Push-up".into(),
                sets: vec![WorkoutSet {
                    reps: Some(reps),
                    done_ms: Some(1),
                    ..Default::default()
                }],
                ..Default::default()
            }],
            routine: String::new(),
        };
        let recs = new_records(&push_ups(20), &[&push_ups(15)]);
        assert_eq!(recs.len(), 1);
        assert_eq!(recs[0].kind, "reps");
        // With weight, 10 light reps are not a record over 8 heavier ones.
        let recs = new_records(&bench(vec![set(40.0, 10)]), &[&bench(vec![set(60.0, 8)])]);
        assert!(recs.iter().all(|r| r.kind != "reps"));
    }

    #[test]
    fn warmups_and_planned_sets_never_set_records() {
        let before = bench(vec![set(60.0, 5)]);
        let mut warm = set(100.0, 5);
        warm.kind = SetKind::Warmup;
        let mut planned = set(100.0, 5);
        planned.done_ms = None;
        let today = bench(vec![warm, planned, set(60.0, 5)]);
        assert!(new_records(&today, &[&before]).is_empty());
    }
}
