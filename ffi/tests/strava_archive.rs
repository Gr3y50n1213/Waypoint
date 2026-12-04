//! The Strava archive (archive.rs): the index, recorded files (plain and gzipped), activities typed
//! in by hand, batches for progress, and never twice.

use serde_json::{json, Value};
use std::io::Write;
use waypoint_core::{fit, gpx, Activity, Sport, TrackPoint};
use waypoint_ffi::api::dispatch;

fn call(method: &str, args: Value) -> Value {
    serde_json::from_str(&dispatch(method, &args.to_string())).unwrap()
}
fn ok(method: &str, args: Value) -> Value {
    let r = call(method, args);
    assert!(r.get("err").is_none(), "{method} failed: {r}");
    r["ok"].clone()
}
fn err(method: &str, args: Value) -> String {
    let r = call(method, args);
    r["err"]
        .as_str()
        .unwrap_or_else(|| panic!("{method} should fail: {r}"))
        .to_string()
}

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";
// 2 November 2025, 06:31:12 UTC.
const T0: i64 = 1_762_065_072_000;

fn dir(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("waypoint-strava-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A recorded activity: a sample a second for [secs] seconds, moving north.
fn recorded(start: i64, secs: i64) -> Activity {
    Activity {
        name: "from the file".into(),
        sport: Sport::Other,
        points: (0..=secs)
            .map(|i| {
                let mut p =
                    TrackPoint::new(start + i * 1000, 47.0 + i as f64 * 3.0 / 111_195.0, 8.0);
                p.hr_bpm = Some(140);
                p
            })
            .collect(),
    }
}

fn gz(bytes: &[u8]) -> Vec<u8> {
    let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    e.write_all(bytes).unwrap();
    e.finish().unwrap()
}

fn archive(path: &std::path::Path) {
    let csv = "Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Elapsed Time,Distance,Filename\n\
        101,\"Nov 2, 2025, 6:31:12 AM\",Morning Run,Run,\"Easy, then strides\",1800,5.4,activities/101.gpx\n\
        102,\"Nov 3, 2025, 5:00:00 PM\",Commute,Ride,,1200,8.0,activities/102.fit.gz\n\
        103,\"Nov 4, 2025, 6:00:00 PM\",Leg day,Weight Training,Squats,2700,0,\n\
        104,\"Nov 5, 2025, 6:00:00 PM\",Lost,Run,,600,1.0,activities/104.gpx\n";
    let f = std::fs::File::create(path).unwrap();
    let mut z = zip::ZipWriter::new(f);
    let o = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    z.start_file("activities.csv", o).unwrap();
    z.write_all(csv.as_bytes()).unwrap();
    z.start_file("activities/101.gpx", o).unwrap();
    z.write_all(gpx::write(&recorded(T0, 1800)).as_bytes())
        .unwrap();
    z.start_file(
        "activities/102.fit.gz",
        zip::write::SimpleFileOptions::default(),
    )
    .unwrap();
    z.write_all(&gz(
        &fit::write(&recorded(T0 + 34 * 3_600_000, 1200)).unwrap()
    ))
    .unwrap();
    // 104's file is missing: counted as one that could not be read.
    z.finish().unwrap();
}

#[test]
fn an_archive_comes_in_with_names_sports_notes_and_only_once() {
    let d = dir("once");
    let zip_path = d.join("export.zip").to_string_lossy().to_string();
    archive(std::path::Path::new(&zip_path));
    let db = d.join("log.db").to_string_lossy().to_string();

    let scan = ok("archive_scan", json!({"path": zip_path}));
    assert_eq!(
        (scan["total"].as_u64(), scan["with_files"].as_u64()),
        (Some(4), Some(3))
    );

    // Two batches, as the app does for the progress bar.
    let a = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 0, "count": 2}),
    );
    assert_eq!(
        (a["added"].as_u64(), a["next"].as_u64(), a["total"].as_u64()),
        (Some(2), Some(2), Some(4))
    );
    let b = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 2, "count": 2}),
    );
    assert_eq!(
        (
            b["added"].as_u64(),
            b["failed"].as_u64(),
            b["next"].as_u64()
        ),
        (Some(1), Some(1), Some(4))
    );
    assert!(
        b["problems"][0].as_str().unwrap().starts_with("Lost:"),
        "{}",
        b["problems"]
    );

    let list = ok("store_list", json!({"db": db, "key_hex": KEY}));
    let names: Vec<(String, String, String)> = list
        .as_array()
        .unwrap()
        .iter()
        .map(|x| {
            let s = &x["summary"];
            (
                s["name"].as_str().unwrap().into(),
                s["sport"].as_str().unwrap().into(),
                s["source"].as_str().unwrap().into(),
            )
        })
        .collect();
    assert!(
        names.contains(&("Morning Run".into(), "run".into(), "Strava".into())),
        "{names:?}"
    );
    assert!(
        names.contains(&("Commute".into(), "ride".into(), "Strava".into())),
        "the gzipped FIT file"
    );
    assert!(
        names.contains(&("Leg day".into(), "strength".into(), "Strava".into())),
        "typed in on Strava"
    );
    let run = list
        .as_array()
        .unwrap()
        .iter()
        .find(|x| x["summary"]["name"] == "Morning Run")
        .unwrap();
    assert_eq!(run["summary"]["notes"], "Easy, then strides");

    // The same archive again: nothing new.
    let again = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 0, "count": 200}),
    );
    assert_eq!(
        (again["added"].as_u64(), again["already"].as_u64()),
        (Some(0), Some(3))
    );
}

#[test]
fn something_else_is_not_taken_for_an_archive() {
    let d = dir("other");
    let p = d.join("photo.zip");
    std::fs::write(&p, b"not a zip at all").unwrap();
    assert!(err("archive_scan", json!({"path": p.to_string_lossy()})).contains("not a ZIP"));
    let q = d.join("other.zip");
    let mut z = zip::ZipWriter::new(std::fs::File::create(&q).unwrap());
    z.start_file("readme.txt", zip::write::SimpleFileOptions::default())
        .unwrap();
    z.write_all(b"hello").unwrap();
    z.finish().unwrap();
    assert!(
        err("archive_scan", json!({"path": q.to_string_lossy()})).contains("not a Strava archive")
    );
}

/// A Zwift ride as Strava exports it: gzipped TCX, spaces before the XML declaration, no
/// positions, distance and power on every point.
fn strava_tcx(start: &str, secs: usize) -> String {
    let mut s = String::from("          <?xml version=\"1.0\" encoding=\"UTF-8\"?>
<TrainingCenterDatabase xmlns:ns3=\"http://www.garmin.com/xmlschemas/ActivityExtension/v2\" xmlns=\"http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2\">
 <Activities>
  <Activity Sport=\"Biking\">
   <Id>");
    s.push_str(start);
    s.push_str(
        "</Id>
   <Lap StartTime=\"",
    );
    s.push_str(start);
    s.push_str(
        "\">
    <Track>
",
    );
    let t0 =
        time::OffsetDateTime::parse(start, &time::format_description::well_known::Rfc3339).unwrap();
    for i in 0..=secs {
        let at = (t0 + time::Duration::seconds(i as i64))
            .format(&time::format_description::well_known::Rfc3339)
            .unwrap();
        s.push_str(&format!(
            "     <Trackpoint>
      <Time>{at}</Time>
      <DistanceMeters>{:.1}</DistanceMeters>
      <HeartRateBpm><Value>{}</Value></HeartRateBpm>
      <Cadence>85</Cadence>
      <Extensions><ns3:TPX><ns3:Watts>210</ns3:Watts></ns3:TPX></Extensions>
     </Trackpoint>
",
            i as f64 * 9.0,
            130 + i / 60
        ));
    }
    s.push_str(
        "    </Track>
   </Lap>
  </Activity>
 </Activities>
</TrainingCenterDatabase>
",
    );
    s
}

/// A run as Strava exports it: GPX with its numeric type and heart rate in the Garmin extension.
fn strava_gpx(start: i64, secs: i64) -> String {
    let mut s = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<gpx creator=\"StravaGPX\" version=\"1.1\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">
 <trk>
  <name>Lunch Run</name>
  <type>9</type>
  <trkseg>
");
    for i in 0..=secs {
        let at = time::OffsetDateTime::from_unix_timestamp(start / 1000 + i)
            .unwrap()
            .format(&time::format_description::well_known::Rfc3339)
            .unwrap();
        s.push_str(&format!(
            "   <trkpt lat=\"{:.7}\" lon=\"8.0000000\">
    <ele>410.2</ele>
    <time>{at}</time>
    <extensions>
     <gpxtpx:TrackPointExtension>
      <gpxtpx:hr>{}</gpxtpx:hr>
     </gpxtpx:TrackPointExtension>
    </extensions>
   </trkpt>
",
            47.0 + i as f64 * 3.0 / 111_195.0,
            150
        ));
    }
    s.push_str(
        "  </trkseg>
 </trk>
</gpx>
",
    );
    s
}

#[test]
fn strava_shaped_files_with_their_quirks_come_in() {
    let d = dir("quirks");
    let zip_path = d.join("export.zip");
    let csv = "Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Elapsed Time,Distance,Filename
        201,\"Nov 4, 2025, 12:10:00 PM\",Zwift - Watopia,Virtual Ride,,600,5.4,activities/201.tcx.gz
        202,\"Nov 5, 2025, 12:00:00 PM\",Lunch Run,Run,,900,2.4,activities/202.gpx
";
    let mut z = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
    let o = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    z.start_file("activities.csv", o).unwrap();
    z.write_all(csv.as_bytes()).unwrap();
    z.start_file(
        "activities/201.tcx.gz",
        zip::write::SimpleFileOptions::default(),
    )
    .unwrap();
    z.write_all(&gz(strava_tcx("2025-11-04T12:10:00Z", 600).as_bytes()))
        .unwrap();
    z.start_file("activities/202.gpx", o).unwrap();
    z.write_all(strava_gpx(1_762_344_000_000, 900).as_bytes())
        .unwrap();
    z.finish().unwrap();

    let db = d.join("log.db").to_string_lossy().to_string();
    let r = ok(
        "archive_import",
        json!({"path": zip_path.to_string_lossy(), "db": db, "key_hex": KEY, "from": 0, "count": 50}),
    );
    assert_eq!(
        (r["added"].as_u64(), r["failed"].as_u64()),
        (Some(2), Some(0)),
        "{}",
        r["problems"]
    );

    let list = ok("store_list", json!({"db": db, "key_hex": KEY}));
    let find = |name: &str| {
        list.as_array()
            .unwrap()
            .iter()
            .find(|x| x["summary"]["name"] == name)
            .unwrap()["summary"]
            .clone()
    };
    let ride = find("Zwift - Watopia");
    assert_eq!(ride["sport"], "ride");
    assert_eq!(
        ride["distance_source"], "device",
        "indoors: the distance the trainer measured"
    );
    assert!(
        (ride["distance_m"].as_f64().unwrap() - 5400.0).abs() < 1.0,
        "{}",
        ride["distance_m"]
    );
    assert_eq!(ride["max_hr"], 140);
    assert_eq!(ride["avg_power"].as_f64(), Some(210.0));
    let run = find("Lunch Run");
    assert_eq!(run["sport"], "run");
    assert_eq!(run["avg_hr"].as_f64(), Some(150.0));
    assert!(
        !run["track"].as_array().unwrap().is_empty(),
        "the route comes with it"
    );
}

#[test]
fn a_log_changed_between_batches_is_read_again() {
    // The log's index is kept between the batches of one import (review 2026-11-25); a log that
    // changed meanwhile is read again, so the next batch never works from a stale index.
    let d = dir("changed-between");
    let zip_path = d.join("export.zip").to_string_lossy().to_string();
    archive(std::path::Path::new(&zip_path));
    let db = d.join("log.db").to_string_lossy().to_string();
    let first = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 0, "count": 2}),
    );
    assert_eq!(first["added"].as_u64(), Some(2));
    // One of them is deleted between the batches.
    let list = ok("store_list", json!({"db": db, "key_hex": KEY}));
    let gone = list[0]["id"].as_str().unwrap().to_string();
    ok(
        "store_delete",
        json!({"db": db, "key_hex": KEY, "id": gone}),
    );
    let second = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 2, "count": 2}),
    );
    assert_eq!(
        (second["added"].as_u64(), second["failed"].as_u64()),
        (Some(1), Some(1)),
        "{second}"
    );
    // The whole archive again: the deleted one comes back once, the rest are already there.
    let again = ok(
        "archive_import",
        json!({"path": zip_path, "db": db, "key_hex": KEY, "from": 0, "count": 200}),
    );
    assert_eq!(
        (again["added"].as_u64(), again["already"].as_u64()),
        (Some(1), Some(2)),
        "{again}"
    );
}

/// An archive is a file from outside: its names are cleaned as for a single imported file, and
/// notes keep their line breaks but no control or direction-flipping characters.
#[test]
fn names_and_notes_from_an_archive_are_made_safe_to_show() {
    let d = dir("hostile");
    let zip_path = d.join("export.zip");
    let csv = "Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Elapsed Time,Distance,Filename\n\
        301,\"Nov 2, 2025, 6:31:12 AM\",\"Hill\u{202e} loop\u{7}\nagain\",Run,\"One\u{2066}\u{0}\nTwo\",1800,5.4,activities/301.gpx\n\
        302,\"Nov 4, 2025, 6:00:00 PM\",\"Leg\u{200b} day\u{1b}\",Weight Training,\"Squats\u{202e}\",2700,0,\n";
    let mut z = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
    let o = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    z.start_file("activities.csv", o).unwrap();
    z.write_all(csv.as_bytes()).unwrap();
    z.start_file("activities/301.gpx", o).unwrap();
    z.write_all(gpx::write(&recorded(T0, 1800)).as_bytes())
        .unwrap();
    z.finish().unwrap();

    let db = d.join("log.db").to_string_lossy().to_string();
    let r = ok(
        "archive_import",
        json!({"path": zip_path.to_string_lossy(), "db": db, "key_hex": KEY, "from": 0, "count": 50}),
    );
    assert_eq!(
        (r["added"].as_u64(), r["failed"].as_u64()),
        (Some(2), Some(0)),
        "{}",
        r["problems"]
    );
    let list = ok("store_list", json!({"db": db, "key_hex": KEY}));
    let mut seen: Vec<(String, String)> = list
        .as_array()
        .unwrap()
        .iter()
        .map(|x| {
            let got = ok(
                "store_get",
                json!({"db": db, "key_hex": KEY, "id": x["id"]}),
            );
            (
                x["summary"]["name"].as_str().unwrap().to_string(),
                got["notes"].as_str().unwrap().to_string(),
            )
        })
        .collect();
    seen.sort();
    assert_eq!(
        seen,
        vec![
            ("Hill loop again".to_string(), "One\nTwo".to_string()),
            ("Leg day".to_string(), "Squats".to_string()),
        ]
    );
}
