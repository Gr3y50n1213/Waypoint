//! Off-site backup copies (offsite.rs) against a stand-in for S3-compatible storage on this
//! computer: a copy is locked before it leaves, old copies are removed, and a fetched copy opens
//! only with the backup key.

use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::routing::get;
use axum::Router;
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use waypoint_server::offsite::{new_key, Offsite};
use waypoint_server::Config;

type Store = Arc<Mutex<BTreeMap<String, Vec<u8>>>>;

async fn storage() -> (String, Store) {
    let store: Store = Arc::default();
    let list = |State(s): State<Store>| async move {
        let items: String = s
                    .lock()
                    .unwrap()
                    .iter()
                    .map(|(k, v)| {
                        format!(
                            "<Contents><Key>{k}</Key><LastModified>2026-11-07T00:00:00.000Z</LastModified><ETag>&quot;x&quot;</ETag><Size>{}</Size><StorageClass>STANDARD</StorageClass></Contents>",
                            v.len()
                        )
                    })
                    .collect();
        format!(
                    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Name>b</Name><Prefix>waypoint-backup-</Prefix><KeyCount>1</KeyCount><MaxKeys>1000</MaxKeys><IsTruncated>false</IsTruncated>{items}</ListBucketResult>"
                )
    };
    // Listing a bucket is asked for with and without the closing slash.
    let app = Router::new()
        .route("/{bucket}", get(list))
        .route("/{bucket}/", get(list))
        .route(
            "/{bucket}/{key}",
            get(|State(s): State<Store>, Path((_, k)): Path<(String, String)>| async move {
                match s.lock().unwrap().get(&k) {
                    Some(v) => (StatusCode::OK, v.clone()),
                    None => (StatusCode::NOT_FOUND, Vec::new()),
                }
            })
            .put(|State(s): State<Store>, Path((_, k)): Path<(String, String)>, body: Bytes| async move {
                s.lock().unwrap().insert(k, body.to_vec());
                StatusCode::OK
            })
            .delete(|State(s): State<Store>, Path((_, k)): Path<(String, String)>| async move {
                s.lock().unwrap().remove(&k);
                StatusCode::NO_CONTENT
            }),
        )
        .with_state(store.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (format!("http://{addr}"), store)
}

fn config(endpoint: &str, key: &str) -> Config {
    let mut c = Config::for_tests(std::env::temp_dir().join("waypoint-offsite-unused"));
    c.offsite_endpoint = Some(endpoint.to_string());
    c.offsite_bucket = Some("waypoint-backups".into());
    c.offsite_access_key = Some("access".into());
    c.offsite_secret_key = Some("secret".into());
    c.offsite_key = Some(key.to_string());
    c
}

#[tokio::test]
async fn a_copy_leaves_locked_old_ones_go_and_it_opens_only_with_the_key() {
    let (endpoint, store) = storage().await;
    let key = new_key().unwrap();
    let off = Offsite::from_config(&config(&endpoint, &key))
        .unwrap()
        .expect("set up");
    // A copy older than the keep time, already there.
    store
        .lock()
        .unwrap()
        .insert("waypoint-backup-2000-01-01.wpbk".into(), b"old".to_vec());

    let dir = std::env::temp_dir().join(format!("waypoint-offsite-it-{}", std::process::id()));
    let today = {
        let d = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_secs()
            / 86_400;
        // A day number back to a date, the same way the server writes folder names.
        let z = d as i64 + 719_468;
        let era = z.div_euclid(146_097);
        let doe = z.rem_euclid(146_097);
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let day = doy - (153 * mp + 2) / 5 + 1;
        let month = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = yoe + era * 400 + i64::from(month <= 2);
        format!("{year:04}-{month:02}-{day:02}")
    };
    let folder = dir.join(&today);
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder).unwrap();
    // A folder that is not a whole backup is never sent (review 2026-11-17).
    assert!(
        off.send(&folder).await.is_err(),
        "an empty folder is refused"
    );
    std::fs::write(
        folder.join("waypoint.db"),
        b"usernames and who follows whom",
    )
    .unwrap();
    std::fs::write(folder.join("opaque-setup.bin"), b"secret").unwrap();
    // A real backup holds all three secrets (ops::verify_backup).
    std::fs::write(folder.join("server-identity.bin"), b"node key").unwrap();
    std::fs::write(folder.join("name-key.bin"), b"name key").unwrap();
    assert!(
        off.send(&folder).await.is_err(),
        "a damaged database is refused"
    );
    std::fs::remove_file(folder.join("waypoint.db")).unwrap();
    {
        let db = rusqlite::Connection::open(folder.join("waypoint.db")).unwrap();
        db.execute_batch(
            "CREATE TABLE t (v TEXT); INSERT INTO t VALUES ('usernames and who follows whom');",
        )
        .unwrap();
    }
    let db_bytes = std::fs::read(folder.join("waypoint.db")).unwrap();
    assert!(
        store.lock().unwrap().len() == 1,
        "nothing was sent by the refusals"
    );

    let (name, removed) = off.send(&folder).await.unwrap();
    assert_eq!(name, format!("waypoint-backup-{today}.wpbk"));
    assert_eq!(removed, 1, "the copy from 2000 is past the keep time");
    let kept = store.lock().unwrap().get(&name).cloned().unwrap();
    assert!(
        !kept.windows(9).any(|w| w == b"usernames"),
        "the storage holds nothing readable"
    );
    assert_eq!(off.list().await.unwrap(), std::slice::from_ref(&name));

    let back = dir.join("restored");
    let files = off.fetch(&name, &back).await.unwrap();
    let mut files = files;
    files.sort();
    assert_eq!(
        files,
        [
            "name-key.bin",
            "opaque-setup.bin",
            "server-identity.bin",
            "waypoint.db"
        ]
    );
    assert_eq!(std::fs::read(back.join("waypoint.db")).unwrap(), db_bytes);

    // With another key the same copy does not open.
    let other = Offsite::from_config(&config(&endpoint, &new_key().unwrap()))
        .unwrap()
        .unwrap();
    assert!(other.fetch(&name, &dir.join("nope")).await.is_err());
    assert!(
        off.fetch("../etc/passwd", &dir.join("nope")).await.is_err(),
        "only backup names"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn off_until_every_setting_is_there() {
    let mut c = config("http://127.0.0.1:1", &new_key().unwrap());
    c.offsite_secret_key = None;
    assert!(Offsite::from_config(&c).unwrap().is_none());
    let mut bad = config("http://127.0.0.1:1", "too short");
    assert!(Offsite::from_config(&bad).is_err());
    bad.offsite_key = Some("z".repeat(64));
    assert!(Offsite::from_config(&bad).is_err());
}

#[tokio::test]
async fn a_storage_that_does_not_answer_is_said_without_the_signed_address() {
    // Nothing listens on port 1, so every request fails before an answer. What is said goes into
    // the server's logs, and a signed address works as a password for ten minutes.
    let off = Offsite::from_config(&config("http://127.0.0.1:1", &new_key().unwrap()))
        .unwrap()
        .unwrap();
    let listed = off.list().await.unwrap_err();
    let back = std::env::temp_dir().join("waypoint-offsite-unanswered");
    let fetched = off
        .fetch("waypoint-backup-2026-01-01.wpbk", &back)
        .await
        .unwrap_err();
    for said in [listed, fetched] {
        for part in ["X-Amz", "127.0.0.1", "waypoint-backups"] {
            assert!(!said.contains(part), "{said}");
        }
        assert!(said.contains("did not answer"), "{said}");
    }
}
