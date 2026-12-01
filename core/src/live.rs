//! Live recording session: takes raw location fixes from the platform, filters them,
//! applies auto-pause, journals them crash-safely and keeps running totals for the
//! live screen. Platform code (Android service, iOS) only feeds fixes in.

use crate::indoor::{IndoorSample, Odometer};
use crate::model::{Sport, TrackPoint};
use crate::recorder::{AutoPause, Entry, Journal, MoveState, RecorderError, Recovered};
use crate::stats::{haversine_m, max_plausible_speed_ms};
use crate::track_filter::TrackFilter;
use std::collections::VecDeque;
use std::path::Path;

/// Fixes with a reported horizontal accuracy worse than this are ignored.
pub const MAX_ACCURACY_M: f32 = 50.0;
const MOVING_SPEED_MS: f64 = 0.5;
/// A fix implying more than this multiple of the sport's plausible top speed is a bad fix.
const MAX_JUMP_FACTOR: f64 = 3.0;
/// After this many consecutive such fixes the new position is accepted as real.
const RESYNC_AFTER: u8 = 5;
/// Flush to disk at least this often (also survives power loss, not only app kills).
const SYNC_EVERY_MS: i64 = 5_000;

#[derive(Debug, Clone, PartialEq)]
pub struct Fix {
    pub time_ms: i64,
    pub lat: f64,
    pub lon: f64,
    pub ele_m: Option<f64>,
    pub accuracy_m: Option<f32>,
    pub hr_bpm: Option<u16>,
    pub cadence: Option<u16>,
    pub power_w: Option<u16>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FixOutcome {
    Recorded,
    /// Accepted for speed tracking but not recorded (auto-paused or manually paused).
    Paused,
    BadAccuracy,
    BadPosition,
    /// Timestamp not after the previous fix.
    OutOfOrder,
    /// Implies a speed far beyond what the sport allows (a bad fix); not recorded.
    ImplausibleJump,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RunState {
    Moving,
    AutoPaused,
    Paused,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct Status {
    pub state: RunState,
    pub distance_m: f64,
    pub elapsed_ms: i64,
    pub moving_ms: i64,
    pub points: u64,
    pub laps: u32,
    pub last_lat: Option<f64>,
    pub last_lon: Option<f64>,
    pub last_hr: Option<u16>,
    /// Climb so far, with the same filter as the saved activity (stats::elevation_gain_loss_m).
    pub elevation_gain_m: f64,
    /// Average heart rate over the recorded points, as the saved activity counts it.
    pub avg_hr: Option<f64>,
    /// Cadence from the latest fix and the average over recorded points (as stored: strides a
    /// minute on foot, which is steps divided by two; revolutions a minute on a bike).
    pub last_cadence: Option<u16>,
    pub avg_cadence: Option<f64>,
    /// Power from the latest sample and the average over recorded points, in watts.
    pub last_power: Option<u16>,
    pub avg_power: Option<f64>,
    /// Indoors: the sensor's speed now (m/s), the treadmill's incline (%), and where distance
    /// comes from ("treadmill", "footpod", "bike", "cadence_speed", "steps"). None outdoors.
    pub speed_ms: Option<f64>,
    pub incline_pct: Option<f64>,
    /// Floors climbed in this recording, from a stair climber that counts them.
    pub floors: Option<u32>,
    pub distance_from: Option<String>,
    /// Recording indoors (no GPS): set at start, so the screen knows before the first sample.
    pub indoor: bool,
}

pub struct LiveRecorder {
    /// The strength workout so far (journaled on every change), if this is one.
    workout: Option<crate::workout::WorkoutLog>,
    journal: Journal,
    auto: AutoPause,
    manual_paused: bool,
    start_ms: i64,
    last_seen: Option<(i64, f64, f64)>,
    last_recorded: Option<TrackPoint>,
    last_time_ms: i64,
    distance_m: f64,
    moving_ms: i64,
    points: u64,
    laps: u32,
    last_hr: Option<u16>,
    last_sync_ms: i64,
    sport: Sport,
    /// Consecutive fixes rejected as impossibly far from the last recorded position.
    outliers: u8,
    /// Smooths the recorded points for distance and moving time, exactly as the saved
    /// activity will (track_filter.rs), a few seconds behind.
    filter: TrackFilter,
    /// Distance already final in [filter].
    final_m: f64,
    /// For each recorded point not yet final: its time and raw speed from the point before.
    unfinal: VecDeque<(i64, f64)>,
    /// Time of the last point whose step is final.
    final_time_ms: Option<i64>,
    /// Smooths every accepted fix, recorded or not, for an undelayed speed for auto-pause.
    speed_filter: TrackFilter,
    /// A Resume was journaled: the next recorded point starts a new segment (as in the saved
    /// activity, see Recovered::to_activity).
    after_break: bool,
    /// While auto-paused: the last fix taken standing still. On resume it starts the new stretch,
    /// so the metres walked before the resume speed was reached are not lost (audit F04).
    still: Option<TrackPoint>,
    /// The sport's Auto-pause option. Off: every accepted fix is recorded, even standing still.
    auto_pause: bool,
    /// The climb filter's last counted height, and the climb so far.
    ele_anchor: Option<f64>,
    gain_m: f64,
    /// Sums for the averages, over recorded points that have the value.
    hr_sum: f64,
    hr_n: u64,
    cad_sum: f64,
    cad_n: u64,
    last_cadence: Option<u16>,
    pow_sum: f64,
    pow_n: u64,
    last_power: Option<u16>,
    /// Indoor distance (indoor.rs), and what the sensors said last.
    odo: Odometer,
    indoor_speed: Option<f64>,
    incline: Option<f64>,
    distance_from: Option<String>,
    indoor: bool,
}

impl LiveRecorder {
    pub fn start(path: &Path, sport: Sport, start_ms: i64) -> Result<Self, RecorderError> {
        let journal = Journal::create(path, sport, start_ms)?;
        Ok(Self::new(journal, sport, start_ms))
    }

    /// Continues a recording after the app or phone died. Totals are rebuilt from the
    /// journal. Distance is not joined across the downtime, so the straight line between
    /// the last fix before the crash and the first fix after is not counted.
    pub fn resume(path: &Path) -> Result<(Self, Recovered), RecorderError> {
        let (journal, rec) = Journal::resume(path)?;
        let mut me = Self::new(journal, rec.sport, rec.start_ms);
        for e in &rec.entries {
            match e {
                Entry::Point(p) => me.absorb_point(p),
                Entry::Lap { .. } => me.laps += 1,
                Entry::Resume { .. } => me.after_break = true,
                _ => {}
            }
        }
        // Indoors, distance carries on from the last stored total.
        let last = rec.entries.iter().rev().find_map(|e| match e {
            Entry::Point(p) => Some(p),
            _ => None,
        });
        if let Some(p) = last.filter(|p| p.pos.is_none()) {
            me.indoor = true;
            me.odo = Odometer::resume(p.dist_m.unwrap_or(0.0), p.ele_m);
        }
        me.workout = rec.workout();
        me.last_recorded = None;
        me.last_seen = None;
        me.last_sync_ms = me.last_time_ms;
        let now = me.last_time_ms.max(rec.start_ms);
        me.journal.append(&Entry::Resume { time_ms: now })?;
        me.after_break = true;
        Ok((me, rec))
    }

    fn new(journal: Journal, sport: Sport, start_ms: i64) -> Self {
        Self {
            workout: None,
            journal,
            auto: AutoPause::for_sport(sport),
            manual_paused: false,
            start_ms,
            last_seen: None,
            last_recorded: None,
            last_time_ms: start_ms,
            distance_m: 0.0,
            moving_ms: 0,
            points: 0,
            laps: 0,
            last_hr: None,
            last_sync_ms: start_ms,
            sport,
            outliers: 0,
            filter: TrackFilter::new(),
            final_m: 0.0,
            unfinal: VecDeque::new(),
            final_time_ms: None,
            speed_filter: TrackFilter::new(),
            after_break: false,
            still: None,
            auto_pause: true,
            ele_anchor: None,
            gain_m: 0.0,
            hr_sum: 0.0,
            hr_n: 0,
            cad_sum: 0.0,
            cad_n: 0,
            last_cadence: None,
            pow_sum: 0.0,
            pow_n: 0,
            last_power: None,
            odo: Odometer::new(),
            indoor_speed: None,
            incline: None,
            distance_from: None,
            indoor: false,
        }
    }

    /// Feeds one location fix from the platform.
    pub fn add_fix(&mut self, fix: &Fix) -> Result<FixOutcome, RecorderError> {
        if !(-90.0..=90.0).contains(&fix.lat)
            || !(-180.0..=180.0).contains(&fix.lon)
            || !fix.lat.is_finite()
            || !fix.lon.is_finite()
        {
            return Ok(FixOutcome::BadPosition);
        }
        if fix
            .accuracy_m
            .is_some_and(|a| !(0.0..=MAX_ACCURACY_M).contains(&a))
        {
            return Ok(FixOutcome::BadAccuracy);
        }
        if fix.time_ms <= self.last_time_ms && self.points > 0 {
            return Ok(FixOutcome::OutOfOrder);
        }
        if let Some(prev) = self.last_recorded.as_ref().filter(|_| !self.manual_paused) {
            if let (Some(p), dt) = (prev.pos, fix.time_ms - prev.time_ms) {
                let limit = MAX_JUMP_FACTOR * max_plausible_speed_ms(self.sport);
                if dt > 0 && haversine_m(p, (fix.lat, fix.lon)) / (dt as f64 / 1000.0) > limit {
                    self.outliers = self.outliers.saturating_add(1);
                    if self.outliers < RESYNC_AFTER {
                        return Ok(FixOutcome::ImplausibleJump);
                    }
                    // The new location has persisted: treat it as real (a car ride, a bad
                    // earlier fix) and start a new segment instead of joining the distance.
                    self.journal.append(&Entry::Resume {
                        time_ms: fix.time_ms,
                    })?;
                    self.after_break = true;
                    self.last_recorded = None;
                    self.last_seen = None;
                }
            }
        }
        self.outliers = 0;
        // Speed for auto-pause comes from every accepted fix, recorded or not, smoothed so that
        // GPS wobble while standing still does not look like moving.
        let mut seen = TrackPoint::new(fix.time_ms, fix.lat, fix.lon);
        seen.new_segment = self.last_seen.is_none();
        self.speed_filter.push(&seen);
        let speed = self.speed_filter.live_speed_ms().unwrap_or(f64::INFINITY); // first fix: moving
                                                                                // The raw step from the fix before: standing still now, not just slow on average.
        let still_now = self.last_seen.is_some_and(|(t, la, lo)| {
            fix.time_ms > t
                && self.auto.is_still(
                    haversine_m((la, lo), (fix.lat, fix.lon)) / ((fix.time_ms - t) as f64 / 1000.0),
                )
        });
        self.last_seen = Some((fix.time_ms, fix.lat, fix.lon));
        self.last_cadence = fix.cadence;
        self.last_power = fix.power_w;

        if self.manual_paused {
            return Ok(FixOutcome::Paused);
        }
        let before = self.auto.state();
        let after = if self.auto_pause {
            self.auto.update(speed, fix.time_ms)
        } else {
            MoveState::Moving
        };
        let mut p = TrackPoint::new(fix.time_ms, fix.lat, fix.lon);
        p.ele_m = fix.ele_m;
        p.hr_bpm = fix.hr_bpm;
        p.cadence = fix.cadence;
        p.power_w = fix.power_w;
        if before != after {
            let e = match after {
                MoveState::Paused => Entry::Pause {
                    time_ms: fix.time_ms,
                },
                MoveState::Moving => {
                    self.after_break = true;
                    Entry::Resume {
                        time_ms: fix.time_ms,
                    }
                }
            };
            self.journal.append(&e)?;
            if after == MoveState::Moving {
                if let Some(a) = self.still.take().filter(|a| a.time_ms < fix.time_ms) {
                    self.journal.append(&Entry::Point(a.clone()))?;
                    self.absorb_point(&a);
                }
            }
        }
        if after == MoveState::Paused {
            // Where the pause began, then each fix taken truly standing still.
            if before != after || still_now {
                self.still = Some(p);
            }
            return Ok(FixOutcome::Paused);
        }
        self.still = None;

        self.journal.append(&Entry::Point(p.clone()))?;
        if fix.time_ms - self.last_sync_ms >= SYNC_EVERY_MS {
            self.journal.sync()?;
            self.last_sync_ms = fix.time_ms;
        }
        self.absorb_point(&p);
        Ok(FixOutcome::Recorded)
    }

    /// Feeds one indoor sample (treadmill, footpod, trainer or the phone's steps; no position).
    /// Distance comes from [Odometer]; auto-pause from the sensor's speed.
    pub fn add_indoor(&mut self, s: &IndoorSample) -> Result<FixOutcome, RecorderError> {
        if s.time_ms <= self.last_time_ms && self.points > 0 {
            return Ok(FixOutcome::OutOfOrder);
        }
        self.indoor = true;
        let speed = self.odo.speed_hint(s);
        self.last_cadence = s.cadence;
        self.last_power = s.power_w;
        self.indoor_speed = speed;
        self.incline = s.incline_pct;
        self.distance_from = Some(s.source.clone()).filter(|x| !x.is_empty());
        if self.manual_paused {
            self.odo.pause();
            return Ok(FixOutcome::Paused);
        }
        let before = self.auto.state();
        let after = if self.auto_pause {
            // No speed reading at all: treat as moving rather than pause on silence.
            self.auto.update(speed.unwrap_or(f64::INFINITY), s.time_ms)
        } else {
            MoveState::Moving
        };
        if before != after {
            let e = match after {
                MoveState::Paused => Entry::Pause { time_ms: s.time_ms },
                MoveState::Moving => {
                    self.after_break = true;
                    Entry::Resume { time_ms: s.time_ms }
                }
            };
            self.journal.append(&e)?;
        }
        if after == MoveState::Paused {
            self.odo.pause();
            return Ok(FixOutcome::Paused);
        }
        let r = self.odo.push(s, max_plausible_speed_ms(self.sport));
        let p = TrackPoint {
            time_ms: s.time_ms,
            pos: None,
            dist_m: Some(r.distance_m),
            ele_m: r.ele_m,
            hr_bpm: s.hr_bpm,
            cadence: s.cadence,
            power_w: s.power_w,
            new_segment: false,
        };
        self.journal.append(&Entry::Point(p.clone()))?;
        if s.time_ms - self.last_sync_ms >= SYNC_EVERY_MS {
            self.journal.sync()?;
            self.last_sync_ms = s.time_ms;
        }
        self.absorb_point(&p);
        Ok(FixOutcome::Recorded)
    }

    pub fn set_manual_pause(&mut self, paused: bool, time_ms: i64) -> Result<(), RecorderError> {
        if paused == self.manual_paused {
            return Ok(());
        }
        self.manual_paused = paused;
        let e = if paused {
            Entry::Pause { time_ms }
        } else {
            // Do not join distance across a manual pause (the user may have travelled).
            self.last_recorded = None;
            self.last_seen = None;
            self.after_break = true;
            self.odo.pause();
            Entry::Resume { time_ms }
        };
        self.journal.append(&e)
    }

    /// Turns auto-pause on or off for this recording (the sport's Options). Turning it off
    /// while auto-paused resumes at the next fix.
    pub fn set_auto_pause(&mut self, on: bool) {
        self.auto_pause = on;
        if !on && self.auto.state() == MoveState::Paused {
            self.auto = AutoPause::for_sport(self.sport);
        }
    }

    /// Indoors or out, as chosen at start (the sport's Indoors option).
    pub fn set_indoor(&mut self, on: bool) {
        self.indoor = on;
    }

    /// Replaces the workout so far and journals it at once (crash-safe: a set ticked is never
    /// lost). Unchanged workouts are not written again.
    pub fn set_workout(&mut self, w: crate::workout::WorkoutLog) -> Result<(), RecorderError> {
        if self.workout.as_ref() == Some(&w) {
            return Ok(());
        }
        self.journal.append(&Entry::Workout { data: w.encode() })?;
        self.journal.sync()?;
        self.workout = Some(w);
        Ok(())
    }

    pub fn workout(&self) -> Option<&crate::workout::WorkoutLog> {
        self.workout.as_ref()
    }

    pub fn lap(&mut self, time_ms: i64) -> Result<(), RecorderError> {
        self.journal.append(&Entry::Lap { time_ms })?;
        self.laps += 1;
        Ok(())
    }

    pub fn status(&self, now_ms: i64) -> Status {
        Status {
            state: if self.manual_paused {
                RunState::Paused
            } else if self.auto.state() == MoveState::Paused {
                RunState::AutoPaused
            } else {
                RunState::Moving
            },
            // Final distance plus the last few seconds estimated, so the number keeps moving.
            distance_m: self.final_m + self.filter.provisional_m(),
            elapsed_ms: (now_ms - self.start_ms).max(0),
            moving_ms: self.moving_ms + self.unfinal_moving_ms(),
            points: self.points,
            laps: self.laps,
            last_lat: self.last_recorded.as_ref().and_then(|p| p.pos).map(|p| p.0),
            last_lon: self.last_recorded.as_ref().and_then(|p| p.pos).map(|p| p.1),
            last_hr: self.last_hr,
            elevation_gain_m: self.gain_m,
            avg_hr: (self.hr_n > 0).then(|| self.hr_sum / self.hr_n as f64),
            last_cadence: self.last_cadence,
            avg_cadence: (self.cad_n > 0).then(|| self.cad_sum / self.cad_n as f64),
            last_power: self.last_power,
            avg_power: (self.pow_n > 0).then(|| self.pow_sum / self.pow_n as f64),
            speed_ms: self.indoor_speed,
            incline_pct: self.incline,
            floors: self.odo.floors(),
            distance_from: self.distance_from.clone(),
            indoor: self.indoor,
        }
    }

    /// Forces the journal to disk and ends the session. The journal file is left in place;
    /// the caller turns it into a saved activity and then deletes it.
    pub fn finish(mut self) -> Result<(), RecorderError> {
        self.journal.sync()
    }

    /// Moving time for points not yet final: counted while you are moving, so the live
    /// number does not lag; it is replaced by the final value a few seconds later.
    fn unfinal_moving_ms(&self) -> i64 {
        if !crate::sports::def(self.sport).measures_distance() {
            return 0; // counted point by point already
        }
        // Counted from the last final point, or from the first point at the very start (so
        // the live number does not sit at zero for the first few seconds).
        let base = self
            .final_time_ms
            .or_else(|| self.unfinal.front().map(|&(t, _)| t));
        match (base, self.unfinal.back()) {
            (Some(f), Some(&(last, _))) if self.auto.state() == MoveState::Moving => {
                (last - f).max(0)
            }
            _ => 0,
        }
    }

    fn absorb_point(&mut self, p: &TrackPoint) {
        // Averages as the saved summary takes them (summary::mean over the points that have one).
        if let Some(h) = p.hr_bpm {
            self.hr_sum += f64::from(h);
            self.hr_n += 1;
        }
        if let Some(c) = p.cadence.filter(|c| *c > 0) {
            self.cad_sum += f64::from(c);
            self.cad_n += 1;
        }
        // Power as the saved summary averages it: every point that has a reading, zeros included.
        if let Some(w) = p.power_w {
            self.pow_sum += f64::from(w);
            self.pow_n += 1;
        }
        // Climb, point by point, exactly as stats::elevation_gain_loss_m counts it.
        if let Some(e) = p.ele_m {
            match self.ele_anchor {
                None => self.ele_anchor = Some(e),
                Some(a) => {
                    let d = e - a;
                    if d >= crate::stats::ELEVATION_THRESHOLD_M {
                        self.gain_m += d;
                        self.ele_anchor = Some(e);
                    } else if d <= -crate::stats::ELEVATION_THRESHOLD_M {
                        self.ele_anchor = Some(e);
                    }
                }
            }
        }
        let mut q = p.clone();
        if self.after_break && self.points > 0 {
            q.new_segment = true;
        }
        self.after_break = false;
        // Raw speed from the point before, as in stats::moving_time_s.
        let raw = match (&self.last_recorded, q.pos) {
            (Some(prev), Some(here)) if !q.new_segment && q.time_ms > prev.time_ms => {
                prev.pos.map_or(0.0, |pp| {
                    haversine_m(pp, here) / ((q.time_ms - prev.time_ms) as f64 / 1000.0)
                })
            }
            // Indoors: from the stored running total, as stats::step_m does.
            (Some(prev), None) if !q.new_segment && q.time_ms > prev.time_ms => {
                match (prev.dist_m, q.dist_m) {
                    (Some(a), Some(b)) => {
                        (b - a).max(0.0) / ((q.time_ms - prev.time_ms) as f64 / 1000.0)
                    }
                    _ => 0.0,
                }
            }
            _ => 0.0,
        };
        // A sport that measures no movement (a gym, a court) moves the whole time it is not
        // paused: otherwise its clock would sit at zero (found on the tablet, 2026-11-12).
        let time_only = !crate::sports::def(self.sport).measures_distance();
        if time_only {
            if let Some(prev) = &self.last_recorded {
                if !q.new_segment && q.time_ms > prev.time_ms {
                    self.moving_ms += q.time_ms - prev.time_ms;
                }
            }
        }
        self.unfinal.push_back((q.time_ms, raw));
        for s in self.filter.push(&q) {
            let (t, raw) = self.unfinal.pop_front().unwrap_or((q.time_ms, 0.0));
            self.final_m += s.distance_m;
            self.distance_m = self.final_m;
            if !time_only && s.dt_s > 0.0 && s.speed_ms >= MOVING_SPEED_MS && raw >= MOVING_SPEED_MS
            {
                self.moving_ms += (s.dt_s * 1000.0).round() as i64;
            }
            self.final_time_ms = Some(t);
        }
        self.points += 1;
        self.last_time_ms = p.time_ms;
        self.last_hr = p.hr_bpm.or(self.last_hr);
        self.last_recorded = Some(p.clone());
    }
}

#[cfg(test)]
mod climb_tests {
    use super::*;

    #[test]
    fn the_live_climb_is_the_saved_climb_and_survives_a_resume() {
        let dir = std::env::temp_dir().join(format!("wp-climb-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("climb.wpj");
        let _ = std::fs::remove_file(&path);
        let mut r = LiveRecorder::start(&path, Sport::Run, 0).unwrap();
        for i in 0..240i64 {
            // Up 40 m, down 20 m, with a metre of wobble that must not count.
            let ele = if i < 120 {
                i as f64 / 3.0
            } else {
                40.0 - (i - 120) as f64 / 6.0
            } + if i % 2 == 0 { 0.5 } else { -0.5 };
            let fix = Fix {
                time_ms: i * 1000,
                lat: 47.0 + i as f64 * 0.00003,
                lon: 8.0,
                ele_m: Some(ele),
                accuracy_m: Some(4.0),
                hr_bpm: Some(140 + (i % 10) as u16),
                // 168 or 170 steps a minute, stored as strides (84 or 85); 0 is not counted.
                cadence: Some(if i == 5 {
                    0
                } else if i % 2 == 0 {
                    84
                } else {
                    85
                }),
                power_w: None,
            };
            r.add_fix(&fix).unwrap();
        }
        let live = r.status(240_000).elevation_gain_m;
        let st = r.status(240_000);
        assert!(st.avg_hr.unwrap() > 140.0 && st.avg_hr.unwrap() < 150.0);
        assert_eq!(st.last_cadence, Some(85));
        r.finish().unwrap();
        let (_, rec) = Journal::resume(&path).unwrap();
        let pts: Vec<TrackPoint> = rec
            .entries
            .iter()
            .filter_map(|e| {
                if let Entry::Point(p) = e {
                    Some(p.clone())
                } else {
                    None
                }
            })
            .collect();
        let saved = crate::stats::elevation_gain_loss_m(&pts).0;
        assert!(live > 30.0, "about 40 m up: {live}");
        assert!((live - saved).abs() < 1e-9, "live {live} saved {saved}");
        let (again, _) = LiveRecorder::resume(&path).unwrap();
        assert!((again.status(250_000).elevation_gain_m - live).abs() < 1e-9);
        // Heart rate and cadence averages come back after a resume too, as the saved ones.
        let act = rec.to_activity("Run");
        let saved = crate::summary::ActivitySummary::of(&act);
        let st = again.status(250_000);
        assert_eq!(
            st.avg_hr.map(|h| h.round()),
            saved.avg_hr.map(|h| h.round())
        );
        assert_eq!(
            st.avg_cadence.map(|c| c.round()),
            saved.avg_cadence.map(|c| c.round())
        );
        assert!(st.avg_cadence.is_some_and(|c| (84.0..=85.0).contains(&c)));
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::recorder::recover;

    fn tmp(name: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!("waypoint-live-{}-{name}", std::process::id()));
        let _ = std::fs::remove_file(&p);
        p
    }

    /// A strength session (no movement to measure): the clock runs the whole time it is not
    /// paused, and the saved activity has the same moving time (found on the tablet,
    /// 2026-11-12: the clock sat at 00:00).
    #[test]
    fn a_gym_session_clock_runs_and_pauses() {
        let path = tmp("gym");
        let t0 = 1_767_254_400_000;
        let mut r = LiveRecorder::start(&path, Sport::Strength, t0).unwrap();
        let sample = |t: i64| crate::indoor::IndoorSample {
            time_ms: t,
            hr_bpm: Some(120),
            ..Default::default()
        };
        for i in 1..=60 {
            r.add_indoor(&sample(t0 + i * 1000)).unwrap();
        }
        assert!((r.status(t0 + 60_000).moving_ms - 59_000).abs() <= 1000);
        r.set_manual_pause(true, t0 + 60_500).unwrap();
        for i in 61..=120 {
            r.add_indoor(&sample(t0 + i * 1000)).unwrap();
        }
        r.set_manual_pause(false, t0 + 120_500).unwrap();
        for i in 121..=150 {
            r.add_indoor(&sample(t0 + i * 1000)).unwrap();
        }
        let live = r.status(t0 + 150_000).moving_ms;
        assert!((live - 88_000).abs() <= 2000, "{live}");
        r.finish().unwrap();
        let act = recover(&path).unwrap().to_activity("Gym");
        let saved = crate::counted::moving_time_s(&act);
        assert!(
            (saved * 1000.0 - live as f64).abs() <= 2000.0,
            "{saved} vs {live}"
        );
        assert_eq!(crate::counted::distance_m(&act), 0.0);
        std::fs::remove_file(path).unwrap();
    }

    /// A workout's sets survive a crash: the last one journaled comes back on resume and on
    /// saving.
    #[test]
    fn a_workout_survives_a_crash() {
        use crate::workout::{ExerciseEntry, WorkoutLog, WorkoutSet};
        let path = tmp("workout");
        let t0 = 1_767_254_400_000;
        let mut log = WorkoutLog {
            exercises: vec![ExerciseEntry {
                exercise: "barbell_squat".into(),
                name: "Squat".into(),
                sets: vec![WorkoutSet {
                    weight_kg: Some(100.0),
                    reps: Some(5),
                    done_ms: Some(t0 + 60_000),
                    ..Default::default()
                }],
                rest_s: 180,
                note: String::new(),
            }],
            routine: String::new(),
        };
        {
            let mut r = LiveRecorder::start(&path, Sport::Strength, t0).unwrap();
            r.set_workout(log.clone()).unwrap();
            log.exercises[0].sets.push(WorkoutSet {
                weight_kg: Some(100.0),
                reps: Some(5),
                done_ms: Some(t0 + 240_000),
                ..Default::default()
            });
            r.set_workout(log.clone()).unwrap();
            // Dropped without finish: a crash.
        }
        let rec = recover(&path).unwrap();
        assert_eq!(rec.workout(), Some(log.clone()));
        let (r, _) = LiveRecorder::resume(&path).unwrap();
        assert_eq!(r.workout(), Some(&log));
        drop(r);
        std::fs::remove_file(path).unwrap();
    }

    /// A fix every `step_s` seconds moving north at `speed` m/s.
    fn fix(i: i64, step_s: i64, speed: f64) -> Fix {
        let t = i * step_s;
        Fix {
            time_ms: 1_767_254_400_000 + t * 1000,
            lat: 47.0 + speed * t as f64 / 111_195.0,
            lon: 8.0,
            ele_m: Some(400.0),
            accuracy_m: Some(5.0),
            hr_bpm: Some(150),
            cadence: None,
            power_w: None,
        }
    }

    const START: i64 = 1_767_254_400_000;

    #[test]
    fn records_and_totals_match_the_track() {
        let path = tmp("basic");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        for i in 0..=100 {
            assert_eq!(r.add_fix(&fix(i, 5, 3.0)).unwrap(), FixOutcome::Recorded);
        }
        let s = r.status(START + 500_000);
        assert_eq!(s.points, 101);
        assert!((s.distance_m - 1500.0).abs() < 2.0, "{}", s.distance_m);
        assert_eq!(s.moving_ms, 500_000);
        assert_eq!(s.state, RunState::Moving);
        assert_eq!(s.last_hr, Some(150));
        r.finish().unwrap();
        let rec = recover(&path).unwrap();
        assert_eq!(rec.to_activity("").points.len(), 101);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn bad_fixes_are_rejected_and_not_journaled() {
        let path = tmp("bad");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        assert_eq!(r.add_fix(&fix(1, 5, 3.0)).unwrap(), FixOutcome::Recorded);
        let mut f = fix(2, 5, 3.0);
        f.accuracy_m = Some(120.0);
        assert_eq!(r.add_fix(&f).unwrap(), FixOutcome::BadAccuracy);
        f.accuracy_m = Some(f32::NAN);
        assert_eq!(r.add_fix(&f).unwrap(), FixOutcome::BadAccuracy);
        f.accuracy_m = Some(5.0);
        f.lat = 91.0;
        assert_eq!(r.add_fix(&f).unwrap(), FixOutcome::BadPosition);
        f.lat = f64::NAN;
        assert_eq!(r.add_fix(&f).unwrap(), FixOutcome::BadPosition);
        assert_eq!(r.add_fix(&fix(1, 5, 3.0)).unwrap(), FixOutcome::OutOfOrder);
        assert_eq!(r.status(0).points, 1);
        r.finish().unwrap();
        assert_eq!(recover(&path).unwrap().to_activity("").points.len(), 1);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn standing_still_auto_pauses_and_stops_recording_then_resumes() {
        let path = tmp("auto");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        for i in 0..10 {
            r.add_fix(&fix(i, 1, 3.0)).unwrap();
        }
        // Stand still at the last position for 20 s.
        let last = fix(9, 1, 3.0);
        let mut paused_seen = false;
        for k in 1..=20 {
            let mut f = last.clone();
            f.time_ms += k * 1000;
            if r.add_fix(&f).unwrap() == FixOutcome::Paused {
                paused_seen = true;
            }
        }
        assert!(paused_seen);
        assert_eq!(r.status(0).state, RunState::AutoPaused);
        let pts_while_paused = r.status(0).points;
        assert!(
            pts_while_paused < 10 + 20,
            "paused samples must not be recorded"
        );
        // Start running again.
        let mut t = last.time_ms + 20_000;
        let mut lat = last.lat;
        let mut resumed = false;
        for _ in 0..5 {
            t += 1000;
            lat += 3.0 / 111_195.0;
            let mut f = last.clone();
            f.time_ms = t;
            f.lat = lat;
            if r.add_fix(&f).unwrap() == FixOutcome::Recorded {
                resumed = true;
            }
        }
        assert!(resumed);
        assert_eq!(r.status(0).state, RunState::Moving);
        r.finish().unwrap();
        let rec = recover(&path).unwrap();
        assert!(rec.entries.iter().any(|e| matches!(e, Entry::Pause { .. })));
        assert!(rec
            .entries
            .iter()
            .any(|e| matches!(e, Entry::Resume { .. })));
        std::fs::remove_file(path).unwrap();
    }

    /// Fixes moving north at `speed` m/s, one a second, from `from` (time and latitude go on).
    fn walk_on(from: &Fix, secs: i64, speed: f64) -> Vec<Fix> {
        (1..=secs)
            .map(|k| {
                let mut f = from.clone();
                f.time_ms += k * 1000;
                f.lat += speed * k as f64 / 111_195.0;
                f
            })
            .collect()
    }

    #[test]
    fn a_slow_hike_after_a_stop_keeps_recording() {
        // Metrics audit F03: 60 s at 1.3 m/s, 30 s at a viewpoint, then 10 minutes of steep
        // climbing at 1.0 m/s. All of the climb is recorded.
        let path = tmp("hike");
        let mut r = LiveRecorder::start(&path, Sport::Hike, START).unwrap();
        let first = fix(0, 1, 0.0);
        r.add_fix(&first).unwrap();
        let mut fixes = walk_on(&first, 60, 1.3);
        let top = fixes.last().unwrap().clone();
        fixes.extend(walk_on(&top, 30, 0.0));
        let rest = fixes.last().unwrap().clone();
        fixes.extend(walk_on(&rest, 600, 1.0));
        for f in &fixes {
            r.add_fix(f).unwrap();
        }
        let d = r.status(0).distance_m;
        assert!((d - 678.0).abs() < 20.0, "distance {d}");
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn resuming_counts_the_metres_from_where_you_stood() {
        // Metrics audit F04: a run stops for 20 s, then runs 30 m at 3 m/s. The saved distance is
        // the whole way, not less the metres before the resume speed was reached.
        let path = tmp("anchor");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        let first = fix(0, 1, 0.0);
        r.add_fix(&first).unwrap();
        let mut fixes = walk_on(&first, 30, 3.0); // 90 m
        let stop = fixes.last().unwrap().clone();
        fixes.extend(walk_on(&stop, 20, 0.0));
        let go = fixes.last().unwrap().clone();
        fixes.extend(walk_on(&go, 10, 3.0)); // 30 m
        for f in &fixes {
            r.add_fix(f).unwrap();
        }
        assert_eq!(r.status(0).state, RunState::Moving);
        r.finish().unwrap();
        let act = recover(&path).unwrap().to_activity("");
        let d = crate::stats::distance_m(&act.points);
        assert!((d - 120.0).abs() < 4.0, "distance {d}");
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn manual_pause_ignores_fixes_and_does_not_join_distance() {
        let path = tmp("manual");
        let mut r = LiveRecorder::start(&path, Sport::Ride, START).unwrap();
        for i in 0..5 {
            r.add_fix(&fix(i, 1, 8.0)).unwrap();
        }
        let d_before = r.status(0).distance_m;
        r.set_manual_pause(true, START + 5000).unwrap();
        assert_eq!(r.status(0).state, RunState::Paused);
        // The rider is carried 1 km away while paused.
        assert_eq!(r.add_fix(&fix(200, 5, 8.0)).unwrap(), FixOutcome::Paused);
        r.set_manual_pause(false, START + 1_000_000).unwrap();
        assert_eq!(r.add_fix(&fix(210, 5, 8.0)).unwrap(), FixOutcome::Recorded);
        assert_eq!(r.add_fix(&fix(211, 5, 8.0)).unwrap(), FixOutcome::Recorded);
        let d_after = r.status(0).distance_m;
        assert!(
            d_after - d_before < 100.0,
            "jump while paused must not count: {}",
            d_after - d_before
        );
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn crash_and_resume_keeps_everything_and_does_not_bridge_the_gap() {
        let path = tmp("crash");
        {
            let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
            for i in 0..60 {
                r.add_fix(&fix(i, 5, 3.0)).unwrap();
            }
            r.lap(START + 100_000).unwrap();
            // Dropped without finish(): the app was killed.
        }
        let (mut r, rec) = LiveRecorder::resume(&path).unwrap();
        assert_eq!(rec.to_activity("").points.len(), 60);
        assert_eq!(r.status(0).points, 60);
        assert_eq!(r.status(0).laps, 1);
        let d_before = r.status(0).distance_m;
        // 10 minutes later the runner is 1.8 km further on; resumes recording.
        for i in 160..200 {
            assert_eq!(r.add_fix(&fix(i, 5, 3.0)).unwrap(), FixOutcome::Recorded);
        }
        let s = r.status(0);
        assert_eq!(s.points, 100);
        let added = s.distance_m - d_before;
        assert!(
            (added - 39.0 * 15.0).abs() < 5.0,
            "gap must not be counted, added {added}"
        );
        r.finish().unwrap();
        let full = recover(&path).unwrap();
        assert_eq!(full.dropped_bytes, 0);
        assert_eq!(full.to_activity("").points.len(), 100);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn a_wild_fix_is_rejected_and_the_run_carries_on_unharmed() {
        let path = tmp("wild");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        for i in 0..20 {
            r.add_fix(&fix(i, 1, 3.0)).unwrap();
        }
        // A fix from a different continent (what the real GPS reported on the phone).
        let mut wild = fix(21, 1, 3.0);
        wild.lat = 48.53;
        assert_eq!(r.add_fix(&wild).unwrap(), FixOutcome::ImplausibleJump);
        // Normal fixes continue from where the runner really is.
        for i in 22..40 {
            assert_eq!(r.add_fix(&fix(i, 1, 3.0)).unwrap(), FixOutcome::Recorded);
        }
        let s = r.status(0);
        assert_eq!(s.points, 20 + 18);
        assert!(
            (s.distance_m - 3.0 * 39.0).abs() < 3.0,
            "distance {}",
            s.distance_m
        );
        r.finish().unwrap();
        let rec = recover(&path).unwrap();
        let pts = rec.to_activity("").points;
        assert!(
            pts.iter().all(|p| p.pos.unwrap().0 > 46.9),
            "wild fix must not be journaled"
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn a_persistent_new_location_is_accepted_as_a_new_segment_without_joining_distance() {
        let path = tmp("resync");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        for i in 0..20 {
            r.add_fix(&fix(i, 1, 3.0)).unwrap();
        }
        let d_before = r.status(0).distance_m;
        // The runner gets in a car: far away, and staying consistent from here on.
        let mut outcomes = Vec::new();
        for k in 0..10 {
            let mut f = fix(25 + k, 1, 3.0);
            f.lat = 48.0 + 3.0 * k as f64 / 111_195.0;
            outcomes.push(r.add_fix(&f).unwrap());
        }
        assert_eq!(&outcomes[..4], &[FixOutcome::ImplausibleJump; 4]);
        assert!(
            outcomes[4..].iter().all(|o| *o == FixOutcome::Recorded),
            "{outcomes:?}"
        );
        let added = r.status(0).distance_m - d_before;
        assert!(added < 20.0, "the 111 km move must not count: {added}");
        r.finish().unwrap();
        let act = recover(&path).unwrap().to_activity("");
        let seg_starts = act.points.iter().filter(|p| p.new_segment).count();
        assert_eq!(seg_starts, 1);
        assert!(crate::stats::distance_m(&act.points) < 100.0);
        assert!(
            crate::stats::quality_flags(&act).is_empty(),
            "no false GPS-jump flag"
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn a_genuinely_fast_ride_is_not_rejected() {
        let path = tmp("fastride");
        let mut r = LiveRecorder::start(&path, Sport::Ride, START).unwrap();
        // 20 m/s (72 km/h) downhill: under the 75 m/s rejection limit for rides.
        for i in 0..30 {
            assert_eq!(r.add_fix(&fix(i, 1, 20.0)).unwrap(), FixOutcome::Recorded);
        }
        std::fs::remove_file(path).ok();
    }

    /// The A13 walk from docs/accuracy-testing.md, simulated: a noisy budget-phone walk must
    /// read within 2% live, and the saved activity must show the same number.
    #[test]
    fn a_noisy_walk_reads_right_live_and_the_saved_total_matches() {
        use crate::track_filter::sim::{loop_path, track, Noise};
        let path = tmp("noisywalk");
        let (truth_path, truth) = loop_path(1.35, 1800, &[]);
        let pts = track(&truth_path, Some(&mut Noise::new(1, 3.0, 60.0, 1.5)));
        let start = pts[0].time_ms;
        let mut r = LiveRecorder::start(&path, Sport::Walk, start).unwrap();
        for p in &pts {
            let (lat, lon) = p.pos.unwrap();
            r.add_fix(&Fix {
                time_ms: p.time_ms,
                lat,
                lon,
                ele_m: None,
                accuracy_m: Some(8.0),
                hr_bpm: None,
                cadence: None,
                power_w: None,
            })
            .unwrap();
        }
        let live = r.status(pts.last().unwrap().time_ms).distance_m;
        r.finish().unwrap();
        let act = recover(&path).unwrap().to_activity("");
        let saved = crate::stats::distance_m(&act.points);
        let off = (live - truth) / truth * 100.0;
        assert!(
            off.abs() <= 2.0,
            "live {live:.0} m vs truth {truth:.0} m ({off:+.1}%)"
        );
        assert!(
            (live - saved).abs() <= 10.0,
            "live {live:.0} m and saved {saved:.0} m must agree"
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn standing_still_with_gps_wobble_auto_pauses() {
        use crate::track_filter::sim::{track, Noise};
        let path = tmp("wobble");
        let pts = track(
            &vec![(0.0, 0.0); 120],
            Some(&mut Noise::new(3, 3.0, 60.0, 1.5)),
        );
        let mut r = LiveRecorder::start(&path, Sport::Walk, pts[0].time_ms).unwrap();
        let mut outcomes = Vec::new();
        for p in &pts {
            let (lat, lon) = p.pos.unwrap();
            outcomes.push(
                r.add_fix(&Fix {
                    time_ms: p.time_ms,
                    lat,
                    lon,
                    ele_m: None,
                    accuracy_m: Some(8.0),
                    hr_bpm: None,
                    cadence: None,
                    power_w: None,
                })
                .unwrap(),
            );
        }
        let s = r.status(pts.last().unwrap().time_ms);
        assert_eq!(s.state, RunState::AutoPaused, "two minutes standing still");
        let recorded = outcomes
            .iter()
            .filter(|o| **o == FixOutcome::Recorded)
            .count();
        assert!(
            recorded < 40,
            "most still fixes must not be recorded: {recorded}"
        );
        // Walks pause below 0.5 m/s (so a slow climb keeps recording, audit F03), which lets a
        // little more wobble in before the pause than the old 0.8 m/s did.
        assert!(s.distance_m < 18.0, "distance {}", s.distance_m);
        std::fs::remove_file(path).ok();
    }

    /// Found on the tablet: Moving read 00:00 for the first seconds of a run.
    #[test]
    fn moving_time_counts_from_the_first_seconds() {
        let path = tmp("earlymoving");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        for i in 0..=5 {
            r.add_fix(&fix(i, 1, 3.0)).unwrap();
        }
        assert_eq!(r.status(START + 5000).moving_ms, 5000);
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn with_auto_pause_off_standing_still_keeps_recording() {
        let path = tmp("noauto");
        let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
        r.set_auto_pause(false);
        let first = fix(0, 1, 3.0);
        for k in 0..30 {
            let mut f = first.clone();
            f.time_ms += k * 1000;
            assert_eq!(r.add_fix(&f).unwrap(), FixOutcome::Recorded, "fix {k}");
        }
        assert_eq!(r.status(0).state, RunState::Moving);
        assert_eq!(r.status(0).points, 30);
        std::fs::remove_file(path).ok();
    }

    #[test]
    fn resume_after_torn_write_still_works() {
        let path = tmp("torn");
        {
            let mut r = LiveRecorder::start(&path, Sport::Run, START).unwrap();
            for i in 0..20 {
                r.add_fix(&fix(i, 5, 3.0)).unwrap();
            }
        }
        let len = std::fs::metadata(&path).unwrap().len();
        std::fs::OpenOptions::new()
            .write(true)
            .open(&path)
            .unwrap()
            .set_len(len - 3)
            .unwrap();
        let (r, rec) = LiveRecorder::resume(&path).unwrap();
        assert!(rec.dropped_bytes > 0);
        assert_eq!(r.status(0).points, 19);
        std::fs::remove_file(path).unwrap();
    }
}
