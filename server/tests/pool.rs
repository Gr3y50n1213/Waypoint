//! The core's records of the storage pool (ADR 0035): who may hold parts, which copies of the
//! server are kept and which leave, what a copy made by the core holds, and that after a restore no
//! orders go out until the operator says so.

mod common;
use axum::http::StatusCode;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::json;
use waypoint_core::crypto::SecretKey;
use waypoint_core::identity::Identity;
use waypoint_server::pool::store::{self, Asked};
use waypoint_server::pool::{part, work};

const NOW: i64 = 1_800_000_000_000;
const DAY: i64 = 86_400_000;
/// The id of the backup key the records in these tests were locked with, and of an earlier one.
const KEY: &str = "present key";
const EARLIER: &str = "earlier key";

fn node(seed: u8) -> Identity {
    Identity::from_seed(&[seed; 32])
}

fn id_of(n: &Identity) -> Vec<u8> {
    n.public().fingerprint().to_vec()
}

/// A node that asked and was approved.
fn approved(s: &Server, seed: u8) -> Vec<u8> {
    let n = node(seed);
    s.state.with_db(|db| {
        assert_eq!(
            store::ask(
                db,
                n.public().as_bytes(),
                &format!("operator {seed}"),
                50 << 30,
                NOW
            )
            .unwrap(),
            Asked::Pending
        );
        assert!(store::approve(db, &id_of(&n), None, NOW).unwrap());
    });
    id_of(&n)
}

/// When copy number `n` was made: a day apart, the newest number the newest copy.
fn made(n: i64) -> i64 {
    NOW - (10 - n) * DAY
}

fn day(n: i64) -> String {
    format!("{:013}-{n:016x}", made(n))
}

/// Records copy number `n`, locked with `key`; held by `node` when `complete`, else only placing.
fn copy(s: &Server, n: i64, key: &str, node: &[u8], complete: bool) {
    s.state.with_db(|db| {
        store::add_backup(db, &day(n), key, 1, 100, made(n)).unwrap();
        let piece = format!("p{n}");
        assert!(store::add_copy(db, &day(n), 0, &piece, node, NOW).unwrap());
        if complete {
            assert!(store::copy_checked(db, &piece, node, NOW).unwrap());
        }
    });
}

fn names(s: &Server) -> Vec<String> {
    let all = s.state.with_db(|db| store::backups(db).unwrap());
    all.into_iter().map(|b| b.name).collect()
}

/// One round of placing at `NOW`, with the present key, the server having been up for a while.
fn round(s: &Server) {
    s.state
        .with_db(|db| work::plan(db, &s.dir, KEY, NOW, true).unwrap());
}

fn key_bytes(key: &str) -> [u8; 32] {
    let bytes: Vec<u8> = (0..32)
        .map(|i| u8::from_str_radix(&key[2 * i..2 * i + 2], 16).unwrap())
        .collect();
    bytes.try_into().unwrap()
}

fn drops(s: &Server, node: &[u8]) -> Vec<String> {
    s.state
        .with_db(|db| store::drops_for(db, &s.dir, node, 100).unwrap())
}

#[tokio::test]
async fn a_node_holds_nothing_until_approved_and_a_block_takes_its_parts_away() {
    let s = Server::new("pool-nodes");
    let n = node(1);
    s.state.with_db(|db| {
        let ask = |offer| store::ask(db, n.public().as_bytes(), "someone", offer, NOW).unwrap();
        assert!(matches!(ask(1 << 20), Asked::Refused(_)), "too little room");
        assert!(matches!(
            store::ask(db, b"junk", "someone", 50 << 30, NOW).unwrap(),
            Asked::Refused(_)
        ));
        assert!(matches!(
            store::ask(db, n.public().as_bytes(), "  ", 50 << 30, NOW).unwrap(),
            Asked::Refused(_)
        ));
        assert_eq!(ask(50 << 30), Asked::Pending);
        assert_eq!(ask(60 << 30), Asked::Pending, "asking again never decides");
        store::add_backup(db, &day(1), KEY, 2, 100, NOW).unwrap();
        let add = |name: &str, part, piece: &str| {
            store::add_copy(db, name, part, piece, &id_of(&n), NOW).unwrap()
        };
        assert!(!add(&day(1), 0, "p1"), "not approved yet");
        assert!(!store::approve(db, &[0; 32], None, NOW).unwrap());
        assert!(store::approve(db, &id_of(&n), None, NOW).unwrap());
        assert_eq!(ask(50 << 30), Asked::Approved);
        assert!(add(&day(1), 0, "p1"));
        assert!(!add(&day(1), 0, "p2"), "one copy of a part per node");
        assert!(!add(&day(1), 2, "p3"), "no such part");
        assert!(!add(&day(9), 0, "p4"), "no such copy of the server");
        assert_eq!(store::nodes(db).unwrap()[0].copies, 1);
        assert!(store::block(db, &id_of(&n), NOW).unwrap());
        assert_eq!(ask(50 << 30), Asked::Blocked, "blocked stays blocked");
        assert_eq!(store::nodes(db).unwrap()[0].copies, 0);
        assert!(!add(&day(1), 1, "p5"), "a blocked node gets nothing");
    });
    assert_eq!(drops(&s, &id_of(&n)), ["p1"]);
}

#[tokio::test]
async fn a_lost_copy_stops_counting_and_is_ordered_away() {
    let s = Server::new("pool-lost");
    let a = approved(&s, 1);
    let b = approved(&s, 2);
    s.state.with_db(|db| {
        store::add_backup(db, &day(1), KEY, 1, 100, NOW).unwrap();
        assert!(store::add_copy(db, &day(1), 0, "p1", &a, NOW).unwrap());
        assert!(!store::backups(db).unwrap()[0].complete());
        assert!(
            !store::copy_checked(db, "p1", &b, NOW).unwrap(),
            "not its own"
        );
        assert!(store::copy_checked(db, "p1", &a, NOW).unwrap());
        assert!(store::backups(db).unwrap()[0].complete());
        assert!(store::lose_copy(db, "p1", NOW).unwrap());
        assert!(!store::lose_copy(db, "p1", NOW).unwrap());
        assert!(!store::copy_checked(db, "p1", &a, NOW).unwrap());
        assert!(!store::backups(db).unwrap()[0].complete());
        assert!(!store::dropped(db, &b, "p1").unwrap(), "only its own order");
        assert!(store::dropped(db, &a, "p1").unwrap());
    });
    assert!(drops(&s, &a).is_empty());
}

#[tokio::test]
async fn the_newest_three_complete_copies_are_kept_and_the_rest_leave() {
    let s = Server::new("pool-keep");
    let a = approved(&s, 1);
    // Oldest to newest: complete, complete, complete, not, complete, not.
    for (n, complete) in (1..).zip([true, true, true, false, true, false]) {
        copy(&s, n, KEY, &a, complete);
    }
    round(&s);
    // The newest is still being placed; 5, 3 and 2 are the newest complete ones.
    assert_eq!(names(&s), [day(6), day(5), day(3), day(2)]);
    let mut gone = drops(&s, &a);
    gone.sort();
    assert_eq!(gone, ["p1", "p4"]);
}

#[tokio::test]
async fn whatever_the_clock_does_the_copy_made_last_is_the_newest() {
    let key = waypoint_server::offsite::new_key().unwrap();
    let with = key.clone();
    let s = Server::with("pool-clock", move |mut c| {
        c.pool = true;
        c.offsite_key = Some(with);
        c
    });
    let a = approved(&s, 1);
    let make = |at: i64| work::make_copy(&s.state, at as u64).unwrap();
    let first = make(NOW).unwrap();
    // The clock jumps a year ahead, and is put right again.
    let ahead = make(NOW + 400 * DAY).unwrap();
    let corrected = make(NOW + 60_000).expect("the year-ahead copy does not stand in for today's");
    assert_eq!(make(NOW + 120_000), None, "one a day");
    // Real time reaches the date of the wrong one: that day still gets a copy of its own.
    let later = make(NOW + 400 * DAY).unwrap();
    // The clock goes back a month: one copy, not one every round.
    let back = make(NOW - 30 * DAY).unwrap();
    assert_eq!(make(NOW - 30 * DAY + 60_000), None);
    let made = [first, ahead, corrected, later, back.clone()];
    assert!(
        made.windows(2).all(|w| w[0] < w[1]),
        "in the order made: {made:?}"
    );

    s.state.with_db(|db| {
        for (i, name) in made.iter().enumerate() {
            let parts = store::backups(db).unwrap();
            let parts = parts.iter().find(|b| b.name == *name).unwrap().parts;
            for part in 0..parts {
                let piece = format!("c{i}-{part}");
                assert!(store::add_copy(db, name, part, &piece, &a, NOW).unwrap());
                assert!(store::copy_checked(db, &piece, &a, NOW).unwrap());
            }
        }
    });
    let id = work::key_id(&key_bytes(&key));
    s.state
        .with_db(|db| work::plan(db, &s.dir, &id, NOW, true).unwrap());
    let mut kept = made[2..].to_vec();
    kept.reverse();
    assert_eq!(names(&s), kept, "the three made last");
    let health = s.state.with_db(|db| work::health(db, Some(&id)).unwrap());
    assert_eq!(
        (health.complete, health.newest_complete),
        (3, Some(NOW - 30 * DAY)),
        "the doctor says when the newest was made, which here is not recent"
    );
}

#[tokio::test]
async fn nothing_is_given_up_until_the_server_has_been_up_a_while() {
    let s = Server::new("pool-settle");
    let a = approved(&s, 1);
    copy(&s, 10, KEY, &a, true);
    // The server was off for more than a week: the node looks silent, but nobody was listening.
    let later = NOW + 8 * DAY;
    let plan = |settled| {
        s.state
            .with_db(|db| work::plan(db, &s.dir, KEY, later, settled).unwrap());
        s.state.with_db(|db| store::backups(db).unwrap()[0].held)
    };
    assert_eq!(plan(false), 1);
    assert!(drops(&s, &a).is_empty(), "nothing is ordered away");
    assert_eq!(plan(true), 0, "an hour on and still silent, it is given up");
    assert_eq!(drops(&s, &a).len(), 1);
}

#[tokio::test]
async fn copies_locked_with_an_earlier_key_stay_until_the_new_key_has_a_whole_one() {
    let s = Server::new("pool-new-key");
    let a = approved(&s, 1);
    for n in 1..=3 {
        copy(&s, n, EARLIER, &a, true);
    }
    copy(&s, 4, KEY, &a, false);
    round(&s);
    assert_eq!(names(&s), [day(4), day(3), day(2), day(1)]);
    s.state.with_db(|db| {
        assert_eq!(
            work::health(db, Some(KEY)).unwrap().complete,
            0,
            "an earlier key's copies are not counted"
        );
        assert!(store::copy_checked(db, "p4", &a, NOW).unwrap());
    });
    round(&s);
    assert_eq!(names(&s), [day(4)]);
    assert_eq!(drops(&s, &a).len(), 3);
}

#[tokio::test]
async fn folders_no_record_names_are_removed() {
    let s = Server::new("pool-sweep");
    let pool = s.dir.join(work::DIR);
    let a = approved(&s, 1);
    copy(&s, 2, KEY, &a, true);
    for name in [day(1), day(2), "something else".to_string()] {
        std::fs::create_dir_all(pool.join(name)).unwrap();
    }
    round(&s);
    assert!(!pool.join(day(1)).exists());
    assert!(pool.join(day(2)).exists());
    assert!(
        pool.join("something else").exists(),
        "only copies' folders are touched"
    );
}

#[tokio::test]
async fn a_copy_that_fails_leaves_nothing_and_is_not_recorded() {
    let key = waypoint_server::offsite::new_key().unwrap();
    let s = Server::with("pool-fail", move |mut c| {
        c.pool = true;
        c.offsite_key = Some(key);
        c
    });
    // Something that is not a folder where the backup is to be made.
    std::fs::create_dir_all(s.dir.join(work::DIR)).unwrap();
    std::fs::write(s.dir.join(work::DIR).join("staging"), b"in the way").unwrap();
    assert!(work::make_copy(&s.state, NOW as u64).is_err());
    assert!(names(&s).is_empty());
    let folders = std::fs::read_dir(s.dir.join(work::DIR))
        .unwrap()
        .filter(|e| e.as_ref().unwrap().path().is_dir())
        .count();
    assert_eq!(folders, 0);
}

#[tokio::test]
async fn a_copy_the_core_makes_is_the_whole_server_and_nothing_in_it_can_be_read() {
    let key = waypoint_server::offsite::new_key().unwrap();
    let with = key.clone();
    let s = Server::with("pool-copy", move |mut c| {
        c.pool = true;
        c.offsite_key = Some(with);
        c
    });
    let pat = s.person("patricia").await;
    let (st, r) = s
        .put(
            &pat,
            "/v1/blobs/0123456789abcdef0123456789abcdef",
            json!({"kind": "activity", "wrapped_key": B64.encode(b"key"), "data": B64.encode(b"a-run-in-the-park"), "base_seq": 0}),
        )
        .await;
    assert_eq!(st, StatusCode::OK, "{r}");

    let bytes = key_bytes(&key);
    // Neither a copy locked with another key today nor one dated next week stands in for it.
    s.state.with_db(|db| {
        store::add_backup(db, &day(10), EARLIER, 1, 100, NOW).unwrap();
        store::add_backup(db, &day(17), &work::key_id(&bytes), 1, 100, made(17)).unwrap();
    });

    let name = work::make_copy(&s.state, NOW as u64).unwrap().unwrap();
    // It sorts after the one dated next week, which was made before it.
    assert_eq!(part::order_of(&name), Some(made(17) + 1));
    assert_eq!(
        work::make_copy(&s.state, NOW as u64).unwrap(),
        None,
        "one a day"
    );
    assert!(
        !s.dir.join(work::DIR).join("staging").exists(),
        "no unlocked copy left behind"
    );
    let recorded = s.state.with_db(|db| {
        let all = store::backups(db).unwrap();
        all.into_iter().find(|b| b.name == name).unwrap()
    });
    assert_eq!(recorded.key_id, work::key_id(&bytes));
    let parts = recorded.parts;
    assert!(parts >= 1);
    let mut packed = Vec::new();
    for i in 0..parts {
        let piece = std::fs::read(work::part_path(&s.dir, &name, i)).unwrap();
        for secret in [&b"patricia"[..], b"a-run-in-the-park", b"SQLite format"] {
            assert!(!piece.windows(secret.len()).any(|w| w == secret), "locked");
        }
        let (label, plain) = part::unlock(&SecretKey::from_bytes(bytes), &piece).unwrap();
        assert_eq!(
            (label.part, label.parts, label.name),
            (i, parts, name.clone())
        );
        packed.extend(plain);
    }
    let out = s.dir.join("opened");
    let mut files = waypoint_server::offsite::unpack(&packed, &out).unwrap();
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
    waypoint_server::ops::verify_backup(&out).unwrap();
}

#[tokio::test]
async fn what_the_project_approves_is_what_it_saw_and_an_operator_name_cannot_be_disguised() {
    let s = Server::new("pool-names");
    let n = node(1);
    s.state.with_db(|db| {
        let ask = |name: &str, offer: u64| {
            store::ask(db, n.public().as_bytes(), name, offer, NOW).unwrap()
        };
        for bad in ["some\u{200b}one", "---", "a\nb", &"x".repeat(81)] {
            assert!(matches!(ask(bad, 50 << 30), Asked::Refused(_)), "{bad:?}");
        }
        assert_eq!(ask("Pat's house", 50 << 30), Asked::Pending);
        assert_eq!(ask("the project", 900 << 30), Asked::Pending);
        let seen = store::nodes(db).unwrap().remove(0);
        assert_eq!(
            (seen.operator.as_str(), seen.offered),
            ("Pat's house", 50 << 30)
        );
        assert!(!store::approve(db, &id_of(&n), Some("\u{200b}"), NOW).unwrap());
        assert_eq!(store::nodes(db).unwrap()[0].state, "pending");
        assert!(store::approve(db, &id_of(&n), Some(" Pat "), NOW).unwrap());
        assert_eq!(store::nodes(db).unwrap()[0].operator, "Pat");
        assert_eq!(
            store::operator_key("P a-t."),
            store::operator_key("pat"),
            "one operator, however it is written"
        );
    });
}

#[tokio::test]
async fn waiting_nodes_expire_and_only_a_node_not_approved_can_be_forgotten() {
    let s = Server::new("pool-forget");
    let a = approved(&s, 1);
    s.state.with_db(|db| {
        let ask = |seed: u8| {
            let n = node(seed);
            store::ask(db, n.public().as_bytes(), "someone", 50 << 30, NOW).unwrap();
            id_of(&n)
        };
        let waiting = ask(2);
        assert!(!store::forget(db, &a).unwrap(), "block it first");
        assert!(store::forget(db, &waiting).unwrap());
        assert!(!store::forget(db, &waiting).unwrap());
        assert!(store::block(db, &a, NOW).unwrap());
        assert!(store::forget(db, &a).unwrap());
        assert!(store::nodes(db).unwrap().is_empty());
        ask(3);
        store::tidy(db, NOW + 6 * 24 * 3_600_000).unwrap();
        assert_eq!(store::nodes(db).unwrap().len(), 1);
        store::tidy(db, NOW + 8 * 24 * 3_600_000).unwrap();
        assert!(store::nodes(db).unwrap().is_empty());
    });
}

#[tokio::test]
async fn a_restore_gives_no_orders_until_the_operator_resumes() {
    let s = Server::new("pool-recovery");
    let a = approved(&s, 1);
    s.state.with_db(|db| {
        store::add_backup(db, &day(1), KEY, 1, 100, NOW).unwrap();
        assert!(store::add_copy(db, &day(1), 0, "p1", &a, NOW).unwrap());
        store::remove_backup(db, &day(1), NOW).unwrap();
    });
    assert_eq!(drops(&s, &a).len(), 1);

    let backup = s.dir.join("backup");
    let config = waypoint_server::Config::for_tests(s.dir.clone());
    waypoint_server::ops::backup(&config, &backup).unwrap();
    let restored = s.dir.join("restored");
    let config = waypoint_server::Config::for_tests(restored.clone());
    waypoint_server::ops::restore(&config, &backup).unwrap();
    assert!(store::in_recovery(&restored));

    store::start_recovery(&s.dir).unwrap();
    assert!(
        drops(&s, &a).is_empty(),
        "nothing is ordered away during recovery"
    );
    store::end_recovery(&s.dir).unwrap();
    store::end_recovery(&s.dir).unwrap();
    assert_eq!(
        drops(&s, &a).len(),
        1,
        "orders go out again, none were lost"
    );
}

/// Without the backup key the copies on the nodes cannot be opened, so it must not live only on
/// the server they are copies of.
#[tokio::test]
async fn the_doctor_says_to_keep_the_backup_key_away_from_the_server() {
    let s = Server::new("pool-key-reminder");
    let mut config = waypoint_server::Config::for_tests(s.dir.clone());
    config.offsite_key = Some(waypoint_server::offsite::new_key().unwrap());
    config.pool = true;
    let (_, text) = waypoint_server::ops::doctor(&config)
        .into_iter()
        .find(|(_, text)| text.starts_with("storage pool"))
        .expect("said while the pool is on");
    assert!(
        text.contains("written down away from this server"),
        "{text}"
    );
}

/// Switched off (after a recovery, say, where the setting was not put back) with nodes still in it,
/// nothing new is kept: the health check must not call that well.
#[tokio::test]
async fn a_pool_switched_off_with_nodes_still_in_it_is_flagged() {
    let key = waypoint_server::offsite::new_key().unwrap();
    let s = Server::new("pool-off");
    let mut config = waypoint_server::Config::for_tests(s.dir.clone());
    config.offsite_key = Some(key);
    let line = || {
        waypoint_server::ops::doctor(&config)
            .into_iter()
            .find(|(_, text)| text.starts_with("storage pool"))
    };
    assert_eq!(line(), None, "never used: nothing to say");
    // A node still waiting counts too: after a recovery from a copy made before it was approved,
    // that is what every node looks like.
    let n = node(1);
    let a = id_of(&n);
    s.state
        .with_db(|db| store::ask(db, n.public().as_bytes(), "operator 1", 50 << 30, NOW).unwrap());
    let (well, text) = line().expect("said once a node has asked");
    assert!(!well, "{text}");
    assert!(text.contains("WAYPOINT_POOL=on"), "{text}");
    s.state
        .with_db(|db| assert!(store::approve(db, &a, None, NOW).unwrap()));
    let (well, text) = line().expect("said once nodes are in it");
    assert!(!well, "{text}");
    s.state
        .with_db(|db| assert!(store::block(db, &a, NOW).unwrap()));
    let (well, text) = line().expect("a blocked node is still listed");
    assert!(well, "nothing is kept there any more: {text}");
}
