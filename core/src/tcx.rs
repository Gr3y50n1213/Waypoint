//! TCX (Training Center XML) reading and writing. Indoor trackpoints without a position
//! are kept, using the device-reported distance.

use crate::model::{Activity, Sport, TrackPoint};
use quick_xml::events::Event;
use quick_xml::Reader;
use time::format_description::well_known::Rfc3339;
use time::OffsetDateTime;

#[derive(Debug, thiserror::Error)]
pub enum TcxError {
    #[error("invalid XML: {0}")]
    Xml(String),
    #[error("bad coordinate on trackpoint")]
    BadCoordinate,
    #[error("bad time value: {0}")]
    BadTime(String),
}

fn parse_time_ms(s: &str) -> Result<i64, TcxError> {
    let t =
        OffsetDateTime::parse(s.trim(), &Rfc3339).map_err(|_| TcxError::BadTime(s.to_string()))?;
    Ok((t.unix_timestamp_nanos() / 1_000_000) as i64)
}

#[derive(Default)]
struct Pending {
    time_ms: Option<i64>,
    lat: Option<f64>,
    lon: Option<f64>,
    point: Option<TrackPoint>,
}

/// Parses the trackpoints of the first activity in a TCX document (all laps, in order).
pub fn parse(input: &str) -> Result<Activity, TcxError> {
    let mut reader = Reader::from_str(input);
    let mut path: Vec<String> = Vec::new();
    let mut act = Activity {
        name: String::new(),
        sport: Sport::Other,
        points: Vec::new(),
    };
    let mut seen_activity = false;
    let mut pending_break = false;
    let mut pend = Pending::default();
    let mut text_buf = String::new();

    loop {
        let ev = reader
            .read_event()
            .map_err(|e| TcxError::Xml(e.to_string()))?;
        match ev {
            Event::Start(e) => {
                text_buf.clear();
                let name = e.local_name().as_ref().to_string();
                if name == "Activity" && !seen_activity {
                    seen_activity = true;
                    for a in e.attributes().flatten() {
                        if a.key.local_name().as_ref() == "Sport" {
                            act.sport = Sport::from_type_str(&a.value);
                        }
                    }
                }
                if name == "Track" {
                    pending_break = !act.points.is_empty();
                }
                if name == "Trackpoint" {
                    pend = Pending {
                        point: Some({
                            let mut tp = TrackPoint::without_position(0);
                            tp.new_segment = std::mem::take(&mut pending_break);
                            tp
                        }),
                        ..Pending::default()
                    };
                }
                path.push(name);
            }
            Event::End(_) => {
                let text = std::mem::take(&mut text_buf);
                let text = text.trim();
                let leaf = path.last().map(String::as_str).unwrap_or("");
                let parent = path
                    .len()
                    .checked_sub(2)
                    .and_then(|i| path.get(i))
                    .map(String::as_str)
                    .unwrap_or("");
                if !text.is_empty() {
                    if let Some(p) = pend.point.as_mut() {
                        match (parent, leaf) {
                            (_, "Time") => pend.time_ms = Some(parse_time_ms(text)?),
                            (_, "LatitudeDegrees") => {
                                pend.lat = Some(text.parse().map_err(|_| TcxError::BadCoordinate)?)
                            }
                            (_, "LongitudeDegrees") => {
                                pend.lon = Some(text.parse().map_err(|_| TcxError::BadCoordinate)?)
                            }
                            (_, "AltitudeMeters") => {
                                p.ele_m = text.parse().ok().and_then(crate::model::real_height)
                            }
                            (_, "DistanceMeters") => {
                                p.dist_m = text.parse().ok().and_then(crate::model::real_distance)
                            }
                            ("HeartRateBpm", "Value") => {
                                p.hr_bpm = text.parse().ok().and_then(crate::model::real_heart_rate)
                            }
                            (_, "Cadence") | (_, "RunCadence") => {
                                p.cadence = text.parse().ok().and_then(crate::model::real_cadence)
                            }
                            (_, "Watts") => {
                                p.power_w = text.parse().ok().and_then(crate::model::real_power)
                            }
                            _ => {}
                        }
                    } else if seen_activity && leaf == "Notes" && act.name.is_empty() {
                        act.name = text.to_string();
                    }
                }
                if path.pop().as_deref() == Some("Trackpoint") {
                    if let Some(mut p) = pend.point.take() {
                        p.time_ms = pend
                            .time_ms
                            .ok_or_else(|| TcxError::BadTime(String::new()))?;
                        if let (Some(la), Some(lo)) = (pend.lat, pend.lon) {
                            if !(-90.0..=90.0).contains(&la) || !(-180.0..=180.0).contains(&lo) {
                                return Err(TcxError::BadCoordinate);
                            }
                            p.pos = Some((la, lo));
                        }
                        act.points.push(p);
                    }
                }
            }
            Event::Text(t) => text_buf.push_str(&t.xml10_content()),
            Event::GeneralRef(r) => {
                if let Ok(Some(c)) = r.resolve_char_ref() {
                    text_buf.push(c);
                } else {
                    match AsRef::<str>::as_ref(&r) {
                        "amp" => text_buf.push('&'),
                        "lt" => text_buf.push('<'),
                        "gt" => text_buf.push('>'),
                        "quot" => text_buf.push('"'),
                        "apos" => text_buf.push('\''),
                        _ => {}
                    }
                }
            }
            Event::Eof => break,
            _ => {}
        }
    }
    Ok(act)
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn fmt_time(ms: i64) -> String {
    OffsetDateTime::from_unix_timestamp_nanos(i128::from(ms) * 1_000_000)
        .ok()
        .and_then(|t| t.format(&Rfc3339).ok())
        .unwrap_or_default()
}

fn sport_attr(s: Sport) -> &'static str {
    crate::sports::def(s).tcx
}

/// Writes a single-lap TCX 2 document.
pub fn write(act: &Activity) -> String {
    let start = act.points.first().map(|p| p.time_ms).unwrap_or(0);
    let total_s = act
        .points
        .last()
        .map(|p| (p.time_ms - start) as f64 / 1000.0)
        .unwrap_or(0.0);
    let dist = crate::stats::distance_m(&act.points);
    let mut s = String::new();
    s.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    s.push_str("<TrainingCenterDatabase xmlns=\"http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2\" xmlns:ns3=\"http://www.garmin.com/xmlschemas/ActivityExtension/v2\">\n<Activities>\n");
    s.push_str(&format!(
        "<Activity Sport=\"{}\"><Id>{}</Id>\n",
        sport_attr(act.sport),
        fmt_time(start)
    ));
    s.push_str(&format!(
        "<Lap StartTime=\"{}\"><TotalTimeSeconds>{total_s}</TotalTimeSeconds><DistanceMeters>{dist}</DistanceMeters><Intensity>Active</Intensity><TriggerMethod>Manual</TriggerMethod><Track>\n",
        fmt_time(start)
    ));
    for p in &act.points {
        if p.new_segment {
            s.push_str(
                "</Track><Track>
",
            );
        }
        s.push_str(&format!("<Trackpoint><Time>{}</Time>", fmt_time(p.time_ms)));
        if let Some((la, lo)) = p.pos {
            s.push_str(&format!(
                "<Position><LatitudeDegrees>{la}</LatitudeDegrees><LongitudeDegrees>{lo}</LongitudeDegrees></Position>"
            ));
        }
        if let Some(e) = p.ele_m {
            s.push_str(&format!("<AltitudeMeters>{e}</AltitudeMeters>"));
        }
        if let Some(d) = p.dist_m {
            s.push_str(&format!("<DistanceMeters>{d}</DistanceMeters>"));
        }
        if let Some(h) = p.hr_bpm {
            s.push_str(&format!("<HeartRateBpm><Value>{h}</Value></HeartRateBpm>"));
        }
        if let Some(c) = p.cadence {
            s.push_str(&format!("<Cadence>{c}</Cadence>"));
        }
        if let Some(w) = p.power_w {
            s.push_str(&format!(
                "<Extensions><ns3:TPX><ns3:Watts>{w}</ns3:Watts></ns3:TPX></Extensions>"
            ));
        }
        s.push_str("</Trackpoint>\n");
    }
    s.push_str("</Track></Lap>\n");
    if !act.name.is_empty() {
        s.push_str(&format!("<Notes>{}</Notes>\n", esc(&act.name)));
    }
    s.push_str("</Activity>\n</Activities>\n</TrainingCenterDatabase>\n");
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Activity {
        let mut pts = Vec::new();
        for i in 0..20 {
            let mut p = TrackPoint::new(1_767_254_400_000 + i * 1000, 47.0 + i as f64 * 1e-4, 8.0);
            p.ele_m = Some(400.0 + i as f64);
            p.hr_bpm = Some(120 + i as u16);
            p.cadence = Some(85);
            p.power_w = Some(200);
            p.dist_m = Some(i as f64 * 11.1);
            pts.push(p);
        }
        Activity {
            name: "Ride & <test>".into(),
            sport: Sport::Ride,
            points: pts,
        }
    }

    #[test]
    fn round_trip_preserves_everything() {
        let a = sample();
        let b = parse(&write(&a)).unwrap();
        assert_eq!(b.sport, Sport::Ride);
        assert_eq!(b.name, a.name);
        assert_eq!(b.points, a.points);
    }

    #[test]
    fn indoor_points_without_position_are_kept() {
        let mut a = sample();
        for p in &mut a.points {
            p.pos = None;
        }
        let b = parse(&write(&a)).unwrap();
        assert!(b.points.iter().all(|p| p.pos.is_none()));
        assert_eq!(b.points.len(), 20);
        assert!((crate::stats::distance_m(&b.points) - 19.0 * 11.1).abs() < 1e-6);
    }

    #[test]
    fn numbers_that_are_not_real_are_dropped_so_the_summary_stays_readable() {
        // Full review 2026-11-17: "inf", "NaN" and "1e999" parse as numbers, and one of them made
        // the climb or the distance infinite, which the Log could not read.
        let xml = write(&sample());
        let xml = xml.replacen(
            "<AltitudeMeters>400</AltitudeMeters>",
            "<AltitudeMeters>inf</AltitudeMeters>",
            1,
        );
        let xml = xml.replacen(
            "<AltitudeMeters>401</AltitudeMeters>",
            "<AltitudeMeters>NaN</AltitudeMeters>",
            1,
        );
        let xml = xml.replacen(
            "<AltitudeMeters>402</AltitudeMeters>",
            "<AltitudeMeters>-1e999</AltitudeMeters>",
            1,
        );
        let last = format!("<DistanceMeters>{}</DistanceMeters>", 19.0 * 11.1);
        assert!(xml.contains(&last), "{xml}");
        let xml = xml.replacen(&last, "<DistanceMeters>1e999</DistanceMeters>", 1);
        let a = parse(&xml).unwrap();
        assert_eq!(a.points[0].ele_m, None);
        assert_eq!(a.points[1].ele_m, None);
        assert_eq!(a.points[2].ele_m, None);
        assert_eq!(a.points[19].dist_m, None);
        let meta = crate::model::ActivityMeta {
            source: "strava".into(),
            ..Default::default()
        };
        let s = crate::summary::ActivitySummary::of_with_meta(&a, &meta);
        for v in [s.distance_m, s.elevation_gain_m, s.elevation_loss_m] {
            assert!(v.is_finite(), "{v}");
        }
        assert!(
            (s.distance_m - 18.0 * 11.1).abs() < 1e-6,
            "the last real distance from the file"
        );
        // An activity stored before the check still gives a finite climb.
        let mut old = sample();
        old.points[0].ele_m = Some(f64::INFINITY);
        old.points[1].ele_m = Some(f64::NAN);
        let (gain, loss) = crate::stats::elevation_gain_loss_m(&old.points);
        assert!(gain.is_finite() && loss.is_finite() && gain > 0.0);
    }

    #[test]
    fn rejects_bad_input() {
        let bad_lat = "<TrainingCenterDatabase><Activities><Activity Sport=\"Running\"><Lap><Track><Trackpoint><Time>2026-01-01T00:00:00Z</Time><Position><LatitudeDegrees>99</LatitudeDegrees><LongitudeDegrees>0</LongitudeDegrees></Position></Trackpoint></Track></Lap></Activity></Activities></TrainingCenterDatabase>";
        assert!(parse(bad_lat).is_err());
        let no_time = "<TrainingCenterDatabase><Activities><Activity><Lap><Track><Trackpoint></Trackpoint></Track></Lap></Activity></Activities></TrainingCenterDatabase>";
        assert!(parse(no_time).is_err());
        let _ = parse("garbage <<<");
    }
}
