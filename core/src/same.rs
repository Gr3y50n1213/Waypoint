//! One workout, one entry (docs/health-sync-plan.md, rule 1): telling when two activities are the
//! same workout recorded twice (on the phone and on a Fitbit, a Galaxy Watch or a Garmin; or
//! brought in from Health Connect and from a Strava archive), and joining them so nothing is lost.
//!
//! The signal is time: one person cannot do two workouts at once, so when most of the shorter
//! one's time falls inside the other they are the same workout, whatever each app called the sport
//! (a run that a watch filed as a walk is still the run). A route check guards against mistakes:
//! when both have a route and they are far apart during the shared time (a clock or time zone set
//! wrong somewhere), they are not joined.

use crate::model::{Activity, TrackPoint};

/// Share of the shorter activity's time that must fall inside the other.
pub const MIN_SHARED: f64 = 0.6;
/// Median distance between the two routes over the shared time beyond which they are not the same.
pub const MAX_APART_M: f64 = 1_000.0;
/// How far apart in time two samples may be and still describe the same moment.
pub const SAME_MOMENT_MS: i64 = 5_000;

fn span(a: &Activity) -> Option<(i64, i64)> {
    Some((a.points.first()?.time_ms, a.points.last()?.time_ms))
}

/// Whether [a] and [b] are the same workout.
pub fn same_workout(a: &Activity, b: &Activity) -> bool {
    let (Some((s1, e1)), Some((s2, e2))) = (span(a), span(b)) else {
        return false;
    };
    let shared = e1.min(e2) - s1.max(s2);
    if shared <= 0 {
        return false;
    }
    let shorter = (e1 - s1).min(e2 - s2).max(1);
    if (shared as f64) < MIN_SHARED * shorter as f64 {
        return false;
    }
    match median_apart_m(a, b, s1.max(s2), e1.min(e2)) {
        Some(d) => d <= MAX_APART_M,
        // Without two routes to compare, time decides.
        None => true,
    }
}

/// The position nearest in time to [t] (within 30 s), from points in time order.
fn position_at(points: &[TrackPoint], t: i64) -> Option<(f64, f64)> {
    let i = points.partition_point(|p| p.time_ms < t);
    let near = [i.checked_sub(1), Some(i)]
        .into_iter()
        .flatten()
        .filter_map(|k| points.get(k))
        .filter(|p| p.pos.is_some())
        .min_by_key(|p| (p.time_ms - t).abs())?;
    ((near.time_ms - t).abs() <= 30_000).then_some(near.pos?)
}

fn metres(a: (f64, f64), b: (f64, f64)) -> f64 {
    let r = 6_371_000.0_f64;
    let (la1, la2) = (a.0.to_radians(), b.0.to_radians());
    let dla = la2 - la1;
    let dlo = (b.1 - a.1).to_radians();
    let h = (dla / 2.0).sin().powi(2) + la1.cos() * la2.cos() * (dlo / 2.0).sin().powi(2);
    2.0 * r * h.sqrt().asin()
}

/// The median distance between the two routes at up to 50 moments over [from, to], or None when
/// either has no route there.
fn median_apart_m(a: &Activity, b: &Activity, from: i64, to: i64) -> Option<f64> {
    let mut d = Vec::new();
    for k in 0..50 {
        let t = from + (to - from) * k / 49;
        if let (Some(p), Some(q)) = (position_at(&a.points, t), position_at(&b.points, t)) {
            d.push(metres(p, q));
        }
    }
    if d.len() < 10 {
        return None;
    }
    d.sort_by(f64::total_cmp);
    Some(d[d.len() / 2])
}

/// Fills in what [into] lacks from [from], the same workout recorded elsewhere: heart rate,
/// cadence and power at the same moment (within [SAME_MOMENT_MS]). Values [into] has are kept.
/// Returns what was filled in ("heart rate", "cadence", "power").
pub fn fill_in(into: &mut Activity, from: &Activity) -> Vec<&'static str> {
    let mut src: Vec<&TrackPoint> = from.points.iter().collect();
    src.sort_by_key(|p| p.time_ms);
    fn near<T: Copy>(
        src: &[&TrackPoint],
        t: i64,
        get: impl Fn(&TrackPoint) -> Option<T>,
    ) -> Option<T> {
        let i = src.partition_point(|p| p.time_ms < t);
        let lo = i.saturating_sub(3);
        src[lo..(i + 3).min(src.len())]
            .iter()
            .filter(|p| (p.time_ms - t).abs() <= SAME_MOMENT_MS)
            .filter_map(|p| get(p).map(|v| ((p.time_ms - t).abs(), v)))
            .min_by_key(|(d, _)| *d)
            .map(|(_, v)| v)
    }
    let (mut hr, mut cad, mut pow) = (false, false, false);
    for p in &mut into.points {
        if p.hr_bpm.is_none() {
            if let Some(v) = near(&src, p.time_ms, |q| q.hr_bpm) {
                p.hr_bpm = Some(v);
                hr = true;
            }
        }
        if p.cadence.is_none() {
            if let Some(v) = near(&src, p.time_ms, |q| q.cadence) {
                p.cadence = Some(v);
                cad = true;
            }
        }
        if p.power_w.is_none() {
            if let Some(v) = near(&src, p.time_ms, |q| q.power_w) {
                p.power_w = Some(v);
                pow = true;
            }
        }
    }
    [(hr, "heart rate"), (cad, "cadence"), (pow, "power")]
        .into_iter()
        .filter_map(|(on, what)| on.then_some(what))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Sport;

    const T0: i64 = 1_762_065_072_000;

    /// A workout a second a sample, from [start] for [secs], along latitude from [lat].
    fn walk(sport: Sport, start: i64, secs: i64, lat: f64, hr: bool) -> Activity {
        Activity {
            name: "x".into(),
            sport,
            points: (0..=secs)
                .map(|i| {
                    let mut p = TrackPoint::new(start + i * 1000, lat + i as f64 * 3e-5, 8.0);
                    p.hr_bpm = hr.then_some(140);
                    p
                })
                .collect(),
        }
    }

    fn indoor(start: i64, secs: i64) -> Activity {
        Activity {
            name: "x".into(),
            sport: Sport::Run,
            points: (0..=secs / 5)
                .map(|i| {
                    let mut p = TrackPoint::without_position(start + i * 5000);
                    p.hr_bpm = Some(150);
                    p
                })
                .collect(),
        }
    }

    #[test]
    fn the_same_run_on_the_phone_and_a_watch_that_started_late_and_called_it_a_walk() {
        let phone = walk(Sport::Run, T0, 1800, 47.0, false);
        let watch = walk(Sport::Walk, T0 + 120_000, 1500, 47.0 + 120.0 * 3e-5, true);
        assert!(same_workout(&phone, &watch));
        assert!(same_workout(&watch, &phone));
    }

    #[test]
    fn a_short_auto_detected_walk_inside_a_long_hike_is_part_of_it() {
        let hike = walk(Sport::Hike, T0, 3 * 3600, 47.0, false);
        let part = walk(
            Sport::Walk,
            T0 + 3600 * 1000,
            600,
            47.0 + 3600.0 * 3e-5,
            true,
        );
        assert!(same_workout(&hike, &part));
    }

    #[test]
    fn back_to_back_workouts_are_two() {
        let a = walk(Sport::Run, T0, 1800, 47.0, false);
        let b = walk(Sport::Ride, T0 + 1_700_000, 3600, 47.0, false);
        assert!(!same_workout(&a, &b), "100 s of 1800 overlap");
        let c = walk(Sport::Run, T0 + 3_600_000, 600, 47.0, false);
        assert!(!same_workout(&a, &c));
    }

    #[test]
    fn far_apart_at_the_same_time_is_a_clock_mix_up_not_the_same() {
        let here = walk(Sport::Run, T0, 1800, 47.0, false);
        let elsewhere = walk(Sport::Run, T0, 1800, 48.0, true);
        assert!(!same_workout(&here, &elsewhere));
    }

    #[test]
    fn indoors_time_alone_decides() {
        let phone = indoor(T0, 1800);
        let watch = walk(Sport::Other, T0 + 10_000, 1790, 47.0, true);
        assert!(same_workout(&phone, &watch));
    }

    #[test]
    fn heart_rate_from_the_watch_fills_the_phone_recording() {
        let mut phone = walk(Sport::Run, T0, 600, 47.0, false);
        let watch = walk(Sport::Run, T0 + 2000, 590, 47.0, true);
        assert_eq!(fill_in(&mut phone, &watch), ["heart rate"]);
        let with = phone.points.iter().filter(|p| p.hr_bpm.is_some()).count();
        assert!(with >= 590, "{with}");
        // Values the phone has are kept.
        let mut strap = walk(Sport::Run, T0, 60, 47.0, false);
        for p in &mut strap.points {
            p.hr_bpm = Some(120);
        }
        assert!(fill_in(&mut strap, &watch).is_empty());
        assert!(strap.points.iter().all(|p| p.hr_bpm == Some(120)));
    }
}
