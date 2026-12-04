//! A restore must not bring back an account that was deleted after the backup was made (the
//! account deletion page says it would be deleted again).

mod common;

use axum::http::{Method, StatusCode};
use common::Server;
use std::path::{Path, PathBuf};
use waypoint_server::{deletions, ops, router, AppState, Config};

/// A folder of this test's own for its backups: a backup clears half-made folders beside its
/// destination, so tests must not share that place.
fn backups(tag: &str) -> PathBuf {
    let p = std::env::temp_dir().join(format!("waypoint-del-{}-{tag}", std::process::id()));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

/// Loses what a backup holds, as a damaged disk would, leaving the rest of the data folder.
fn lose_database_and_secrets(data: &Path) {
    for name in [
        ops::DB_FILE,
        "waypoint.db-wal",
        "waypoint.db-shm",
        ops::SECRET_FILE,
        ops::SERVER_KEY_FILE,
        ops::NAME_KEY_FILE,
    ] {
        let p = data.join(name);
        if p.exists() {
            std::fs::remove_file(p).unwrap();
        }
    }
}

fn start(dir: PathBuf) -> Server {
    let state = AppState::open(Config::for_tests(dir.clone())).expect("open");
    Server {
        app: router(state.clone()),
        dir,
        state,
    }
}

/// Stops a server and keeps its data folder (dropping a test server as it is would delete it).
fn stop(mut s: Server) -> PathBuf {
    let nowhere = std::env::temp_dir().join(format!("waypoint-nowhere-{}", std::process::id()));
    std::mem::replace(&mut s.dir, nowhere)
}

async fn signed_in(s: &Server, token: &str) -> StatusCode {
    s.call(Method::GET, "/v1/me", None, Some(token)).await.0
}

/// Whether the account is on the server. (A restore ends every sign-in, so a token would not say.)
fn has_account(s: &Server, account_id: &str) -> bool {
    s.state.with_db(|db| {
        db.conn()
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM accounts WHERE account_id = ?1)",
                [account_id],
                |r| r.get(0),
            )
            .unwrap()
    })
}

#[tokio::test]
async fn a_restore_deletes_again_what_was_deleted_since_the_backup() {
    let s = Server::new("del-data");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cfg = Config::for_tests(s.dir.clone());
    let day = backups("data").join("2026-01-01");
    ops::backup(&cfg, &day).unwrap();
    assert_eq!(s.delete(&ana, "/v1/me").await.0, StatusCode::NO_CONTENT);

    let dir = stop(s);
    assert!(dir.join(ops::DB_FILE).is_file());
    lose_database_and_secrets(&dir);
    ops::restore(&cfg, &day).unwrap();

    let s = start(dir);
    assert!(!has_account(&s, &ana.id), "deleted again");
    assert!(has_account(&s, &ben.id));
    assert_eq!(signed_in(&s, &ben.token).await, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn the_backups_know_of_later_deletions_when_the_whole_data_folder_is_lost() {
    let s = Server::new("del-lost");
    let ana = s.person("ana").await;
    let ben = s.person("ben").await;
    let cfg = Config::for_tests(s.dir.clone());
    let folder = backups("lost");
    let day = folder.join("2026-01-01");
    ops::backup(&cfg, &day).unwrap();
    assert_eq!(s.delete(&ana, "/v1/me").await.0, StatusCode::NO_CONTENT);
    assert_eq!(deletions::spread(&cfg, &folder).unwrap(), 1);
    assert_eq!(
        deletions::spread(&cfg, &folder).unwrap(),
        0,
        "nothing new to say"
    );

    let dir = stop(s);
    std::fs::remove_dir_all(&dir).unwrap();
    ops::restore(&cfg, &day).unwrap();

    let s = start(dir.clone());
    assert!(!has_account(&s, &ana.id), "deleted again");
    assert!(has_account(&s, &ben.id));
    assert_eq!(signed_in(&s, &ben.token).await, StatusCode::UNAUTHORIZED);
    // Her name is free again, as after any deletion, and a second start changes nothing.
    let again = s.person("ana").await;
    let s = start(stop(s));
    assert_eq!(signed_in(&s, &again.token).await, StatusCode::OK);
}

#[tokio::test]
async fn a_backup_taken_after_the_deletion_carries_the_list_and_nothing_else_about_the_account() {
    let s = Server::new("del-carry");
    let ana = s.person("ana").await;
    let cfg = Config::for_tests(s.dir.clone());
    assert_eq!(s.delete(&ana, "/v1/me").await.0, StatusCode::NO_CONTENT);
    let day = backups("carry").join("2026-01-02");
    ops::backup(&cfg, &day).unwrap();
    let list = std::fs::read_to_string(day.join(deletions::FILE)).unwrap();
    let words: Vec<&str> = list.split_whitespace().collect();
    assert_eq!(words.len(), 2, "a time and a number: {list:?}");
    assert_eq!(words[1], ana.id);
}
