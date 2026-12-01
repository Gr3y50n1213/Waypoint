//! A recording as it may leave the phone in a file or to Health Connect (full review
//! 2026-11-17): the parts inside the member's privacy zones, and around its start and end, are
//! taken out, as the privacy policy promises for every shared route.
//!
//! Which circles to keep out of comes from the places list (ADR 0032, core/src/places): every
//! zone at its own size, and the place hiding each end at the larger size for files, the same
//! centre as the app's, so comparing a file with a post shows nothing more. Here the track is cut
//! out of those circles.

use crate::model::TrackPoint;

/// A circle to keep the track out of (one type with the places list, ADR 0032).
pub use crate::places::Circle;

/// How far the start and end are hidden, as the app keeps it in its sealed settings
/// (`privacy.ends`, metres; 200 when not set or not a sane number).
pub fn hide_distance(ends: Option<&str>) -> f64 {
    ends.and_then(|e| e.trim().parse::<f64>().ok())
        .filter(|e| e.is_finite() && (0.0..=crate::places::MAX_HIDE_M).contains(e))
        .unwrap_or(crate::places::DEFAULT_HIDE_M)
}

/// The points as they may be shared, kept out of `circles`: none inside one, and a new segment
/// wherever something was taken out or a straight line between two kept points would cross
/// one.
///
/// A track that was cut also tells nothing of the parts left out (review 2026-12-01): the
/// device's running distance starts at 0 at the first point kept and gains nothing across a
/// cut, and readings without a position stay only between two kept positions with nothing left
/// out between them. A track that was not cut, and one with no position at all (indoors),
/// stays as it is.
pub fn hide_by(points: &[TrackPoint], circles: &[Circle]) -> Vec<TrackPoint> {
    if circles.is_empty() {
        return points.to_vec();
    }
    let mut out: Vec<TrackPoint> = Vec::with_capacity(points.len());
    // Readings without a position since the last point kept, held until the next position
    // shows whether the track went on unbroken.
    let mut held: Vec<&TrackPoint> = Vec::new();
    let mut distance = Distance::default();
    let mut gap = false;
    let mut cut = false;
    let mut last_kept: Option<(f64, f64)> = None;
    for p in points {
        let Some(pos) = p.pos else {
            if last_kept.is_some() && !gap {
                held.push(p);
            }
            continue;
        };
        if circles.iter().any(|c| c.contains(pos)) {
            gap = true;
            cut = true;
            held.clear();
            continue;
        }
        let crosses = last_kept.is_some_and(|a| circles.iter().any(|c| c.crossed_by(a, pos)));
        cut |= crosses;
        if gap || crosses {
            held.clear();
            distance.cut();
        }
        out.extend(held.drain(..).map(|h| distance.of(h)));
        let mut q = distance.of(p);
        // (The first point kept starts the track; it needs no break before it.)
        if (gap || crosses) && last_kept.is_some() {
            q.new_segment = true;
        }
        gap = false;
        last_kept = Some(pos);
        out.push(q);
    }
    // Nothing was taken out (or there was never a position): what was recorded, unchanged.
    if !cut {
        return points.to_vec();
    }
    out
}

/// A device's running distance as a cut track may tell it: from 0 at the first point kept, and
/// nothing added across a cut.
#[derive(Default)]
struct Distance {
    /// What is taken off the device's figures since the last cut (set by the next figure).
    off: Option<f64>,
    /// The last figure told.
    told: f64,
}

impl Distance {
    fn cut(&mut self) {
        self.off = None;
    }

    /// `p` with its running distance as it may be told.
    fn of(&mut self, p: &TrackPoint) -> TrackPoint {
        let mut q = p.clone();
        if let Some(d) = p.dist_m {
            let off = *self.off.get_or_insert(d - self.told);
            self.told = (d - off).max(0.0);
            q.dist_m = Some(self.told);
        }
        q
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stats::haversine_m;

    /// A straight run north from (48.6, 2.02), a point every ~11 m for ~2.2 km.
    fn run() -> Vec<TrackPoint> {
        (0..200)
            .map(|i| TrackPoint::new(1_000 * i, 48.6 + i as f64 * 1e-4, 2.02))
            .collect()
    }

    #[test]
    fn nothing_inside_a_circle_is_kept_and_a_gap_starts_a_new_segment() {
        let pts = run();
        let mid = Circle {
            lat: 48.61,
            lon: 2.02,
            radius_m: 200.0,
        };
        let start = Circle {
            lat: 48.6,
            lon: 2.02,
            radius_m: 300.0,
        };
        let out = hide_by(&pts, &[mid, start]);
        assert!(!out.is_empty());
        for p in &out {
            let q = p.pos.unwrap();
            assert!(haversine_m(q, (mid.lat, mid.lon)) > 200.0);
            assert!(haversine_m(q, (start.lat, start.lon)) > 300.0);
        }
        // Two pieces, either side of the middle circle: the second starts a new segment.
        assert_eq!(out.iter().filter(|p| p.new_segment).count(), 1);
        assert_eq!(hide_by(&pts, &[mid, start]), out, "the same each time");
    }

    #[test]
    fn a_line_between_two_kept_points_that_crosses_a_circle_is_broken() {
        // Two points far apart, either side of a circle: kept, but not joined.
        let pts = vec![
            TrackPoint::new(0, 48.60, 2.02),
            TrackPoint::new(1_000, 48.62, 2.02),
        ];
        let c = Circle {
            lat: 48.61,
            lon: 2.02,
            radius_m: 100.0,
        };
        let out = hide_by(&pts, &[c]);
        assert_eq!(out.len(), 2);
        assert!(out[1].new_segment);
    }

    #[test]
    fn with_nothing_to_hide_the_track_is_whole_and_indoor_points_stay() {
        let pts = run();
        assert_eq!(hide_by(&pts, &[]), pts);
        let mut indoor = pts.clone();
        for p in &mut indoor {
            p.pos = None;
        }
        let c = Circle {
            lat: 48.6,
            lon: 2.02,
            radius_m: 300.0,
        };
        assert_eq!(hide_by(&indoor, &[c]), indoor);
    }

    #[test]
    fn a_cut_track_tells_no_distance_or_reading_from_what_was_left_out() {
        // A watch file: a running distance from the real start, and readings taken without a
        // position before the lock, along the way and at the end.
        let reading = |time_ms: i64, dist_m: f64| {
            let mut p = TrackPoint::without_position(time_ms);
            p.dist_m = Some(dist_m);
            p
        };
        let mut pts = vec![reading(-500, 4_990.0)];
        for (i, mut p) in run().into_iter().enumerate() {
            let d = 5_000.0 + 11.0 * i as f64;
            p.dist_m = Some(d);
            let t = p.time_ms;
            pts.push(p);
            // After point 50 (shown), 82 (the next is inside the middle circle), 117 (inside
            // it) and 199 (inside the end's).
            if [50, 82, 117, 199].contains(&i) {
                pts.push(reading(t + 500, d + 5.0));
            }
        }
        let circle = |lat: f64, radius_m: f64| Circle {
            lat,
            lon: 2.02,
            radius_m,
        };
        let circles = [
            circle(48.6, 300.0),
            circle(48.61, 200.0),
            circle(48.62, 200.0),
        ];
        let out = hide_by(&pts, &circles);
        let blanks: Vec<i64> = out
            .iter()
            .filter(|p| p.pos.is_none())
            .map(|p| p.time_ms)
            .collect();
        assert_eq!(
            blanks,
            [50_500],
            "only the one with nothing left out around it"
        );
        assert_eq!(out[0].time_ms, 27_000);
        assert_eq!(out[0].dist_m, Some(0.0), "no distance from the real start");
        let after = out.iter().position(|p| p.new_segment).unwrap();
        assert_eq!(out[after].time_ms, 118_000);
        assert_eq!(
            out[after].dist_m,
            out[after - 1].dist_m,
            "nothing gained across the cut"
        );
        // Points 27 to 82 and 118 to 182: the distance told is only what is shown.
        let told = out.last().unwrap().dist_m.unwrap();
        assert!((told - 11.0 * (55.0 + 64.0)).abs() < 1e-6, "{told}");
    }

    #[test]
    fn a_track_not_cut_stays_whole_and_one_cut_away_leaves_nothing() {
        let mut pts = run();
        pts.insert(0, TrackPoint::without_position(-1));
        for p in &mut pts {
            p.dist_m = Some(700.0);
        }
        let far = Circle {
            lat: 49.0,
            lon: 2.02,
            radius_m: 100.0,
        };
        assert_eq!(hide_by(&pts, &[far]), pts);
        let all = Circle {
            lat: 48.61,
            lon: 2.02,
            radius_m: 5_000.0,
        };
        assert!(
            hide_by(&pts, &[all]).is_empty(),
            "not even the readings without a position"
        );
    }

    #[test]
    fn the_hide_distance_is_read_as_the_app_keeps_it() {
        assert_eq!(hide_distance(Some("400.0")), 400.0);
        assert_eq!(hide_distance(Some(" 0 ")), 0.0);
        assert_eq!(hide_distance(None), 200.0);
        for bad in ["-1", "NaN", "inf", "1e9", "far"] {
            assert_eq!(hide_distance(Some(bad)), 200.0, "{bad}");
        }
    }
}
