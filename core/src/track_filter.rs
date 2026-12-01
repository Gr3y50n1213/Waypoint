//! GPS smoothing for distance, speed and moving time (docs/metrics.md, "Distance").
//!
//! Phone GPS positions wobble by a few metres from one second to the next even when you stand
//! still. Summing the straight lines between raw fixes adds that wobble to the distance; on a
//! budget phone at walking pace it added about 8% to a real walk, and far more with noisier fixes
//! (docs/accuracy-testing.md, result log 2026-11-02). This estimates the real path instead:
//!
//! 1. A constant-velocity Kalman filter per axis (east and north, in metres) treats each fix as
//!    the true position plus noise.
//! 2. Each position is then corrected with the next [`LAG`] fixes as well (a fixed-lag
//!    Rauch-Tung-Striebel smoother). Looking both ways removes the overshoot a one-way filter
//!    adds at every bend, which would otherwise make clean tracks too long.
//! 3. Distance is measured along the smoothed positions, but only once the path has moved at
//!    least [`DEADBAND_M`] from the last counted point, so leftover drift while standing still
//!    adds nothing.
//! 4. Speed (moving time, auto-pause) is the smoothed displacement over a few seconds, not the
//!    jump between two raw fixes.
//!
//! The raw points are never changed: this only decides how much distance they add. Live
//! recording runs exactly the same steps as the saved activity, a few seconds behind, so the
//! number does not change when you save.

use crate::model::TrackPoint;
use crate::stats::haversine_m;
use std::collections::VecDeque;

/// Assumed standard deviation of a phone GPS fix, in metres. Stored points carry no accuracy,
/// so one value is used for live and saved tracks alike.
const GPS_SIGMA_M: f64 = 5.0;
/// How quickly the filter believes speed can change (acceleration noise, m^2/s^3) when slow.
pub const ACCEL_NOISE: f64 = 0.3;
/// Extra acceleration noise per (m/s)^2 of speed: turning at speed changes the velocity
/// faster (v^2 / radius), so the filter must follow quicker or it cuts corners.
pub const ACCEL_PER_SPEED2: f64 = 0.2;
/// How many later fixes correct each position.
pub const LAG: usize = 10;
/// Smoothed movement smaller than this from the last counted position is not counted yet.
pub const DEADBAND_M: f64 = 8.0;
/// Speed is measured over this many seconds of smoothed positions.
const SPEED_WINDOW_S: f64 = 10.0;
/// Samples further apart than this start afresh (the same gap rule as moving time).
const GAP_MS: i64 = 30_000;
const DEG: f64 = std::f64::consts::PI / 180.0;
const EARTH_M: f64 = 6_371_008.8;

/// Mean and covariance of (position, velocity) along one axis.
#[derive(Debug, Clone, Copy)]
struct Axis {
    p: f64,
    v: f64,
    pp: f64,
    pv: f64,
    vv: f64,
}

impl Axis {
    fn new(z: f64) -> Self {
        Self {
            p: z,
            v: 0.0,
            pp: GPS_SIGMA_M * GPS_SIGMA_M,
            pv: 0.0,
            vv: 9.0,
        }
    }

    /// One Kalman step. Returns the prediction (before the measurement) for the smoother.
    fn step(&mut self, z: f64, dt: f64, q: f64) -> Axis {
        let r = GPS_SIGMA_M * GPS_SIGMA_M;
        let pred = Axis {
            p: self.p + self.v * dt,
            v: self.v,
            pp: self.pp + 2.0 * dt * self.pv + dt * dt * self.vv + q * dt.powi(3) / 3.0,
            pv: self.pv + dt * self.vv + q * dt * dt / 2.0,
            vv: self.vv + q * dt,
        };
        let s = pred.pp + r;
        let (kp, kv) = (pred.pp / s, pred.pv / s);
        let y = z - pred.p;
        *self = Axis {
            p: pred.p + kp * y,
            v: pred.v + kv * y,
            pp: (1.0 - kp) * pred.pp,
            pv: (1.0 - kp) * pred.pv,
            vv: pred.vv - kv * pred.pv,
        };
        pred
    }

    /// Smoother correction: this filtered state, given the smoothed (p, v) of the next sample,
    /// that sample's prediction and the time between them.
    fn smooth(&self, next: (f64, f64), next_pred: &Axis, dt: f64) -> (f64, f64) {
        // C = P F^T Pp^-1, with F = [[1, dt], [0, 1]].
        let (m11, m12) = (self.pp + dt * self.pv, self.pv);
        let (m21, m22) = (self.pv + dt * self.vv, self.vv);
        let (a, b, c) = (next_pred.pp, next_pred.pv, next_pred.vv);
        let det = a * c - b * b;
        if det.abs() < 1e-12 {
            return (self.p, self.v);
        }
        let (i11, i12, i22) = (c / det, -b / det, a / det);
        let (c11, c12) = (m11 * i11 + m12 * i12, m11 * i12 + m12 * i22);
        let (c21, c22) = (m21 * i11 + m22 * i12, m21 * i12 + m22 * i22);
        let (dp, dv) = (next.0 - next_pred.p, next.1 - next_pred.v);
        (self.p + c11 * dp + c12 * dv, self.v + c21 * dp + c22 * dv)
    }
}

/// Forward results kept for one sample until it is final.
#[derive(Debug, Clone, Copy)]
struct Rec {
    time_ms: i64,
    /// Seconds since the previous sample in the segment (0 for the first).
    dt: f64,
    fx: Axis,
    fy: Axis,
    px: Axis,
    py: Axis,
}

/// One GPS segment: no distance is joined across segments.
#[derive(Debug, Clone)]
struct Seg {
    origin: (f64, f64),
    cos_lat: f64,
    x: Axis,
    y: Axis,
    last_ms: i64,
    pending: VecDeque<Rec>,
    /// Last position distance was counted from; None until the first sample is final.
    anchor: Option<(f64, f64)>,
    /// Recent smoothed positions (time, x, y) for the speed estimate.
    recent: VecDeque<(i64, f64, f64)>,
}

impl Seg {
    fn new(p: &TrackPoint, pos: (f64, f64)) -> Self {
        let x = Axis::new(0.0);
        let y = Axis::new(0.0);
        let first = Rec {
            time_ms: p.time_ms,
            dt: 0.0,
            fx: x,
            fy: y,
            px: x,
            py: y,
        };
        Self {
            origin: pos,
            cos_lat: (pos.0 * DEG).cos().max(1e-6),
            x,
            y,
            last_ms: p.time_ms,
            pending: VecDeque::from([first]),
            anchor: None,
            recent: VecDeque::new(),
        }
    }

    fn to_xy(&self, (lat, lon): (f64, f64)) -> (f64, f64) {
        (
            (lon - self.origin.1) * DEG * EARTH_M * self.cos_lat,
            (lat - self.origin.0) * DEG * EARTH_M,
        )
    }

    fn to_latlon(&self, x: f64, y: f64) -> (f64, f64) {
        (
            self.origin.0 + y / (DEG * EARTH_M),
            self.origin.1 + x / (DEG * EARTH_M * self.cos_lat),
        )
    }

    /// Smoothed (x, y) for every pending sample, using all pending samples.
    fn smoothed(&self) -> Vec<(f64, f64)> {
        let n = self.pending.len();
        let mut sx = vec![(0.0, 0.0); n];
        let mut sy = vec![(0.0, 0.0); n];
        sx[n - 1] = (self.pending[n - 1].fx.p, self.pending[n - 1].fx.v);
        sy[n - 1] = (self.pending[n - 1].fy.p, self.pending[n - 1].fy.v);
        for k in (0..n - 1).rev() {
            let (r, next) = (&self.pending[k], &self.pending[k + 1]);
            sx[k] = r.fx.smooth(sx[k + 1], &next.px, next.dt);
            sy[k] = r.fy.smooth(sy[k + 1], &next.py, next.dt);
        }
        sx.iter().zip(&sy).map(|(a, b)| (a.0, b.0)).collect()
    }

    /// Makes the oldest `count` pending samples final and returns their steps.
    /// At the end of a segment ([end] true) the last sample also counts the stretch since
    /// the last counted point, so up to a dead zone of real movement is not lost.
    fn emit(&mut self, count: usize, deadband_m: f64, end: bool) -> Vec<Step> {
        let smoothed = self.smoothed();
        let mut out = Vec::with_capacity(count);
        for (i, &(x, y)) in smoothed.iter().take(count).enumerate() {
            let r = self.pending.pop_front().expect("pending sample");
            let deadband_m = if end && i + 1 == count {
                0.0
            } else {
                deadband_m
            };
            let here = self.to_latlon(x, y);
            let distance_m = match self.anchor {
                None => {
                    self.anchor = Some(here);
                    0.0
                }
                Some(a) => {
                    let moved = haversine_m(a, here);
                    if moved >= deadband_m {
                        self.anchor = Some(here);
                        moved
                    } else {
                        0.0
                    }
                }
            };
            self.recent.push_back((r.time_ms, x, y));
            while self.recent.len() > 2
                && (r.time_ms - self.recent[1].0) as f64 / 1000.0 >= SPEED_WINDOW_S
            {
                self.recent.pop_front();
            }
            let (t0, x0, y0) = self.recent[0];
            let span = (r.time_ms - t0) as f64 / 1000.0;
            let speed_ms = if span > 0.0 {
                (x - x0).hypot(y - y0) / span
            } else {
                0.0
            };
            out.push(Step {
                distance_m,
                speed_ms,
                dt_s: r.dt,
            });
        }
        out
    }

    /// Distance along the not-yet-final samples, from the forward filter (a live estimate).
    fn provisional_m(&self) -> f64 {
        let mut prev = self.anchor;
        let mut total = 0.0;
        for r in &self.pending {
            let here = self.to_latlon(r.fx.p, r.fy.p);
            if let Some(p) = prev {
                total += haversine_m(p, here);
            }
            prev = Some(here);
        }
        total
    }

    /// Current speed from the forward filter alone (no delay), for auto-pause.
    fn live_speed_ms(&self) -> f64 {
        self.x.v.hypot(self.y.v)
    }
}

/// Distance and speed for one sample.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Step {
    /// Metres added by this sample (0 for the first sample of a segment).
    pub distance_m: f64,
    /// Estimated speed at this sample in m/s.
    pub speed_ms: f64,
    /// Seconds since the previous sample in the same segment (0 if it starts a segment).
    pub dt_s: f64,
}

const NONE: Step = Step {
    distance_m: 0.0,
    speed_ms: 0.0,
    dt_s: 0.0,
};

/// Feeds samples in time order. Each sample's [`Step`] comes out once it is final (a few
/// samples later, or at [`TrackFilter::flush`]), always in the order the samples went in.
#[derive(Debug, Clone)]
pub struct TrackFilter {
    seg: Option<Seg>,
    last_dev: Option<(i64, f64)>,
    q: f64,
    k: f64,
    lag: usize,
    deadband_m: f64,
}

impl Default for TrackFilter {
    fn default() -> Self {
        Self::tuned(ACCEL_NOISE, ACCEL_PER_SPEED2, LAG, DEADBAND_M)
    }
}

impl TrackFilter {
    pub fn new() -> Self {
        Self::default()
    }

    fn tuned(q: f64, k: f64, lag: usize, deadband_m: f64) -> Self {
        Self {
            seg: None,
            last_dev: None,
            q,
            k,
            lag,
            deadband_m,
        }
    }

    /// Makes every pending sample final, for example at a pause or at the end.
    pub fn flush(&mut self) -> Vec<Step> {
        match self.seg.take() {
            Some(mut s) => {
                let n = s.pending.len();
                s.emit(n, self.deadband_m, true)
            }
            None => Vec::new(),
        }
    }

    /// Adds one sample; returns the steps that became final (possibly none, possibly
    /// several, including ones for earlier samples).
    pub fn push(&mut self, p: &TrackPoint) -> Vec<Step> {
        let mut out = Vec::new();
        let joins = |s: &Seg| p.time_ms > s.last_ms && p.time_ms - s.last_ms <= GAP_MS;
        if p.new_segment || p.pos.is_none() || self.seg.as_ref().is_some_and(|s| !joins(s)) {
            out.extend(self.flush());
        }
        let Some(pos) = p.pos else {
            // No position: use a device-reported cumulative distance if there is one.
            let step = match (self.last_dev, p.dist_m) {
                (Some((t, prev)), Some(d)) if !p.new_segment && p.time_ms > t => {
                    let dt = (p.time_ms - t) as f64 / 1000.0;
                    let dd = (d - prev).max(0.0);
                    Step {
                        distance_m: dd,
                        speed_ms: dd / dt,
                        dt_s: dt,
                    }
                }
                _ => NONE,
            };
            self.last_dev = p.dist_m.map(|d| (p.time_ms, d));
            out.push(step);
            return out;
        };
        self.last_dev = None;
        let Some(seg) = self.seg.as_mut() else {
            self.seg = Some(Seg::new(p, pos));
            return out;
        };
        let dt = (p.time_ms - seg.last_ms) as f64 / 1000.0;
        seg.last_ms = p.time_ms;
        let (zx, zy) = seg.to_xy(pos);
        let q = self.q + self.k * seg.live_speed_ms().powi(2);
        let px = seg.x.step(zx, dt, q);
        let py = seg.y.step(zy, dt, q);
        seg.pending.push_back(Rec {
            time_ms: p.time_ms,
            dt,
            fx: seg.x,
            fy: seg.y,
            px,
            py,
        });
        if seg.pending.len() > self.lag {
            let n = seg.pending.len() - self.lag;
            out.extend(seg.emit(n, self.deadband_m, false));
        }
        out
    }

    /// Distance not yet final, estimated from the forward filter. Shown live so the total
    /// keeps moving; it becomes final a few seconds later.
    pub fn provisional_m(&self) -> f64 {
        self.seg.as_ref().map_or(0.0, Seg::provisional_m)
    }

    /// Speed right now from the forward filter, with no delay (for auto-pause).
    pub fn live_speed_ms(&self) -> Option<f64> {
        self.seg
            .as_ref()
            .filter(|s| s.pending.len() > 1 || s.anchor.is_some())
            .map(Seg::live_speed_ms)
    }
}

/// The final step for every sample, in order.
pub fn steps(points: &[TrackPoint]) -> Vec<Step> {
    steps_with(points, TrackFilter::new())
}

fn steps_with(points: &[TrackPoint], mut f: TrackFilter) -> Vec<Step> {
    let mut out = Vec::with_capacity(points.len());
    for p in points {
        out.extend(f.push(p));
    }
    out.extend(f.flush());
    debug_assert_eq!(out.len(), points.len());
    out
}

#[cfg(test)]
pub(crate) mod sim {
    //! Simulated GPS for tests: a known true path plus realistic phone noise.
    use crate::model::TrackPoint;

    /// Small deterministic random generator (xorshift) so tests always see the same noise.
    pub struct Rng(u64);
    impl Rng {
        pub fn new(seed: u64) -> Self {
            Self(seed.max(1))
        }
        fn next_f64(&mut self) -> f64 {
            let mut x = self.0;
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            self.0 = x;
            (x >> 11) as f64 / (1u64 << 53) as f64
        }
        /// Standard normal (Box-Muller).
        pub fn gauss(&mut self) -> f64 {
            let u1 = self.next_f64().max(1e-12);
            let u2 = self.next_f64();
            (-2.0 * u1.ln()).sqrt() * (2.0 * std::f64::consts::PI * u2).cos()
        }
    }

    /// Phone GPS error: a slowly wandering part (correlated over `tau_s` seconds, size
    /// `slow_m`) plus a jumpy part that changes every fix (size `fast_m`).
    pub struct Noise {
        rng: Rng,
        slow: (f64, f64),
        pub slow_m: f64,
        pub tau_s: f64,
        pub fast_m: f64,
    }
    impl Noise {
        pub fn new(seed: u64, slow_m: f64, tau_s: f64, fast_m: f64) -> Self {
            Self {
                rng: Rng::new(seed),
                slow: (0.0, 0.0),
                slow_m,
                tau_s,
                fast_m,
            }
        }
        /// Error in metres (east, north) for the next one-second fix.
        pub fn next(&mut self) -> (f64, f64) {
            let a = (-1.0 / self.tau_s).exp();
            let b = self.slow_m * (1.0 - a * a).sqrt();
            self.slow = (
                a * self.slow.0 + b * self.rng.gauss(),
                a * self.slow.1 + b * self.rng.gauss(),
            );
            (
                self.slow.0 + self.fast_m * self.rng.gauss(),
                self.slow.1 + self.fast_m * self.rng.gauss(),
            )
        }
    }

    /// One fix per second along a path given as (east, north) metres at each second.
    pub fn track(path: &[(f64, f64)], noise: Option<&mut Noise>) -> Vec<TrackPoint> {
        const LAT0: f64 = 48.6059;
        const LON0: f64 = 2.0167;
        let k = 111_195.0;
        let c = (LAT0 * std::f64::consts::PI / 180.0).cos();
        let mut noise = noise;
        path.iter()
            .enumerate()
            .map(|(i, &(e, n))| {
                let (ne, nn) = noise.as_mut().map(|z| z.next()).unwrap_or((0.0, 0.0));
                TrackPoint::new(
                    1_767_254_400_000 + i as i64 * 1000,
                    LAT0 + (n + nn) / k,
                    LON0 + (e + ne) / (k * c),
                )
            })
            .collect()
    }

    /// A rectangle-ish loop with rounded corners walked at `speed` m/s for `secs` seconds,
    /// with optional stops. Returns the path and its true length.
    pub fn loop_path(speed: f64, secs: usize, stops: &[(usize, usize)]) -> (Vec<(f64, f64)>, f64) {
        // A 400 m by 250 m block with 20 m radius corners.
        let (w, h, r) = (400.0_f64, 250.0_f64, 20.0_f64);
        let straight = 2.0 * (w - 2.0 * r) + 2.0 * (h - 2.0 * r);
        let perimeter = straight + 2.0 * std::f64::consts::PI * r;
        let at = |s: f64| -> (f64, f64) {
            let mut s = s.rem_euclid(perimeter);
            let legs = [
                ((r, 0.0), (1.0, 0.0), w - 2.0 * r, (w - r, r), -90.0),
                ((w, r), (0.0, 1.0), h - 2.0 * r, (w - r, h - r), 0.0),
                ((w - r, h), (-1.0, 0.0), w - 2.0 * r, (r, h - r), 90.0),
                ((0.0, h - r), (0.0, -1.0), h - 2.0 * r, (r, r), 180.0),
            ];
            let arc = std::f64::consts::FRAC_PI_2 * r;
            for (start, dir, len, centre, a0) in legs {
                if s <= len {
                    return (start.0 + dir.0 * s, start.1 + dir.1 * s);
                }
                s -= len;
                if s <= arc {
                    let a =
                        (a0 + s / r * 180.0 / std::f64::consts::PI) * std::f64::consts::PI / 180.0;
                    return (centre.0 + r * a.cos(), centre.1 + r * a.sin());
                }
                s -= arc;
            }
            (r, 0.0)
        };
        let mut travelled = 0.0;
        let mut out = Vec::with_capacity(secs + 1);
        for t in 0..=secs {
            out.push(at(travelled));
            let stopped = stops.iter().any(|&(a, b)| t >= a && t < b);
            if !stopped && t < secs {
                travelled += speed;
            }
        }
        (out, travelled)
    }
}

#[cfg(test)]
mod tests {
    use super::sim::*;
    use super::*;
    use crate::stats::{distance_m, moving_time_s};

    fn raw_m(points: &[TrackPoint]) -> f64 {
        points
            .windows(2)
            .map(|w| haversine_m(w[0].pos.unwrap(), w[1].pos.unwrap()))
            .sum()
    }

    fn pct(got: f64, want: f64) -> f64 {
        (got - want) / want * 100.0
    }

    /// The walk from the result log: about 2.4 km in 30 minutes on a noisy budget phone.
    #[test]
    fn a_noisy_walk_is_measured_within_2_percent() {
        let (path, truth) = loop_path(1.35, 1800, &[]);
        for (seed, fast) in [(1, 1.5), (2, 2.5), (3, 4.0)] {
            let mut noise = Noise::new(seed, 3.0, 60.0, fast);
            let pts = track(&path, Some(&mut noise));
            let got = distance_m(&pts);
            let raw = raw_m(&pts);
            println!(
                "walk fast={fast}: truth {truth:.0} m, raw {raw:.0} m ({:+.1}%), filtered {got:.0} m ({:+.1}%)",
                pct(raw, truth),
                pct(got, truth)
            );
            assert!(
                pct(raw, truth) > 30.0,
                "the simulation must reproduce the problem"
            );
            // The target is 2%. Jitter of 4 m every second (three times the A13 walk, where
            // raw summing is over four times too long) is held to 3%.
            let limit = if fast > 3.0 { 3.0 } else { 2.0 };
            assert!(
                pct(got, truth).abs() <= limit,
                "fast={fast}: {:+.1}%",
                pct(got, truth)
            );
        }
    }

    #[test]
    fn standing_still_adds_almost_nothing_and_is_not_moving() {
        let path = vec![(0.0, 0.0); 600];
        let mut noise = Noise::new(7, 3.0, 60.0, 2.5);
        let pts = track(&path, Some(&mut noise));
        let got = distance_m(&pts);
        let moving = moving_time_s(&pts);
        println!(
            "still 10 min: raw {:.0} m, filtered {got:.1} m, moving {moving:.0} s",
            raw_m(&pts)
        );
        // Slow GPS drift cannot be told apart from creeping forward, so a little remains
        // (live recording also auto-pauses and stops recording when you stand still).
        assert!(got < 50.0, "{got}");
        assert!(moving < 60.0, "{moving}");
    }

    #[test]
    fn a_walk_with_stops_counts_only_the_walking() {
        // 25 minutes of walking with two 2.5-minute stops.
        let (path, truth) = loop_path(1.35, 1800, &[(400, 550), (1100, 1250)]);
        let mut noise = Noise::new(11, 3.0, 60.0, 2.5);
        let pts = track(&path, Some(&mut noise));
        let got = distance_m(&pts);
        let moving = moving_time_s(&pts);
        println!(
            "walk with stops: truth {truth:.0}, filtered {got:.0} ({:+.1}%), moving {moving:.0} s",
            pct(got, truth)
        );
        assert!(pct(got, truth).abs() <= 2.5, "{:+.1}%", pct(got, truth));
        assert!((moving - 1500.0).abs() <= 90.0, "moving {moving}");
    }

    #[test]
    fn clean_tracks_are_unchanged_within_1_percent() {
        for speed in [1.35, 3.0, 8.0, 12.0] {
            let (path, truth) = loop_path(speed, 1200, &[]);
            let pts = track(&path, None);
            let got = distance_m(&pts);
            println!("clean {speed} m/s: {:+.2}%", pct(got, truth));
            assert!(
                pct(got, truth).abs() <= 1.0,
                "{speed} m/s: {:+.2}%",
                pct(got, truth)
            );
        }
    }

    #[test]
    fn a_noisy_ride_is_measured_within_2_percent() {
        let (path, truth) = loop_path(8.0, 1800, &[]);
        let mut noise = Noise::new(5, 3.0, 60.0, 2.5);
        let pts = track(&path, Some(&mut noise));
        let got = distance_m(&pts);
        println!(
            "ride: raw {:+.1}%, filtered {:+.1}%",
            pct(raw_m(&pts), truth),
            pct(got, truth)
        );
        assert!(pct(got, truth).abs() <= 2.0, "{:+.1}%", pct(got, truth));
    }

    /// Tuning aid: cargo test sweep -- --ignored --nocapture
    #[test]
    #[ignore]
    fn sweep() {
        let cases: Vec<(&str, Vec<TrackPoint>, f64)> = {
            let mut v = Vec::new();
            for (seed, fast) in [(1u64, 1.5), (2, 2.5)] {
                let (p, t) = loop_path(1.35, 1800, &[]);
                v.push((
                    if fast < 2.0 { "walk1.5" } else { "walk2.5" },
                    track(&p, Some(&mut Noise::new(seed, 3.0, 60.0, fast))),
                    t,
                ));
            }
            let (p, t) = loop_path(8.0, 1800, &[]);
            v.push((
                "ride",
                track(&p, Some(&mut Noise::new(5, 3.0, 60.0, 2.5))),
                t,
            ));
            v.push(("clean8", track(&p, None), t));
            let (p, t) = loop_path(12.0, 1200, &[]);
            v.push(("clean12", track(&p, None), t));
            v.push((
                "still",
                track(
                    &vec![(0.0, 0.0); 600],
                    Some(&mut Noise::new(7, 3.0, 60.0, 1.5)),
                ),
                1.0,
            ));
            v
        };
        for q in [0.3, 1.0] {
            for k in [0.1, 0.2, 0.4] {
                for (lag, d) in [(10usize, 8.0), (15, 8.0)] {
                    let mut line = format!("q={q:<4} k={k:<4} lag={lag:<3} d={d:<4}");
                    for (name, pts, truth) in &cases {
                        let got: f64 = steps_with(pts, TrackFilter::tuned(q, k, lag, d))
                            .iter()
                            .map(|s| s.distance_m)
                            .sum();
                        if *name == "still" {
                            line += &format!(" {name}={got:.0}m");
                        } else {
                            line += &format!(" {name}={:+.1}%", pct(got, *truth));
                        }
                    }
                    println!("{line}");
                }
            }
        }
    }

    #[test]
    fn a_new_segment_is_never_joined() {
        let mut pts = track(&loop_path(3.0, 60, &[]).0, None);
        let far = TrackPoint::new(pts.last().unwrap().time_ms + 1000, 49.6, 2.1);
        let mut far = far;
        far.new_segment = true;
        pts.push(far);
        let before = distance_m(&pts[..pts.len() - 1]);
        assert!((distance_m(&pts) - before).abs() < 1e-9);
    }
}
