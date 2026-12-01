//! Routes: a path to follow, as opposed to an activity that was recorded. A route can come
//! from one of the user's own activities, be drawn on the map, or be imported from a file.
//!
//! Difficulty and time are **estimates** from documented formulas (docs/metrics.md).

use crate::model::{Activity, Sport, TrackPoint};
use crate::stats::{self, haversine_m};

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RouteSource {
    Drawn,
    FromActivity,
    Imported,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct RoutePoint {
    pub lat: f64,
    pub lon: f64,
    pub ele_m: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Route {
    pub name: String,
    pub sport: Sport,
    pub source: RouteSource,
    pub created_ms: i64,
    pub points: Vec<RoutePoint>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Difficulty {
    Easy,
    Moderate,
    Hard,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct RouteSummary {
    pub name: String,
    pub sport: String,
    pub source: RouteSource,
    pub created_ms: i64,
    pub point_count: usize,
    pub distance_m: f64,
    /// `None` when the route has no elevation data (for example a hand-drawn route).
    pub ascent_m: Option<f64>,
    pub descent_m: Option<f64>,
    pub est_time_s: f64,
    pub difficulty: Difficulty,
    /// (min_lat, min_lon, max_lat, max_lon)
    pub bbox: (f64, f64, f64, f64),
    pub start: (f64, f64),
    /// At most `SHAPE_POINTS` (lat, lon) pairs, evenly thinned, for previews on cards.
    pub shape: Vec<(f64, f64)>,
}

pub const SHAPE_POINTS: usize = 80;
/// Points closer than this to the previous kept point are dropped when a route is made from a
/// recording, so a route stays small and smooth.
const MIN_SPACING_M: f64 = 5.0;

impl Route {
    /// Builds a route from raw (lat, lon, elevation) points.
    pub fn new(
        name: &str,
        sport: Sport,
        source: RouteSource,
        created_ms: i64,
        points: Vec<RoutePoint>,
    ) -> Self {
        Self {
            name: name.to_string(),
            sport,
            source,
            created_ms,
            points,
        }
    }

    /// Makes a route from an activity. Only the longest unbroken stretch is used, so a stray
    /// fix far away or a pause jump never becomes part of the route.
    pub fn from_activity(act: &Activity, name: &str, created_ms: i64) -> Route {
        let mut best: Vec<&TrackPoint> = Vec::new();
        let mut cur: Vec<&TrackPoint> = Vec::new();
        for p in act.points.iter().filter(|p| p.pos.is_some()) {
            if p.new_segment && !cur.is_empty() {
                if cur.len() > best.len() {
                    best = std::mem::take(&mut cur);
                } else {
                    cur.clear();
                }
            }
            cur.push(p);
        }
        if cur.len() > best.len() {
            best = cur;
        }
        let mut points: Vec<RoutePoint> = Vec::new();
        for p in best {
            let (lat, lon) = p.pos.unwrap_or((0.0, 0.0));
            let keep = match points.last() {
                None => true,
                Some(l) => haversine_m((l.lat, l.lon), (lat, lon)) >= MIN_SPACING_M,
            };
            if keep {
                points.push(RoutePoint {
                    lat,
                    lon,
                    ele_m: p.ele_m,
                });
            }
        }
        Route::new(
            name,
            act.sport,
            RouteSource::FromActivity,
            created_ms,
            points,
        )
    }

    /// The points as a track without times: what the hiding rule works on (shared_track).
    pub fn track(&self) -> Vec<TrackPoint> {
        self.points
            .iter()
            .map(|p| {
                let mut t = TrackPoint::new(0, p.lat, p.lon);
                t.ele_m = p.ele_m;
                t
            })
            .collect()
    }

    pub fn distance_m(&self) -> f64 {
        self.points
            .windows(2)
            .map(|w| haversine_m((w[0].lat, w[0].lon), (w[1].lat, w[1].lon)))
            .sum()
    }

    fn ascent_descent(&self) -> Option<(f64, f64)> {
        if self.points.iter().filter(|p| p.ele_m.is_some()).count() < 2 {
            return None;
        }
        let pts: Vec<TrackPoint> = self
            .points
            .iter()
            .enumerate()
            .map(|(i, p)| {
                let mut t = TrackPoint::new(i as i64 * 1000, p.lat, p.lon);
                t.ele_m = p.ele_m;
                t
            })
            .collect();
        Some(stats::elevation_gain_loss_m(&pts))
    }

    pub fn summary(&self) -> RouteSummary {
        let distance_m = self.distance_m();
        let ad = self.ascent_descent();
        let ascent = ad.map(|a| a.0);
        let (difficulty, est_time_s) = estimate(self.sport, distance_m, ascent.unwrap_or(0.0));
        let mut bbox = (90.0f64, 180.0f64, -90.0f64, -180.0f64);
        for p in &self.points {
            bbox = (
                bbox.0.min(p.lat),
                bbox.1.min(p.lon),
                bbox.2.max(p.lat),
                bbox.3.max(p.lon),
            );
        }
        if self.points.is_empty() {
            bbox = (0.0, 0.0, 0.0, 0.0);
        }
        let all: Vec<(f64, f64)> = self.points.iter().map(|p| (p.lat, p.lon)).collect();
        RouteSummary {
            name: self.name.clone(),
            sport: sport_key(self.sport).to_string(),
            source: self.source,
            created_ms: self.created_ms,
            point_count: self.points.len(),
            distance_m,
            ascent_m: ascent,
            descent_m: ad.map(|a| a.1),
            est_time_s,
            difficulty,
            bbox,
            start: all.first().copied().unwrap_or((0.0, 0.0)),
            shape: thin(&all, SHAPE_POINTS),
        }
    }

    /// GPX 1.1 route of `track` under this route's name, readable by other apps: one `<rte>`
    /// for each unbroken piece, so no line is drawn across what was left out of a shared copy.
    pub fn gpx_of(&self, track: &[TrackPoint]) -> String {
        let esc = |s: &str| {
            s.replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;")
                .replace('"', "&quot;")
        };
        let mut s = String::from(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Waypoint\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n",
        );
        let open = format!("<rte><name>{}</name>\n", esc(&self.name));
        s.push_str(&open);
        for (i, p) in track.iter().enumerate() {
            let Some((lat, lon)) = p.pos else {
                continue;
            };
            if p.new_segment && i > 0 {
                s.push_str("</rte>\n");
                s.push_str(&open);
            }
            s.push_str(&format!("<rtept lat=\"{lat}\" lon=\"{lon}\">"));
            if let Some(e) = p.ele_m {
                s.push_str(&format!("<ele>{e}</ele>"));
            }
            s.push_str("</rtept>\n");
        }
        s.push_str("</rte>\n</gpx>\n");
        s
    }
}

pub fn sport_key(s: Sport) -> &'static str {
    s.key()
}

/// Difficulty and time estimate. See docs/metrics.md ("Routes").
///
/// Effort is distance plus climb expressed as flat distance: every 100 m of ascent counts as
/// 1 km on foot, and cycling distance counts 0.3 times as much. Difficulty: under 5 easy,
/// under 12 moderate, otherwise hard. Time uses a typical pace per sport plus a climbing
/// penalty (run 6:00 per km + 3 s per metre of ascent, walk and hike 12:00 per km + 6 s per
/// metre, ride 2:00 per km + 1.2 s per metre).
pub fn estimate(sport: Sport, distance_m: f64, ascent_m: f64) -> (Difficulty, f64) {
    let km = distance_m / 1000.0;
    let (factor, pace_s_per_km, climb_s_per_m) = match sport {
        Sport::Ride => (0.3, 120.0, 1.2),
        Sport::Walk | Sport::Hike => (1.0, 720.0, 6.0),
        _ => (1.0, 360.0, 3.0),
    };
    let effort = km * factor + ascent_m / 100.0 * factor;
    let difficulty = if effort < 5.0 {
        Difficulty::Easy
    } else if effort < 12.0 {
        Difficulty::Moderate
    } else {
        Difficulty::Hard
    };
    (difficulty, km * pace_s_per_km + ascent_m * climb_s_per_m)
}

fn thin(v: &[(f64, f64)], max: usize) -> Vec<(f64, f64)> {
    if v.len() <= max || max < 2 {
        return v.to_vec();
    }
    let step = (v.len() - 1) as f64 / (max - 1) as f64;
    (0..max)
        .map(|i| v[((i as f64 * step).round() as usize).min(v.len() - 1)])
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pt(lat: f64, lon: f64, ele: Option<f64>) -> RoutePoint {
        RoutePoint {
            lat,
            lon,
            ele_m: ele,
        }
    }

    fn line(n: usize, step_m: f64, climb_per_pt: Option<f64>) -> Vec<RoutePoint> {
        (0..n)
            .map(|i| {
                pt(
                    47.0 + step_m * i as f64 / 111_195.0,
                    8.0,
                    climb_per_pt.map(|c| 400.0 + c * i as f64),
                )
            })
            .collect()
    }

    #[test]
    fn distance_and_summary_of_a_flat_5k_run() {
        let r = Route::new(
            "Park loop",
            Sport::Run,
            RouteSource::Drawn,
            1,
            line(501, 10.0, None),
        );
        let s = r.summary();
        assert!((s.distance_m - 5000.0).abs() < 5.0, "{}", s.distance_m);
        assert_eq!(s.ascent_m, None, "no elevation data means no climb figure");
        assert_eq!(s.difficulty, Difficulty::Moderate); // effort 5.0 km: not under 5
        assert!((s.est_time_s - 1800.0).abs() < 5.0, "5 km at 6:00 per km");
        assert_eq!(s.point_count, 501);
        assert!(s.shape.len() <= SHAPE_POINTS);
        assert!(s.bbox.0 <= s.bbox.2 && s.bbox.1 <= s.bbox.3);
    }

    #[test]
    fn climbing_makes_a_route_harder_and_slower() {
        // 4 km with 400 m of ascent (steady 1 m per 10 m).
        let flat = Route::new(
            "a",
            Sport::Hike,
            RouteSource::Drawn,
            0,
            line(401, 10.0, None),
        )
        .summary();
        let hilly = Route::new(
            "b",
            Sport::Hike,
            RouteSource::Drawn,
            0,
            line(401, 10.0, Some(1.0)),
        )
        .summary();
        assert_eq!(flat.difficulty, Difficulty::Easy);
        assert_eq!(hilly.difficulty, Difficulty::Moderate); // 4 + 4 = 8 effort
        assert!((hilly.ascent_m.unwrap() - 400.0).abs() < 6.0);
        assert!(hilly.est_time_s > flat.est_time_s + 2000.0);
    }

    #[test]
    fn cycling_distance_counts_less_than_running_distance() {
        let (run, _) = estimate(Sport::Run, 30_000.0, 0.0);
        let (ride, _) = estimate(Sport::Ride, 30_000.0, 0.0);
        assert_eq!(run, Difficulty::Hard);
        assert_eq!(ride, Difficulty::Moderate);
    }

    #[test]
    fn difficulty_thresholds_are_exact() {
        assert_eq!(estimate(Sport::Run, 4_999.0, 0.0).0, Difficulty::Easy);
        assert_eq!(estimate(Sport::Run, 5_000.0, 0.0).0, Difficulty::Moderate);
        assert_eq!(estimate(Sport::Run, 11_999.0, 0.0).0, Difficulty::Moderate);
        assert_eq!(estimate(Sport::Run, 12_000.0, 0.0).0, Difficulty::Hard);
    }

    #[test]
    fn empty_and_single_point_routes_do_not_panic() {
        let e = Route::new("e", Sport::Run, RouteSource::Drawn, 0, vec![]).summary();
        assert_eq!(e.distance_m, 0.0);
        assert_eq!(e.point_count, 0);
        let one = Route::new(
            "o",
            Sport::Run,
            RouteSource::Drawn,
            0,
            vec![pt(1.0, 2.0, None)],
        )
        .summary();
        assert_eq!(one.start, (1.0, 2.0));
    }

    fn activity_with(points: Vec<TrackPoint>) -> Activity {
        Activity {
            name: "run".into(),
            sport: Sport::Run,
            points,
        }
    }

    #[test]
    fn from_activity_thins_close_points() {
        // 1 m spacing: far closer than the 5 m minimum.
        let pts = (0..1000)
            .map(|i| TrackPoint::new(i * 1000, 47.0 + i as f64 / 111_195.0, 8.0))
            .collect();
        let r = Route::from_activity(&activity_with(pts), "x", 5);
        assert!(
            r.points.len() < 250 && r.points.len() > 150,
            "{}",
            r.points.len()
        );
        assert!((r.distance_m() - 999.0).abs() < 8.0);
        assert_eq!(r.source, RouteSource::FromActivity);
    }

    #[test]
    fn from_activity_uses_only_the_longest_unbroken_stretch() {
        let mut pts: Vec<TrackPoint> = Vec::new();
        for i in 0..100 {
            pts.push(TrackPoint::new(
                i * 1000,
                47.0 + i as f64 * 10.0 / 111_195.0,
                8.0,
            ));
        }
        // A few stray fixes on another continent, marked as a new segment.
        for i in 0..3 {
            let mut p = TrackPoint::new((100 + i) * 1000, 48.5 + i as f64 * 1e-4, 1.85);
            p.new_segment = i == 0;
            pts.push(p);
        }
        let r = Route::from_activity(&activity_with(pts), "x", 0);
        assert!(
            r.points.iter().all(|p| p.lat > 46.9),
            "stray fixes must not become part of the route"
        );
        assert!(r.points.len() >= 90);
    }

    #[test]
    fn indoor_activities_without_positions_give_an_empty_route() {
        let pts = (0..10)
            .map(|i| TrackPoint::without_position(i * 1000))
            .collect();
        assert!(Route::from_activity(&activity_with(pts), "x", 0)
            .points
            .is_empty());
    }

    #[test]
    fn gpx_export_is_well_formed_and_escapes_names() {
        let r = Route::new(
            "Hills & <dales>",
            Sport::Run,
            RouteSource::Drawn,
            0,
            line(3, 10.0, Some(1.0)),
        );
        let g = r.gpx_of(&r.track());
        assert!(g.contains("<rte><name>Hills &amp; &lt;dales&gt;</name>"));
        assert_eq!(g.matches("<rtept").count(), 3);
        assert!(g.contains("<ele>401</ele>"));
    }
}
