//! What an activity honestly counts (docs/plan-stage5.md section 3a): distance only where the
//! sport can measure it, and for downhill skiing and snowboarding, the time on lifts left out of
//! distance, moving time and speed (the Compendium's downhill values are "active time only").

use std::borrow::Cow;

use crate::model::{Activity, TrackPoint};
use crate::sports::{self, Distance};
use crate::stats;

/// A lift is a steady climb of at least this much...
pub const LIFT_MIN_ASCENT_M: f64 = 40.0;
/// ...lasting at least this long...
pub const LIFT_MIN_S: f64 = 60.0;
/// ...climbing at least this fast on average (skinning or walking up is far slower)...
pub const LIFT_MIN_VERTICAL_MS: f64 = 0.3;
/// ...and moving no faster than a gondola over the ground.
pub const LIFT_MAX_GROUND_MS: f64 = 9.0;
/// A run counts when it drops at least this much.
pub const RUN_MIN_DROP_M: f64 = 30.0;

#[derive(Debug, Clone, Default, PartialEq, serde::Serialize)]
pub struct Downhill {
    pub lifts: u32,
    pub lift_ascent_m: f64,
    pub lift_s: f64,
    pub runs: u32,
    pub descent_m: f64,
    /// False when the track has no heights: lifts could not be told apart, and nothing was
    /// left out.
    pub detected: bool,
}

/// A sample's height, if it has a real one (a file can carry NaN).
fn height(p: &TrackPoint) -> Option<f64> {
    p.ele_m.filter(|e| e.is_finite())
}

/// Elevation smoothed over about 30 seconds either side (phone heights are noisy), or `None`
/// for samples without one.
fn smooth_heights(pts: &[TrackPoint]) -> Vec<Option<f64>> {
    let half_ms = 30_000;
    let mut out = Vec::with_capacity(pts.len());
    let (mut lo, mut hi) = (0usize, 0usize);
    let (mut sum, mut n) = (0.0f64, 0usize);
    for i in 0..pts.len() {
        let t = pts[i].time_ms;
        while hi < pts.len() && pts[hi].time_ms <= t + half_ms {
            if let Some(e) = height(&pts[hi]) {
                sum += e;
                n += 1;
            }
            hi += 1;
        }
        while lo < hi && pts[lo].time_ms < t - half_ms {
            if let Some(e) = height(&pts[lo]) {
                sum -= e;
                n -= 1;
            }
            lo += 1;
        }
        out.push(if height(&pts[i]).is_some() && n > 0 {
            Some(sum / n as f64)
        } else {
            None
        });
    }
    out
}

/// Which samples were on a lift: index ranges (inclusive start, exclusive end).
pub fn lift_ranges(pts: &[TrackPoint]) -> Vec<(usize, usize)> {
    let h = smooth_heights(pts);
    let mut out = Vec::new();
    let mut i = 0;
    while i + 1 < pts.len() {
        // Start of a climb: height rising over the next sample.
        let rising = |a: usize, b: usize| match (h[a], h[b]) {
            (Some(x), Some(y)) => y > x,
            _ => false,
        };
        if !rising(i, i + 1) || pts[i + 1].new_segment {
            i += 1;
            continue;
        }
        // Extend while the height keeps rising, allowing short flat or noisy stretches (up to
        // 20 s below the highest point so far by less than 3 m).
        let start = i;
        let mut top = start;
        let mut j = start + 1;
        while j < pts.len() && !pts[j].new_segment {
            match (h[j], h[top]) {
                (Some(y), Some(t)) if y >= t => top = j,
                (Some(y), Some(t)) if t - y < 3.0 && pts[j].time_ms - pts[top].time_ms < 20_000 => {
                }
                _ => break,
            }
            j += 1;
        }
        let (Some(h0), Some(h1)) = (h[start], h[top]) else {
            i = top.max(i + 1);
            continue;
        };
        let ascent = h1 - h0;
        let secs = (pts[top].time_ms - pts[start].time_ms) as f64 / 1000.0;
        let ground = stats::distance_m(&pts[start..=top]);
        if ascent >= LIFT_MIN_ASCENT_M
            && secs >= LIFT_MIN_S
            && ascent / secs >= LIFT_MIN_VERTICAL_MS
            && ground / secs <= LIFT_MAX_GROUND_MS
        {
            out.push((start, top + 1));
        }
        i = top.max(i + 1);
    }
    out
}

/// The samples that count: for downhill sports, everything but the lifts (the first sample
/// after a lift starts a new segment, so the ride up never joins a run); otherwise all of them.
pub fn counted_points(act: &Activity) -> Cow<'_, [TrackPoint]> {
    if !sports::def(act.sport).downhill {
        return Cow::Borrowed(&act.points);
    }
    let lifts = lift_ranges(&act.points);
    if lifts.is_empty() {
        return Cow::Borrowed(&act.points);
    }
    let mut out = Vec::with_capacity(act.points.len());
    let mut skip_to = 0usize;
    let mut next = lifts.iter().peekable();
    let mut after_lift = false;
    for (i, p) in act.points.iter().enumerate() {
        if i < skip_to {
            continue;
        }
        if let Some(&&(s, e)) = next.peek() {
            if i == s {
                // Keep the bottom of the lift (the end of the run before it), skip the ride.
                let mut q = p.clone();
                q.new_segment = q.new_segment || after_lift;
                out.push(q);
                skip_to = e;
                after_lift = true;
                next.next();
                continue;
            }
        }
        let mut q = p.clone();
        if after_lift {
            q.new_segment = true;
            after_lift = false;
        }
        out.push(q);
    }
    Cow::Owned(out)
}

/// The stretches between lifts (the whole track for other sports). Totals add these up one by
/// one, so the time and ground of a lift ride can never join a run.
pub fn parts(act: &Activity) -> Vec<&[TrackPoint]> {
    let pts = &act.points[..];
    if !sports::def(act.sport).downhill {
        return vec![pts];
    }
    let mut out = Vec::new();
    let mut from = 0usize;
    for (s, e) in lift_ranges(pts) {
        if s > from {
            out.push(&pts[from..=s]);
        }
        from = e;
    }
    if from < pts.len() {
        out.push(&pts[from..]);
    }
    out
}

/// Distance that counts: none for sports that cannot measure it honestly (a court, a gym),
/// lifts left out for downhill sports.
pub fn distance_m(act: &Activity) -> f64 {
    match sports::def(act.sport).distance {
        Distance::Court | Distance::None => 0.0,
        Distance::Gps | Distance::Machine => parts(act).iter().map(|p| stats::distance_m(p)).sum(),
    }
}

/// Moving time that counts: lifts left out for downhill sports; for a sport that measures no
/// movement (a gym, a court), all the time between samples that is not a pause.
pub fn moving_time_s(act: &Activity) -> f64 {
    if !sports::def(act.sport).measures_distance() {
        return active_time_s(&act.points);
    }
    parts(act).iter().map(|p| stats::moving_time_s(p)).sum()
}

/// Time between samples, never across a pause or a break (a new segment).
pub fn active_time_s(pts: &[TrackPoint]) -> f64 {
    pts.windows(2)
        .filter(|w| !w[1].new_segment && w[1].time_ms > w[0].time_ms)
        .map(|w| (w[1].time_ms - w[0].time_ms) as f64 / 1000.0)
        .sum()
}

/// Lifts, runs and descent for downhill sports; `None` for other sports. Lifts are found on
/// smoothed heights; the metres up and down are measured on the samples themselves with the
/// usual climb rule (stats.rs), since smoothing rounds off the bottom and top of every lift.
pub fn downhill(act: &Activity) -> Option<Downhill> {
    if !sports::def(act.sport).downhill {
        return None;
    }
    let pts = &act.points;
    if !pts.iter().any(|p| height(p).is_some()) {
        return Some(Downhill::default());
    }
    let mut d = Downhill {
        detected: true,
        ..Downhill::default()
    };
    for (s, e) in lift_ranges(pts) {
        d.lifts += 1;
        d.lift_ascent_m += stats::elevation_gain_loss_m(&pts[s..e]).0;
        d.lift_s += (pts[e - 1].time_ms - pts[s].time_ms) as f64 / 1000.0;
    }
    for part in parts(act) {
        let drop = stats::elevation_gain_loss_m(part).1;
        d.descent_m += drop;
        if drop >= RUN_MIN_DROP_M {
            d.runs += 1;
        }
    }
    Some(d)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Sport;

    /// A day on the hill: 3 runs of about 300 m down at 10 m/s along the ground, each followed
    /// by a chairlift 300 m up at 2.5 m/s vertical and 4 m/s along the ground. One sample a
    /// second, heights with a little noise.
    fn ski_day(sport: Sport) -> Activity {
        let mut pts = Vec::new();
        let (mut t, mut x, mut h) = (0i64, 0.0f64, 2000.0f64);
        let deg_per_m = 1.0 / 111_320.0;
        let mut push = |t: i64, x: f64, h: f64| {
            let mut p = TrackPoint::new(t, 46.0, 7.0 + x * deg_per_m / 0.69);
            p.ele_m = Some(h + ((t / 1000) % 3) as f64 - 1.0);
            pts.push(p);
        };
        for _ in 0..3 {
            // Run: 300 m down over 120 s, 1200 m along the ground.
            for _ in 0..120 {
                t += 1000;
                x += 10.0;
                h -= 2.5;
                push(t, x, h);
            }
            // Lift: 300 m up over 120 s, 480 m along the ground.
            for _ in 0..120 {
                t += 1000;
                x += 4.0;
                h += 2.5;
                push(t, x, h);
            }
        }
        // A last run home.
        for _ in 0..120 {
            t += 1000;
            x += 10.0;
            h -= 2.5;
            push(t, x, h);
        }
        Activity {
            name: "Ski day".into(),
            sport,
            points: pts,
        }
    }

    #[test]
    fn lifts_are_found_and_left_out() {
        let a = ski_day(Sport::SkiAlpine);
        let d = downhill(&a).unwrap();
        assert!(d.detected);
        assert_eq!(d.lifts, 3);
        assert_eq!(d.runs, 4);
        assert!(
            (d.lift_ascent_m - 900.0).abs() < 60.0,
            "{}",
            d.lift_ascent_m
        );
        assert!((d.descent_m - 1200.0).abs() < 80.0, "{}", d.descent_m);
        // Four runs of 1200 m along the ground; the lifts' 3 x 480 m are not counted.
        let dist = distance_m(&a);
        assert!((dist - 4800.0).abs() < 200.0, "{dist}");
        let all = stats::distance_m(&a.points);
        assert!(all > dist + 1300.0, "{all} vs {dist}");
        // About 4 x 120 s skiing, not the 840 s with lifts.
        let moving = moving_time_s(&a);
        assert!((moving - 480.0).abs() < 40.0, "{moving}");
    }

    #[test]
    fn other_sports_count_everything() {
        let a = ski_day(Sport::SkiXc);
        assert!(downhill(&a).is_none());
        assert_eq!(distance_m(&a), stats::distance_m(&a.points));
    }

    #[test]
    fn walking_up_is_not_a_lift() {
        // Skinning 400 m up over 40 minutes (0.17 m/s vertical) stays in.
        let mut pts = Vec::new();
        for i in 0..2400 {
            let mut p = TrackPoint::new(i * 1000, 46.0, 7.0 + i as f64 * 1e-5);
            p.ele_m = Some(1500.0 + i as f64 / 6.0);
            pts.push(p);
        }
        let a = Activity {
            name: "Tour".into(),
            sport: Sport::SkiAlpine,
            points: pts,
        };
        assert!(lift_ranges(&a.points).is_empty());
        assert_eq!(downhill(&a).unwrap().lifts, 0);
    }

    #[test]
    fn without_heights_nothing_is_left_out_and_it_says_so() {
        let mut a = ski_day(Sport::Snowboard);
        for p in &mut a.points {
            p.ele_m = None;
        }
        let d = downhill(&a).unwrap();
        assert!(!d.detected);
        assert_eq!(distance_m(&a), stats::distance_m(&a.points));
    }

    /// A gym session moves the whole time it is not paused (its clock never sits at zero).
    #[test]
    fn a_gym_session_counts_its_unpaused_time() {
        let mut pts = Vec::new();
        for i in 0..60 {
            pts.push(TrackPoint::without_position(i * 1000));
        }
        // A 5-minute pause, then 30 s more.
        for i in 0..31 {
            let mut p = TrackPoint::without_position(360_000 + i * 1000);
            p.new_segment = i == 0;
            pts.push(p);
        }
        let a = Activity {
            name: "Gym".into(),
            sport: Sport::Strength,
            points: pts,
        };
        assert_eq!(moving_time_s(&a), 59.0 + 30.0);
        assert_eq!(distance_m(&a), 0.0);
        // A run with the same samples (no movement) has no moving time.
        let mut run = a.clone();
        run.sport = Sport::Run;
        assert_eq!(moving_time_s(&run), 0.0);
    }

    #[test]
    fn courts_and_gyms_count_no_distance() {
        let mut a = ski_day(Sport::Tennis);
        assert_eq!(distance_m(&a), 0.0);
        a.sport = Sport::Strength;
        assert_eq!(distance_m(&a), 0.0);
        a.sport = Sport::Soccer;
        assert!(distance_m(&a) > 0.0);
    }
}
