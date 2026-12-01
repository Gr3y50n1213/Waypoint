//! **Medals and milestones** (plan-to-launch.md, phase F1), worked out on the phone from the
//! person's own log; nothing about them is sent anywhere. A medal marks something that happened:
//! it is earned once, by the first activity that reached it, and never taken away. There are no
//! countdowns and nothing here nags: what is still ahead is only listed.
//!
//! This module covers the kinds the log alone decides: first times, lifetime totals per sport,
//! weeks active, and personal records set (counted by `logbook::records_set`). Challenges and
//! segments come with their own systems.

use std::collections::{BTreeMap, BTreeSet};

/// One activity as the medals need it.
#[derive(Debug, Clone)]
pub struct Entry {
    pub id: String,
    /// Start, ms since the epoch (UTC).
    pub start_ms: i64,
    /// "run", "ride", "walk", "swim", "strength" or anything else (counted for time only).
    pub family: String,
    pub distance_m: f64,
    pub moving_s: f64,
    /// Personal records this activity set (logbook::records_set; 0 for most).
    pub records: u32,
}

/// A medal earned: which, when, and by which activity.
#[derive(Debug, Clone, PartialEq)]
pub struct Earned {
    /// Stable name, for example `first:run:10000` or `lifetime:ride:km:1000`.
    pub key: String,
    pub earned_ms: i64,
    pub activity_id: String,
}

/// First times: (family, metres in one activity, key). Distances are the race distances.
const FIRSTS: &[(&str, f64, &str)] = &[
    ("run", 5_000.0, "first:run:5000"),
    ("run", 10_000.0, "first:run:10000"),
    ("run", 21_097.5, "first:run:half"),
    ("run", 42_195.0, "first:run:marathon"),
    ("ride", 100_000.0, "first:ride:100000"),
];

/// Lifetime distance per family, in km.
const LIFETIME_KM: &[u32] = &[100, 500, 1_000, 2_500, 5_000, 10_000];
/// Lifetime active time over every sport, in hours.
const LIFETIME_H: &[u32] = &[10, 50, 100, 250, 500, 1_000];
/// Weeks in a row meeting the weekly goal.
const WEEKS: &[u32] = &[4, 8, 12, 26, 52, 104];
/// Personal records set, in all.
const RECORDS: &[u32] = &[1, 5, 10, 25, 50, 100];
/// Families whose activities can set records.
const RECORD_FAMILIES: &[&str] = &["run", "ride", "strength"];

const DAY_MS: i64 = 86_400_000;

/// The week an activity falls in, numbered from the epoch, on the person's local clock
/// (`offset_ms` from UTC) with weeks starting on Monday (`monday`) or Sunday.
fn week_of(start_ms: i64, offset_ms: i64, monday: bool) -> i64 {
    let day = (start_ms + offset_ms).div_euclid(DAY_MS);
    // 1970-01-01 was a Thursday: day 0. Monday-start weeks begin on day -3, Sunday on day -4.
    let shift = if monday { 3 } else { 4 };
    (day + shift).div_euclid(7)
}

/// The phone's clock offset from UTC through time: `changes` are (from_ms, offset_ms), oldest
/// first, each the moment the clock moved to that offset (summer time); before the first, and
/// with none, `fallback`. Each activity's day is worked out with the offset of its own moment,
/// so a clock change does not move late-evening activities into another week (full review
/// 2026-11-17).
#[derive(Debug, Clone, Default)]
pub struct Offsets {
    pub fallback: i64,
    pub changes: Vec<(i64, i64)>,
}

impl Offsets {
    pub fn at(&self, ms: i64) -> i64 {
        match self.changes.partition_point(|(from, _)| *from <= ms) {
            0 => self.fallback,
            i => self.changes[i - 1].1,
        }
    }
}

/// Every medal the log has earned, oldest first, with one clock offset for every activity.
pub fn earned(entries: &[Entry], weekly_goal: u32, offset_ms: i64, monday: bool) -> Vec<Earned> {
    earned_local(
        entries,
        weekly_goal,
        &Offsets {
            fallback: offset_ms,
            changes: Vec::new(),
        },
        monday,
    )
}

/// Every medal the log has earned, oldest first. `weekly_goal` is the activities a week that keep
/// a streak going (0: weeks active are not counted); each activity's week is on the clock as it
/// was then (`offsets`).
pub fn earned_local(
    entries: &[Entry],
    weekly_goal: u32,
    offsets: &Offsets,
    monday: bool,
) -> Vec<Earned> {
    let mut list: Vec<&Entry> = entries.iter().collect();
    list.sort_by(|a, b| a.start_ms.cmp(&b.start_ms).then_with(|| a.id.cmp(&b.id)));
    let mut out = Vec::new();
    let mut have = BTreeSet::new();
    let mut give = |key: String, e: &Entry, out: &mut Vec<Earned>| {
        if have.insert(key.clone()) {
            out.push(Earned {
                key,
                earned_ms: e.start_ms,
                activity_id: e.id.clone(),
            });
        }
    };
    let mut km: BTreeMap<String, f64> = BTreeMap::new();
    let mut hours = 0.0;
    let mut per_week: BTreeMap<i64, u32> = BTreeMap::new();
    let mut run = 0u32;
    let mut last_week: Option<i64> = None;
    let mut records = 0u32;
    for e in list {
        if e.records > 0 {
            records += e.records;
            for k in RECORDS {
                if records >= *k {
                    give(format!("records:{k}"), e, &mut out);
                }
            }
        }
        if e.family == "strength" {
            give("first:strength".into(), e, &mut out);
        }
        for (family, metres, key) in FIRSTS {
            if e.family == *family && e.distance_m >= *metres {
                give((*key).into(), e, &mut out);
            }
        }
        if e.distance_m > 0.0 && e.family != "strength" {
            let total = km.entry(e.family.clone()).or_insert(0.0);
            *total += e.distance_m / 1000.0;
            for k in LIFETIME_KM {
                if *total >= f64::from(*k) {
                    give(format!("lifetime:{}:km:{k}", e.family), e, &mut out);
                }
            }
        }
        hours += e.moving_s.max(0.0) / 3600.0;
        for h in LIFETIME_H {
            if hours >= f64::from(*h) {
                give(format!("lifetime:all:h:{h}"), e, &mut out);
            }
        }
        if weekly_goal > 0 {
            let w = week_of(e.start_ms, offsets.at(e.start_ms), monday);
            let n = per_week.entry(w).or_insert(0);
            *n += 1;
            // The week reaches its goal with this activity: the run of weeks grows or starts over.
            if *n == weekly_goal {
                run = if last_week == Some(w - 1) { run + 1 } else { 1 };
                last_week = Some(w);
                for k in WEEKS {
                    if run >= *k {
                        give(format!("weeks:{k}"), e, &mut out);
                    }
                }
            }
        }
    }
    out
}

/// The next medal of each ladder not yet earned, for the plain "still ahead" list (no progress
/// bars, no reminders).
pub fn ahead(earned: &[Earned], families: &[&str]) -> Vec<String> {
    let have: BTreeSet<&str> = earned.iter().map(|e| e.key.as_str()).collect();
    let mut out = Vec::new();
    for (family, _, key) in FIRSTS {
        if families.contains(family) && !have.contains(key) {
            out.push((*key).to_string());
        }
    }
    for family in families.iter().filter(|f| **f != "strength") {
        if let Some(k) = LIFETIME_KM
            .iter()
            .find(|k| !have.contains(format!("lifetime:{family}:km:{k}").as_str()))
        {
            out.push(format!("lifetime:{family}:km:{k}"));
        }
    }
    if let Some(h) = LIFETIME_H
        .iter()
        .find(|h| !have.contains(format!("lifetime:all:h:{h}").as_str()))
    {
        out.push(format!("lifetime:all:h:{h}"));
    }
    if let Some(k) = WEEKS
        .iter()
        .find(|k| !have.contains(format!("weeks:{k}").as_str()))
    {
        out.push(format!("weeks:{k}"));
    }
    if families.iter().any(|f| RECORD_FAMILIES.contains(f)) {
        if let Some(k) = RECORDS
            .iter()
            .find(|k| !have.contains(format!("records:{k}").as_str()))
        {
            out.push(format!("records:{k}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const WEEK: i64 = 7 * DAY_MS;
    /// Monday 2026-11-02 12:00 UTC.
    const MON: i64 = 1_793_620_800_000;

    fn e(id: &str, at: i64, family: &str, km: f64, minutes: f64) -> Entry {
        Entry {
            id: id.into(),
            start_ms: at,
            family: family.into(),
            distance_m: km * 1000.0,
            moving_s: minutes * 60.0,
            records: 0,
        }
    }

    fn keys(v: &[Earned]) -> Vec<&str> {
        v.iter().map(|e| e.key.as_str()).collect()
    }

    #[test]
    fn a_first_time_is_earned_by_the_first_activity_that_reached_it_and_never_again() {
        let log = [
            e("a", MON, "run", 6.0, 35.0),
            e("b", MON + DAY_MS, "run", 10.2, 59.0),
            e("c", MON + 2 * DAY_MS, "run", 12.0, 70.0),
        ];
        let got = earned(&log, 0, 0, true);
        assert_eq!(keys(&got), vec!["first:run:5000", "first:run:10000"]);
        assert_eq!(got[1].activity_id, "b");
        assert_eq!(got[1].earned_ms, MON + DAY_MS);
    }

    #[test]
    fn lifetime_distance_counts_per_sport_and_time_over_all_of_them() {
        let mut log: Vec<Entry> = (0..11)
            .map(|i| e(&format!("r{i}"), MON + i * DAY_MS, "run", 10.0, 60.0))
            .collect();
        log.push(e("lift", MON + 20 * DAY_MS, "strength", 0.0, 60.0));
        let got = earned(&log, 0, 0, true);
        let k = keys(&got);
        assert!(k.contains(&"lifetime:run:km:100"), "{k:?}");
        assert!(!k.iter().any(|x| x.starts_with("lifetime:ride")));
        assert!(
            k.contains(&"lifetime:all:h:10"),
            "11 h of runs and an hour of strength"
        );
        assert!(k.contains(&"first:strength"));
        assert_eq!(
            got.iter()
                .find(|m| m.key == "lifetime:run:km:100")
                .unwrap()
                .activity_id,
            "r9"
        );
    }

    #[test]
    fn weeks_active_count_weeks_in_a_row_meeting_the_goal_and_a_gap_starts_over() {
        let mut log = Vec::new();
        for w in 0..4 {
            log.push(e(&format!("a{w}"), MON + w * WEEK, "walk", 2.0, 20.0));
            log.push(e(
                &format!("b{w}"),
                MON + w * WEEK + DAY_MS,
                "walk",
                2.0,
                20.0,
            ));
        }
        assert!(keys(&earned(&log, 2, 0, true)).contains(&"weeks:4"));
        // A week short in the middle: no medal (it is not a countdown, nothing is lost later).
        log.retain(|x| x.id != "b2");
        assert!(!keys(&earned(&log, 2, 0, true)).contains(&"weeks:4"));
        assert!(!keys(&earned(&log, 0, 0, true))
            .iter()
            .any(|k| k.starts_with("weeks")));
    }

    #[test]
    fn what_is_still_ahead_is_the_next_rung_of_each_ladder() {
        let log = [e("a", MON, "run", 10.5, 60.0)];
        let got = earned(&log, 0, 0, true);
        let next = ahead(&got, &["run", "ride"]);
        assert!(next.contains(&"first:run:half".to_string()));
        assert!(!next.contains(&"first:run:10000".to_string()));
        assert!(next.contains(&"lifetime:run:km:100".to_string()));
        assert!(next.contains(&"first:ride:100000".to_string()));
        assert!(next.contains(&"weeks:4".to_string()));
    }

    #[test]
    fn weeks_follow_the_local_clock_and_the_chosen_first_day() {
        // Sunday 2026-11-08 23:30 UTC is already Monday in UTC+1.
        let sun = MON + 6 * DAY_MS + 11 * 3_600_000 + 30 * 60_000;
        assert_eq!(week_of(sun, 0, true), week_of(MON, 0, true));
        assert_eq!(week_of(sun, 3_600_000, true), week_of(MON, 0, true) + 1);
        assert_eq!(
            week_of(sun, 0, false),
            week_of(MON, 0, false) + 1,
            "Sunday starts the next week"
        );
    }

    #[test]
    fn each_activity_is_placed_in_its_week_by_the_clock_of_its_own_time() {
        // Full review 2026-11-17: a Sunday 23:30 run in winter (UTC+0) stays on Sunday when the
        // medals are worked out in summer (UTC+1), so the streak holds.
        // (MON is Monday noon UTC.)
        let sun_late = MON + 6 * DAY_MS + 11 * 3_600_000 + 30 * 60_000;
        let log = [
            e("a", sun_late, "run", 5.0, 30.0),
            e("b", MON + 7 * DAY_MS, "run", 5.0, 30.0),
            e("c", MON + 14 * DAY_MS, "run", 5.0, 30.0),
            e("d", MON + 21 * DAY_MS, "run", 5.0, 30.0),
        ];
        assert!(
            !keys(&earned(&log, 1, 3_600_000, true)).contains(&"weeks:4"),
            "today's offset for all moves it"
        );
        let clock = Offsets {
            fallback: 0,
            changes: vec![(MON + 6 * DAY_MS + 12 * 3_600_000, 3_600_000)],
        };
        assert_eq!(clock.at(sun_late), 0);
        assert_eq!(clock.at(MON + 8 * DAY_MS), 3_600_000);
        assert!(keys(&earned_local(&log, 1, &clock, true)).contains(&"weeks:4"));
    }

    #[test]
    fn records_add_up_across_activities_and_the_next_is_ahead() {
        let mut a = e("a", 1_000, "run", 5.0, 30.0);
        a.records = 3;
        let mut b = e("b", 2_000, "strength", 0.0, 40.0);
        b.records = 2;
        let got = earned(&[a, b], 0, 0, true);
        let keys: Vec<&str> = got
            .iter()
            .map(|x| x.key.as_str())
            .filter(|k| k.starts_with("records:"))
            .collect();
        assert_eq!(keys, ["records:1", "records:5"]);
        assert_eq!(
            got.iter()
                .find(|x| x.key == "records:5")
                .unwrap()
                .activity_id,
            "b"
        );
        assert!(ahead(&got, &["run", "strength"]).contains(&"records:10".to_string()));
        assert!(
            !ahead(&[], &["walk"])
                .iter()
                .any(|k| k.starts_with("records:")),
            "walks set no records"
        );
    }
}
