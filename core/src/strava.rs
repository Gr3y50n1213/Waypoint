//! Reading the archive Strava gives when you ask for your data ("Download or Delete Your
//! Account" > "Request your archive"): a ZIP with `activities.csv` (one row per activity) and the
//! recorded files under `activities/` (GPX, TCX or FIT, often gzipped). This module reads the
//! index; opening the ZIP and the files is done by the caller (the app's bridge), which hands the
//! files to the GPX, TCX and FIT parsers.
//!
//! Strava's CSV has many columns, some names twice (a second "Distance" in metres, a second
//! "Elapsed Time"); the first of each name is used, which is the one shown on Strava.

use crate::model::Sport;

/// One activity in the archive's index.
#[derive(Debug, Clone, PartialEq)]
pub struct ArchiveEntry {
    /// Strava's own id, kept so the same activity is never imported twice ("strava:<id>").
    pub id: String,
    pub name: String,
    pub sport: Sport,
    pub description: String,
    /// When it started, from the index (UTC). Needed only for activities with no file.
    pub start_ms: Option<i64>,
    pub elapsed_s: Option<i64>,
    /// In metres (the index gives kilometres in its first Distance column).
    pub distance_m: Option<f64>,
    /// The recorded file inside the archive ("activities/123.fit.gz"); None for one typed in by
    /// hand on Strava.
    pub file: Option<String>,
}

#[derive(Debug, thiserror::Error, PartialEq)]
pub enum StravaError {
    #[error(
        "this is not a Strava archive (activities.csv is missing or has no Activity ID column)"
    )]
    NotAnArchive,
}

/// Reads `activities.csv`.
pub fn read_index(csv: &str) -> Result<Vec<ArchiveEntry>, StravaError> {
    let rows = parse_csv(csv);
    let mut it = rows.into_iter();
    let header = it.next().ok_or(StravaError::NotAnArchive)?;
    let col = |name: &str| {
        header
            .iter()
            .position(|h| h.trim().eq_ignore_ascii_case(name))
    };
    let id = col("Activity ID").ok_or(StravaError::NotAnArchive)?;
    let (date, name, kind, desc, elapsed, dist, file) = (
        col("Activity Date"),
        col("Activity Name"),
        col("Activity Type"),
        col("Activity Description"),
        col("Elapsed Time"),
        col("Distance"),
        col("Filename"),
    );
    let get = |row: &[String], i: Option<usize>| -> String {
        i.and_then(|i| row.get(i))
            .map(|s| s.trim().to_string())
            .unwrap_or_default()
    };
    let mut out = Vec::new();
    for row in it {
        let rid = get(&row, Some(id));
        if rid.is_empty() || !rid.chars().all(|c| c.is_ascii_digit()) {
            continue;
        }
        let f = get(&row, file);
        out.push(ArchiveEntry {
            id: rid,
            name: get(&row, name),
            sport: sport_of(&get(&row, kind)),
            description: get(&row, desc),
            start_ms: parse_date(&get(&row, date)),
            elapsed_s: get(&row, elapsed)
                .parse::<f64>()
                .ok()
                .filter(|s| *s > 0.0)
                .map(|s| s as i64),
            distance_m: get(&row, dist)
                .replace(',', "")
                .parse::<f64>()
                .ok()
                .filter(|d| *d > 0.0)
                .map(|km| km * 1000.0),
            file: (!f.is_empty()).then_some(f),
        });
    }
    Ok(out)
}

/// Waypoint's sport for a Strava activity type ("Run", "Virtual Ride", "Weight Training", ...).
pub fn sport_of(kind: &str) -> Sport {
    crate::sports::from_word(kind)
}

/// Strava's index dates, in UTC: "Nov 2, 2025, 6:31:12 AM" (older archives: "2025-11-02
/// 06:31:12"). None when it cannot be read.
pub fn parse_date(s: &str) -> Option<i64> {
    let s = s.trim();
    // ISO-like first.
    if let Some((d, t)) = s.split_once(' ') {
        let dp: Vec<&str> = d.split('-').collect();
        let tp: Vec<&str> = t.split(':').collect();
        if dp.len() == 3 && tp.len() == 3 {
            let n = |x: &str| x.parse::<i64>().ok();
            if let (Some(y), Some(m), Some(dd), Some(h), Some(mi), Some(se)) =
                (n(dp[0]), n(dp[1]), n(dp[2]), n(tp[0]), n(tp[1]), n(tp[2]))
            {
                return to_ms(y, m, dd, h, mi, se);
            }
        }
    }
    // "Nov 2, 2025, 6:31:12 AM"
    let parts: Vec<&str> = s.split(',').map(str::trim).collect();
    if parts.len() != 3 {
        return None;
    }
    let (md, year, time) = (parts[0], parts[1], parts[2]);
    let (mon, day) = md.split_once(' ')?;
    const MONTHS: [&str; 12] = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ];
    let m = MONTHS
        .iter()
        .position(|x| mon.to_ascii_lowercase().starts_with(x))? as i64
        + 1;
    let day: i64 = day.trim().parse().ok()?;
    let year: i64 = year.parse().ok()?;
    let (clock, ampm) = time.split_once(' ').unwrap_or((time, ""));
    let tp: Vec<i64> = clock
        .split(':')
        .map(|x| x.parse().ok())
        .collect::<Option<_>>()?;
    if tp.len() != 3 {
        return None;
    }
    let mut h = tp[0];
    match ampm.trim().to_ascii_uppercase().as_str() {
        "AM" if h == 12 => h = 0,
        "PM" if h < 12 => h += 12,
        _ => {}
    }
    to_ms(year, m, day, h, tp[1], tp[2])
}

fn to_ms(y: i64, m: i64, d: i64, h: i64, mi: i64, s: i64) -> Option<i64> {
    if !(1970..=2200).contains(&y)
        || !(1..=12).contains(&m)
        || !(1..=31).contains(&d)
        || !(0..=23).contains(&h)
        || !(0..=59).contains(&mi)
        || !(0..=60).contains(&s)
    {
        return None;
    }
    // Days from 1970-01-01 (the civil-from-days algorithm, in reverse).
    let y2 = if m <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    Some(((days * 24 + h) * 60 + mi) * 60_000 + s * 1000)
}

/// RFC 4180 CSV: fields in double quotes may hold commas, line breaks and "" for a quote.
fn parse_csv(text: &str) -> Vec<Vec<String>> {
    let mut rows = Vec::new();
    let mut row = Vec::new();
    let mut field = String::new();
    let mut quoted = false;
    let mut chars = text.trim_start_matches('\u{feff}').chars().peekable();
    while let Some(c) = chars.next() {
        if quoted {
            if c == '"' {
                if chars.peek() == Some(&'"') {
                    field.push('"');
                    chars.next();
                } else {
                    quoted = false;
                }
            } else {
                field.push(c);
            }
            continue;
        }
        match c {
            '"' if field.is_empty() => quoted = true,
            ',' => row.push(std::mem::take(&mut field)),
            '\r' => {}
            '\n' => {
                row.push(std::mem::take(&mut field));
                rows.push(std::mem::take(&mut row));
            }
            _ => field.push(c),
        }
    }
    if !field.is_empty() || !row.is_empty() {
        row.push(field);
        rows.push(row);
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::*;

    const CSV: &str = "\u{feff}Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Elapsed Time,Distance,Max Heart Rate,Filename,Elapsed Time,Distance\n\
        123,\"Nov 2, 2025, 6:31:12 AM\",Morning Run,Run,\"Easy, with \"\"strides\"\"\nand a cool-down\",1850,5.21,171,activities/123.fit.gz,1850.0,5210.4\n\
        124,\"Nov 3, 2025, 6:05:00 PM\",Leg day,Weight Training,,2700,0,,,2700.0,0.0\n\
        125,\"Nov 4, 2025, 12:10:00 PM\",Zwift,Virtual Ride,,3600,30.1,,activities/125.tcx.gz,3600.0,30100.0\n";

    #[test]
    fn the_index_reads_with_quotes_line_breaks_and_repeated_columns() {
        let e = read_index(CSV).unwrap();
        assert_eq!(e.len(), 3);
        assert_eq!(e[0].id, "123");
        assert_eq!(e[0].name, "Morning Run");
        assert_eq!(e[0].sport, Sport::Run);
        assert_eq!(e[0].description, "Easy, with \"strides\"\nand a cool-down");
        assert_eq!(e[0].elapsed_s, Some(1850));
        assert!(
            (e[0].distance_m.unwrap() - 5210.0).abs() < 1e-6,
            "the first Distance column, in km"
        );
        assert_eq!(e[0].file.as_deref(), Some("activities/123.fit.gz"));
        assert_eq!(e[1].sport, Sport::Strength);
        assert_eq!(e[1].file, None, "typed in on Strava");
        assert_eq!(e[1].distance_m, None);
        assert_eq!(e[2].sport, Sport::Ride);
    }

    #[test]
    fn dates_in_both_forms() {
        // 2 November 2025, 06:31:12 UTC.
        assert_eq!(
            parse_date("Nov 2, 2025, 6:31:12 AM"),
            Some(1_762_065_072_000)
        );
        assert_eq!(parse_date("2025-11-02 06:31:12"), Some(1_762_065_072_000));
        assert_eq!(
            parse_date("Nov 2, 2025, 12:00:00 AM"),
            Some(1_762_041_600_000)
        );
        assert_eq!(
            parse_date("Nov 2, 2025, 12:00:00 PM"),
            Some(1_762_084_800_000)
        );
        assert_eq!(parse_date("yesterday"), None);
        // A time no clock shows is no date (and never an overflow).
        for bad in [
            "2025-11-02 -9223372036854775808:31:12",
            "2025-11-02 06:-9223372036854775808:12",
            "2025-11-02 06:31:-9223372036854775808",
        ] {
            assert_eq!(parse_date(bad), None, "{bad}");
        }
    }

    #[test]
    fn not_an_archive() {
        assert_eq!(
            read_index("name,date\nx,y\n"),
            Err(StravaError::NotAnArchive)
        );
        assert_eq!(read_index(""), Err(StravaError::NotAnArchive));
    }

    #[test]
    fn strava_sports() {
        assert_eq!(sport_of("Trail Run"), Sport::Run);
        assert_eq!(sport_of("E-Bike Ride"), Sport::Ride);
        assert_eq!(sport_of("Hike"), Sport::Hike);
        assert_eq!(sport_of("Rock Climbing"), Sport::Climbing);
        assert_eq!(sport_of("Alpine Ski"), Sport::SkiAlpine);
        assert_eq!(sport_of("Stand Up Paddling"), Sport::Sup);
        assert_eq!(sport_of("Curling"), Sport::Other);
    }
}
