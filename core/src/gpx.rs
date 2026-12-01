//! GPX 1.1 reading and writing (track points, elevation, time, HR/cadence extensions).

use crate::model::{Activity, Sport, TrackPoint};
use quick_xml::events::Event;
use quick_xml::Reader;
use time::format_description::well_known::Rfc3339;
use time::OffsetDateTime;

#[derive(Debug, thiserror::Error)]
pub enum GpxError {
    #[error("invalid XML: {0}")]
    Xml(String),
    #[error("bad coordinate on track point")]
    BadCoordinate,
    #[error("bad time value: {0}")]
    BadTime(String),
}

fn parse_time_ms(s: &str) -> Result<i64, GpxError> {
    let t =
        OffsetDateTime::parse(s.trim(), &Rfc3339).map_err(|_| GpxError::BadTime(s.to_string()))?;
    Ok((t.unix_timestamp_nanos() / 1_000_000) as i64)
}

/// Parses the track points of a GPX document. All segments are concatenated in order.
pub fn parse(input: &str) -> Result<Activity, GpxError> {
    let mut reader = Reader::from_str(input);
    let mut path: Vec<String> = Vec::new();
    let mut act = Activity {
        name: String::new(),
        sport: Sport::Other,
        points: Vec::new(),
    };
    let mut cur: Option<TrackPoint> = None;
    let mut in_trk = false;
    let mut pending_break = false;
    let mut text_buf = String::new();

    loop {
        let ev = reader
            .read_event()
            .map_err(|e| GpxError::Xml(e.to_string()))?;
        match ev {
            Event::Start(e) => {
                text_buf.clear();
                let name = e.local_name().as_ref().to_string();
                if name == "trk" || name == "rte" {
                    in_trk = true;
                }
                if name == "trkseg" {
                    pending_break = !act.points.is_empty();
                }
                if name == "trkpt" || name == "rtept" {
                    let mut lat = None;
                    let mut lon = None;
                    for a in e.attributes().flatten() {
                        let v = a.value.to_string();
                        match a.key.local_name().as_ref() {
                            "lat" => lat = v.parse::<f64>().ok(),
                            "lon" => lon = v.parse::<f64>().ok(),
                            _ => {}
                        }
                    }
                    match (lat, lon) {
                        (Some(a), Some(b))
                            if (-90.0..=90.0).contains(&a) && (-180.0..=180.0).contains(&b) =>
                        {
                            let mut tp = TrackPoint::new(0, a, b);
                            tp.new_segment = std::mem::take(&mut pending_break);
                            cur = Some(tp);
                        }
                        _ => return Err(GpxError::BadCoordinate),
                    }
                }
                path.push(name);
            }
            Event::End(_) => {
                let text = std::mem::take(&mut text_buf);
                let text = text.trim();
                let leaf = path.last().map(String::as_str).unwrap_or("");
                if !text.is_empty() {
                    if let Some(p) = cur.as_mut() {
                        match leaf {
                            "ele" => {
                                p.ele_m = text.parse().ok().and_then(crate::model::real_height)
                            }
                            "time" => p.time_ms = parse_time_ms(text)?,
                            "hr" => {
                                p.hr_bpm = text.parse().ok().and_then(crate::model::real_heart_rate)
                            }
                            "cad" => {
                                p.cadence = text.parse().ok().and_then(crate::model::real_cadence)
                            }
                            "power" | "watts" => {
                                p.power_w = text.parse().ok().and_then(crate::model::real_power)
                            }
                            _ => {}
                        }
                    } else if in_trk && act.points.is_empty() {
                        match leaf {
                            "name" if act.name.is_empty() => act.name = text.to_string(),
                            "type" => act.sport = Sport::from_type_str(text),
                            _ => {}
                        }
                    }
                }
                if let Some(name) = path.pop() {
                    if name == "trkpt" || name == "rtept" {
                        if let Some(p) = cur.take() {
                            act.points.push(p);
                        }
                    }
                    if name == "trk" || name == "rte" {
                        in_trk = false;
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

/// Writes GPX 1.1 with the Garmin TrackPointExtension v1 for HR and cadence.
pub fn write(act: &Activity) -> String {
    let mut s = String::new();
    s.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    s.push_str("<gpx version=\"1.1\" creator=\"Waypoint\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">\n");
    s.push_str(&format!(
        "<trk><name>{}</name><type>{}</type><trkseg>\n",
        esc(&act.name),
        act.sport.as_str()
    ));
    for p in &act.points {
        // GPX needs a position; indoor samples without one cannot be represented.
        let Some((lat, lon)) = p.pos else { continue };
        if p.new_segment {
            s.push_str(
                "</trkseg><trkseg>
",
            );
        }
        s.push_str(&format!("<trkpt lat=\"{lat}\" lon=\"{lon}\">"));
        if let Some(e) = p.ele_m {
            s.push_str(&format!("<ele>{e}</ele>"));
        }
        s.push_str(&format!("<time>{}</time>", fmt_time(p.time_ms)));
        if p.hr_bpm.is_some() || p.cadence.is_some() {
            s.push_str("<extensions><gpxtpx:TrackPointExtension>");
            if let Some(h) = p.hr_bpm {
                s.push_str(&format!("<gpxtpx:hr>{h}</gpxtpx:hr>"));
            }
            if let Some(c) = p.cadence {
                s.push_str(&format!("<gpxtpx:cad>{c}</gpxtpx:cad>"));
            }
            s.push_str("</gpxtpx:TrackPointExtension></extensions>");
        }
        s.push_str("</trkpt>\n");
    }
    s.push_str("</trkseg></trk>\n</gpx>\n");
    s
}
