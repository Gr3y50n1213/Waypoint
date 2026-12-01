//! PLAN.md Phase 2 acceptance: "a server operator with full database and disk access cannot
//! recover any activity content; server-stored data is indistinguishable from random without the
//! client keys" (AGENT-GUARDRAILS 6.2, the server-operator test).
//!
//! One account does what a person does (a recorded activity with a track and heart rate, notes,
//! a route, a private bio, a followers post, a recovery key), through the real bridge and the
//! real server. Then the test acts as the operator: it reads every file in the server's data
//! folder byte by byte, and every value in every column of every table of its database, and
//! checks that none of that content is there and that every sealed value looks random.
//! The phone's own files (device-*.db) share the temporary folder and are left out.

mod common;
use common::*;

use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde_json::json;
use std::path::{Path, PathBuf};
use waypoint_core::model::{Activity, ActivityMeta, Sport, TrackPoint};
use waypoint_core::route::{Route, RoutePoint, RouteSource};

const PASSWORD: &str = "Operator check pass phrase 7731";
const NAME: &str = "Riverside tempo 4417";
const NOTES: &str = "Felt strong past the old mill 5521";
const ROUTE_NAME: &str = "Mill loop route 6608";
const BIO: &str = "Trains at dawn before work 3390";
const POST: &str = "Ridge loop with Sam 8812";
const FOLLOWS: &str = "people I follow 2264";
// The simulated Paris coordinates used for every test (CLAUDE.md).
const LAT: f64 = 48.605_912_3;
const LON: f64 = 2.016_654_4;

/// Columns whose long values are public or structured by design, each with the reason. Every
/// other long value must look random. Keep this in step with docs/what-the-server-sees.md.
const NOT_SEALED: &[(&str, &str)] = &[];

#[tokio::test]
async fn an_operator_with_the_whole_database_and_disk_finds_no_content() {
    let _g = lock().await;
    let p = Phone::new("operator");
    p.sign_up("operator.check", PASSWORD).await;
    let (token, id) = p.log_in("operator.check", PASSWORD).await.unwrap();
    let recovery = p.set_recovery(&token, &id).await;
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "operator.check"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );

    // What the person keeps: an activity with a track and heart rate, its notes, a route and
    // their follow list, all backed up by the normal sync.
    let dev = Device::new(&p, "a", 1, &token, &id);
    let points: Vec<TrackPoint> = (0..120)
        .map(|i| {
            let mut t =
                TrackPoint::new(1_700_000_000_000 + i * 1000, LAT + i as f64 * 0.000_05, LON);
            t.hr_bpm = Some(150 + (i % 30) as u16);
            t.ele_m = Some(180.0 + i as f64 * 0.1);
            t
        })
        .collect();
    let act = Activity {
        name: NAME.into(),
        sport: Sport::Run,
        points,
    };
    let meta = ActivityMeta {
        notes: NOTES.into(),
        ..Default::default()
    };
    dev.store().insert_with_meta(&act, &meta).unwrap();
    dev.store()
        .insert_route(&Route {
            name: ROUTE_NAME.into(),
            sport: Sport::Run,
            source: RouteSource::Drawn,
            created_ms: 1_700_000_000_000,
            points: (0..40)
                .map(|i| RoutePoint {
                    lat: LAT + i as f64 * 0.000_1,
                    lon: LON,
                    ele_m: None,
                })
                .collect(),
        })
        .unwrap();
    dev.store()
        .set_sealed_note("follow_list", FOLLOWS.as_bytes())
        .unwrap();
    let sent = dev.sync(&p).await.unwrap();
    assert!(
        sent.uploaded >= 3,
        "activity, its details and the route went up: {sent:?}"
    );

    // A private profile's bio, sealed on the phone.
    let sealed_bio = p
        .core(
            "account_own_seal",
            json!({"account_id": id, "purpose": "profile-bio", "body": B64.encode(BIO)}),
        )
        .unwrap()["sealed"]
        .clone();
    let (s, _) = p
        .http(
            Method::PUT,
            "/v1/profile",
            json!({"display_name": "Op", "bio": "", "bio_sealed": sealed_bio, "public": false}),
            Some(&token),
        )
        .await;
    assert!(s.is_success(), "profile saved: {s}");

    // A followers post, sealed and signed on the phone.
    let scope = format!("followers/{id}");
    p.core("account_group_new", json!({"scope": scope, "epoch": 1}))
        .unwrap();
    let keys = p
        .core("account_group_seal", json!({"scope": scope, "epoch": 1, "account_id": id, "recipients": [
            {"username": "operator.check", "account_id": id, "public": made["public"], "claim": made["claim"]}]}))
        .unwrap();
    let (s, _) = p
        .http(
            Method::POST,
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": [keys["envelopes"][0]]}),
            Some(&token),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);
    let post_id = "0123456789abcdef0123456789abcdef";
    let plain = format!(r#"{{"name":"{POST}","distance_m":9800,"lat":{LAT}}}"#);
    let post_body = p
        .core(
            "account_content_seal",
            json!({"scope": scope, "epoch": 1, "item": post_id, "body": B64.encode(&plain)}),
        )
        .unwrap()["sealed"]
        .as_str()
        .unwrap()
        .to_string();
    let signature = p
        .core("account_sign", json!({"kind": "post", "id": post_id, "post_kind": "activity", "audience": "followers", "epoch": 1, "body": post_body}))
        .unwrap()["signature"]
        .clone();
    let (s, _) = p
        .http(Method::PUT, &format!("/v1/posts/{post_id}"), json!({"kind": "activity", "audience": "followers", "epoch": 1, "body": post_body, "signature": signature}), Some(&token))
        .await;
    assert!(s.is_success(), "post accepted: {s}");

    // Now the operator's view.
    // The account's master key, as the Android layer would keep it: with it the operator could
    // open everything, so it must not be anywhere on the server, raw or as text (review C5).
    let master = p.core("account_master_export", json!({})).unwrap()["hex"]
        .as_str()
        .unwrap()
        .to_string();
    let mut secrets = Secrets::new(&recovery);
    secrets.add_key("the master key", &master);
    let files = server_files(&p.dir);
    assert!(
        files.iter().any(|f| f.ends_with("waypoint.db")),
        "the database is among the files read"
    );
    for f in &files {
        let bytes = std::fs::read(f).unwrap();
        if let Some(found) = secrets.found_in(&bytes) {
            panic!("{found} is readable in {}", f.display());
        }
    }
    let report = read_every_column(&p.dir.join("waypoint.db"), &secrets);
    for line in &report {
        println!("{line}");
    }
}

/// Everything the person put in, in the forms an operator might search for.
struct Secrets {
    needles: Vec<(String, Vec<u8>)>,
}

impl Secrets {
    fn new(recovery: &str) -> Self {
        let mut needles = Vec::new();
        let mut add = |label: &str, text: &str| {
            needles.push((label.to_string(), text.as_bytes().to_vec()));
            let utf16: Vec<u8> = text.encode_utf16().flat_map(|u| u.to_le_bytes()).collect();
            needles.push((format!("{label} (UTF-16)"), utf16));
        };
        add("the password", PASSWORD);
        add("the activity name", NAME);
        add("the activity notes", NOTES);
        add("the route name", ROUTE_NAME);
        add("the private bio", BIO);
        add("the post text", POST);
        add("the follow list", FOLLOWS);
        add("the recovery key", recovery);
        add("the recovery key", &recovery.replace('-', ""));
        add(
            "the recovery key",
            &recovery.replace('-', "").to_lowercase(),
        );
        // When the activity started (2023, unlike any time the server stamps itself; review C5).
        add("the start time", "1700000000000");
        add("the start time (seconds)", "1700000000");
        add("a latitude", "48.6059");
        add("a longitude", "2.0167");
        needles.push((
            "the start time (i64)".into(),
            1_700_000_000_000i64.to_le_bytes().to_vec(),
        ));
        // Eight-byte forms only: a four-byte one (f32, degrees times 1e7) turns up in a few
        // megabytes of random bytes about once in a hundred runs.
        for (label, v) in [("a latitude", LAT), ("a longitude", LON)] {
            needles.push((format!("{label} (f64)"), v.to_le_bytes().to_vec()));
            needles.push((format!("{label} (f64, big end)"), v.to_be_bytes().to_vec()));
        }
        Secrets { needles }
    }

    /// A key given as hex: looked for as its raw bytes and as the text.
    fn add_key(&mut self, label: &str, hex: &str) {
        let raw: Vec<u8> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        self.needles.push((label.to_string(), raw));
        self.needles
            .push((format!("{label} (hex)"), hex.as_bytes().to_vec()));
    }

    fn found_in(&self, hay: &[u8]) -> Option<&str> {
        let lower = hay.to_ascii_lowercase();
        self.needles.iter().find_map(|(label, n)| {
            let n_lower = n.to_ascii_lowercase();
            lower
                .windows(n.len())
                .any(|w| w == n_lower.as_slice())
                .then_some(label.as_str())
        })
    }
}

/// Every file the server keeps, at any depth; the phone's own database files are left out.
fn server_files(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut todo = vec![dir.to_path_buf()];
    while let Some(d) = todo.pop() {
        for e in std::fs::read_dir(&d).unwrap() {
            let path = e.unwrap().path();
            let name = path.file_name().unwrap().to_string_lossy().to_string();
            if path.is_dir() {
                todo.push(path);
            } else if !name.starts_with("device-") {
                out.push(path);
            }
        }
    }
    out.sort();
    out
}

/// Reads every value of every column of every table, as an operator with the file could.
/// Fails on any content found, and on any long value that does not look random unless its
/// column is in `NOT_SEALED`. Returns one plain line per column for the record.
fn read_every_column(db: &Path, secrets: &Secrets) -> Vec<String> {
    let conn =
        rusqlite::Connection::open_with_flags(db, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
            .unwrap();
    let mut tables: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    tables.retain(|t| !t.starts_with("sqlite_"));
    let mut report = Vec::new();
    for t in &tables {
        let mut stmt = conn.prepare(&format!("SELECT * FROM \"{t}\"")).unwrap();
        let cols: Vec<String> = stmt.column_names().map(|c| c.to_string()).collect();
        let mut rows = stmt.query([]).unwrap();
        let mut seen = vec![(0usize, 0usize, 0usize); cols.len()]; // rows with a value, longest, sealed
        while let Some(row) = rows.next().unwrap() {
            for (i, c) in cols.iter().enumerate() {
                let bytes = match row.get_ref(i).unwrap() {
                    rusqlite::types::ValueRef::Null => continue,
                    rusqlite::types::ValueRef::Integer(n) => n.to_string().into_bytes(),
                    rusqlite::types::ValueRef::Real(x) => x.to_string().into_bytes(),
                    rusqlite::types::ValueRef::Text(s) => s.to_vec(),
                    rusqlite::types::ValueRef::Blob(b) => b.to_vec(),
                };
                let column = format!("{t}.{c}");
                let decoded = decode_base64(&bytes);
                for v in std::iter::once(&bytes).chain(decoded.as_ref()) {
                    if let Some(found) = secrets.found_in(v) {
                        panic!("{found} is readable in {column}");
                    }
                }
                let value = decoded.unwrap_or(bytes);
                let s = &mut seen[i];
                s.0 += 1;
                s.1 = s.1.max(value.len());
                if value.len() >= 256 {
                    let listed = NOT_SEALED.iter().any(|(col, _)| *col == column);
                    if looks_random(&value) {
                        s.2 += 1;
                    } else {
                        assert!(
                            listed,
                            "{column} holds {} bytes that do not look random",
                            value.len()
                        );
                    }
                }
            }
        }
        for (i, c) in cols.iter().enumerate() {
            let (n, longest, sealed) = seen[i];
            if n > 0 {
                report.push(format!(
                    "{t}.{c}: {n} rows, longest {longest} bytes, {sealed} look random"
                ));
            }
        }
    }
    report
}

/// Text that is base64 or hex of at least 12 bytes, decoded (a short name hides in 16
/// characters of base64; review C5); anything else stays as it is.
fn decode_base64(v: &[u8]) -> Option<Vec<u8>> {
    if v.len() < 16 {
        return None;
    }
    let s = std::str::from_utf8(v).ok()?.trim();
    if s.len() % 2 == 0 && s.bytes().all(|b| b.is_ascii_hexdigit()) {
        return (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok())
            .collect();
    }
    B64.decode(s).ok().or_else(|| {
        base64::engine::general_purpose::URL_SAFE_NO_PAD
            .decode(s)
            .ok()
    })
}

/// Bytes whose spread over the 256 possible values is what random bytes give. Sealed data (an
/// AEAD ciphertext, a KEM ciphertext, a key) passes; text, JSON, numbers and tracks do not.
/// A chi-square test over the 256 byte values: random bytes give about 255 with a standard
/// deviation of about 23 from 256 bytes up, so the limit of 400 is six deviations away. (The
/// count of distinct values used below 1,024 bytes let float tracks of 32 points through;
/// review C5.)
fn looks_random(v: &[u8]) -> bool {
    let mut counts = [0usize; 256];
    for &b in v {
        counts[b as usize] += 1;
    }
    let expect = v.len() as f64 / 256.0;
    let chi: f64 = counts
        .iter()
        .map(|&c| (c as f64 - expect).powi(2) / expect)
        .sum();
    chi < 400.0
}

#[test]
fn the_randomness_check_passes_sealed_bytes_and_refuses_plain_ones() {
    use waypoint_core::crypto::{seal, SecretKey};
    let key = SecretKey::from_bytes([7; 32]);
    let track: Vec<u8> = (0..400)
        .flat_map(|i| (LAT + i as f64 * 0.000_05).to_le_bytes())
        .collect();
    let json = format!(
        r#"{{"name":"{NAME}","notes":"{NOTES}","points":{:?}}}"#,
        &track[..200]
    );
    // 32 points: 256 bytes, the size the old distinct-values check let through.
    let short_track = track[..256].to_vec();
    for plain in [
        track.clone(),
        short_track,
        json.into_bytes(),
        vec![0u8; 4096],
    ] {
        assert!(!looks_random(&plain), "plain bytes are refused");
        for len in [256, 600, plain.len()] {
            let sealed = seal(&key, b"operator-view", &plain[..len.min(plain.len())]).unwrap();
            assert!(looks_random(&sealed), "{} sealed bytes pass", sealed.len());
        }
    }
}
