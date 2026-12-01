//! Editing activities: trim, split, merge, and creating one by hand.
//!
//! All functions are pure (they return new activities and never modify their inputs), so the
//! caller can show a preview and only save when the user confirms.

use crate::model::{Activity, ActivityMeta, Sport, TrackPoint};

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum EditError {
    #[error("The part you picked has fewer than two samples.")]
    TooFewSamples,
    #[error("The end must be after the start.")]
    BadRange,
    #[error("These activities are different sports.")]
    DifferentSports,
    #[error("These activities overlap in time.")]
    Overlap,
    #[error("The duration must be between 1 minute and 48 hours.")]
    BadDuration,
    #[error("The distance must be between 0 and 1,000 km.")]
    BadDistance,
    #[error("The start time is not a sensible date.")]
    BadStart,
}

fn clone_range(act: &Activity, from_ms: i64, to_ms: i64) -> Vec<TrackPoint> {
    act.points
        .iter()
        .filter(|p| p.time_ms >= from_ms && p.time_ms <= to_ms)
        .cloned()
        .collect()
}

/// Keeps only the samples from `start_ms` to `end_ms` (inclusive). The first kept sample never
/// starts a "new segment": a trimmed activity begins cleanly.
pub fn trim(act: &Activity, start_ms: i64, end_ms: i64) -> Result<Activity, EditError> {
    if end_ms <= start_ms {
        return Err(EditError::BadRange);
    }
    let mut points = clone_range(act, start_ms, end_ms);
    if points.len() < 2 {
        return Err(EditError::TooFewSamples);
    }
    points[0].new_segment = false;
    Ok(Activity {
        name: act.name.clone(),
        sport: act.sport,
        points,
    })
}

/// Splits into the samples up to and including `at_ms`, and the samples after it.
pub fn split(act: &Activity, at_ms: i64) -> Result<(Activity, Activity), EditError> {
    let first: Vec<TrackPoint> = act
        .points
        .iter()
        .filter(|p| p.time_ms <= at_ms)
        .cloned()
        .collect();
    let mut second: Vec<TrackPoint> = act
        .points
        .iter()
        .filter(|p| p.time_ms > at_ms)
        .cloned()
        .collect();
    if first.len() < 2 || second.len() < 2 {
        return Err(EditError::TooFewSamples);
    }
    second[0].new_segment = false;
    let mk = |suffix: &str, points| Activity {
        name: format!("{} ({suffix})", act.name),
        sport: act.sport,
        points,
    };
    Ok((mk("part 1", first), mk("part 2", second)))
}

/// Joins two activities of the same sport. The later one starts a new segment, so distance is
/// never counted across the gap between them. Overlapping activities are refused.
pub fn merge(a: &Activity, b: &Activity) -> Result<Activity, EditError> {
    if a.sport != b.sport {
        return Err(EditError::DifferentSports);
    }
    let (first, second) = match (a.points.first(), b.points.first()) {
        (Some(x), Some(y)) if x.time_ms <= y.time_ms => (a, b),
        _ => (b, a),
    };
    let (Some(first_last), Some(second_first)) = (first.points.last(), second.points.first())
    else {
        return Err(EditError::TooFewSamples);
    };
    if second_first.time_ms <= first_last.time_ms {
        return Err(EditError::Overlap);
    }
    let mut points = first.points.clone();
    let mut tail = second.points.clone();
    tail[0].new_segment = true;
    points.extend(tail);
    Ok(Activity {
        name: first.name.clone(),
        sport: first.sport,
        points,
    })
}

const MS_PER_MIN: i64 = 60_000;
const MAX_DURATION_S: i64 = 48 * 3600;
/// 2000-01-01 and 2100-01-01, in Unix milliseconds: anything outside is a typo.
const MIN_START_MS: i64 = 946_684_800_000;
const MAX_START_MS: i64 = 4_102_444_800_000;

/// An activity typed in by hand (strength, yoga, a swim from a watch, a treadmill run...).
/// It has a start, an end and optionally a distance, and nothing else. It is marked manual,
/// so it is never used for records, splits or quality checks.
pub fn manual_activity(
    name: &str,
    sport: Sport,
    start_ms: i64,
    duration_s: i64,
    distance_m: Option<f64>,
    notes: &str,
) -> Result<(Activity, ActivityMeta), EditError> {
    if !(MS_PER_MIN / 1000..=MAX_DURATION_S).contains(&duration_s) {
        return Err(EditError::BadDuration);
    }
    if !(MIN_START_MS..=MAX_START_MS).contains(&start_ms) {
        return Err(EditError::BadStart);
    }
    if let Some(d) = distance_m {
        if !d.is_finite() || !(0.0..=1_000_000.0).contains(&d) {
            return Err(EditError::BadDistance);
        }
    }
    let mut a = TrackPoint::without_position(start_ms);
    let mut b = TrackPoint::without_position(start_ms + duration_s * 1000);
    if let Some(d) = distance_m {
        a.dist_m = Some(0.0);
        b.dist_m = Some(d);
    }
    let act = Activity {
        name: name.trim().to_string(),
        sport,
        points: vec![a, b],
    };
    Ok((
        act,
        ActivityMeta {
            manual: true,
            notes: notes.trim().to_string(),
            ..Default::default()
        },
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stats;

    const T0: i64 = 1_767_254_400_000;

    fn run(n: i64, start: i64) -> Activity {
        Activity {
            name: "Run".into(),
            sport: Sport::Run,
            points: (0..n)
                .map(|i| TrackPoint::new(start + i * 1000, 47.0 + 3.0 * i as f64 / 111_195.0, 8.0))
                .collect(),
        }
    }

    #[test]
    fn trim_keeps_the_requested_window_and_changes_the_totals() {
        let a = run(101, T0);
        let t = trim(&a, T0 + 20_000, T0 + 70_000).unwrap();
        assert_eq!(t.points.len(), 51);
        assert_eq!(t.points[0].time_ms, T0 + 20_000);
        assert!((stats::distance_m(&t.points) - 150.0).abs() < 1.0);
        assert_eq!(a.points.len(), 101, "the original is untouched");
    }

    #[test]
    fn trim_refuses_bad_ranges_and_tiny_results() {
        let a = run(101, T0);
        assert_eq!(trim(&a, T0 + 50_000, T0 + 50_000), Err(EditError::BadRange));
        assert_eq!(trim(&a, T0 + 60_000, T0 + 10_000), Err(EditError::BadRange));
        assert_eq!(
            trim(&a, T0 + 10_000, T0 + 10_500),
            Err(EditError::TooFewSamples)
        );
        assert_eq!(
            trim(&a, T0 + 900_000, T0 + 999_000),
            Err(EditError::TooFewSamples)
        );
    }

    #[test]
    fn trim_does_not_start_with_a_segment_break() {
        let mut a = run(10, T0);
        a.points[4].new_segment = true;
        let t = trim(&a, T0 + 4000, T0 + 9000).unwrap();
        assert!(!t.points[0].new_segment);
    }

    #[test]
    fn split_makes_two_activities_that_together_have_every_sample() {
        let a = run(100, T0);
        let (x, y) = split(&a, T0 + 39_000).unwrap();
        assert_eq!(x.points.len(), 40);
        assert_eq!(y.points.len(), 60);
        assert_eq!(x.name, "Run (part 1)");
        assert_eq!(y.name, "Run (part 2)");
        assert!(y.points.iter().all(|p| p.time_ms > T0 + 39_000));
        assert_eq!(x.points.len() + y.points.len(), a.points.len());
    }

    #[test]
    fn split_refuses_to_leave_a_one_sample_piece() {
        let a = run(100, T0);
        assert_eq!(split(&a, T0).unwrap_err(), EditError::TooFewSamples);
        assert_eq!(
            split(&a, T0 + 98_000).unwrap_err(),
            EditError::TooFewSamples
        );
        assert!(split(&a, T0 + 1000).is_ok());
    }

    #[test]
    fn merge_orders_by_time_and_never_counts_the_gap() {
        let a = run(50, T0);
        let mut b = run(50, T0 + 3_600_000); // an hour later
        for p in &mut b.points {
            p.pos = p.pos.map(|(la, lo)| (la + 0.1, lo)); // and about 11 km away
        }
        let m = merge(&b, &a).unwrap(); // given in the wrong order on purpose
        assert_eq!(m.points.len(), 100);
        assert_eq!(m.points[0].time_ms, T0);
        assert!(m.points[50].new_segment);
        let d = stats::distance_m(&m.points);
        assert!((d - 2.0 * 49.0 * 3.0).abs() < 3.0, "gap excluded, got {d}");
        assert!(stats::quality_flags(&m).is_empty());
    }

    #[test]
    fn merge_refuses_other_sports_and_overlaps() {
        let a = run(50, T0);
        let mut ride = run(50, T0 + 3_600_000);
        ride.sport = Sport::Ride;
        assert_eq!(merge(&a, &ride), Err(EditError::DifferentSports));
        let overlapping = run(50, T0 + 20_000);
        assert_eq!(merge(&a, &overlapping), Err(EditError::Overlap));
        let touching = run(50, T0 + 49_000); // starts exactly at the other's last sample
        assert_eq!(merge(&a, &touching), Err(EditError::Overlap));
    }

    #[test]
    fn manual_activity_with_and_without_distance() {
        let (a, m) = manual_activity(
            "  Leg day ",
            Sport::Strength,
            T0,
            45 * 60,
            None,
            " heavy squats ",
        )
        .unwrap();
        assert!(m.manual);
        assert_eq!(m.notes, "heavy squats");
        assert_eq!(a.name, "Leg day");
        assert_eq!(a.points.len(), 2);
        assert_eq!(stats::elapsed_s(&a.points), 2700.0);
        assert!(a.points.iter().all(|p| p.pos.is_none()));

        let (b, _) =
            manual_activity("Treadmill", Sport::Run, T0, 30 * 60, Some(5000.0), "").unwrap();
        assert_eq!(stats::distance_m(&b.points), 5000.0);
    }

    #[test]
    fn manual_activity_rejects_nonsense() {
        let ok = |d, dist: Option<f64>, start| manual_activity("x", Sport::Run, start, d, dist, "");
        assert_eq!(ok(0, None, T0).unwrap_err(), EditError::BadDuration);
        assert_eq!(ok(30, None, T0).unwrap_err(), EditError::BadDuration);
        assert_eq!(ok(49 * 3600, None, T0).unwrap_err(), EditError::BadDuration);
        assert_eq!(
            ok(3600, Some(-1.0), T0).unwrap_err(),
            EditError::BadDistance
        );
        assert_eq!(
            ok(3600, Some(f64::NAN), T0).unwrap_err(),
            EditError::BadDistance
        );
        assert_eq!(
            ok(3600, Some(2_000_000.0), T0).unwrap_err(),
            EditError::BadDistance
        );
        assert_eq!(ok(3600, None, 0).unwrap_err(), EditError::BadStart);
        assert_eq!(
            ok(3600, None, 9_999_999_999_999).unwrap_err(),
            EditError::BadStart
        );
        assert!(ok(60, Some(0.0), T0).is_ok());
    }
}
