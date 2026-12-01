//! The logbook: totals per week, month and year, a calendar of active days, and personal
//! records across all activities. Everything is computed on the device. Times are shifted by
//! the phone's UTC offset first, so a run at 23:30 local time lands on the right day.

use crate::model::{Activity, ActivityMeta, Sport};
use crate::stats;
use std::collections::BTreeMap;
use time::{Date, Duration, OffsetDateTime};

/// One stored activity as the logbook sees it.
pub struct Entry<'a> {
    pub id: String,
    pub act: &'a Activity,
    pub meta: &'a ActivityMeta,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Period {
    Week,
    Month,
    Year,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct PeriodTotals {
    /// "2026-W44" (ISO week, Monday first), "2026-10" or "2026".
    pub key: String,
    /// First day of the period, "YYYY-MM-DD" (Monday for weeks).
    pub start_date: String,
    pub count: usize,
    pub distance_m: f64,
    pub moving_s: f64,
    pub ascent_m: f64,
}

fn local(ms: i64, offset_s: i32) -> Option<OffsetDateTime> {
    OffsetDateTime::from_unix_timestamp(ms.div_euclid(1000) + i64::from(offset_s)).ok()
}

fn start_ms(act: &Activity) -> Option<i64> {
    act.points.first().map(|p| p.time_ms)
}

/// Distance, moving time and ascent used in totals. Hand-entered activities count their typed
/// duration as moving time.
fn quick(act: &Activity, meta: &ActivityMeta) -> (f64, f64, f64) {
    // What the sport can honestly count (counted.rs): no distance on a court or in a gym,
    // lifts left out for downhill sports.
    let dist = crate::counted::distance_m(act);
    let moving = if meta.manual {
        stats::elapsed_s(&act.points)
    } else {
        crate::counted::moving_time_s(act)
    };
    (dist, moving, stats::elevation_gain_loss_m(&act.points).0)
}

fn iso_date(d: Date) -> String {
    format!("{:04}-{:02}-{:02}", d.year(), u8::from(d.month()), d.day())
}

fn period_of(t: OffsetDateTime, period: Period) -> (String, String) {
    let d = t.date();
    match period {
        Period::Week => {
            let (iso_year, week, _) = d.to_iso_week_date();
            let monday = d - Duration::days(i64::from(d.weekday().number_days_from_monday()));
            (format!("{iso_year:04}-W{week:02}"), iso_date(monday))
        }
        Period::Month => (
            format!("{:04}-{:02}", d.year(), u8::from(d.month())),
            format!("{:04}-{:02}-01", d.year(), u8::from(d.month())),
        ),
        Period::Year => (format!("{:04}", d.year()), format!("{:04}-01-01", d.year())),
    }
}

/// Totals per period, newest first. `sport` limits the totals to one sport.
pub fn totals(
    entries: &[Entry],
    period: Period,
    offset_s: i32,
    sport: Option<Sport>,
) -> Vec<PeriodTotals> {
    let mut map: std::collections::BTreeMap<String, PeriodTotals> =
        std::collections::BTreeMap::new();
    for e in entries {
        if sport.is_some_and(|s| s != e.act.sport) {
            continue;
        }
        let Some(t) = start_ms(e.act).and_then(|ms| local(ms, offset_s)) else {
            continue;
        };
        let (key, start) = period_of(t, period);
        let (d, m, a) = quick(e.act, e.meta);
        let row = map.entry(key.clone()).or_insert(PeriodTotals {
            key,
            start_date: start,
            count: 0,
            distance_m: 0.0,
            moving_s: 0.0,
            ascent_m: 0.0,
        });
        row.count += 1;
        row.distance_m += d;
        row.moving_s += m;
        row.ascent_m += a;
    }
    let mut out: Vec<PeriodTotals> = map.into_values().collect();
    out.reverse();
    out
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct DayTotals {
    pub day: u8,
    pub count: usize,
    pub distance_m: f64,
}

/// The days of one month (local time) that have at least one activity.
pub fn calendar(entries: &[Entry], year: i32, month: u8, offset_s: i32) -> Vec<DayTotals> {
    let mut days: std::collections::BTreeMap<u8, DayTotals> = std::collections::BTreeMap::new();
    for e in entries {
        let Some(t) = start_ms(e.act).and_then(|ms| local(ms, offset_s)) else {
            continue;
        };
        if t.year() != year || u8::from(t.month()) != month {
            continue;
        }
        let (d, _, _) = quick(e.act, e.meta);
        let row = days.entry(t.day()).or_insert(DayTotals {
            day: t.day(),
            count: 0,
            distance_m: 0.0,
        });
        row.count += 1;
        row.distance_m += d;
    }
    days.into_values().collect()
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct RecordEntry {
    /// "5 km", "Longest run", "Biggest climb"...
    pub label: String,
    /// Seconds for effort records; metres for "longest"; metres of climb for "biggest climb".
    pub value: f64,
    /// "time", "distance" or "climb": how to show `value`.
    pub kind: String,
    pub activity_id: String,
    pub start_ms: i64,
}

pub const RIDE_RECORD_DISTANCES: [(&str, f64); 4] = [
    ("10 km", 10_000.0),
    ("20 km", 20_000.0),
    ("40 km", 40_000.0),
    ("100 km", 100_000.0),
];

/// Personal records for one sport. Only GPS activities with no data-quality flags count; hand
/// entered activities never do. Records exist for run and ride (best efforts at standard
/// distances), plus the longest distance and the biggest climb for any sport.
pub fn records(entries: &[Entry], sport: Sport) -> Vec<RecordEntry> {
    let eligible: Vec<&Entry> = entries
        .iter()
        .filter(|e| {
            e.act.sport == sport
                && !e.meta.manual
                && e.act.points.iter().any(|p| p.pos.is_some())
                && stats::quality_flags(e.act).is_empty()
        })
        .collect();
    let distances: &[(&str, f64)] = match sport {
        Sport::Run => &stats::RUN_RECORD_DISTANCES,
        Sport::Ride => &RIDE_RECORD_DISTANCES,
        _ => &[],
    };
    let mut out = Vec::new();
    for (label, metres) in distances {
        let best = eligible
            .iter()
            .filter_map(|e| stats::best_effort_s(&e.act.points, *metres).map(|t| (t, e)))
            .min_by(|a, b| a.0.total_cmp(&b.0));
        if let Some((t, e)) = best {
            out.push(RecordEntry {
                label: (*label).to_string(),
                value: t,
                kind: "time".into(),
                activity_id: e.id.clone(),
                start_ms: start_ms(e.act).unwrap_or(0),
            });
        }
    }
    let longest = eligible
        .iter()
        .map(|e| (crate::counted::distance_m(e.act), e))
        .max_by(|a, b| a.0.total_cmp(&b.0));
    if let Some((d, e)) = longest.filter(|(d, _)| *d > 0.0) {
        out.push(RecordEntry {
            label: "Longest distance".into(),
            value: d,
            kind: "distance".into(),
            activity_id: e.id.clone(),
            start_ms: start_ms(e.act).unwrap_or(0),
        });
    }
    // A climb record only where climbing is the sport's own effort (not a lift ride up).
    let climb = eligible
        .iter()
        .filter(|_| crate::sports::def(sport).climb)
        .map(|e| (stats::elevation_gain_loss_m(&e.act.points).0, e))
        .max_by(|a, b| a.0.total_cmp(&b.0));
    if let Some((c, e)) = climb.filter(|(c, _)| *c > 0.0) {
        out.push(RecordEntry {
            label: "Biggest climb".into(),
            value: c,
            kind: "climb".into(),
            activity_id: e.id.clone(),
            start_ms: start_ms(e.act).unwrap_or(0),
        });
    }
    out
}

/// How many personal records each activity set when it happened, for the records medals: a faster
/// best effort at a standard run or ride distance, or a strength exercise done better than ever
/// before (heaviest, best estimated 1RM, or most reps for bodyweight work; one per exercise). The
/// same activities count as for [`records`] (GPS, not typed in, no data-quality flags). A first
/// time is never a record. Ids that set none are left out.
pub fn records_set(entries: &[Entry]) -> BTreeMap<String, u32> {
    let mut list: Vec<&Entry> = entries.iter().collect();
    list.sort_by(|a, b| {
        start_ms(a.act)
            .cmp(&start_ms(b.act))
            .then_with(|| a.id.cmp(&b.id))
    });
    let mut out = BTreeMap::new();
    let mut best: BTreeMap<(u8, usize), f64> = BTreeMap::new();
    let mut lifts: Vec<&crate::workout::WorkoutLog> = Vec::new();
    for e in list {
        let mut n = 0u32;
        let distances: &[(&str, f64)] = match e.act.sport {
            Sport::Run => &stats::RUN_RECORD_DISTANCES,
            Sport::Ride => &RIDE_RECORD_DISTANCES,
            _ => &[],
        };
        let fair = !e.meta.manual
            && e.act.points.iter().any(|p| p.pos.is_some())
            && stats::quality_flags(e.act).is_empty();
        if fair && !distances.is_empty() {
            let sport = if e.act.sport == Sport::Run { 0 } else { 1 };
            for (i, (_, metres)) in distances.iter().enumerate() {
                if let Some(t) = stats::best_effort_s(&e.act.points, *metres) {
                    match best.get(&(sport, i)) {
                        Some(was) if t < *was - 1e-9 => {
                            n += 1;
                            best.insert((sport, i), t);
                        }
                        Some(_) => {}
                        None => {
                            best.insert((sport, i), t);
                        }
                    }
                }
            }
        }
        if let Some(log) = e.meta.extra.workout.as_ref() {
            let exercises: std::collections::BTreeSet<String> =
                crate::workout::new_records(log, &lifts)
                    .into_iter()
                    .map(|r| r.exercise)
                    .collect();
            n += exercises.len() as u32;
            lifts.push(log);
        }
        if n > 0 {
            out.insert(e.id.clone(), n);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::edit::manual_activity;
    use crate::model::TrackPoint;

    /// 2026-01-05 12:00:00 UTC, a Monday.
    const MON: i64 = 1_767_614_400_000;
    const DAY: i64 = 86_400_000;

    fn run_at(start: i64, speed: f64, secs: i64, ele_per_s: f64) -> Activity {
        Activity {
            name: "Run".into(),
            sport: Sport::Run,
            points: (0..=secs)
                .map(|i| {
                    let mut p =
                        TrackPoint::new(start + i * 1000, 47.0 + speed * i as f64 / 111_195.0, 8.0);
                    p.ele_m = Some(400.0 + ele_per_s * i as f64);
                    p
                })
                .collect(),
        }
    }

    fn entry<'a>(id: &str, act: &'a Activity, meta: &'a ActivityMeta) -> Entry<'a> {
        Entry {
            id: id.into(),
            act,
            meta,
        }
    }

    #[test]
    fn weekly_monthly_yearly_totals() {
        let m = ActivityMeta::default();
        let a = run_at(MON, 3.0, 1000, 0.0); // Mon 5 Jan
        let b = run_at(MON + 2 * DAY, 3.0, 2000, 0.0); // Wed 7 Jan
        let c = run_at(MON + 7 * DAY, 3.0, 1000, 0.0); // Mon 12 Jan
        let d = run_at(MON + 40 * DAY, 3.0, 1000, 0.0); // Sat 14 Feb, ISO week 7
        let entries = [
            entry("a", &a, &m),
            entry("b", &b, &m),
            entry("c", &c, &m),
            entry("d", &d, &m),
        ];

        let w = totals(&entries, Period::Week, 0, None);
        assert_eq!(
            w.iter()
                .map(|x| (x.key.as_str(), x.count))
                .collect::<Vec<_>>(),
            vec![("2026-W07", 1), ("2026-W03", 1), ("2026-W02", 2)]
        );
        assert_eq!(w[2].start_date, "2026-01-05");
        assert!(
            (w[2].distance_m - 9000.0).abs() < 10.0,
            "{}",
            w[2].distance_m
        );

        let mo = totals(&entries, Period::Month, 0, None);
        assert_eq!(
            mo.iter().map(|x| x.key.as_str()).collect::<Vec<_>>(),
            vec!["2026-02", "2026-01"]
        );
        assert_eq!(mo[1].count, 3);
        let y = totals(&entries, Period::Year, 0, None);
        assert_eq!(y.len(), 1);
        assert_eq!(y[0].count, 4);
        assert_eq!(y[0].start_date, "2026-01-01");
    }

    #[test]
    fn iso_week_belongs_to_the_year_of_its_thursday() {
        let m = ActivityMeta::default();
        // Mon 29 Dec 2025 is ISO week 1 of 2026; Sun 4 Jan 2026 too.
        let dec29 = run_at(MON - 7 * DAY, 3.0, 100, 0.0);
        let jan4 = run_at(MON - DAY, 3.0, 100, 0.0);
        let entries = [entry("a", &dec29, &m), entry("b", &jan4, &m)];
        let w = totals(&entries, Period::Week, 0, None);
        assert_eq!(w.len(), 1);
        assert_eq!(w[0].key, "2026-W01");
        assert_eq!(w[0].start_date, "2025-12-29");
        assert_eq!(w[0].count, 2);
        // But the calendar month and year are the real ones.
        assert_eq!(totals(&entries, Period::Year, 0, None).len(), 2);
    }

    #[test]
    fn local_time_decides_the_day() {
        let m = ActivityMeta::default();
        // Sun 4 Jan 2026 23:30 UTC. In UTC+2 it is already Monday 5 Jan, a new ISO week.
        let late = run_at(MON - DAY + 11 * 3_600_000 + 30 * 60_000, 3.0, 100, 0.0);
        let e = [entry("a", &late, &m)];
        assert_eq!(totals(&e, Period::Week, 0, None)[0].key, "2026-W01");
        assert_eq!(totals(&e, Period::Week, 2 * 3600, None)[0].key, "2026-W02");
        assert_eq!(calendar(&e, 2026, 1, 0)[0].day, 4);
        assert_eq!(calendar(&e, 2026, 1, 2 * 3600)[0].day, 5);
        assert_eq!(totals(&e, Period::Week, -5 * 3600, None)[0].key, "2026-W01");
    }

    #[test]
    fn sport_filter_and_manual_entries_in_totals() {
        let m = ActivityMeta::default();
        let run = run_at(MON, 3.0, 1000, 0.0);
        let (yoga, ym) =
            manual_activity("Flow", Sport::Yoga, MON + 3_600_000, 3600, None, "").unwrap();
        let e = [entry("r", &run, &m), entry("y", &yoga, &ym)];
        assert_eq!(totals(&e, Period::Week, 0, None)[0].count, 2);
        let only_yoga = totals(&e, Period::Week, 0, Some(Sport::Yoga));
        assert_eq!(only_yoga[0].count, 1);
        assert_eq!(
            only_yoga[0].moving_s, 3600.0,
            "typed duration counts as time"
        );
        assert_eq!(only_yoga[0].distance_m, 0.0);
    }

    #[test]
    fn calendar_lists_only_active_days_of_that_month() {
        let m = ActivityMeta::default();
        let a = run_at(MON, 3.0, 600, 0.0);
        let b = run_at(MON + 3_600_000, 3.0, 600, 0.0); // same day
        let c = run_at(MON + 10 * DAY, 3.0, 600, 0.0); // 15 Jan
        let f = run_at(MON + 40 * DAY, 3.0, 600, 0.0); // February
        let e = [
            entry("a", &a, &m),
            entry("b", &b, &m),
            entry("c", &c, &m),
            entry("f", &f, &m),
        ];
        let cal = calendar(&e, 2026, 1, 0);
        assert_eq!(
            cal.iter().map(|d| (d.day, d.count)).collect::<Vec<_>>(),
            vec![(5, 2), (15, 1)]
        );
        assert!(calendar(&e, 2026, 3, 0).is_empty());
    }

    #[test]
    fn records_set_counts_each_improvement_never_a_first_time() {
        let m = ActivityMeta::default();
        let first = run_at(MON, 3.0, 1700, 0.0); // 5.1 km: the first 5 km, not a record
        let slower = run_at(MON + DAY, 2.9, 1800, 0.0);
        let faster = run_at(MON + 2 * DAY, 3.5, 1500, 0.0); // beats 1 km and 5 km
        let (typed, tm) =
            manual_activity("Typed", Sport::Run, MON + 3 * DAY, 600, Some(5000.0), "").unwrap();
        let e = [
            entry("first", &first, &m),
            entry("slower", &slower, &m),
            entry("faster", &faster, &m),
            entry("typed", &typed, &tm),
        ];
        let r = records_set(&e);
        assert!(!r.contains_key("first"), "a first time is not a record");
        assert!(!r.contains_key("slower"));
        assert!(!r.contains_key("typed"), "typed in by hand never counts");
        assert!(r["faster"] >= 2, "{r:?}");
    }

    #[test]
    fn records_pick_the_best_across_activities_and_ignore_unreliable_ones() {
        let m = ActivityMeta::default();
        let slow = run_at(MON, 3.0, 1700, 0.0); // 5.1 km at 3.0 m/s
        let fast = run_at(MON + DAY, 4.0, 1300, 0.04); // 5.2 km at 4.0 m/s, some climb
                                                       // A cheat: teleports, flagged, would otherwise have a perfect time.
        let mut cheat = run_at(MON + 2 * DAY, 3.0, 1700, 0.0);
        for p in cheat.points.iter_mut().skip(500) {
            p.pos = p.pos.map(|(la, lo)| (la + 0.5, lo));
        }
        let (treadmill, tm) = manual_activity(
            "Treadmill",
            Sport::Run,
            MON + 3 * DAY,
            1200,
            Some(5000.0),
            "",
        )
        .unwrap();
        let e = [
            entry("slow", &slow, &m),
            entry("fast", &fast, &m),
            entry("cheat", &cheat, &m),
            entry("tm", &treadmill, &tm),
        ];
        let r = records(&e, Sport::Run);
        let five = r.iter().find(|x| x.label == "5 km").unwrap();
        assert_eq!(five.activity_id, "fast");
        assert!(
            (five.value - 1250.0).abs() < 5.0,
            "5 km at 4 m/s, got {}",
            five.value
        );
        assert!(r
            .iter()
            .all(|x| x.activity_id != "cheat" && x.activity_id != "tm"));
        assert_eq!(
            r.iter()
                .find(|x| x.label == "Longest distance")
                .unwrap()
                .activity_id,
            "fast"
        );
        assert_eq!(
            r.iter()
                .find(|x| x.label == "Biggest climb")
                .unwrap()
                .activity_id,
            "fast"
        );
        assert!(
            r.iter().all(|x| x.label != "10 km"),
            "no activity is long enough"
        );
    }

    #[test]
    fn records_are_per_sport_and_empty_when_there_is_nothing() {
        let m = ActivityMeta::default();
        let run = run_at(MON, 3.0, 1700, 0.0);
        let e = [entry("r", &run, &m)];
        assert!(records(&e, Sport::Ride).is_empty());
        assert!(records(&e, Sport::Swim).is_empty());
        assert!(records(&[], Sport::Run).is_empty());
        assert!(!records(&e, Sport::Run).is_empty());
    }
}
