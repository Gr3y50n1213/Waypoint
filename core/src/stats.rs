//! On-device statistics and data-quality checks. Formulas are documented in docs/metrics.md.

use crate::model::{Activity, Sport, TrackPoint};
use std::collections::BTreeMap;
use time::OffsetDateTime;

pub const EARTH_RADIUS_M: f64 = 6_371_008.8;
/// Elevation changes smaller than this are ignored (noise filter for gain/loss).
pub(crate) const ELEVATION_THRESHOLD_M: f64 = 3.0;
/// Gap between samples that counts as a recording gap (not moving time).
const GAP_MS: i64 = 30_000;
/// Below this speed a sample interval does not count as moving.
const MOVING_SPEED_MS: f64 = 0.5;

/// Great-circle distance in metres between two (lat, lon) pairs in degrees (haversine).
pub fn haversine_m(a: (f64, f64), b: (f64, f64)) -> f64 {
    let (la1, la2) = (a.0.to_radians(), b.0.to_radians());
    let dlat = la2 - la1;
    let dlon = (b.1 - a.1).to_radians();
    let h = (dlat / 2.0).sin().powi(2) + la1.cos() * la2.cos() * (dlon / 2.0).sin().powi(2);
    2.0 * EARTH_RADIUS_M * h.sqrt().asin()
}

/// Distance covered between two samples: GPS if both have a position, else the
/// device-reported distance delta, else zero.
fn step_m(a: &TrackPoint, b: &TrackPoint) -> f64 {
    if b.new_segment {
        return 0.0;
    }
    match (a.pos, b.pos) {
        (Some(p), Some(q)) => haversine_m(p, q),
        _ => match (a.dist_m, b.dist_m) {
            (Some(x), Some(y)) => (y - x).max(0.0),
            _ => 0.0,
        },
    }
}

/// Cumulative distance in metres at every sample (first value is 0), measured along the
/// GPS-smoothed path (see track_filter.rs) so position wobble is not counted as distance.
pub fn cumulative_m(points: &[TrackPoint]) -> Vec<f64> {
    let mut total = 0.0;
    crate::track_filter::steps(points)
        .into_iter()
        .map(|s| {
            total += s.distance_m;
            total
        })
        .collect()
}

/// Total distance along the track in metres.
pub fn distance_m(points: &[TrackPoint]) -> f64 {
    cumulative_m(points).last().copied().unwrap_or(0.0)
}

/// Elapsed time from first to last sample, in seconds (includes pauses).
pub fn elapsed_s(points: &[TrackPoint]) -> f64 {
    match (points.first(), points.last()) {
        (Some(a), Some(b)) => (b.time_ms - a.time_ms) as f64 / 1000.0,
        _ => 0.0,
    }
}

/// Moving time in seconds: intervals shorter than 30 s with a smoothed speed of at least
/// 0.5 m/s (raw GPS wobble alone makes standing still look like moving).
/// Heart-rate profile bands: [HR_BAND_START, +HR_BAND_WIDTH), and so on, HR_BANDS of them.
pub const HR_BAND_START: u16 = 60;
pub const HR_BAND_WIDTH: u16 = 5;
pub const HR_BANDS: usize = 32;

/// Seconds spent in each 5 bpm band from 60 to 220 bpm (the app works out training load from
/// these for the person's own maximum, docs/metrics.md). Each sample counts for the time since
/// the one before it; a gap over 10 s (a pause, a lost strap), the jump across a pause, readings
/// under 60 and over 250 bpm are not counted. Empty when there is no heart rate.
pub fn hr_seconds(points: &[TrackPoint]) -> Vec<f32> {
    let mut out = [0f32; HR_BANDS];
    let mut any = false;
    for w in points.windows(2) {
        let (a, b) = (&w[0], &w[1]);
        let Some(bpm) = b.hr_bpm else { continue };
        if b.new_segment || !(HR_BAND_START..=250).contains(&bpm) {
            continue;
        }
        let dt = (b.time_ms - a.time_ms) as f32 / 1000.0;
        if dt <= 0.0 || dt > 10.0 {
            continue;
        }
        let i = (((bpm - HR_BAND_START) / HR_BAND_WIDTH) as usize).min(HR_BANDS - 1);
        out[i] += dt;
        any = true;
    }
    if !any {
        return Vec::new();
    }
    // Tenths of a second are plenty, and keep the list small.
    out.iter().map(|s| (s * 10.0).round() / 10.0).collect()
}

pub fn moving_time_s(points: &[TrackPoint]) -> f64 {
    cumulative_moving_s(points).last().copied().unwrap_or(0.0)
}

/// Moving seconds up to each point (the same rule as [moving_time_s]), so splits can be timed in
/// moving time and add up to it exactly.
fn cumulative_moving_s(points: &[TrackPoint]) -> Vec<f64> {
    let steps = crate::track_filter::steps(points);
    let mut out = Vec::with_capacity(points.len());
    let mut total = 0.0;
    for i in 0..points.len() {
        // One step per point; a missing one (never expected) counts as standing still.
        let Some(s) = steps.get(i) else {
            out.push(total);
            continue;
        };
        if i > 0
            && s.dt_s > 0.0
            && s.speed_ms >= MOVING_SPEED_MS
            && step_m(&points[i - 1], &points[i]) / s.dt_s >= MOVING_SPEED_MS
        {
            total += s.dt_s;
        }
        out.push(total);
    }
    out
}

/// The highest average heart rate over any 30 s stretch, or None when no stretch of at least
/// 20 s has two or more readings (sparse imports). Readings are averaged as they come.
pub fn peak_hr_30s(points: &[TrackPoint]) -> Option<u16> {
    let hr: Vec<(i64, f64)> = points
        .iter()
        .filter_map(|p| {
            p.hr_bpm
                .filter(|h| *h > 0)
                .map(|h| (p.time_ms, f64::from(h)))
        })
        .collect();
    let mut best: Option<f64> = None;
    let (mut i, mut sum) = (0usize, 0.0);
    for j in 0..hr.len() {
        sum += hr[j].1;
        while hr[j].0 - hr[i].0 > 30_000 {
            sum -= hr[i].1;
            i += 1;
        }
        let n = j + 1 - i;
        if n >= 2 && hr[j].0 - hr[i].0 >= 20_000 {
            let avg = sum / n as f64;
            if best.is_none_or(|b| avg > b) {
                best = Some(avg);
            }
        }
    }
    best.map(|b| b.round() as u16)
}

/// Elevation gain and loss in metres, using a fixed-threshold filter so GPS noise is not counted.
pub fn elevation_gain_loss_m(points: &[TrackPoint]) -> (f64, f64) {
    let mut gain = 0.0;
    let mut loss = 0.0;
    let mut anchor: Option<f64> = None;
    // Activities stored before files' heights were checked may still carry inf or NaN.
    for e in points
        .iter()
        .filter_map(|p| p.ele_m)
        .filter(|e| e.is_finite())
    {
        match anchor {
            None => anchor = Some(e),
            Some(a) => {
                let d = e - a;
                if d >= ELEVATION_THRESHOLD_M {
                    gain += d;
                    anchor = Some(e);
                } else if d <= -ELEVATION_THRESHOLD_M {
                    loss += -d;
                    anchor = Some(e);
                }
            }
        }
    }
    (gain, loss)
}

#[derive(Debug, Clone, PartialEq)]
pub struct Split {
    /// 1-based split number.
    pub index: usize,
    pub distance_m: f64,
    /// Moving seconds for this split: pauses and stops left out, as in the live splits, the voice
    /// cues and the average pace (metrics audit F07). The splits add up to the moving time.
    pub time_s: f64,
}

/// Splits every `unit_m` metres (1000.0 for km, 1609.344 for miles). A final shorter
/// split is included when more than 1 m remains.
pub fn splits(points: &[TrackPoint], unit_m: f64) -> Vec<Split> {
    let mut out = Vec::new();
    if points.len() < 2 || unit_m <= 0.0 {
        return out;
    }
    let cum = cumulative_m(points);
    let moving = cumulative_moving_s(points);
    let mut boundary = unit_m;
    let mut last_t = 0.0;
    let mut last_d = 0.0;
    for i in 1..points.len() {
        let (d0, d1) = (cum[i - 1], cum[i]);
        let (t0, t1) = (moving[i - 1], moving[i]);
        while d1 >= boundary && d1 > d0 {
            let tb = t0 + (boundary - d0) / (d1 - d0) * (t1 - t0);
            out.push(Split {
                index: out.len() + 1,
                distance_m: boundary - last_d,
                time_s: tb - last_t,
            });
            last_t = tb;
            last_d = boundary;
            boundary += unit_m;
        }
    }
    let total = *cum.last().unwrap_or(&0.0);
    if total - last_d > 1.0 {
        let t_end = moving[moving.len() - 1];
        out.push(Split {
            index: out.len() + 1,
            distance_m: total - last_d,
            time_s: t_end - last_t,
        });
    }
    out
}

/// Fastest time in seconds to cover `target_m` anywhere in the track, or `None` if the
/// track is shorter. Callers should not use this on activities with quality flags.
pub fn best_effort_s(points: &[TrackPoint], target_m: f64) -> Option<f64> {
    if points.len() < 2 || target_m <= 0.0 {
        return None;
    }
    let cum = cumulative_m(points);
    let time = |i: usize| points[i].time_ms as f64 / 1000.0;
    let mut best: Option<f64> = None;
    let mut j = 0usize;
    for i in 1..points.len() {
        let want = cum[i] - target_m;
        if want < 0.0 {
            continue;
        }
        while j + 1 < i && cum[j + 1] <= want {
            j += 1;
        }
        let t_start = if cum[j + 1] > cum[j] {
            time(j) + (want - cum[j]) / (cum[j + 1] - cum[j]) * (time(j + 1) - time(j))
        } else {
            time(j)
        };
        let dt = time(i) - t_start;
        if dt > 0.0 && best.is_none_or(|b| dt < b) {
            best = Some(dt);
        }
    }
    best
}

/// Standard running best-effort distances (label, metres).
pub const RUN_RECORD_DISTANCES: [(&str, f64); 5] = [
    ("1 km", 1000.0),
    ("5 km", 5000.0),
    ("10 km", 10_000.0),
    ("Half marathon", 21_097.5),
    ("Marathon", 42_195.0),
];

/// Best efforts for the standard distances that the activity is long enough for.
pub fn personal_records(points: &[TrackPoint]) -> Vec<(&'static str, f64)> {
    RUN_RECORD_DISTANCES
        .iter()
        .filter_map(|(label, m)| best_effort_s(points, *m).map(|t| (*label, t)))
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Period {
    Month,
    Year,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Summary {
    pub count: usize,
    pub distance_m: f64,
    pub moving_time_s: f64,
    pub elevation_gain_m: f64,
}

/// Totals per calendar month ("2026-01") or year ("2026"), in UTC, by activity start time.
pub fn summarize(activities: &[Activity], period: Period) -> BTreeMap<String, Summary> {
    let mut out: BTreeMap<String, Summary> = BTreeMap::new();
    for a in activities {
        let Some(first) = a.points.first() else {
            continue;
        };
        let Ok(t) = OffsetDateTime::from_unix_timestamp(first.time_ms.div_euclid(1000)) else {
            continue;
        };
        let key = match period {
            Period::Month => format!("{:04}-{:02}", t.year(), u8::from(t.month())),
            Period::Year => format!("{:04}", t.year()),
        };
        let s = out.entry(key).or_default();
        s.count += 1;
        s.distance_m += crate::counted::distance_m(a);
        s.moving_time_s += crate::counted::moving_time_s(a);
        s.elevation_gain_m += elevation_gain_loss_m(&a.points).0;
    }
    out
}

/// Maximum plausible speed in m/s per sport (used for jump detection, not for cheating verdicts).
pub fn max_plausible_speed_ms(sport: Sport) -> f64 {
    crate::sports::def(sport).jump_ms
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QualityFlag {
    /// A pause in samples longer than 30 s (tunnel, signal loss, auto-pause).
    GpsGap,
    /// Consecutive samples implying an impossible speed for the sport.
    GpsJump,
    /// Timestamps that do not increase.
    TimeOrder,
    /// Fewer than two samples.
    TooFewPoints,
}

/// Returns the data-quality flags present in the activity (empty means no problems found).
pub fn quality_flags(act: &Activity) -> Vec<QualityFlag> {
    let mut flags = Vec::new();
    if act.points.len() < 2 {
        flags.push(QualityFlag::TooFewPoints);
        return flags;
    }
    let limit = max_plausible_speed_ms(act.sport);
    for w in act.points.windows(2) {
        let dt = w[1].time_ms - w[0].time_ms;
        if dt <= 0 {
            if !flags.contains(&QualityFlag::TimeOrder) {
                flags.push(QualityFlag::TimeOrder);
            }
            continue;
        }
        // A pause or crash-resume gap is a deliberate segment break, not a GPS fault.
        if dt > GAP_MS && !w[1].new_segment && !flags.contains(&QualityFlag::GpsGap) {
            flags.push(QualityFlag::GpsGap);
        }
        let speed = step_m(&w[0], &w[1]) / (dt as f64 / 1000.0);
        if speed > limit && !flags.contains(&QualityFlag::GpsJump) {
            flags.push(QualityFlag::GpsJump);
        }
    }
    flags
}

#[cfg(test)]
mod hr_profile_tests {
    use super::*;

    fn at(t_s: i64, bpm: Option<u16>) -> TrackPoint {
        let mut p = TrackPoint::new(t_s * 1000, 47.0, 8.0);
        p.hr_bpm = bpm;
        p
    }

    #[test]
    fn seconds_land_in_five_bpm_bands() {
        let mut pts: Vec<TrackPoint> = (0..=600).map(|t| at(t, Some(150))).collect();
        pts.extend((601..=900).map(|t| at(t, Some(172))));
        let b = hr_seconds(&pts);
        assert_eq!(b.len(), HR_BANDS);
        assert_eq!(b[((150 - 60) / 5) as usize], 600.0);
        assert_eq!(b[((172 - 60) / 5) as usize], 300.0);
        assert_eq!(b.iter().sum::<f32>(), 900.0);
    }

    #[test]
    fn gaps_pauses_and_odd_readings_are_left_out() {
        let mut pts = vec![
            at(0, Some(140)),
            at(1, Some(140)),
            at(30, Some(140)),
            at(31, Some(140)),
        ];
        let mut resumed = at(32, Some(140));
        resumed.new_segment = true;
        pts.push(resumed);
        pts.push(at(33, Some(40)));
        pts.push(at(34, Some(255)));
        pts.push(at(35, None));
        pts.push(at(36, Some(230)));
        let b = hr_seconds(&pts);
        // 0-1 and 30-31 count; the 29 s gap, the jump across the pause and 40, 255 and nothing do not.
        assert_eq!(b[((140 - 60) / 5) as usize], 2.0);
        // 230 bpm goes in the top band.
        assert_eq!(b[HR_BANDS - 1], 1.0);
    }

    #[test]
    fn no_heart_rate_gives_nothing() {
        let pts: Vec<TrackPoint> = (0..100).map(|t| at(t, None)).collect();
        assert!(hr_seconds(&pts).is_empty());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(speed: f64, secs: i64, step: i64) -> Vec<TrackPoint> {
        // Moves due north at `speed` m/s.
        (0..=secs / step)
            .map(|i| {
                let t = i * step;
                TrackPoint::new(t * 1000, speed * t as f64 / 111_195.0, 0.0)
            })
            .collect()
    }

    fn with_ele(t: i64, e: f64) -> TrackPoint {
        let mut x = TrackPoint::new(t, 0.0, 0.0);
        x.ele_m = Some(e);
        x
    }

    #[test]
    fn haversine_known_value() {
        let d = haversine_m((0.0, 0.0), (1.0, 0.0));
        assert!((d - 111_195.0).abs() < 50.0, "got {d}");
    }

    #[test]
    fn distance_of_empty_and_single_is_zero() {
        assert_eq!(distance_m(&[]), 0.0);
        assert_eq!(distance_m(&[TrackPoint::new(0, 1.0, 1.0)]), 0.0);
    }

    #[test]
    fn elevation_ignores_noise_counts_real_climb() {
        let pts = [
            with_ele(0, 100.0),
            with_ele(1000, 101.0),
            with_ele(2000, 99.5),
            with_ele(3000, 110.0),
            with_ele(4000, 104.0),
        ];
        let (g, l) = elevation_gain_loss_m(&pts);
        assert_eq!(g, 10.0);
        assert_eq!(l, 6.0);
    }

    #[test]
    fn device_distance_used_when_no_position() {
        let mut a = TrackPoint::without_position(0);
        a.dist_m = Some(0.0);
        let mut b = TrackPoint::without_position(10_000);
        b.dist_m = Some(30.0);
        assert_eq!(distance_m(&[a, b]), 30.0);
    }

    #[test]
    fn moving_time_excludes_stops_and_gaps() {
        let mut pts = line(3.0, 100, 5);
        // 60 s stationary, then a 100 s gap, then 20 s moving again.
        let last = pts.last().unwrap().clone();
        let mut t = last.time_ms;
        for _ in 0..12 {
            t += 5000;
            let mut p = last.clone();
            p.time_ms = t;
            pts.push(p);
        }
        t += 100_000;
        let mut p = last.clone();
        p.time_ms = t;
        pts.push(p);
        let mv = moving_time_s(&pts);
        assert!((mv - 100.0).abs() < 1e-6, "moving {mv}");
    }

    #[test]
    fn km_splits_have_equal_times_at_constant_speed() {
        let pts = line(4.0, 1300, 5); // 5.2 km at 4 m/s => 250 s per km
        let s = splits(&pts, 1000.0);
        assert_eq!(s.len(), 6);
        for sp in &s[..5] {
            assert!((sp.time_s - 250.0).abs() < 1.0, "{sp:?}");
            assert!((sp.distance_m - 1000.0).abs() < 1e-6);
        }
        assert!((s[5].distance_m - 200.0).abs() < 5.0);
    }

    #[test]
    fn splits_leave_a_stop_out_and_add_up_to_moving_time() {
        // Metrics audit F07: 4 m/s for 5.2 km with a 40 s stop at 1.5 km. Every full km is
        // still 250 s, as the voice cue says, and the splits add up to the moving time.
        let run = line(4.0, 1300, 5);
        let stop_at = 75; // 375 s, 1500 m
        let mut pts: Vec<TrackPoint> = run[..=stop_at].to_vec();
        let here = run[stop_at].clone();
        for k in 1..=8 {
            let mut p = here.clone();
            p.time_ms += k * 5000;
            pts.push(p);
        }
        for p in &run[stop_at + 1..] {
            let mut q = p.clone();
            q.time_ms += 40_000;
            pts.push(q);
        }
        let s = splits(&pts, 1000.0);
        for sp in &s[..5] {
            assert!((sp.time_s - 250.0).abs() < 1.0, "{sp:?}");
        }
        let sum: f64 = s.iter().map(|x| x.time_s).sum();
        assert!((sum - moving_time_s(&pts)).abs() < 1e-6, "sum {sum}");
    }

    #[test]
    fn one_glitch_reading_does_not_set_the_peak() {
        // Metrics audit F09: 160 bpm for 5 minutes with one 225 reading; the peak stays near 160.
        let mut pts = line(3.0, 300, 1);
        for p in pts.iter_mut() {
            p.hr_bpm = Some(160);
        }
        pts[150].hr_bpm = Some(225);
        let peak = peak_hr_30s(&pts).unwrap();
        assert!(peak <= 163, "peak {peak}");
        // A real minute at 185 shows up.
        for p in pts.iter_mut().skip(200).take(60) {
            p.hr_bpm = Some(185);
        }
        assert_eq!(peak_hr_30s(&pts), Some(185));
        // A reading a minute is too sparse to judge.
        let sparse: Vec<TrackPoint> = line(3.0, 600, 60)
            .into_iter()
            .map(|mut p| {
                p.hr_bpm = Some(150);
                p
            })
            .collect();
        assert_eq!(peak_hr_30s(&sparse), None);
    }

    #[test]
    fn best_effort_finds_fast_section() {
        // 2 km slow (2 m/s), then 1 km fast (5 m/s), then 2 km slow.
        let mut pts = Vec::new();
        let (mut t, mut d) = (0i64, 0.0f64);
        for (speed, meters) in [(2.0, 2000.0), (5.0, 1000.0), (2.0, 2000.0)] {
            let end = d + meters;
            while d < end {
                pts.push(TrackPoint::new(t * 1000, d / 111_195.0, 0.0));
                t += 1;
                d += speed;
            }
        }
        pts.push(TrackPoint::new(t * 1000, d / 111_195.0, 0.0));
        let b = best_effort_s(&pts, 1000.0).unwrap();
        assert!((b - 200.0).abs() < 2.0, "best 1k {b}");
        assert!(best_effort_s(&pts, 10_000.0).is_none());
    }

    #[test]
    fn summaries_group_by_month_and_year() {
        let mk = |ms: i64| Activity {
            name: String::new(),
            sport: Sport::Run,
            points: line(3.0, 100, 5)
                .into_iter()
                .map(|mut p| {
                    p.time_ms += ms;
                    p
                })
                .collect(),
        };
        // 2026-01-15, 2026-01-20, 2026-02-01 (UTC noon).
        let acts = [
            mk(1_768_478_400_000),
            mk(1_768_910_400_000),
            mk(1_769_947_200_000),
        ];
        let m = summarize(&acts, Period::Month);
        assert_eq!(m["2026-01"].count, 2);
        assert_eq!(m["2026-02"].count, 1);
        assert_eq!(summarize(&acts, Period::Year)["2026"].count, 3);
    }

    #[test]
    fn flags_gap_and_jump_and_order() {
        let mut act = Activity {
            name: String::new(),
            sport: Sport::Run,
            points: vec![
                TrackPoint::new(0, 0.0, 0.0),
                TrackPoint::new(60_000, 0.0, 0.0001),
                TrackPoint::new(61_000, 0.5, 0.0),
                TrackPoint::new(61_000, 0.5, 0.0),
            ],
        };
        let f = quality_flags(&act);
        assert!(f.contains(&QualityFlag::GpsGap));
        assert!(f.contains(&QualityFlag::GpsJump));
        assert!(f.contains(&QualityFlag::TimeOrder));
        act.points.truncate(1);
        assert_eq!(quality_flags(&act), vec![QualityFlag::TooFewPoints]);
    }
}
