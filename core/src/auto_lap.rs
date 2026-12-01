//! Automatic laps: finds loop courses (a track, a park circuit, a block) in a GPS track and
//! returns one lap per loop. Quiet by default: a one-way run, an out-and-back or a walk to the
//! shops gives no laps. See docs/design/auto-laps.md for the reasoning and the sources.
//!
//! Works on the saved points, never changes them, and gives the same answer for a recording,
//! an imported file and a re-opened activity.

use crate::model::{Activity, Sport, TrackPoint};
use crate::stats::{cumulative_m, haversine_m};

/// A return to the start counts when the position is within this many metres of it.
pub const RETURN_RADIUS_M: f64 = 25.0;
/// You must first be further than this from the start before a return counts, so standing
/// at the start line does not make laps.
const AWAY_M: f64 = 60.0;
/// Shortest loop that counts as a lap.
pub const MIN_LOOP_M: f64 = 150.0;
/// Loops within this share of the median length count as the same course.
const SAME_LENGTH: f64 = 0.15;
/// Fewest consistent loops before laps are shown.
const MIN_LOOPS: usize = 2;
/// A leftover after the last return is shown only if longer than this.
const MIN_REMAINDER_M: f64 = 50.0;

/// One lap: points `start..=end` of the activity.
#[derive(Debug, Clone, PartialEq)]
pub struct Lap {
    pub start_idx: usize,
    pub end_idx: usize,
    pub distance_m: f64,
    pub time_s: f64,
    /// False for the leftover after the last return to the start.
    pub complete: bool,
}

fn has_laps(sport: Sport) -> bool {
    matches!(sport, Sport::Run | Sport::Ride | Sport::Walk | Sport::Hike)
}

/// Laps for a loop course, or an empty list when the track is not obviously laps.
pub fn loop_laps(act: &Activity) -> Vec<Lap> {
    if !has_laps(act.sport) {
        return Vec::new();
    }
    laps_of(&act.points)
}

fn laps_of(points: &[TrackPoint]) -> Vec<Lap> {
    let Some((first, start)) = points
        .iter()
        .enumerate()
        .find_map(|(i, p)| p.pos.map(|pos| (i, pos)))
    else {
        return Vec::new();
    };
    let cum = cumulative_m(points);
    // Indexes where the track returns to the start (the first point back inside the radius).
    let mut returns: Vec<usize> = Vec::new();
    let mut away = false;
    for (i, p) in points.iter().enumerate().skip(first + 1) {
        if p.new_segment {
            // A pause or a gap breaks the course: start again from the next position.
            away = false;
        }
        let Some(pos) = p.pos else { continue };
        let d = haversine_m(start, pos);
        if d > AWAY_M {
            away = true;
        } else if away && d <= RETURN_RADIUS_M {
            returns.push(i);
            away = false;
        }
    }
    if returns.len() < MIN_LOOPS {
        return Vec::new();
    }
    // Loop lengths along the smoothed distance.
    let mut bounds = vec![first];
    bounds.extend(&returns);
    let lens: Vec<f64> = bounds.windows(2).map(|w| cum[w[1]] - cum[w[0]]).collect();
    let mut sorted = lens.clone();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let median = sorted[sorted.len() / 2];
    if median < MIN_LOOP_M {
        return Vec::new();
    }
    let consistent = lens
        .iter()
        .filter(|l| ((**l - median) / median).abs() <= SAME_LENGTH)
        .count();
    if consistent < MIN_LOOPS {
        return Vec::new();
    }
    let lap = |a: usize, b: usize, complete: bool| Lap {
        start_idx: a,
        end_idx: b,
        distance_m: cum[b] - cum[a],
        time_s: (points[b].time_ms - points[a].time_ms) as f64 / 1000.0,
        complete,
    };
    let mut out: Vec<Lap> = bounds.windows(2).map(|w| lap(w[0], w[1], true)).collect();
    let last = points.len() - 1;
    let end = *bounds.last().expect("has returns");
    if last > end && cum[last] - cum[end] > MIN_REMAINDER_M {
        out.push(lap(end, last, false));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track_filter::sim::{loop_path, track, Noise};

    fn act(sport: Sport, points: Vec<TrackPoint>) -> Activity {
        Activity {
            name: String::new(),
            sport,
            points,
        }
    }

    /// loop_path is a 400 m by 250 m block (perimeter about 1.2 km) starting at its corner.
    fn block(speed: f64, secs: usize) -> Vec<TrackPoint> {
        track(&loop_path(speed, secs, &[]).0, None)
    }

    #[test]
    fn a_run_round_a_block_gives_one_lap_per_circuit() {
        // 3 circuits and a bit: about 1.27 km each at 3 m/s.
        let laps = loop_laps(&act(Sport::Run, block(3.0, 1350)));
        let complete: Vec<_> = laps.iter().filter(|l| l.complete).collect();
        assert_eq!(complete.len(), 3, "{laps:?}");
        for l in &complete {
            // 2 x 360 + 2 x 210 + a circle of radius 20 = 1,266 m.
            assert!((l.distance_m - 1266.0).abs() < 40.0, "{}", l.distance_m);
        }
        let last = laps.last().unwrap();
        assert!(!last.complete || laps.len() == 3);
    }

    #[test]
    fn noisy_gps_still_finds_the_same_laps() {
        let (path, _) = loop_path(1.35, 3200, &[]);
        let pts = track(&path, Some(&mut Noise::new(4, 3.0, 60.0, 2.0)));
        let laps = loop_laps(&act(Sport::Walk, pts));
        let complete = laps.iter().filter(|l| l.complete).count();
        // 3,200 s at 1.35 m/s is 3.4 circuits: three laps and a partial one.
        assert_eq!(complete, 3, "{laps:?}");
        assert!(!laps.last().unwrap().complete);
        for l in laps.iter().filter(|l| l.complete) {
            assert!((l.distance_m - 1266.0).abs() < 80.0, "{}", l.distance_m);
        }
    }

    #[test]
    fn a_one_way_run_has_no_laps() {
        let pts: Vec<TrackPoint> = (0..1200)
            .map(|i| TrackPoint::new(i * 1000, 48.0 + 3.0 * i as f64 / 111_195.0, 3.0))
            .collect();
        assert!(loop_laps(&act(Sport::Run, pts)).is_empty());
    }

    #[test]
    fn an_out_and_back_has_no_laps() {
        // 1 km out and 1 km back: one return only.
        let mut pts = Vec::new();
        for i in 0..=330 {
            pts.push(TrackPoint::new(
                i * 1000,
                48.0 + 3.0 * i as f64 / 111_195.0,
                3.0,
            ));
        }
        for i in 1..=330 {
            pts.push(TrackPoint::new(
                (330 + i) * 1000,
                48.0 + 3.0 * (330 - i) as f64 / 111_195.0,
                3.0,
            ));
        }
        assert!(loop_laps(&act(Sport::Run, pts)).is_empty());
    }

    #[test]
    fn passing_home_twice_at_different_lengths_is_not_a_lap_course() {
        // Loop 1 is 1.2 km, loop 2 is about 400 m (a short loop, not within 15%).
        let (path, _) = loop_path(3.0, 400, &[]);
        let mut pts = track(&path, None);
        let t0 = pts.last().unwrap().time_ms;
        // A small square of about 100 m sides from the same corner, twice the size gap.
        let (la, lo) = pts[0].pos.unwrap();
        let k = 111_195.0;
        let c = (la * std::f64::consts::PI / 180.0).cos();
        let sq = [
            (0.0, 0.0),
            (100.0, 0.0),
            (100.0, 80.0),
            (0.0, 80.0),
            (0.0, 0.0),
        ];
        for (j, (e, n)) in sq.iter().enumerate() {
            pts.push(TrackPoint::new(
                t0 + (j as i64 + 1) * 40_000,
                la + n / k,
                lo + e / (k * c),
            ));
        }
        assert!(loop_laps(&act(Sport::Run, pts)).is_empty());
    }

    #[test]
    fn standing_at_the_start_does_not_make_laps() {
        let pts: Vec<TrackPoint> = (0..600)
            .map(|i| TrackPoint::new(i * 1000, 48.0 + (i % 3) as f64 * 2.0 / 111_195.0, 3.0))
            .collect();
        assert!(loop_laps(&act(Sport::Run, pts)).is_empty());
    }

    #[test]
    fn sports_without_loops_never_get_laps() {
        for sport in [Sport::Strength, Sport::Yoga, Sport::Swim, Sport::Other] {
            assert!(
                loop_laps(&act(sport, block(3.0, 1350))).is_empty(),
                "{sport:?}"
            );
        }
    }

    #[test]
    fn a_short_loop_under_the_minimum_is_ignored() {
        // A 60 m wide circle never gets further than AWAY_M from the start.
        let pts: Vec<TrackPoint> = (0..600)
            .map(|i| {
                let a = i as f64 / 20.0;
                TrackPoint::new(
                    i * 1000,
                    48.0 + 20.0 * a.sin() / 111_195.0,
                    3.0 + 20.0 * (1.0 - a.cos()) / 74_400.0,
                )
            })
            .collect();
        assert!(loop_laps(&act(Sport::Run, pts)).is_empty());
    }

    #[test]
    fn lap_times_add_up_to_the_time_on_the_loops() {
        let pts = block(3.0, 1350);
        let laps = loop_laps(&act(Sport::Run, pts.clone()));
        let sum: f64 = laps.iter().map(|l| l.time_s).sum();
        let total = (pts.last().unwrap().time_ms - pts[0].time_ms) as f64 / 1000.0;
        assert!((sum - total).abs() < 1.0, "{sum} vs {total}");
        assert!(laps.windows(2).all(|w| w[0].end_idx == w[1].start_idx));
    }
}
