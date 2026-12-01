//! One-call summary of an activity for display (detail screen, log list, share card).

use crate::model::{Activity, ActivityMeta, Sport};
use crate::stats::{self, QualityFlag};

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct SplitOut {
    pub index: usize,
    pub distance_m: f64,
    pub time_s: f64,
}

/// One lap of a loop course (see auto_lap.rs). Empty unless the track clearly shows loops.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct LapOut {
    pub index: usize,
    pub distance_m: f64,
    pub time_s: f64,
    /// False for the leftover after the last return to the start.
    pub complete: bool,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct RecordOut {
    pub label: String,
    pub time_s: f64,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct ActivitySummary {
    pub name: String,
    pub sport: String,
    pub start_ms: i64,
    pub point_count: usize,
    pub distance_m: f64,
    pub elapsed_s: f64,
    pub moving_s: f64,
    pub elevation_gain_m: f64,
    pub elevation_loss_m: f64,
    pub avg_hr: Option<f64>,
    pub max_hr: Option<u16>,
    /// The highest heart rate held for 30 seconds (stats::peak_hr_30s): one glitch reading cannot
    /// raise it, so it is the one used to estimate your maximum (metrics audit F09).
    pub peak_hr: Option<u16>,
    /// Seconds in each 5 bpm band from 60 bpm (stats::hr_seconds), for training load on the
    /// phone; empty without heart rate.
    pub hr_seconds: Vec<f32>,
    pub avg_power: Option<f64>,
    /// Average cadence over the points that have one, as stored (strides a minute on foot,
    /// revolutions a minute on a bike). Zero (standing) is left out.
    pub avg_cadence: Option<f64>,
    /// Where the distance came from: "gps", "device" or "none". Always shown to the user.
    pub distance_source: String,
    pub splits_km: Vec<SplitOut>,
    /// The same for every mile, for people who use miles.
    pub splits_mi: Vec<SplitOut>,
    /// Laps of a loop course (a track, a park circuit). Empty for a one-way run or ride.
    pub laps: Vec<LapOut>,
    pub records: Vec<RecordOut>,
    /// Plain data-quality flags ("gps_gap", "gps_jump", "time_order", "too_few_points").
    pub quality: Vec<String>,
    /// Route for drawing, at most `MAX_TRACK_POINTS` (lat, lon) pairs, evenly thinned.
    pub track: Vec<(f64, f64)>,
    pub charts: ChartSeries,
    /// Entered by hand: there is no sensor data, so no splits, records, charts or quality checks.
    pub manual: bool,
    pub notes: String,
    /// Where it was imported from ("Samsung Health"); empty when recorded or entered here.
    pub source: String,
    /// Where copies of this same workout came from that were joined into it ("Health
    /// Connect", "Strava", "a file"), once each.
    pub joined: Vec<String>,
    /// How hard it felt, 1 to 10, if the person said (ActivityMeta::effort).
    pub effort: Option<u8>,
    /// The sport's variant key ("trail", "pool"), empty for none.
    pub variant: String,
    /// The name given to an Other activity, empty for none.
    pub own_name: String,
    /// Lifts, runs and descent for downhill skiing and snowboarding (lifts are left out of
    /// distance, moving time and speed); `None` for other sports.
    pub downhill: Option<crate::counted::Downhill>,
    /// A strength workout's exercises and sets, with its totals (workout.rs).
    pub workout: Option<crate::workout::WorkoutLog>,
    pub volume_kg: f64,
    pub sets_done: usize,
    /// A pool swim's pool, laps and stroke.
    pub pool: Option<crate::model::PoolSwim>,
}

pub const MAX_TRACK_POINTS: usize = 600;

/// Where joined copies came from, by their ids' prefixes, once each.
fn joined_from(ids: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for id in ids {
        let name = match id.split(':').next().unwrap_or("") {
            "hc" => "Health Connect",
            "strava" => "Strava",
            _ => "another app",
        };
        if !out.iter().any(|n| n == name) {
            out.push(name.to_string());
        }
    }
    out
}

/// Thinned per-sample series for the detail charts. All vectors have the same length.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize)]
pub struct ChartSeries {
    pub elapsed_s: Vec<f64>,
    pub distance_m: Vec<f64>,
    pub elevation_m: Vec<Option<f64>>,
    pub hr_bpm: Vec<Option<u16>>,
    pub power_w: Vec<Option<u16>>,
    /// Smoothed speed, m/s (0 where unknown).
    pub speed_ms: Vec<f64>,
}

pub const MAX_CHART_POINTS: usize = 400;

pub fn chart_series(act: &Activity) -> ChartSeries {
    let pts = &act.points;
    if pts.len() < 2 {
        return ChartSeries::default();
    }
    let steps = crate::track_filter::steps(pts);
    let mut total = 0.0;
    let cum: Vec<f64> = steps
        .iter()
        .map(|s| {
            total += s.distance_m;
            total
        })
        .collect();
    let t0 = pts[0].time_ms;
    let n = pts.len();
    let idx: Vec<usize> = if n <= MAX_CHART_POINTS {
        (0..n).collect()
    } else {
        let step = (n - 1) as f64 / (MAX_CHART_POINTS - 1) as f64;
        (0..MAX_CHART_POINTS)
            .map(|i| ((i as f64 * step).round() as usize).min(n - 1))
            .collect()
    };
    let mut out = ChartSeries::default();
    for &i in &idx {
        let speed = steps[i].speed_ms;
        out.elapsed_s.push((pts[i].time_ms - t0) as f64 / 1000.0);
        out.distance_m.push(cum[i]);
        out.elevation_m.push(pts[i].ele_m);
        out.hr_bpm.push(pts[i].hr_bpm);
        out.power_w.push(pts[i].power_w);
        out.speed_ms.push(speed);
    }
    out
}

fn sport_label(s: Sport) -> &'static str {
    s.key()
}

fn flag_label(f: QualityFlag) -> &'static str {
    match f {
        QualityFlag::GpsGap => "gps_gap",
        QualityFlag::GpsJump => "gps_jump",
        QualityFlag::TimeOrder => "time_order",
        QualityFlag::TooFewPoints => "too_few_points",
    }
}

impl ActivitySummary {
    pub fn of(act: &Activity) -> Self {
        Self::of_with_meta(act, &ActivityMeta::default())
    }

    pub fn of_with_meta(act: &Activity, meta: &ActivityMeta) -> Self {
        let pts = &act.points;
        let (gain, loss) = stats::elevation_gain_loss_m(pts);
        let quality = stats::quality_flags(act);
        let def = crate::sports::def(act.sport);
        // What the sport honestly counts (counted.rs): lifts left out for downhill sports.
        let counted = crate::counted::counted_points(act);
        let measures = !matches!(
            def.distance,
            crate::sports::Distance::Court | crate::sports::Distance::None
        );
        // Splits per kilometre mean nothing on a ski hill (and would join runs across lifts).
        let splits = measures && !def.downhill;
        // Records are only offered for clean data (PLAN: flagged activities do not set records),
        // and only in sports whose distance can be trusted for them.
        let records = if quality.is_empty() && def.bests {
            stats::personal_records(pts)
                .into_iter()
                .map(|(label, t)| RecordOut {
                    label: label.to_string(),
                    time_s: t,
                })
                .collect()
        } else {
            Vec::new()
        };
        let hrs: Vec<u16> = pts.iter().filter_map(|p| p.hr_bpm).collect();
        let pows: Vec<u16> = pts.iter().filter_map(|p| p.power_w).collect();
        let cads: Vec<u16> = pts
            .iter()
            .filter_map(|p| p.cadence)
            .filter(|c| *c > 0)
            .collect();
        let any_gps = pts.iter().any(|p| p.pos.is_some());
        let any_dev = pts.iter().any(|p| p.dist_m.is_some());
        let distance_source = if !measures {
            "none"
        } else if any_gps {
            "gps"
        } else if any_dev {
            "device"
        } else {
            "none"
        };
        let gps: Vec<(f64, f64)> = pts.iter().filter_map(|p| p.pos).collect();
        let track = thin(&gps, MAX_TRACK_POINTS);
        let mut out = Self {
            name: act.name.clone(),
            sport: sport_label(act.sport).to_string(),
            start_ms: pts.first().map(|p| p.time_ms).unwrap_or(0),
            point_count: pts.len(),
            distance_m: crate::counted::distance_m(act),
            elapsed_s: stats::elapsed_s(pts),
            moving_s: crate::counted::moving_time_s(act),
            elevation_gain_m: gain,
            elevation_loss_m: loss,
            avg_hr: mean(&hrs),
            max_hr: hrs.iter().copied().max(),
            peak_hr: stats::peak_hr_30s(pts),
            hr_seconds: stats::hr_seconds(pts),
            avg_power: mean(&pows),
            avg_cadence: mean(&cads),
            distance_source: distance_source.to_string(),
            splits_km: (if splits {
                stats::splits(&counted, 1000.0)
            } else {
                Vec::new()
            })
            .into_iter()
            .map(|s| SplitOut {
                index: s.index,
                distance_m: s.distance_m,
                time_s: s.time_s,
            })
            .collect(),
            splits_mi: (if splits {
                stats::splits(&counted, 1609.344)
            } else {
                Vec::new()
            })
            .into_iter()
            .map(|s| SplitOut {
                index: s.index,
                distance_m: s.distance_m,
                time_s: s.time_s,
            })
            .collect(),
            laps: crate::auto_lap::loop_laps(act)
                .into_iter()
                .enumerate()
                .map(|(i, l)| LapOut {
                    index: i + 1,
                    distance_m: l.distance_m,
                    time_s: l.time_s,
                    complete: l.complete,
                })
                .collect(),
            records,
            quality: quality
                .into_iter()
                .map(|f| flag_label(f).to_string())
                .collect(),
            track,
            charts: chart_series(act),
            manual: meta.manual,
            notes: meta.notes.clone(),
            source: meta.source.clone(),
            joined: joined_from(&meta.also_from),
            effort: meta.effort.filter(|e| (1..=10).contains(e)),
            variant: meta.extra.variant.clone(),
            own_name: meta.extra.own_name.clone(),
            downhill: crate::counted::downhill(act),
            workout: meta.extra.workout.clone(),
            volume_kg: meta.extra.workout.as_ref().map_or(0.0, |w| w.volume_kg()),
            sets_done: meta.extra.workout.as_ref().map_or(0, |w| w.sets_done()),
            pool: meta.extra.pool.clone(),
        };
        // Imported from another app: its own distance is shown as it was measured there, not worked
        // out again from the route (docs/health-sync-plan.md, rule 3).
        if !meta.source.is_empty() {
            if let Some(d) = pts
                .iter()
                .rev()
                .find_map(|p| p.dist_m.and_then(crate::model::real_distance))
            {
                out.distance_m = d;
                out.distance_source = "device".to_string();
            }
        }
        if meta.manual {
            // Typed in by hand: the numbers are the user's own, so only totals are shown.
            out.moving_s = out.elapsed_s;
            out.splits_km.clear();
            out.splits_mi.clear();
            out.laps.clear();
            out.records.clear();
            out.quality.clear();
            out.track.clear();
            out.charts = ChartSeries::default();
            out.distance_source = if act.points.iter().any(|p| p.dist_m.is_some()) {
                "manual"
            } else {
                "none"
            }
            .to_string();
        }
        out
    }
}

fn mean(v: &[u16]) -> Option<f64> {
    if v.is_empty() {
        None
    } else {
        Some(v.iter().map(|x| f64::from(*x)).sum::<f64>() / v.len() as f64)
    }
}

/// Evenly thins to at most `max` items, always keeping the first and last.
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
    use crate::model::TrackPoint;

    fn run(n: i64, speed: f64) -> Activity {
        let pts = (0..n)
            .map(|i| {
                let mut p = TrackPoint::new(i * 5000, speed * (i * 5) as f64 / 111_195.0, 8.0);
                p.hr_bpm = Some(140 + (i % 10) as u16);
                p.ele_m = Some(400.0 + (i as f64 / 10.0).sin() * 20.0);
                p
            })
            .collect();
        Activity {
            name: "Test".into(),
            sport: Sport::Run,
            points: pts,
        }
    }

    #[test]
    fn summary_of_a_clean_run() {
        let s = ActivitySummary::of(&run(700, 3.0)); // ~10.4 km
        assert_eq!(s.sport, "run");
        assert!((s.distance_m - 10_467.0).abs() < 100.0, "{}", s.distance_m);
        assert!(s.quality.is_empty());
        assert!(s.records.iter().any(|r| r.label == "10 km"));
        assert_eq!(s.splits_km.len(), 11);
        assert_eq!(s.splits_mi.len(), 7); // 6.5 miles: six and a part
        assert_eq!(s.distance_source, "gps");
        assert!(s.track.len() <= MAX_TRACK_POINTS);
        assert!(s.avg_hr.unwrap() > 140.0 && s.max_hr == Some(149));
    }

    #[test]
    fn flagged_activity_sets_no_records() {
        let mut a = run(700, 3.0);
        a.points[300].time_ms += 120_000; // inject a gap
        for p in a.points.iter_mut().skip(301) {
            p.time_ms += 120_000;
        }
        let s = ActivitySummary::of(&a);
        assert!(s.quality.contains(&"gps_gap".to_string()));
        assert!(s.records.is_empty());
    }

    #[test]
    fn indoor_activity_reports_device_distance() {
        let pts = (0..10)
            .map(|i| {
                let mut p = TrackPoint::without_position(i * 1000);
                p.dist_m = Some(i as f64 * 3.0);
                p
            })
            .collect();
        let s = ActivitySummary::of(&Activity {
            name: String::new(),
            sport: Sport::Run,
            points: pts,
        });
        assert_eq!(s.distance_source, "device");
        assert!(s.track.is_empty());
        assert!((s.distance_m - 27.0).abs() < 1e-9);
    }

    #[test]
    fn empty_activity_does_not_panic() {
        let s = ActivitySummary::of(&Activity {
            name: String::new(),
            sport: Sport::Other,
            points: vec![],
        });
        assert_eq!(s.distance_source, "none");
        assert_eq!(s.quality, vec!["too_few_points".to_string()]);
    }

    #[test]
    fn thinning_keeps_ends_and_limit() {
        let v: Vec<(f64, f64)> = (0..5000).map(|i| (i as f64, 0.0)).collect();
        let t = thin(&v, 600);
        assert_eq!(t.len(), 600);
        assert_eq!(t[0], v[0]);
        assert_eq!(t[599], v[4999]);
    }
}

#[cfg(test)]
mod chart_tests {
    use super::*;
    use crate::model::TrackPoint;

    #[test]
    fn chart_series_are_aligned_thinned_and_sane() {
        let pts: Vec<TrackPoint> = (0..3000)
            .map(|i| {
                let mut p = TrackPoint::new(i * 1000, 3.0 * i as f64 / 111_195.0, 8.0);
                p.ele_m = Some(100.0 + (i % 50) as f64);
                p.hr_bpm = if i % 2 == 0 { Some(150) } else { None };
                p
            })
            .collect();
        let c = chart_series(&Activity {
            name: String::new(),
            sport: Sport::Run,
            points: pts,
        });
        let n = c.elapsed_s.len();
        assert_eq!(n, MAX_CHART_POINTS);
        for len in [
            c.distance_m.len(),
            c.elevation_m.len(),
            c.hr_bpm.len(),
            c.power_w.len(),
            c.speed_ms.len(),
        ] {
            assert_eq!(len, n);
        }
        assert_eq!(c.elapsed_s[0], 0.0);
        assert!((c.elapsed_s[n - 1] - 2999.0).abs() < 1e-9);
        // 3 m/s steady, after the first few samples.
        assert!((c.speed_ms[200] - 3.0).abs() < 0.05, "{}", c.speed_ms[200]);
        assert!(c.distance_m.windows(2).all(|w| w[1] >= w[0]));
    }

    #[test]
    fn tiny_activities_give_empty_charts() {
        let c = chart_series(&Activity {
            name: String::new(),
            sport: Sport::Run,
            points: vec![TrackPoint::new(0, 0.0, 0.0)],
        });
        assert!(c.elapsed_s.is_empty());
    }
}
