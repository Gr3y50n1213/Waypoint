//! Indoor distance, with no GPS: from a treadmill's own odometer, a footpod's, or speed (a belt,
//! a footpod without a total, a trainer, or the phone's steps times a stride). One running total
//! per recording that never goes backwards and never counts the same metres twice:
//!
//! - A source that keeps a total (FTMS treadmills, most footpods) is followed exactly, so the
//!   recording matches what the treadmill shows. Its total is read from when the recording first
//!   heard it; a dropout in between is caught up from the total when the sensor is heard again.
//! - When a total goes backwards (the treadmill was restarted) or jumps further than the sport
//!   allows, it is read afresh from that point and nothing is added for that step.
//! - With no total, speed is added up second by second (trapezoids), but never over a gap of
//!   more than [GAP_S]: nothing is invented for time no sensor reported.
//! - A pause (manual or auto) breaks the chain: what happens while paused is not counted.
//! - Climb from a treadmill's incline, along the belt: rise = distance x grade / sqrt(1 + grade^2).

/// Longest time between two speed readings that is still added up.
pub const GAP_S: f64 = 10.0;
/// Room above the sport's top speed for a total that arrives in whole metres.
const SLACK_M: f64 = 5.0;

/// One indoor sample.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct IndoorSample {
    pub time_ms: i64,
    /// Where distance comes from: "treadmill", "footpod", "bike", "cadence_speed" or "steps".
    /// A change of source starts reading its total afresh.
    pub source: String,
    /// The source's own running total in metres, when it keeps one.
    pub total_m: Option<f64>,
    /// Speed now in m/s.
    pub speed_ms: Option<f64>,
    /// Treadmill incline in percent.
    pub incline_pct: Option<f64>,
    /// A machine's own running climb in metres (a stair climber). Used for height in place of
    /// the incline, read afresh after a pause or a reset like [total_m].
    pub climb_total_m: Option<f64>,
    /// A stair climber's own running count of floors.
    pub floors_total: Option<u32>,
    pub hr_bpm: Option<u16>,
    pub cadence: Option<u16>,
    pub power_w: Option<u16>,
}

/// The distance and height to store for one sample.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Reading {
    pub distance_m: f64,
    pub ele_m: Option<f64>,
    /// Metres added by this sample.
    pub step_m: f64,
}

#[derive(Debug, Clone, Default)]
pub struct Odometer {
    distance_m: f64,
    ele_m: Option<f64>,
    /// The previous sample's time and speed.
    last: Option<(i64, Option<f64>)>,
    /// (source, its total, our distance) when the total was first read.
    anchor: Option<(String, f64, f64)>,
    /// The source's previous total and when it came, for the plausibility check.
    prev_total: Option<(i64, f64)>,
    /// (machine climb, our height) when the machine's climb was first read, and its last value.
    climb_anchor: Option<(f64, f64)>,
    climb_prev: Option<f64>,
    /// Floors climbed in this recording, and (machine floors, ours) when first read.
    floors: Option<u32>,
    floors_anchor: Option<(u32, u32)>,
    floors_prev: Option<u32>,
}

/// Most a machine's climb may grow between two samples (about one second apart) before it is
/// taken as a reset rather than climbing: no one climbs 10 m of stairs in a second.
const CLIMB_JUMP_M: f64 = 10.0;
const FLOORS_JUMP: u32 = 3;

impl Odometer {
    pub fn new() -> Self {
        Self::default()
    }

    /// Carries on after a crash from what the journal already holds.
    pub fn resume(distance_m: f64, ele_m: Option<f64>) -> Self {
        Self {
            distance_m,
            ele_m,
            ..Self::default()
        }
    }

    pub fn distance_m(&self) -> f64 {
        self.distance_m
    }

    /// Floors climbed so far in this recording, when the machine counts them.
    pub fn floors(&self) -> Option<u32> {
        self.floors
    }

    /// A pause: nothing between now and the next sample is counted.
    pub fn pause(&mut self) {
        self.last = None;
        self.anchor = None;
        self.prev_total = None;
        self.climb_anchor = None;
        self.climb_prev = None;
        self.floors_anchor = None;
        self.floors_prev = None;
    }

    /// Speed for auto-pause: the sensor's, or from its total since the last sample.
    pub fn speed_hint(&self, s: &IndoorSample) -> Option<f64> {
        if let Some(v) = s.speed_ms.filter(|v| v.is_finite() && *v >= 0.0) {
            return Some(v);
        }
        match (self.prev_total, s.total_m) {
            (Some((t, prev)), Some(now)) if s.time_ms > t && now >= prev => {
                Some((now - prev) / ((s.time_ms - t) as f64 / 1000.0))
            }
            _ => None,
        }
    }

    /// Adds one sample; [max_speed_ms] is the sport's top plausible speed.
    pub fn push(&mut self, s: &IndoorSample, max_speed_ms: f64) -> Reading {
        let before = self.distance_m;
        let speed = s
            .speed_ms
            .filter(|v| v.is_finite() && *v >= 0.0 && *v <= max_speed_ms);
        let dt = self
            .last
            .map(|(t, _)| (s.time_ms - t) as f64 / 1000.0)
            .filter(|dt| *dt > 0.0);
        let prev_speed = self.last.and_then(|(_, v)| v);
        match s.total_m.filter(|t| t.is_finite() && *t >= 0.0) {
            Some(total) => {
                let anchor = self
                    .anchor
                    .as_ref()
                    .filter(|(src, _, _)| *src == s.source)
                    .map(|(_, t0, d0)| (*t0, *d0));
                let believable = match (anchor, self.prev_total) {
                    (Some(_), Some((t, prev))) if s.time_ms > t => {
                        let dt = (s.time_ms - t) as f64 / 1000.0;
                        total >= prev && total - prev <= max_speed_ms * dt + SLACK_M
                    }
                    _ => false,
                };
                match anchor {
                    // Catch up to the source, never going back (speed may have filled a dropout).
                    Some((t0, d0)) if believable => {
                        self.distance_m = self.distance_m.max(d0 + (total - t0));
                    }
                    // First reading, a new source, a restart or a jump: read afresh from here.
                    _ => self.anchor = Some((s.source.clone(), total, self.distance_m)),
                }
                self.prev_total = Some((s.time_ms, total));
            }
            None => {
                if let (Some(dt), Some(v)) = (dt, speed) {
                    if dt <= GAP_S {
                        self.distance_m += (prev_speed.unwrap_or(v) + v) / 2.0 * dt;
                    }
                }
            }
        }
        self.last = Some((s.time_ms, speed));
        let step = self.distance_m - before;
        if let Some(total) = s.climb_total_m.filter(|t| t.is_finite() && *t >= 0.0) {
            // The machine says how far up we have gone: follow it, never going down, and read
            // afresh after a pause, a reset of the machine or a jump no one could climb.
            let ele = self.ele_m.unwrap_or(0.0);
            let steady = matches!(self.climb_prev, Some(prev) if total >= prev && total - prev <= CLIMB_JUMP_M);
            match self.climb_anchor {
                Some((t0, e0)) if steady => self.ele_m = Some(ele.max(e0 + (total - t0))),
                _ => {
                    self.climb_anchor = Some((total, ele));
                    self.ele_m = Some(ele);
                }
            }
            self.climb_prev = Some(total);
        } else if let Some(pct) = s.incline_pct.filter(|p| p.is_finite() && p.abs() <= 40.0) {
            let g = pct / 100.0;
            self.ele_m = Some(self.ele_m.unwrap_or(0.0) + step * g / (1.0 + g * g).sqrt());
        }
        if let Some(total) = s.floors_total {
            let ours = self.floors.unwrap_or(0);
            let steady = matches!(self.floors_prev, Some(prev) if total >= prev && total - prev <= FLOORS_JUMP);
            match self.floors_anchor {
                Some((f0, b0)) if steady => self.floors = Some(ours.max(b0 + (total - f0))),
                _ => {
                    self.floors_anchor = Some((total, ours));
                    self.floors = Some(ours);
                }
            }
            self.floors_prev = Some(total);
        }
        Reading {
            distance_m: self.distance_m,
            ele_m: self.ele_m,
            step_m: step,
        }
    }
}

/// Scales a recording's distance so it ends at [total_m] (what the treadmill said), keeping its
/// shape. Returns the factor used, or None when there is nothing to scale or the factor is not
/// believable (more than twice or less than half).
pub fn scale_distance(points: &mut [crate::model::TrackPoint], total_m: f64) -> Option<f64> {
    if points.iter().any(|p| p.pos.is_some()) {
        return None; // outdoors: the route decides the distance
    }
    let last = points.iter().rev().find_map(|p| p.dist_m)?;
    if last <= 0.0 || !total_m.is_finite() || total_m <= 0.0 {
        return None;
    }
    let f = total_m / last;
    if !(0.5..=2.0).contains(&f) {
        return None;
    }
    for p in points.iter_mut() {
        if let Some(d) = p.dist_m.as_mut() {
            *d *= f;
        }
    }
    Some(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RUN: f64 = 12.0;

    fn tread(t_s: i64, total: f64, speed: f64) -> IndoorSample {
        IndoorSample {
            time_ms: t_s * 1000,
            source: "treadmill".into(),
            total_m: Some(total),
            speed_ms: Some(speed),
            ..Default::default()
        }
    }
    fn steps(t_s: i64, speed: f64) -> IndoorSample {
        IndoorSample {
            time_ms: t_s * 1000,
            source: "steps".into(),
            speed_ms: Some(speed),
            ..Default::default()
        }
    }

    #[test]
    fn follows_the_treadmill_from_where_it_was_when_recording_started() {
        let mut o = Odometer::new();
        // The treadmill already shows 400 m from a warm-up before Record was pressed.
        assert_eq!(o.push(&tread(0, 400.0, 3.0), RUN).distance_m, 0.0);
        for i in 1..=100 {
            o.push(&tread(i, 400.0 + 3.0 * i as f64, 3.0), RUN);
        }
        assert!((o.distance_m() - 300.0).abs() < 1e-9);
    }

    #[test]
    fn a_dropout_is_caught_up_from_the_total_without_counting_twice() {
        let mut o = Odometer::new();
        for i in 0..=10 {
            o.push(&tread(i, 3.0 * i as f64, 3.0), RUN);
        }
        // 30 s without the treadmill: the phone's steps fill in meanwhile.
        for i in 11..=40 {
            o.push(&steps(i, 3.0), RUN);
        }
        let filled = o.distance_m();
        assert!(filled > 100.0);
        // Back: its total says 3 m/s all along, so 150 m at 50 s, not 150 + what steps added.
        o.push(&tread(50, 150.0, 3.0), RUN);
        assert!((o.distance_m() - 150.0).abs() < 1e-9, "{}", o.distance_m());
    }

    #[test]
    fn a_restarted_treadmill_is_read_afresh_not_subtracted() {
        let mut o = Odometer::new();
        for i in 0..=10 {
            o.push(&tread(i, 1000.0 + 3.0 * i as f64, 3.0), RUN);
        }
        // Stopped and started again: the total goes back to 0.
        o.push(&tread(11, 0.0, 3.0), RUN);
        o.push(&tread(12, 3.0, 3.0), RUN);
        assert!((o.distance_m() - 33.0).abs() < 1e-9);
    }

    #[test]
    fn an_impossible_jump_adds_nothing() {
        let mut o = Odometer::new();
        o.push(&tread(0, 0.0, 3.0), RUN);
        o.push(&tread(1, 3.0, 3.0), RUN);
        o.push(&tread(2, 5000.0, 3.0), RUN); // a garbled total
        o.push(&tread(3, 5003.0, 3.0), RUN);
        assert!((o.distance_m() - 6.0).abs() < 1e-9);
    }

    #[test]
    fn speed_alone_is_added_up_but_not_across_a_long_gap() {
        let mut o = Odometer::new();
        for i in 0..=10 {
            o.push(&steps(i, 2.5), RUN);
        }
        assert!((o.distance_m() - 25.0).abs() < 1e-9);
        o.push(&steps(60, 2.5), RUN); // 50 s with nothing
        assert!((o.distance_m() - 25.0).abs() < 1e-9);
        // Speeding up: the step between counts the average of both readings.
        o.push(&steps(61, 3.5), RUN);
        assert!((o.distance_m() - 28.0).abs() < 1e-9);
    }

    #[test]
    fn a_pause_counts_nothing_of_what_happened_while_paused() {
        let mut o = Odometer::new();
        for i in 0..=10 {
            o.push(&tread(i, 3.0 * i as f64, 3.0), RUN);
        }
        o.pause();
        // Kept walking on the belt while paused: 60 m on its total.
        o.push(&tread(30, 90.0, 3.0), RUN);
        o.push(&tread(31, 93.0, 3.0), RUN);
        assert!((o.distance_m() - 33.0).abs() < 1e-9);
    }

    #[test]
    fn incline_gives_climb_along_the_belt() {
        let mut o = Odometer::new();
        let mut s = tread(0, 0.0, 3.0);
        s.incline_pct = Some(10.0);
        o.push(&s, RUN);
        s = tread(100, 300.0, 3.0);
        s.incline_pct = Some(10.0);
        let r = o.push(&s, RUN);
        // 300 m along a 10 % grade rises 29.85 m.
        assert!((r.ele_m.unwrap() - 300.0 * 0.1 / (1.01f64).sqrt()).abs() < 1e-9);
    }

    #[test]
    fn scaling_to_what_the_treadmill_said() {
        use crate::model::TrackPoint;
        let mut pts: Vec<TrackPoint> = (0..=4)
            .map(|i| TrackPoint {
                pos: None,
                dist_m: Some(250.0 * i as f64),
                ..TrackPoint::new(i * 1000, 0.0, 0.0)
            })
            .collect();
        assert_eq!(scale_distance(&mut pts, 1100.0), Some(1.1));
        assert!((pts[4].dist_m.unwrap() - 1100.0).abs() < 1e-9);
        assert!((pts[2].dist_m.unwrap() - 550.0).abs() < 1e-9);
        // Not believable: refused, nothing changed.
        assert_eq!(scale_distance(&mut pts, 5000.0), None);
        assert!((pts[4].dist_m.unwrap() - 1100.0).abs() < 1e-9);
    }

    #[test]
    fn a_stair_climber_gives_its_own_climb_and_floors_from_this_recording_only() {
        let mut o = Odometer::new();
        let at = |t: i64, climb: f64, floors: u32| IndoorSample {
            time_ms: t * 1000,
            climb_total_m: Some(climb),
            floors_total: Some(floors),
            ..IndoorSample::default()
        };
        // The machine already showed 30 m and 10 floors from someone else's session.
        let r = o.push(&at(0, 30.0, 10), 3.0);
        assert_eq!(r.ele_m, Some(0.0));
        assert_eq!(o.floors(), Some(0));
        o.push(&at(1, 30.6, 10), 3.0);
        let r = o.push(&at(2, 33.0, 11), 3.0);
        assert_eq!(r.ele_m, Some(3.0));
        assert_eq!(o.floors(), Some(1));
        assert_eq!(r.distance_m, 0.0, "a stair climber never makes distance");
        // Paused: what the machine climbs meanwhile is not counted.
        o.pause();
        o.push(&at(30, 60.0, 20), 3.0);
        let r = o.push(&at(31, 63.0, 21), 3.0);
        assert_eq!(r.ele_m, Some(6.0));
        assert_eq!(o.floors(), Some(2));
        // The machine resets to zero: carry on from where we were, never going down.
        let r = o.push(&at(32, 0.0, 0), 3.0);
        assert_eq!(r.ele_m, Some(6.0));
        let r = o.push(&at(33, 3.0, 1), 3.0);
        assert_eq!(r.ele_m, Some(9.0));
        assert_eq!(o.floors(), Some(3));
        // A jump no one could climb in a second is a reset, not 500 m.
        let r = o.push(&at(34, 503.0, 101), 3.0);
        assert_eq!(r.ele_m, Some(9.0));
        assert_eq!(o.floors(), Some(3));
    }
}
