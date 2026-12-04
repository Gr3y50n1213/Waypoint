//! Reports to NCMEC's CyberTipline against a stand-in for it (docs/adr/0034-automatic-reports-to-ncmec.md,
//! ADR 0034): the order of the calls, what is sent and what is not, a failure before the finish
//! (retracted, tried again, sent once), a finish whose answer is lost (asked again alone, not a
//! second report), a refused login, and nothing in any log or count that names an item.
//! The stand-in follows NCMEC's public documentation; it does not check the XML against their
//! schema, which needs a login (first step after registration: `waypoint-server cybertip check`
//! against their test server).

mod common;
use axum::body::Bytes;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::Router;
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use common::*;
use rusqlite::params;
use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use waypoint_server::cybertip::{Client, Settings};
use waypoint_server::cybertip_cases::{counts, doctor_lines, enqueue, work_once};
use waypoint_server::AppState;

const USER: &str = "operator-account";
const PASSWORD: &str = "Zq8vK2mT9xLw";

#[derive(Default)]
struct Ncmec {
    calls: Vec<String>,
    reports: Vec<String>,
    files: Vec<(String, Vec<u8>)>,
    fileinfos: Vec<String>,
    seen_auth: Vec<String>,
    next_report: i64,
    finished: HashSet<i64>,
    retracted: HashSet<i64>,
    fail_upload_once: bool,
    lose_finish_answer_once: bool,
    /// The next this-many finish calls are never processed (an answer of 500, nothing finished).
    finish_not_processed: u32,
    /// Answer every finish with this code, finishing nothing.
    finish_code: Option<i64>,
    refuse_login: bool,
    reject_report: bool,
    /// Set to see what the case table says at the moment each call arrives.
    probe: Option<Arc<AppState>>,
    states_seen: Vec<(String, String)>,
}

impl Ncmec {
    fn see(&mut self, call: &str) {
        if let Some(s) = &self.probe {
            let state = s.with_db(|db| {
                db.conn()
                    .query_row("SELECT state || ':' || COALESCE(report_id, '') FROM cybertip_cases LIMIT 1", [], |r| {
                        r.get::<_, String>(0)
                    })
                    .unwrap_or_default()
            });
            self.states_seen.push((call.to_string(), state));
        }
    }
}

type N = Arc<Mutex<Ncmec>>;

fn reply(code: i64, extra: &str) -> (StatusCode, String) {
    (
        StatusCode::OK,
        format!("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><reportResponse><responseCode>{code}</responseCode><responseDescription>x</responseDescription>{extra}</reportResponse>"),
    )
}

/// Checks the login and records the call. None when the call may go on.
fn enter(n: &N, call: &str, headers: &HeaderMap) -> Option<(StatusCode, String)> {
    let mut g = n.lock().unwrap();
    g.calls.push(call.to_string());
    let auth = headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .to_string();
    g.seen_auth.push(auth.clone());
    let want = format!("Basic {}", B64.encode(format!("{USER}:{PASSWORD}")));
    if g.refuse_login || auth != want {
        return Some((StatusCode::UNAUTHORIZED, String::new()));
    }
    None
}

type Fields = std::collections::HashMap<String, String>;
/// A file part: its name and bytes.
type FilePart = (String, Vec<u8>);

/// The text fields and the file of a multipart body, read from the raw bytes.
fn parts(headers: &HeaderMap, body: &[u8]) -> (Fields, Option<FilePart>) {
    let ct = headers.get("content-type").unwrap().to_str().unwrap();
    let boundary = format!("--{}", ct.split("boundary=").nth(1).unwrap());
    let delim = boundary.as_bytes();
    let mut fields = std::collections::HashMap::new();
    let mut file = None;
    let mut pos = find(body, delim).unwrap();
    loop {
        pos += delim.len();
        if body[pos..].starts_with(b"--") {
            break;
        }
        let head_start = pos + 2;
        let head_end = head_start + find(&body[head_start..], b"\r\n\r\n").unwrap();
        let head = String::from_utf8_lossy(&body[head_start..head_end]).to_string();
        let data_start = head_end + 4;
        let data_end =
            data_start + find(&body[data_start..], format!("\r\n{boundary}").as_bytes()).unwrap();
        let data = &body[data_start..data_end];
        let name = head
            .split("name=\"")
            .nth(1)
            .unwrap()
            .split('"')
            .next()
            .unwrap()
            .to_string();
        if let Some(f) = head.split("filename=\"").nth(1) {
            file = Some((f.split('"').next().unwrap().to_string(), data.to_vec()));
        } else {
            fields.insert(name, String::from_utf8_lossy(data).to_string());
        }
        pos = data_end + 2;
    }
    (fields, file)
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

async fn status(State(n): State<N>, h: HeaderMap) -> (StatusCode, String) {
    enter(&n, "status", &h).unwrap_or_else(|| reply(0, ""))
}

async fn submit(State(n): State<N>, h: HeaderMap, body: String) -> (StatusCode, String) {
    if let Some(r) = enter(&n, "submit", &h) {
        return r;
    }
    let mut g = n.lock().unwrap();
    if g.reject_report {
        return reply(4100, "");
    }
    g.next_report += 1;
    let id = 9000 + g.next_report;
    g.reports.push(body);
    reply(0, &format!("<reportId>{id}</reportId>"))
}

async fn upload(State(n): State<N>, h: HeaderMap, body: Bytes) -> (StatusCode, String) {
    if let Some(r) = enter(&n, "upload", &h) {
        return r;
    }
    let (fields, file) = parts(&h, &body);
    let mut g = n.lock().unwrap();
    g.see("upload");
    if g.fail_upload_once {
        g.fail_upload_once = false;
        return reply(1111, "");
    }
    let (name, bytes) = file.expect("a file part");
    g.files.push((name, bytes));
    let id = g.files.len();
    reply(
        0,
        &format!(
            "<reportId>{}</reportId><fileId>file{id}</fileId><hash>00</hash>",
            fields["id"]
        ),
    )
}

async fn fileinfo(State(n): State<N>, h: HeaderMap, body: String) -> (StatusCode, String) {
    if let Some(r) = enter(&n, "fileinfo", &h) {
        return r;
    }
    n.lock().unwrap().fileinfos.push(body);
    reply(0, "")
}

async fn finish(State(n): State<N>, h: HeaderMap, body: Bytes) -> (StatusCode, String) {
    if let Some(r) = enter(&n, "finish", &h) {
        return r;
    }
    let (fields, _) = parts(&h, &body);
    let id: i64 = fields["id"].parse().unwrap();
    let mut g = n.lock().unwrap();
    g.see("finish");
    if g.finish_not_processed > 0 {
        g.finish_not_processed -= 1;
        return (StatusCode::INTERNAL_SERVER_ERROR, String::new());
    }
    if let Some(code) = g.finish_code {
        return reply(code, "");
    }
    if g.finished.contains(&id) {
        return reply(5102, "");
    }
    g.finished.insert(id);
    if g.lose_finish_answer_once {
        g.lose_finish_answer_once = false;
        return (StatusCode::INTERNAL_SERVER_ERROR, String::new());
    }
    (
        StatusCode::OK,
        format!("<reportDoneResponse><responseCode>0</responseCode><reportId>{id}</reportId></reportDoneResponse>"),
    )
}

async fn retract(State(n): State<N>, h: HeaderMap, body: Bytes) -> (StatusCode, String) {
    if let Some(r) = enter(&n, "retract", &h) {
        return r;
    }
    let (fields, _) = parts(&h, &body);
    n.lock()
        .unwrap()
        .retracted
        .insert(fields["id"].parse().unwrap());
    reply(0, "")
}

async fn serve() -> (N, String) {
    let n: N = Arc::default();
    let app = Router::new()
        .route("/ispws/status", get(status))
        .route("/ispws/submit", post(submit))
        .route("/ispws/upload", post(upload))
        .route("/ispws/fileinfo", post(fileinfo))
        .route("/ispws/finish", post(finish))
        .route("/ispws/retract", post(retract))
        .with_state(n.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/ispws", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (n, url)
}

fn settings(url: &str) -> Settings {
    let url = url.to_string();
    Settings::from_lookup(
        move |k| {
            Some(
                match k {
                    "WAYPOINT_NCMEC_URL" => url.as_str(),
                    "WAYPOINT_NCMEC_USER" => USER,
                    "WAYPOINT_NCMEC_PASSWORD_FILE" => "/unused",
                    "WAYPOINT_NCMEC_CONTACT_EMAIL" => "legal@waypoint.test",
                    _ => return None,
                }
                .to_string(),
            )
        },
        |_| Ok(PASSWORD.to_string()),
    )
    .unwrap()
    .unwrap()
}

/// A valid media id (32 hex digits) of its own for each post id.
fn media_id_for(post: &str) -> String {
    let mut h: String = post.bytes().map(|b| format!("{b:02x}")).collect();
    h.truncate(32);
    while h.len() < 32 {
        h.push('0');
    }
    h
}
const PLAIN: &[u8] = b"RIFFfake-webp-picture-bytes";

/// A public (or locked) post with one photo, written straight into the tables.
fn make_post(s: &Server, owner: &str, post: &str, public: bool, held: bool) -> Vec<u8> {
    let media = media_id_for(post);
    let (key, sealed) = waypoint_core::media::seal(&media, PLAIN).unwrap();
    let body = serde_json::to_vec(&serde_json::json!({
        "text": "item text the operator must never see in a log",
        "media": [{"id": media, "kind": "photo", "key": B64.encode(key.as_bytes())}],
    }))
    .unwrap();
    let epoch = i64::from(!public);
    s.state.with_db(|db| {
        let c = db.conn();
        if held {
            c.execute(
                "INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
                 VALUES ('post', ?1, ?1, ?2, ?3, ?4, x'', 1700000000000, 1700000001000)",
                params![post, owner, epoch, body],
            )
            .unwrap();
            c.execute(
                "INSERT INTO held_media (media_id, post_id, bytes, size, created_ms, copied_ms) VALUES (?1, ?2, ?3, ?4, 1700000000000, 1700000001000)",
                params![media, post, sealed, sealed.len() as i64],
            )
            .unwrap();
        } else {
            c.execute(
                "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms, hidden)
                 VALUES (?1, ?2, 'note', 'public', ?3, ?4, x'', 1700000000000, 1700000000000, 1)",
                params![post, owner, epoch, body],
            )
            .unwrap();
            c.execute(
                "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES (?1, ?2, ?3, ?4, ?5, 1700000000000)",
                params![media, owner, post, sealed, sealed.len() as i64],
            )
            .unwrap();
        }
    });
    body
}

fn queue(s: &Server, kind: &str, id: &str) -> bool {
    s.state
        .with_db(|db| enqueue(db, kind, id, 1_700_000_100_000).unwrap())
}

fn case(s: &Server, id: &str) -> (String, i64, i64, String, Option<i64>) {
    s.state.with_db(|db| {
        db.conn()
            .query_row(
                "SELECT state, attempts, attention, last_error, report_id FROM cybertip_cases WHERE item_id = ?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .unwrap()
    })
}

fn due_now(s: &Server) {
    s.state.with_db(|db| {
        db.conn()
            .execute("UPDATE cybertip_cases SET next_ms = 0", [])
            .unwrap()
    });
}

async fn run(s: &Server, set: &Settings) -> bool {
    work_once(&s.state, set, &Client::new(set).unwrap())
        .await
        .unwrap()
}

fn log_of(s: &Server, id: &str) -> Vec<(String, String)> {
    s.state.with_db(|db| {
        let mut st = db
            .conn()
            .prepare("SELECT action, why FROM mod_log WHERE item_id = ?1 ORDER BY at_ms, rowid")
            .unwrap();
        st.query_map([id], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    })
}

#[tokio::test]
async fn a_confirmed_public_post_is_reported_once_with_its_files() {
    let s = Server::new("ct-happy");
    let pat = s.person("pat").await;
    let body = make_post(&s, &pat.id, "post-1", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    assert!(queue(&s, "post", "post-1"));
    assert!(
        !queue(&s, "post", "post-1"),
        "a hold confirmed again makes no second case"
    );

    assert!(run(&s, &set).await, "the case was due");
    assert!(!run(&s, &set).await, "and is done: nothing is sent twice");

    let g = n.lock().unwrap();
    assert_eq!(
        g.calls,
        ["submit", "upload", "fileinfo", "upload", "fileinfo", "finish"]
    );
    assert_eq!((g.reports.len(), g.finished.len()), (1, 1));
    let want = format!("Basic {}", B64.encode(format!("{USER}:{PASSWORD}")));
    assert!(g.seen_auth.iter().all(|a| *a == want));
    // The post as stored, and the photo opened with the key in the public post.
    assert_eq!(g.files[0], ("post.json".to_string(), body));
    assert_eq!(g.files[1].0, "media-0.webp");
    assert_eq!(g.files[1].1, PLAIN);
    let xml = &g.reports[0];
    assert!(xml.contains("<email>legal@waypoint.test</email>"));
    assert!(xml.contains("<screenName>pat</screenName>"));
    assert!(xml.contains(&format!("<espIdentifier>{}</espIdentifier>", pat.id)));
    assert!(xml.contains("<incidentDateTime>2023-11-14T22:13:20Z</incidentDateTime>"));
    assert!(g
        .fileinfos
        .iter()
        .all(|f| f.contains("<fileViewedByEsp>false</fileViewedByEsp>")
            && f.contains("<publiclyAvailable>true</publiclyAvailable>")));
    drop(g);

    let (state, tries, attention, err, report) = case(&s, "post-1");
    assert_eq!(
        (state.as_str(), tries, attention, err.as_str(), report),
        ("sent", 1, 0, "", Some(9001))
    );
    let c = s.state.with_db(|db| counts(db).unwrap());
    assert_eq!((c.sent, c.waiting, c.failed), (1, 0, 0));
    let log = log_of(&s, "post-1");
    assert_eq!(
        log.last().unwrap(),
        &(
            "cybertip_sent".to_string(),
            "NCMEC report number 9001".to_string()
        )
    );
}

#[tokio::test]
async fn a_locked_post_goes_as_the_encrypted_bytes_it_is_and_says_so() {
    let s = Server::new("ct-locked");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-2", false, false);
    let (n, url) = serve().await;
    queue(&s, "post", "post-2");
    assert!(run(&s, &settings(&url)).await);
    let g = n.lock().unwrap();
    let names: Vec<_> = g.files.iter().map(|f| f.0.as_str()).collect();
    assert_eq!(names, ["post.sealed", "media-0.sealed"]);
    assert_ne!(
        g.files[1].1, PLAIN,
        "the server cannot open a locked photo and does not pretend to"
    );
    assert!(g.reports[0].contains("cannot open them"));
    assert!(g
        .fileinfos
        .iter()
        .all(|f| f.contains("<publiclyAvailable>false</publiclyAvailable>")));
}

#[tokio::test]
async fn a_failure_before_the_finish_retracts_and_the_case_is_sent_once_later() {
    let s = Server::new("ct-retry");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-3", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().fail_upload_once = true;
    queue(&s, "post", "post-3");

    assert!(run(&s, &set).await);
    assert_eq!(n.lock().unwrap().calls, ["submit", "upload", "retract"]);
    let (state, tries, attention, err, report) = case(&s, "post-3");
    assert_eq!(
        (state.as_str(), tries, attention, report),
        ("queued", 1, 0, None)
    );
    assert!(err.contains("1111"), "{err}");
    assert!(!run(&s, &set).await, "it waits before trying again");

    due_now(&s);
    assert!(run(&s, &set).await);
    let g = n.lock().unwrap();
    assert_eq!(
        (g.reports.len(), g.retracted.len(), g.finished.len()),
        (2, 1, 1),
        "one report opened and retracted, one finished"
    );
    assert!(g.finished.is_disjoint(&g.retracted));
    drop(g);
    assert_eq!(case(&s, "post-3").0, "sent");
}

#[tokio::test]
async fn a_lost_finish_answer_is_asked_again_alone_and_is_not_a_second_report() {
    let s = Server::new("ct-lost");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-4", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().lose_finish_answer_once = true;
    queue(&s, "post", "post-4");

    assert!(run(&s, &set).await);
    let (state, _, _, _, report) = case(&s, "post-4");
    assert_eq!((state.as_str(), report), ("finishing", Some(9001)));

    due_now(&s);
    assert!(run(&s, &set).await);
    let g = n.lock().unwrap();
    assert_eq!(g.calls.last().unwrap(), "finish");
    assert_eq!(
        g.calls.iter().filter(|c| *c == "submit").count(),
        1,
        "the report was opened once"
    );
    assert_eq!((g.reports.len(), g.finished.len()), (1, 1));
    drop(g);
    let (state, _, _, _, report) = case(&s, "post-4");
    assert_eq!(
        (state.as_str(), report),
        ("sent", Some(9001)),
        "'already finished' counts as done"
    );
}

#[tokio::test]
async fn a_refused_login_waits_asks_for_attention_and_mends_without_losing_the_case() {
    let s = Server::new("ct-login");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-5", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().refuse_login = true;
    queue(&s, "post", "post-5");

    assert!(run(&s, &set).await);
    let (state, tries, attention, _, _) = case(&s, "post-5");
    assert_eq!((state.as_str(), tries, attention), ("queued", 1, 1));
    assert_eq!(s.state.with_db(|db| counts(db).unwrap()).stuck, 1);
    assert!(log_of(&s, "post-5")
        .iter()
        .any(|(a, _)| a == "cybertip_blocked"));

    n.lock().unwrap().refuse_login = false;
    due_now(&s);
    assert!(run(&s, &set).await);
    let (state, _, attention, _, report) = case(&s, "post-5");
    assert_eq!((state.as_str(), attention, report), ("sent", 0, Some(9001)));
}

#[tokio::test]
async fn a_report_ncmec_rejects_is_marked_failed_and_nothing_is_left_open() {
    let s = Server::new("ct-reject");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-6", true, false);
    let (n, url) = serve().await;
    n.lock().unwrap().reject_report = true;
    queue(&s, "post", "post-6");
    assert!(run(&s, &settings(&url)).await);
    assert_eq!(n.lock().unwrap().calls, ["submit"]);
    let (state, _, attention, err, _) = case(&s, "post-6");
    assert_eq!((state.as_str(), attention), ("failed", 1));
    assert_eq!(err, "NCMEC answered 4100 (validation failed)");
    assert!(log_of(&s, "post-6")
        .iter()
        .any(|(a, _)| a == "cybertip_failed"));
    assert_eq!(s.state.with_db(|db| counts(db).unwrap()).failed, 1);
}

#[tokio::test]
async fn an_item_whose_poster_deleted_the_account_is_sent_from_the_evidence_store() {
    let s = Server::new("ct-held");
    let (n, url) = serve().await;
    make_post(&s, "acc-gone", "post-7", true, true);
    queue(&s, "post", "post-7");
    assert!(run(&s, &settings(&url)).await);
    let g = n.lock().unwrap();
    assert_eq!(g.calls.last().unwrap(), "finish");
    assert_eq!(g.files[1].1, PLAIN);
    assert!(g.reports[0].contains("<espIdentifier>acc-gone</espIdentifier>"));
    assert!(
        !g.reports[0].contains("screenName"),
        "the username is gone with the account"
    );
}

#[tokio::test]
async fn kinds_that_cannot_be_sent_yet_and_items_with_nothing_held_are_recorded_not_dropped() {
    let s = Server::new("ct-skip");
    let (n, url) = serve().await;
    queue(&s, "club", "club-1");
    queue(&s, "post", "post-nothing");
    assert_eq!(case(&s, "club-1").0, "skipped");
    assert!(run(&s, &settings(&url)).await);
    assert_eq!(case(&s, "post-nothing").0, "skipped");
    assert!(
        n.lock().unwrap().calls.is_empty(),
        "nothing was sent for either"
    );
    assert!(log_of(&s, "post-nothing")
        .iter()
        .any(|(a, w)| a == "cybertip_skipped" && w == "nothing is held to send"));
    let c = s.state.with_db(|db| counts(db).unwrap());
    assert_eq!(c.skipped, 2);
    // doctor says so (not fine), in counts only.
    let lines = s.state.with_db(doctor_lines);
    assert!(
        lines
            .iter()
            .any(|(fine, l)| !fine && l.contains("2 not sendable")),
        "{lines:?}"
    );
}

#[tokio::test]
async fn nothing_that_the_operator_can_see_names_an_item_or_holds_a_secret() {
    let s = Server::new("ct-leak");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-8", true, false);
    let (n, url) = serve().await;
    n.lock().unwrap().refuse_login = true;
    queue(&s, "post", "post-8");
    run(&s, &settings(&url)).await;
    let everything = s.state.with_db(|db| {
        let mut out = String::new();
        for sql in [
            "SELECT state || last_error FROM cybertip_cases",
            "SELECT action || why FROM mod_log",
        ] {
            let mut st = db.conn().prepare(sql).unwrap();
            for row in st.query_map([], |r| r.get::<_, String>(0)).unwrap() {
                out.push_str(&row.unwrap());
            }
        }
        for (_, line) in doctor_lines(db) {
            out.push_str(&line);
        }
        out
    });
    for secret in [
        PASSWORD,
        "item text the operator must never see",
        "RIFFfake",
    ] {
        assert!(!everything.contains(secret), "found {secret}");
    }
}

fn held_profile_rows(s: &Server, account: &str) {
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
                 VALUES ('profile', ?1, '', ?1, 0, x'626f', x'', 7, 8),
                        ('profile_avatar', ?1, '', ?1, 1, x'aa', x'', 9, 10)",
                [account],
            )
            .unwrap();
    });
}

fn profile_names(s: &Server, account: &str) -> (Vec<(String, bool)>, i64, bool) {
    s.state.with_db(|db| {
        let m = waypoint_server::cybertip_cases::gather(db, "profile", account)
            .unwrap()
            .unwrap();
        (
            m.files
                .iter()
                .map(|f| (f.name.clone(), f.readable))
                .collect(),
            m.incident_ms,
            m.public,
        )
    })
}

#[tokio::test]
async fn the_comment_is_gathered_as_it_is_held() {
    let s = Server::new("ct-comment");
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
                 VALUES ('comment', 'c-1', 'p', 'acc-1', 0, x'7b7d', x'', 5, 6)",
                [],
            )
            .unwrap();
        let m = waypoint_server::cybertip_cases::gather(db, "comment", "c-1")
            .unwrap()
            .unwrap();
        assert_eq!(
            (m.kind.as_str(), m.public, m.files[0].name.as_str()),
            ("comment", true, "comment.json")
        );
        assert!(waypoint_server::cybertip_cases::gather(db, "post", "nope")
            .unwrap()
            .is_none());
    });
}

#[tokio::test]
async fn a_profile_is_called_readable_only_when_the_profile_is_public() {
    let s = Server::new("ct-profile");
    let open = s.person("open").await;
    let shut = s.person("shut").await;
    s.profile(&open, true).await;
    s.profile(&shut, false).await;
    held_profile_rows(&s, &open.id);
    held_profile_rows(&s, &shut.id);
    held_profile_rows(&s, "acc-deleted");

    let (files, incident, public) = profile_names(&s, &open.id);
    assert_eq!(
        files,
        [
            ("bio.bin".to_string(), true),
            ("avatar.sealed".to_string(), false)
        ],
        "a public profile's epoch-0 text is readable, a sealed avatar is not"
    );
    assert_eq!((incident, public), (7, true));
    for private in [&shut.id[..], "acc-deleted"] {
        let (files, _, public) = profile_names(&s, private);
        assert!(!public);
        assert!(
            files
                .iter()
                .all(|(n, readable)| n.ends_with(".sealed") && !readable),
            "a private or gone profile may hold phone-sealed text under epoch 0: {files:?}"
        );
    }
}

#[tokio::test]
async fn only_the_posts_own_media_is_listed_and_every_listed_picture_is_opened() {
    let s = Server::new("ct-media");
    let pat = s.person("pat").await;
    let eve = s.person("eve").await;
    make_post(&s, &pat.id, "post-9", true, false);
    // A stranger's upload under the same post id, and a picture the body lists only inside a video.
    let (_, stranger) =
        waypoint_core::media::seal("fedcba9876543210fedcba9876543210", b"stranger").unwrap();
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms)
                 VALUES ('fedcba9876543210fedcba9876543210', ?1, 'post-9', ?2, ?3, 1700000000001)",
                params![eve.id, stranger, stranger.len() as i64],
            )
            .unwrap();
    });
    let m = s.state.with_db(|db| {
        waypoint_server::cybertip_cases::gather(db, "post", "post-9")
            .unwrap()
            .unwrap()
    });
    let names: Vec<_> = m.files.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(
        names,
        ["post.json", "media-0.webp"],
        "the stranger's file is not listed"
    );
}

#[tokio::test]
async fn a_finish_that_fails_twice_is_still_the_same_report_and_is_never_opened_again() {
    let s = Server::new("ct-finish-twice");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-10", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().finish_not_processed = 2;
    queue(&s, "post", "post-10");

    for round in 1..=2 {
        due_now(&s);
        assert!(run(&s, &set).await);
        let (state, tries, _, _, report) = case(&s, "post-10");
        assert_eq!(
            (state.as_str(), tries, report),
            ("finishing", round, Some(9001)),
            "round {round}"
        );
    }
    due_now(&s);
    assert!(run(&s, &set).await);
    let g = n.lock().unwrap();
    assert_eq!(
        g.calls.iter().filter(|c| *c == "submit").count(),
        1,
        "opened once"
    );
    assert_eq!(g.calls.iter().filter(|c| *c == "finish").count(), 3);
    assert_eq!(
        (g.reports.len(), g.finished.len(), g.retracted.len()),
        (1, 1, 0)
    );
    drop(g);
    assert_eq!(case(&s, "post-10").0, "sent");
}

#[tokio::test]
async fn the_case_is_written_down_before_each_step_that_cannot_be_undone() {
    let s = Server::new("ct-order");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-11", true, false);
    let (n, url) = serve().await;
    n.lock().unwrap().probe = Some(s.state.clone());
    queue(&s, "post", "post-11");
    assert!(run(&s, &settings(&url)).await);
    let g = n.lock().unwrap();
    let seen: Vec<_> = g
        .states_seen
        .iter()
        .map(|(c, st)| (c.as_str(), st.as_str()))
        .collect();
    assert_eq!(
        seen,
        [
            ("upload", "open:9001"),
            ("upload", "open:9001"),
            ("finish", "finishing:9001")
        ],
        "open is recorded before the first upload and finishing before the finish"
    );
}

#[tokio::test]
async fn a_report_left_open_by_a_crash_is_cancelled_and_the_case_starts_afresh() {
    let s = Server::new("ct-crash");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-12", true, false);
    let (n, url) = serve().await;
    queue(&s, "post", "post-12");
    // As if the server died after /submit gave report 777 and before anything else was written.
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "UPDATE cybertip_cases SET state = 'open', report_id = 777",
                [],
            )
            .unwrap();
    });
    assert!(run(&s, &settings(&url)).await);
    let g = n.lock().unwrap();
    assert_eq!(g.calls[0], "retract");
    assert!(g.retracted.contains(&777));
    assert_eq!(g.calls.iter().filter(|c| *c == "submit").count(), 1);
    assert_eq!(g.finished.len(), 1);
    drop(g);
    assert_eq!(
        case(&s, "post-12").4,
        Some(9001),
        "reported once, as a new report"
    );
}

#[tokio::test]
async fn retry_makes_a_waiting_case_due_but_never_turns_a_finishing_case_into_a_new_report() {
    let s = Server::new("ct-retry-cmd");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-13", true, false);
    make_post(&s, &pat.id, "post-14", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().finish_not_processed = 1;
    queue(&s, "post", "post-13");
    assert!(run(&s, &set).await);
    assert_eq!(case(&s, "post-13").0, "finishing");
    // A second case that NCMEC rejected outright.
    queue(&s, "post", "post-14");
    n.lock().unwrap().reject_report = true;
    assert!(run(&s, &set).await);
    assert_eq!(case(&s, "post-14").0, "failed");

    let changed = s
        .state
        .with_db(|db| waypoint_server::cybertip_cases::retry_all(db).unwrap());
    assert_eq!(changed, 2);
    assert_eq!(
        case(&s, "post-13").0,
        "finishing",
        "still only to be finished"
    );
    assert_eq!(case(&s, "post-13").4, Some(9001));
    assert_eq!(
        case(&s, "post-14").0,
        "queued",
        "a rejected case may be tried afresh"
    );
    assert_eq!(case(&s, "post-14").4, None);

    n.lock().unwrap().reject_report = false;
    while run(&s, &set).await {}
    let g = n.lock().unwrap();
    assert_eq!(g.finished.len(), 2);
    assert_eq!(
        g.calls.iter().filter(|c| *c == "submit").count(),
        3,
        "one report for the first case, two tries for the second"
    );
}

#[tokio::test]
async fn a_report_that_keeps_vanishing_waits_between_tries_and_is_not_sent_in_a_loop() {
    let s = Server::new("ct-vanish");
    let pat = s.person("pat").await;
    make_post(&s, &pat.id, "post-15", true, false);
    let (n, url) = serve().await;
    let set = settings(&url);
    n.lock().unwrap().finish_code = Some(5001);
    queue(&s, "post", "post-15");
    assert!(run(&s, &set).await);
    let (state, tries, _, why, report) = case(&s, "post-15");
    assert_eq!((state.as_str(), tries, report), ("queued", 1, None));
    assert!(why.contains("starting again"), "{why}");
    assert!(!run(&s, &set).await, "it waits before the next try");
    assert_eq!(
        n.lock()
            .unwrap()
            .calls
            .iter()
            .filter(|c| *c == "submit")
            .count(),
        1
    );
}

/// A profile can be the subject of a second incident long after the first was sent.
#[tokio::test]
async fn a_later_confirmed_hold_on_the_same_item_gets_a_case_of_its_own() {
    let s = Server::new("cybertip-again");
    assert!(queue(&s, "profile", "acc"));
    assert!(!queue(&s, "profile", "acc"), "once per incident");
    s.state.with_db(|db| {
        db.conn()
            .execute(
                "UPDATE cybertip_cases SET state = 'sent', report_id = 7",
                [],
            )
            .unwrap();
        // A hold that began after that report was made, now confirmed.
        db.conn()
            .execute(
                "INSERT INTO child_holds (kind, item_id, started_ms, outcome)
                 VALUES ('profile', 'acc', 1700000200000, 'confirmed')",
                [],
            )
            .unwrap();
    });
    assert!(s
        .state
        .with_db(|db| enqueue(db, "profile", "acc", 1_700_000_300_000).unwrap()));
    assert!(
        !s.state
            .with_db(|db| enqueue(db, "profile", "acc", 1_700_000_400_000).unwrap()),
        "and once"
    );
    let n = s.state.with_db(|db| counts(db).unwrap());
    assert_eq!(
        (n.waiting, n.sent),
        (1, 1),
        "the first report stays on record"
    );
}
