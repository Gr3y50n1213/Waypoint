//! The server audit of 2026-12-01: a test or more for each finding, each failing without its
//! fix. M1 is in passkeys.rs, and the large upload passed on by a copy in cluster.rs. One long
//! file on purpose: each test file is linked on its own, which is slow on the build PC.

mod common;

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use common::*;
use http_body_util::BodyExt;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::task::Poll;
use std::time::Duration;
use tower::ServiceExt;
use waypoint_core::account::client;
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::identity::Identity;
use waypoint_core::signed;

// Simulated lines (Paris): about 1 km and about 200 m long.
const LONG: [[f64; 2]; 2] = [[48.605_9, 2.016_7], [48.614_9, 2.016_7]];
const SHORT: [[f64; 2]; 2] = [[48.605_9, 2.016_7], [48.607_7, 2.016_7]];
const DAY_MS: i64 = 86_400_000;
const APPEND: &str = "/v1/cluster/append";

fn clock() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

fn post_body(p: &Person, id: &str, body: &[u8]) -> Value {
    let message = signed::post(id, "note", "public", 0, body);
    let sig = p.keys.sign(signed::POST_LABEL, &message).unwrap();
    json!({"kind": "note", "audience": "public", "epoch": 0, "body": b64(body), "signature": b64(&sig)})
}

async fn publish(s: &Server, p: &Person, id: &str, body: &[u8]) -> StatusCode {
    let path = format!("/v1/posts/{id}");
    s.put(p, &path, post_body(p, id, body)).await.0
}

async fn say(s: &Server, p: &Person, post: &str, id: &str, text: &[u8]) -> StatusCode {
    let message = signed::comment(id, post, 0, text);
    let sig = p.keys.sign(signed::COMMENT_LABEL, &message).unwrap();
    let body = json!({"epoch": 0, "body": b64(text), "signature": b64(&sig)});
    let path = format!("/v1/posts/{post}/comments/{id}");
    s.put(p, &path, body).await.0
}

/// A group key (epoch 1) sealed by `from` for `to`, as the app sends it.
fn seal(from: &Person, to: &Person, name: &str, key: &SecretKey) -> Value {
    let scope = Scope {
        name,
        epoch: 1,
        sender_account: &from.id,
        recipient_account: &to.id,
    };
    let sealed = envelope::seal_to(&from.keys, &to.keys.public(), &scope, key).unwrap();
    json!({"username": to.name, "envelope": b64(&sealed)})
}

/// The first column of the one row `sql` finds for `of`.
fn one<T: rusqlite::types::FromSql>(s: &Server, sql: &str, of: &str) -> T {
    s.state
        .with_db(|db| db.conn().query_row(sql, [of], |r| r.get(0)).unwrap())
}

// ---- H1: bodies are not read before the caller is checked ----

/// A request body that notes whether anyone read any of it.
fn watched(bytes: &[u8]) -> (Body, Arc<AtomicBool>) {
    let read = Arc::new(AtomicBool::new(false));
    let seen = read.clone();
    let mut left = Some(bytes.to_vec());
    let stream = futures_util::stream::poll_fn(move |_| {
        seen.store(true, Ordering::SeqCst);
        Poll::Ready(left.take().map(Ok::<_, std::io::Error>))
    });
    (Body::from_stream(stream), read)
}

/// Sends a watched body with no sign-in: the answer's status, and whether the body was read.
async fn unread(
    s: &Server,
    method: Method,
    path: &str,
    headers: &[(&str, String)],
    bytes: &[u8],
) -> (StatusCode, bool) {
    let (body, read) = watched(bytes);
    let mut req = Request::builder().method(method).uri(path);
    for (k, v) in headers {
        req = req.header(*k, v);
    }
    let resp = s.app.clone().oneshot(req.body(body).unwrap()).await;
    (resp.unwrap().status(), read.load(Ordering::SeqCst))
}

#[tokio::test]
async fn nobody_who_is_not_allowed_has_their_body_read() {
    let single = Server::new("audit-single");
    let answer = unread(&single, Method::POST, APPEND, &[], b"entries").await;
    assert_eq!(answer, (StatusCode::NOT_FOUND, false), "no cluster");

    let copy = Server::new("audit-copy");
    let primary = Identity::generate().unwrap();
    copy.state
        .cluster_join_copy("http://127.0.0.1:9".into(), primary.public())
        .unwrap();
    let answer = unread(&copy, Method::POST, APPEND, &[], b"entries").await;
    assert_eq!(answer, (StatusCode::UNAUTHORIZED, false), "unsigned");
    let signed_for =
        |body: &[u8]| waypoint_server::cluster_net::sign(&primary, "POST", APPEND, body);
    // Signed by the primary, but for another body.
    let headers = signed_for(b"one body");
    let (st, _) = unread(&copy, Method::POST, APPEND, &headers, b"another").await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);
    // For its own body: past the signature (these are not entries).
    let headers = signed_for(b"not entries");
    let answer = unread(&copy, Method::POST, APPEND, &headers, b"not entries").await;
    assert_eq!(answer, (StatusCode::BAD_REQUEST, true));

    // An upload by nobody: refused before the body, on a node alone and on a copy.
    let (a, b) = (new_id(), new_id());
    for s in [&single, &copy] {
        for (path, kind) in [
            (
                format!("/v1/media/{a}?post={b}"),
                "application/octet-stream",
            ),
            (format!("/v1/blobs/{a}"), "application/json"),
        ] {
            let headers = [("content-type", kind.to_string())];
            let answer = unread(s, Method::PUT, &path, &headers, b"{}").await;
            assert_eq!(answer, (StatusCode::UNAUTHORIZED, false), "{path}");
        }
    }
    copy.state.cluster_leave();
}

// ---- H2: evidence is never written over ----

fn age(s: &Server, p: &Person, days: i64) {
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "UPDATE accounts SET created_ms = created_ms - ?2 WHERE account_id = ?1",
                rusqlite::params![p.id, days * DAY_MS],
            )
            .unwrap()
    });
}

async fn child_report(s: &Server, who: &Person, kind: &str, id: &str) {
    let body = json!({"kind": kind, "id": id, "code": "child"});
    assert_eq!(
        s.post(who, "/v1/reports", body).await.0,
        StatusCode::CREATED
    );
}

fn evidence(s: &Server, id: &str) -> Vec<u8> {
    one(s, "SELECT body FROM held_evidence WHERE item_id = ?1", id)
}

#[tokio::test]
async fn an_id_a_child_safety_hold_was_on_is_never_used_again() {
    let s = Server::with("audit-ids", |c| waypoint_server::Config {
        moderation: true,
        ..c
    });
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    let (cal, dee) = (s.person("cal").await, s.person("dee").await);
    age(&s, &ben, 90);
    let (post, comment) = (new_id(), new_id());
    // A held post whose owner deletes the account.
    assert_eq!(
        publish(&s, &ana, &post, b"first").await,
        StatusCode::NO_CONTENT
    );
    child_report(&s, &ben, "post", &post).await;
    s.state.with_db(|db| db.delete_account(&ana.id).unwrap());
    assert_eq!(evidence(&s, &post), b"first");
    assert_eq!(
        publish(&s, &cal, &post, b"second").await,
        StatusCode::CONFLICT
    );
    assert_eq!(evidence(&s, &post), b"first");

    // A held comment, kept when the post under it goes.
    let (under, other) = (new_id(), new_id());
    assert_eq!(
        publish(&s, &cal, &under, b"a run").await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        say(&s, &dee, &under, &comment, b"held").await,
        StatusCode::CREATED
    );
    child_report(&s, &ben, "comment", &comment).await;
    let (st, _) = s.delete(&cal, &format!("/v1/posts/{under}")).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert_eq!(evidence(&s, &comment), b"held");
    assert_eq!(
        publish(&s, &cal, &other, b"again").await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        say(&s, &cal, &other, &comment, b"new").await,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn evidence_already_kept_is_not_written_over() {
    let s = Server::new("audit-ignore");
    let eve = s.person("eve").await;
    let id = new_id();
    s.state.with_db(|db| {
        for sql in [
            "INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
             VALUES ('post', ?1, ?1, ?2, 0, x'01', x'00', 1, 1)",
            "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms, hidden)
             VALUES (?1, ?2, 'note', 'public', 0, x'02', x'00', 1, 1, 1)",
            "INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms)
             VALUES ('post', ?1, ?2, 'hidden', 1, 1)",
        ] {
            db.conn().execute(sql, [&id, &eve.id]).unwrap();
        }
        db.delete_account(&eve.id).unwrap();
    });
    assert_eq!(evidence(&s, &id), [1u8]);
}

#[tokio::test]
async fn another_account_cannot_take_a_deleted_items_id() {
    let s = Server::new("audit-taken");
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    let id = new_id();
    let path = format!("/v1/posts/{id}");
    let versioned = |p: &Person, version: u64| {
        let item = signed::post(&id, "note", "public", 0, b"x");
        let stamped = signed::version_stamp("post", &id, "", version, &item);
        let stamp = p.keys.sign(signed::VERSION_LABEL, &stamped).unwrap();
        let mut body = post_body(p, &id, b"x");
        body["version"] = json!(version);
        body["stamp"] = json!(b64(&stamp));
        body
    };
    let (st, r) = s.put(&ana, &path, versioned(&ana, 10)).await;
    assert_eq!(st, StatusCode::NO_CONTENT, "{r}");
    let gone = signed::deletion("post", &id, "", 11);
    let sig = ana.keys.sign(signed::DELETE_LABEL, &gone).unwrap();
    let body = json!({"version": 11, "signature": b64(&sig)});
    let (st, r) = s
        .call(Method::DELETE, &path, Some(body), Some(&ana.token))
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT, "{r}");
    assert_eq!(
        s.put(&ben, &path, versioned(&ben, 100)).await.0,
        StatusCode::CONFLICT
    );
}

// ---- H3: every write counts, and an account keeps only so many of each thing ----

#[tokio::test]
async fn a_full_share_stops_every_kind_of_write() {
    let s = Server::with("audit-share", |c| waypoint_server::Config {
        written_quota_bytes: 1,
        ..c
    });
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    s.profile(&ana, true).await;
    s.follow(&ben, &ana).await;
    let key = envelope::new_group_key().unwrap();
    let followers = format!("followers/{}", ana.id);
    let chat = new_id();
    let chat_scope = format!("conversation/{chat}");
    let club = Identity::generate().unwrap();
    let now = clock();
    let writes = [
        (
            "/v1/segments",
            json!({"id": new_id(), "name": "Hill", "sport": "run", "points": LONG}),
        ),
        (
            "/v1/clubs",
            json!({"public_key": b64(club.public().as_bytes()), "name": "Crew", "public": true, "join_policy": "open"}),
        ),
        (
            "/v1/challenges",
            json!({"id": new_id(), "title": "Ten", "kind": "count", "sport": "run", "target": 10, "starts_ms": now, "ends_ms": now + DAY_MS}),
        ),
        (
            "/v1/audience/epochs",
            json!({"epoch": 1, "envelopes": [seal(&ana, &ana, &followers, &key), seal(&ana, &ben, &followers, &key)]}),
        ),
        (
            "/v1/conversations",
            json!({"id": chat, "members": ["ben"], "envelopes": [seal(&ana, &ana, &chat_scope, &key), seal(&ana, &ben, &chat_scope, &key)]}),
        ),
    ];
    for (path, body) in writes {
        let (st, r) = s.post(&ana, path, body).await;
        assert_eq!(st, StatusCode::INSUFFICIENT_STORAGE, "{path}: {r}");
    }
    let (_, chats) = s.get(&ana, "/v1/conversations").await;
    assert_eq!(chats["conversations"], json!([]), "nothing half made");
}

#[tokio::test]
async fn signatures_count_and_each_thing_has_a_most() {
    let s = Server::new("audit-count");
    let cal = s.person("cal").await;
    assert_eq!(
        publish(&s, &cal, &new_id(), b"tiny").await,
        StatusCode::NO_CONTENT
    );
    let (_, room) = s.get(&cal, "/v1/storage").await;
    assert!(room["written"]["used"].as_u64().unwrap() > 3_000, "{room}");
    s.state.with_db(|db| {
        for i in 0..1_000 {
            db.conn()
                .execute(
                    "INSERT INTO segments (segment_id, owner_id, name, sport, geometry, distance_m, min_lat, min_lon, max_lat, max_lon, created_ms)
                     VALUES (?1, ?2, 'Hill', 'run', '[]', 200, 0, 0, 0, 0, 1)",
                    rusqlite::params![format!("{i:032x}"), cal.id],
                )
                .unwrap();
        }
    });
    let one_more = json!({"id": new_id(), "name": "Hill", "sport": "run", "points": LONG});
    assert_eq!(
        s.post(&cal, "/v1/segments", one_more).await.0,
        StatusCode::INSUFFICIENT_STORAGE
    );
}

// ---- H4: adding up sizes reads no stored file ----

fn plan_of(s: &Server, sql: &str) -> String {
    s.state.with_db(|db| {
        let mut st = db
            .conn()
            .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))
            .unwrap();
        let none = vec![0i64; st.parameter_count()];
        let steps: Vec<String> = st
            .query_map(rusqlite::params_from_iter(none), |r| r.get(3))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        steps.join("; ")
    })
}

#[tokio::test]
async fn adding_up_sizes_reads_no_stored_file() {
    let s = Server::new("audit-plans");
    for sql in [
        "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE account_id = ?1 AND deleted = 0",
        "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE deleted = 0",
        "SELECT COALESCE(SUM(size), 0) FROM media",
        "SELECT COALESCE(SUM(size), 0) FROM media WHERE owner_id = ?1 AND media_id != ?2",
        "SELECT blob_id, kind, seq, size, deleted, counter, tombstone FROM blobs
         WHERE account_id = ?1 AND seq > ?2 AND withdrawn = 0 ORDER BY seq LIMIT ?3",
    ] {
        let plan = plan_of(&s, sql);
        assert!(plan.contains("COVERING INDEX"), "{sql}: {plan}");
    }
}

// ---- H5: a page of posts is cut by size too ----

#[tokio::test]
async fn a_page_of_large_posts_is_cut_by_size_and_nothing_is_skipped() {
    let s = Server::new("audit-pages");
    let ana = s.person("ana").await;
    s.profile(&ana, true).await;
    let large = vec![7u8; 1_000_000];
    let mut all = Vec::new();
    for i in 0..6i64 {
        let id = new_id();
        assert_eq!(publish(&s, &ana, &id, &large).await, StatusCode::NO_CONTENT);
        // Each in a millisecond of its own, oldest first.
        s.state.with_db(|db| {
            db.conn()
                .execute(
                    "UPDATE posts SET created_ms = ?2 WHERE post_id = ?1",
                    rusqlite::params![id, 1_790_000_000_000i64 + i],
                )
                .unwrap()
        });
        all.push(id);
    }
    let first = "/v1/people/ana/posts?limit=100".to_string();
    let (mut seen, mut path, mut pages) = (Vec::new(), first.clone(), 0);
    loop {
        let (st, page) = s.call(Method::GET, &path, None, None).await;
        assert_eq!(st, StatusCode::OK);
        let posts = page["posts"].as_array().unwrap();
        assert!(posts.len() < 6, "no page holds them all");
        seen.extend(posts.iter().map(|p| p["id"].as_str().unwrap().to_string()));
        pages += 1;
        assert!(pages < 10, "the pages end");
        let Some(next) = page["next"].as_i64() else {
            break;
        };
        path = format!("{first}&before={next}");
    }
    all.reverse();
    assert_eq!(seen, all, "newest first, each once");
}

// ---- M2: email codes ----

#[tokio::test]
async fn email_codes_stay_limited_across_removals_and_accounts() {
    let s = Server::with("audit-mail", |c| waypoint_server::Config {
        smtp_url: Some("test:outbox".into()),
        mail_from: Some("Waypoint <noreply@example.org>".into()),
        ..c
    });
    let (kay, lou) = (s.person("kay").await, s.person("lou").await);
    let to = json!({"email": "kay@example.org"});
    for _ in 0..5 {
        let (st, _) = s.put(&kay, "/v1/me/email", to.clone()).await;
        assert_eq!(st, StatusCode::ACCEPTED);
    }
    let (st, _) = s.delete(&kay, "/v1/me/email").await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, _) = s.put(&kay, "/v1/me/email", to.clone()).await;
    assert_eq!(st, StatusCode::TOO_MANY_REQUESTS, "the account's limit");
    let (st, _) = s.put(&lou, "/v1/me/email", to).await;
    assert_eq!(st, StatusCode::TOO_MANY_REQUESTS, "the address's limit");
}

// ---- M3: limits hold when requests arrive together; map files are streamed ----

/// The body of a register finish for `name`.
async fn finish_body(s: &Server, name: &str) -> Vec<u8> {
    let first = client::register_start(b"pw").unwrap();
    let start = json!({"username": name, "message": b64(&first.message)});
    let (st, r) = s
        .call(Method::POST, "/v1/auth/register/start", Some(start), None)
        .await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let done = first
        .finish(b"pw", name.as_bytes(), &unb64(&r["message"]))
        .unwrap();
    serde_json::to_vec(&json!({"username": name, "message": b64(&done.message)})).unwrap()
}

/// Sends a register finish whose body arrives half a second late.
async fn register_slowly(s: &Server, body: Vec<u8>) -> StatusCode {
    let late = futures_util::stream::once(async move {
        tokio::time::sleep(Duration::from_millis(500)).await;
        Ok::<_, std::io::Error>(body)
    });
    let req = Request::builder()
        .method(Method::POST)
        .uri("/v1/auth/register/finish")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from_stream(late))
        .unwrap();
    s.app.clone().oneshot(req).await.unwrap().status()
}

#[tokio::test]
async fn sign_ups_arriving_together_share_the_days_limit() {
    let s = Server::with("audit-signups", |c| waypoint_server::Config {
        signups_per_day: 1,
        ..c
    });
    let one = finish_body(&s, "first").await;
    let two = finish_body(&s, "second").await;
    let (a, b) = tokio::join!(register_slowly(&s, one), register_slowly(&s, two));
    let mut got = [a, b];
    got.sort();
    assert_eq!(got, [StatusCode::CREATED, StatusCode::TOO_MANY_REQUESTS]);
}

#[tokio::test]
async fn a_map_file_is_sent_a_piece_at_a_time() {
    let s = Server::new("audit-map");
    let dir = s.dir.join("maps");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("n10e010.pmtiles"), vec![3u8; 1 << 20]).unwrap();
    let req = Request::builder()
        .uri("/v1/maps/n10e010")
        .body(Body::empty())
        .unwrap();
    let resp = s.app.clone().oneshot(req).await.unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let mut body = resp.into_body();
    let (mut pieces, mut total) = (0, 0);
    while let Some(frame) = body.frame().await {
        if let Ok(data) = frame.unwrap().into_data() {
            pieces += 1;
            total += data.len();
        }
    }
    assert_eq!(total, 1 << 20);
    assert!(pieces > 1, "sent in {pieces} piece");
}

// ---- M4: push targets ----

/// A push server of one address that counts pings and answers after `wait`.
async fn push_target(wait: Duration) -> (String, Arc<AtomicUsize>) {
    let hits = Arc::new(AtomicUsize::new(0));
    let seen = hits.clone();
    let app = axum::Router::new().route(
        "/up",
        axum::routing::post(move || {
            let seen = seen.clone();
            async move {
                seen.fetch_add(1, Ordering::SeqCst);
                tokio::time::sleep(wait).await;
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (format!("http://{addr}/up"), hits)
}

async fn pinged(hits: &AtomicUsize, within: Duration) -> bool {
    let until = std::time::Instant::now() + within;
    while std::time::Instant::now() < until {
        if hits.load(Ordering::SeqCst) > 0 {
            return true;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    false
}

#[tokio::test]
async fn a_slow_push_server_delays_nobody_else() {
    let s = Server::new("audit-push");
    waypoint_server::push::start(s.state.clone());
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    let cal = s.person("cal").await;
    let (slow, slow_hits) = push_target(Duration::from_secs(60)).await;
    let (quick, quick_hits) = push_target(Duration::ZERO).await;
    for (who, endpoint) in [(&ana, slow), (&ben, quick)] {
        s.profile(who, true).await;
        let target = json!({"kind": "unifiedpush", "endpoint": endpoint});
        let (st, _) = s.put(who, "/v1/push", target).await;
        assert_eq!(st, StatusCode::NO_CONTENT);
    }
    s.follow(&cal, &ana).await;
    assert!(pinged(&slow_hits, Duration::from_secs(10)).await);
    s.follow(&cal, &ben).await;
    // The send to the slow one is given up only after ten seconds.
    assert!(pinged(&quick_hits, Duration::from_secs(6)).await);
}

#[tokio::test]
async fn an_account_keeps_only_its_newest_push_targets() {
    let s = Server::new("audit-targets");
    let ana = s.person("ana").await;
    for i in 0..12 {
        let (token, _) = s.login("ana").await;
        let endpoint = format!("http://127.0.0.1:9/{i}");
        let target = json!({"kind": "unifiedpush", "endpoint": endpoint});
        let (st, _) = s
            .call(Method::PUT, "/v1/push", Some(target), Some(&token))
            .await;
        assert_eq!(st, StatusCode::NO_CONTENT);
    }
    let sql = "SELECT COUNT(*) FROM push_targets WHERE account_id = ?1";
    assert_eq!(one::<i64>(&s, sql, &ana.id), 10);
    let oldest = "SELECT COUNT(*) FROM push_targets WHERE endpoint IN (?1, 'http://127.0.0.1:9/1')";
    assert_eq!(one::<i64>(&s, oldest, "http://127.0.0.1:9/0"), 0);
}

// ---- M5: an effort stays on its segment ----

async fn time_effort(
    s: &Server,
    p: &Person,
    segment: &str,
    effort: &str,
    elapsed_ms: u64,
) -> StatusCode {
    let day = "2026-11-13";
    let message = signed::effort(effort, segment, elapsed_ms, day);
    let sig = p.keys.sign(signed::EFFORT_LABEL, &message).unwrap();
    let body = json!({"elapsed_ms": elapsed_ms, "day": day, "display_name": p.name, "signature": b64(&sig)});
    let path = format!("/v1/segments/{segment}/efforts/{effort}");
    s.put(p, &path, body).await.0
}

#[tokio::test]
async fn an_effort_cannot_be_re_timed_on_another_segments_line() {
    let s = Server::new("audit-effort");
    let ana = s.person("ana").await;
    let (long, short, effort) = (new_id(), new_id(), new_id());
    for (id, line) in [(&long, LONG), (&short, SHORT)] {
        let segment = json!({"id": id, "name": "Hill", "sport": "run", "points": line});
        let (st, r) = s.post(&ana, "/v1/segments", segment).await;
        assert_eq!(st, StatusCode::CREATED, "{r}");
    }
    let st = time_effort(&s, &ana, &long, &effort, 200_000).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let st = time_effort(&s, &ana, &short, &effort, 100_000).await;
    assert_eq!(st, StatusCode::CONFLICT);
    // A new time on its own segment is still taken.
    let st = time_effort(&s, &ana, &long, &effort, 190_000).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
}

// ---- smaller findings ----

/// The push address is read as the request will read it: a backslash ends the host.
#[tokio::test]
async fn a_push_address_cannot_hide_its_host() {
    let s = Server::with("audit-host", |c| waypoint_server::Config {
        allow_private_push: false,
        ..c
    });
    let ana = s.person("ana").await;
    let target = json!({"kind": "unifiedpush", "endpoint": "https://10.0.0.5\\x.example.org/"});
    let (st, r) = s.put(&ana, "/v1/push", target).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    assert_eq!(r["error"], "push address points to a private network");
}

async fn change_password(s: &Server, p: &Person, new: &[u8]) {
    let first = client::register_start(new).unwrap();
    let start = json!({"message": b64(&first.message)});
    let (st, r) = s.post(p, "/v1/me/password/start", start).await;
    assert_eq!(st, StatusCode::OK, "{r}");
    let done = first
        .finish(new, p.name.as_bytes(), &unb64(&r["message"]))
        .unwrap();
    let finish = json!({"message": b64(&done.message), "key_bundle": b64(b"rewrapped")});
    let (st, r) = s.post(p, "/v1/me/password/finish", finish).await;
    assert!(st.is_success(), "{st} {r}");
}

#[tokio::test]
async fn a_sign_in_begun_before_a_password_change_cannot_be_finished() {
    let s = Server::new("audit-login");
    let ana = s.person("ana").await;
    let first = client::login_start(b"pw").unwrap();
    let start = json!({"username": "ana", "message": b64(&first.message)});
    let (_, offer) = s
        .call(Method::POST, "/v1/auth/login/start", Some(start), None)
        .await;
    change_password(&s, &ana, b"another").await;
    let done = first
        .finish(b"pw", b"ana", &unb64(&offer["message"]))
        .unwrap();
    let finish = json!({"login_id": offer["login_id"], "message": b64(&done.message)});
    let (st, _) = s
        .call(Method::POST, "/v1/auth/login/finish", Some(finish), None)
        .await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn the_download_holds_every_profile_field_and_the_notes_left_for_you() {
    let s = Server::new("audit-export");
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    s.profile(&ana, true).await;
    let note = json!({"note": b64(b"sealed note")});
    assert!(s.post(&ben, "/v1/inbox/ana", note).await.0.is_success());
    let (st, all) = s.get(&ana, "/v1/me/export").await;
    assert_eq!(st, StatusCode::OK);
    for field in ["photo_rev", "bio_locked", "medals_shown", "followers_shown"] {
        assert!(all["profile"][0].get(field).is_some(), "{field}: {all}");
    }
    assert_eq!(unb64(&all["inbox"][0]["note"]), b"sealed note");
}

async fn challenge(s: &Server, p: &Person, id: &str, starts_ms: i64, ends_ms: i64) -> StatusCode {
    let body = json!({"id": id, "title": "Ten runs", "kind": "count", "sport": "run", "target": 10, "starts_ms": starts_ms, "ends_ms": ends_ms});
    s.post(p, "/v1/challenges", body).await.0
}

#[tokio::test]
async fn one_member_cannot_fill_the_list_of_challenges() {
    let s = Server::new("audit-flood");
    let (mia, ned) = (s.person("mia").await, s.person("ned").await);
    let oto = s.person("oto").await;
    let now = clock();
    for _ in 0..101 {
        let st = challenge(&s, &mia, &new_id(), now - 1_000, now + DAY_MS).await;
        assert_eq!(st, StatusCode::CREATED);
    }
    let theirs = new_id();
    let st = challenge(&s, &ned, &theirs, now, now + DAY_MS).await;
    assert_eq!(st, StatusCode::CREATED);
    let (_, list) = s.get(&oto, "/v1/challenges").await;
    let ids: Vec<&str> = list["challenges"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|c| c["id"].as_str())
        .collect();
    assert!(ids.contains(&theirs.as_str()), "{} listed", ids.len());
    assert_eq!(ids.len(), 11, "ten of the one, one of the other");
    // Nor may one end further ahead than ten years.
    let st = challenge(&s, &ned, &new_id(), now, now + 4_000 * DAY_MS).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
}

async fn open_club(s: &Server, owner: &Person) -> String {
    let keys = Identity::generate().unwrap();
    let body = json!({"public_key": b64(keys.public().as_bytes()), "name": "Crew", "public": true, "join_policy": "open"});
    let (st, club) = s.post(owner, "/v1/clubs", body).await;
    assert_eq!(st, StatusCode::OK, "{club}");
    club["id"].as_str().unwrap().to_string()
}

#[tokio::test]
async fn a_club_is_never_left_without_an_owner() {
    let s = Server::new("audit-owner");
    let (olga, pete) = (s.person("olga").await, s.person("pete").await);
    let shared = open_club(&s, &olga).await;
    let alone = open_club(&s, &olga).await;
    let join = format!("/v1/clubs/{shared}/join");
    assert_eq!(s.post(&pete, &join, json!({})).await.0, StatusCode::OK);
    for path in [
        format!("/v1/clubs/{shared}/members/olga/remove"),
        format!("/v1/clubs/{alone}/leave"),
    ] {
        let (st, _) = s.post(&olga, &path, json!({})).await;
        assert_eq!(st, StatusCode::CONFLICT, "{path}");
    }
    s.state.with_db(|db| db.delete_account(&olga.id).unwrap());
    let owner = "SELECT account_id FROM club_members WHERE club_id = ?1 AND role = 'owner'";
    assert_eq!(one::<String>(&s, owner, &shared), pete.id);
    let kept = "SELECT COUNT(*) FROM clubs WHERE club_id = ?1";
    assert_eq!(one::<i64>(&s, kept, &alone), 0, "nobody left in it");
}

#[tokio::test]
async fn a_chat_with_a_bad_envelope_is_not_kept() {
    let s = Server::new("audit-chat");
    let (ana, ben) = (s.person("ana").await, s.person("ben").await);
    s.profile(&ana, true).await;
    s.follow(&ben, &ana).await;
    let id = new_id();
    let key = envelope::new_group_key().unwrap();
    let scope = format!("conversation/{id}");
    let own = seal(&ana, &ana, &scope, &key);
    let junk = json!({"username": "ben", "envelope": b64(b"not an envelope")});
    let bad = json!({"id": id, "members": ["ben"], "envelopes": [own.clone(), junk]});
    let (st, _) = s.post(&ana, "/v1/conversations", bad).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    let good =
        json!({"id": id, "members": ["ben"], "envelopes": [own, seal(&ana, &ben, &scope, &key)]});
    let (st, r) = s.post(&ana, "/v1/conversations", good).await;
    assert_eq!(st, StatusCode::OK, "the id is still free: {r}");
}
