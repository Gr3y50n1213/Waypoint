//! The cases waiting to be reported to NCMEC (ADR 0034). A case is made when a child-safety hold
//! is confirmed by three independent members (`moderation::confirm_if_agreed`); it holds only the
//! kind and id of the item, never its content. A worker on the primary node gathers what the
//! server holds for the item (from the live tables, or from the evidence store after the poster
//! deleted it), sends it through `cybertip`, and records only NCMEC's report number. Nobody opens
//! the material (ADR 0029). With no NCMEC settings the cases wait; `doctor` and `stats` say so
//! without naming any item.
//!
//! **One report per case.** The state is written down before each step that cannot be undone:
//! `open` as soon as NCMEC gives a report number (after a crash the open report is retracted), and
//! `finishing` just before the finish is asked for. A case in `finishing` is only ever finished
//! again, never opened anew, whatever fails ("already finished" counts as done); only NCMEC saying
//! the report is gone starts it over. The table is copied between a cluster's nodes (it holds no
//! reporter identity), so a node that takes over as primary knows what was sent.

use crate::cybertip::{
    Client, Failure, Material, MaterialFile, Settings, MAX_FILES, MAX_FILE_BYTES, MAX_TOTAL_BYTES,
};
use crate::db::Db;
use crate::routes::Shared;
use crate::{lock, now_ms};
use rusqlite::{params, OptionalExtension};
use serde_json::Value;

/// Kinds whose material can be gathered. Others are recorded and skipped, so the operator sees
/// the gap instead of a silent success.
const KINDS: &[&str] = &["post", "comment", "profile"];
/// From this many tries a case is called stuck, and `doctor` asks for attention.
const STUCK_AFTER: i64 = 10;
/// The most media keys read from one post body.
const MAX_KEYS: usize = 40;
/// States in which a case is still to be worked on.
const WAITING: &str = "('queued', 'open', 'finishing')";

/// Makes the case for a confirmed hold. Idempotent: a hold confirmed again changes nothing.
pub fn enqueue(db: &Db, kind: &str, item_id: &str, now: i64) -> rusqlite::Result<bool> {
    let supported = KINDS.contains(&kind);
    let (state, why) = if supported {
        ("queued", "")
    } else {
        ("skipped", "this kind of item cannot be sent yet")
    };
    // A case already finished with belongs to an earlier incident: when a hold begun since it
    // was made is confirmed, it stays on record under its own number and a new one is made.
    db.0.execute(
        "UPDATE cybertip_cases SET item_id = item_id || '#' || case_id
         WHERE kind = ?1 AND item_id = ?2 AND state IN ('sent', 'skipped') AND created_ms <
           (SELECT COALESCE(MAX(started_ms), 0) FROM child_holds WHERE kind = ?1 AND item_id = ?2)",
        params![kind, item_id],
    )?;
    let n = db.0.execute(
        "INSERT OR IGNORE INTO cybertip_cases (kind, item_id, state, last_error, created_ms)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![kind, item_id, state, why, now],
    )?;
    if n > 0 {
        crate::moderation::log(db, kind, item_id, "cybertip_queued", why, now)?;
    }
    Ok(n > 0)
}

/// Something more was taken down under a hold already confirmed (a profile filled again). A case
/// still waiting to be gathered takes it along; otherwise a case of its own is queued, which sends
/// everything kept. An open hold needs nothing here: its confirmation makes the case.
pub(crate) fn more_kept(db: &Db, kind: &str, item_id: &str, now: i64) -> rusqlite::Result<bool> {
    let due: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM child_holds
                 WHERE kind = ?1 AND item_id = ?2 AND outcome = 'confirmed')
           AND NOT EXISTS(SELECT 1 FROM child_holds
                 WHERE kind = ?1 AND item_id = ?2 AND outcome = 'held')
           AND NOT EXISTS(SELECT 1 FROM cybertip_cases WHERE kind = ?1 AND state = 'queued'
                 AND (item_id = ?2 OR substr(item_id, 1, length(?2) + 1) = ?2 || '#'))",
        params![kind, item_id],
        |r| r.get(0),
    )?;
    if !due {
        return Ok(false);
    }
    let n = db.0.execute(
        "INSERT OR IGNORE INTO cybertip_cases (kind, item_id, created_ms)
         VALUES (?1, ?2 || '#' || ?3, ?3)",
        params![kind, item_id, now],
    )?;
    if n > 0 {
        let why = "more was taken down after the case was made";
        crate::moderation::log(db, kind, item_id, "cybertip_queued", why, now)?;
    }
    Ok(n > 0)
}

/// The item a case is about: a later case of the same item carries a number after `#`.
fn item_of(case_item: &str) -> &str {
    case_item.split('#').next().unwrap_or(case_item)
}

#[derive(Debug, Default, PartialEq)]
pub struct Counts {
    pub waiting: i64,
    pub stuck: i64,
    pub failed: i64,
    pub sent: i64,
    pub skipped: i64,
}

pub fn counts(db: &Db) -> rusqlite::Result<Counts> {
    let n = |sql: &str| -> rusqlite::Result<i64> { db.0.query_row(sql, [], |r| r.get(0)) };
    Ok(Counts {
        waiting: n(&format!(
            "SELECT COUNT(*) FROM cybertip_cases WHERE state IN {WAITING}"
        ))?,
        stuck: db.0.query_row(
            &format!(
                "SELECT COUNT(*) FROM cybertip_cases WHERE state IN {WAITING}
                   AND (attempts >= ?1 OR attention = 1)"
            ),
            [STUCK_AFTER],
            |r| r.get(0),
        )?,
        failed: n("SELECT COUNT(*) FROM cybertip_cases WHERE state = 'failed'")?,
        sent: n("SELECT COUNT(*) FROM cybertip_cases WHERE state = 'sent'")?,
        skipped: n("SELECT COUNT(*) FROM cybertip_cases WHERE state = 'skipped'")?,
    })
}

/// Lines for `doctor`: (fine, text). Content-free: counts only.
pub fn doctor_lines(db: &Db) -> Vec<(bool, String)> {
    let c = match counts(db) {
        Ok(c) => c,
        Err(e) => {
            return vec![(
                false,
                format!("child-safety reporting to NCMEC: the case list cannot be read ({e})"),
            )]
        }
    };
    let line = format!(
        "{} waiting, {} stuck, {} failed, {} sent, {} not sendable",
        c.waiting, c.stuck, c.failed, c.sent, c.skipped
    );
    match Settings::from_env() {
        Err(e) => vec![(false, format!("child-safety reporting to NCMEC is set up wrongly: {e}"))],
        Ok(None) if c.waiting > 0 => vec![(
            false,
            format!("{} child-safety reports are waiting and sending is OFF (register with NCMEC, then set WAYPOINT_NCMEC_*; docs/adr/0034-automatic-reports-to-ncmec.md)", c.waiting),
        )],
        Ok(None) => vec![(c.failed == 0 && c.skipped == 0, format!("child-safety reporting to NCMEC is off; {line}"))],
        Ok(Some(_)) => vec![(
            c.stuck == 0 && c.failed == 0 && c.skipped == 0,
            format!("child-safety reporting to NCMEC is on; {line}"),
        )],
    }
}

/// The key to one media file in a public post.
#[derive(Clone)]
struct MediaKey {
    id: String,
    ext: &'static str,
    key: Vec<u8>,
}

/// One stored media file of an item, not yet read.
#[derive(Clone)]
struct MediaRef {
    id: String,
    size: i64,
    created_ms: i64,
}

/// What is found for an item before its media is read: the item's own text, and a list of media to
/// fetch one at a time, so the database lock is never held while pictures are read and opened.
pub struct Head {
    pub material: Material,
    media: Vec<MediaRef>,
    held: bool,
    keys: Vec<MediaKey>,
}

/// Everything the server holds for an item, as bytes. None when nothing is held. The worker uses
/// `gather_head` and reads media a file at a time; this is the same in one call.
pub fn gather(db: &Db, kind: &str, id: &str) -> rusqlite::Result<Option<Material>> {
    let Some(head) = gather_head(db, kind, id)? else {
        return Ok(None);
    };
    let Head {
        mut material,
        media,
        held,
        keys,
    } = head;
    let mut total = material.files.iter().map(|f| f.bytes.len()).sum::<usize>();
    for (n, r) in media.iter().enumerate() {
        if over_budget(material.files.len(), total, r.size) {
            material.left_out += 1;
            continue;
        }
        if let Some(sealed) = fetch_media(db, held, &material.item_id, r)? {
            total += sealed.len();
            material.files.push(media_file(&keys, n, r, sealed));
        }
    }
    Ok(Some(material))
}

/// Whether one more file of `size` bytes would pass the limits.
fn over_budget(files: usize, total: usize, size: i64) -> bool {
    let size = usize::try_from(size).unwrap_or(usize::MAX);
    files >= MAX_FILES || size > MAX_FILE_BYTES || total.saturating_add(size) > MAX_TOTAL_BYTES
}

pub fn gather_head(db: &Db, kind: &str, id: &str) -> rusqlite::Result<Option<Head>> {
    // A set-aside or follow-up case is numbered after `#`; what is kept is under the item itself.
    let id = item_of(id);
    let head = match kind {
        "post" => gather_post(db, id)?,
        "comment" => gather_comment(db, id)?,
        "profile" => gather_profile(db, id)?,
        _ => None,
    };
    let Some(mut head) = head else {
        return Ok(None);
    };
    if let Some(a) = &head.material.account_id {
        head.material.username =
            db.0.query_row(
                "SELECT username FROM accounts WHERE account_id = ?1",
                [a],
                |r| r.get(0),
            )
            .optional()?;
    }
    Ok(Some(head))
}

struct Row {
    owner: String,
    epoch: i64,
    body: Vec<u8>,
    created_ms: i64,
}

fn read_row(r: &rusqlite::Row) -> rusqlite::Result<Row> {
    Ok(Row {
        owner: r.get(0)?,
        epoch: r.get(1)?,
        body: r.get(2)?,
        created_ms: r.get(3)?,
    })
}

fn text_file(name: &str, readable: bool, bytes: Vec<u8>, ms: i64) -> MaterialFile {
    let ext = if readable { "json" } else { "sealed" };
    MaterialFile {
        name: format!("{name}.{ext}"),
        bytes,
        readable,
        stored_ms: ms,
    }
}

fn gather_post(db: &Db, id: &str) -> rusqlite::Result<Option<Head>> {
    let live =
        db.0.query_row(
            "SELECT owner_id, epoch, body, created_ms FROM posts WHERE post_id = ?1",
            [id],
            read_row,
        )
        .optional()?;
    let (row, held) = match live {
        Some(r) => (r, false),
        None => match db
            .0
            .query_row(
                "SELECT author_id, epoch, body, created_ms FROM held_evidence WHERE kind = 'post' AND item_id = ?1",
                [id],
                read_row,
            )
            .optional()?
        {
            Some(r) => (r, true),
            None => return Ok(None),
        },
    };
    let public = row.epoch == 0;
    // Only what the post's own owner stored: anyone may upload media under a post id that does
    // not exist yet, and a stranger's upload must not be listed under the owner.
    let (table, owned) = if held {
        ("held_media", "")
    } else {
        ("media", "AND owner_id = ?2")
    };
    let mut st = db.0.prepare(&format!(
        "SELECT media_id, size, created_ms FROM {table} WHERE post_id = ?1 {owned} ORDER BY created_ms, media_id"
    ))?;
    let map = |r: &rusqlite::Row| {
        Ok(MediaRef {
            id: r.get(0)?,
            size: r.get(1)?,
            created_ms: r.get(2)?,
        })
    };
    let media: Vec<MediaRef> = if held {
        st.query_map([id], map)?.collect::<Result<_, _>>()?
    } else {
        st.query_map(params![id, row.owner], map)?
            .collect::<Result<_, _>>()?
    };
    let keys = if public {
        media_keys(&row.body)
    } else {
        Vec::new()
    };
    Ok(Some(Head {
        material: Material {
            kind: "post".into(),
            item_id: id.into(),
            incident_ms: row.created_ms,
            account_id: Some(row.owner),
            username: None,
            public,
            files: vec![text_file("post", public, row.body, row.created_ms)],
            left_out: 0,
        },
        media,
        held,
        keys,
    }))
}

/// One stored media file's sealed bytes, read on its own so the lock is held only for the read.
fn fetch_media(
    db: &Db,
    held: bool,
    post_id: &str,
    r: &MediaRef,
) -> rusqlite::Result<Option<Vec<u8>>> {
    let table = if held { "held_media" } else { "media" };
    db.0.query_row(
        &format!("SELECT bytes FROM {table} WHERE media_id = ?1 AND post_id = ?2"),
        params![r.id, post_id],
        |row| row.get(0),
    )
    .optional()
}

/// Opens a media file with the key from the public post body if there is one; otherwise it goes
/// as the sealed bytes it is, marked unreadable.
fn media_file(keys: &[MediaKey], n: usize, r: &MediaRef, sealed: Vec<u8>) -> MaterialFile {
    let opened = keys.iter().find(|k| k.id == r.id).and_then(|k| {
        waypoint_core::media::open(&k.id, &k.key, &sealed)
            .ok()
            .map(|plain| (plain, k.ext))
    });
    match opened {
        Some((plain, ext)) => MaterialFile {
            name: format!("media-{n}.{ext}"),
            bytes: plain,
            readable: true,
            stored_ms: r.created_ms,
        },
        None => MaterialFile {
            name: format!("media-{n}.sealed"),
            bytes: sealed,
            readable: false,
            stored_ms: r.created_ms,
        },
    }
}

/// The media a public post's body lists, wherever in it they are: photos and videos, a video's
/// still, a route's map pictures. Any object with a media id and a 32-byte key counts.
fn media_keys(body: &[u8]) -> Vec<MediaKey> {
    let Ok(j) = serde_json::from_slice::<Value>(body) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    collect_keys(&j, &mut out, 0);
    out
}

fn collect_keys(v: &Value, out: &mut Vec<MediaKey>, depth: usize) {
    use base64::Engine;
    if depth > 8 || out.len() >= MAX_KEYS {
        return;
    }
    match v {
        Value::Object(m) => {
            if let (Some(id), Some(key)) = (
                m.get("id").and_then(Value::as_str),
                m.get("key").and_then(Value::as_str),
            ) {
                if waypoint_core::media::valid_id(id) && !out.iter().any(|k| k.id == id) {
                    if let Ok(k) = base64::engine::general_purpose::STANDARD.decode(key) {
                        if k.len() == 32 {
                            let ext = match m.get("kind").and_then(Value::as_str) {
                                Some("video") => "mp4",
                                Some("photo") | None => "webp",
                                Some(_) => "bin",
                            };
                            out.push(MediaKey {
                                id: id.to_string(),
                                ext,
                                key: k,
                            });
                        }
                    }
                }
            }
            for child in m.values() {
                collect_keys(child, out, depth + 1);
            }
        }
        Value::Array(a) => {
            for child in a {
                collect_keys(child, out, depth + 1);
            }
        }
        _ => {}
    }
}

fn gather_comment(db: &Db, id: &str) -> rusqlite::Result<Option<Head>> {
    let found =
        db.0.query_row(
            "SELECT author_id, epoch, body, created_ms FROM comments WHERE comment_id = ?1",
            [id],
            read_row,
        )
        .optional()?;
    let found = match found {
        Some(r) => Some(r),
        None => db
            .0
            .query_row(
                "SELECT author_id, epoch, body, created_ms FROM held_evidence WHERE kind = 'comment' AND item_id = ?1",
                [id],
                read_row,
            )
            .optional()?,
    };
    Ok(found.map(|r| Head {
        material: Material {
            kind: "comment".into(),
            item_id: id.into(),
            incident_ms: r.created_ms,
            account_id: Some(r.owner),
            username: None,
            public: r.epoch == 0,
            files: vec![text_file("comment", r.epoch == 0, r.body, r.created_ms)],
            left_out: 0,
        },
        media: Vec::new(),
        held: false,
        keys: Vec::new(),
    }))
}

/// One kept copy of something that was on a held profile.
struct ProfileCopy {
    kind: String,
    epoch: i64,
    body: Vec<u8>,
    created_ms: i64,
    /// None: made before this was recorded.
    readable: Option<bool>,
}

/// A held profile: its bio, avatar and cover as `hold_profile` copied them (kept by account id),
/// with any put up and taken down again while the hold stood. Whether each can be read was settled
/// when it was copied. A copy from before that was recorded is called readable only when it is
/// unlocked and the profile is public now: a private profile's text may be sealed under epoch 0.
fn gather_profile(db: &Db, account: &str) -> rusqlite::Result<Option<Head>> {
    let mut st = db.0.prepare(
        "SELECT kind, epoch, body, created_ms, readable FROM held_evidence
         WHERE item_id = ?1 AND kind LIKE 'profile%' ORDER BY kind",
    )?;
    let mut rows: Vec<ProfileCopy> = st
        .query_map([account], |r| {
            Ok(ProfileCopy {
                kind: r.get(0)?,
                epoch: r.get(1)?,
                body: r.get(2)?,
                created_ms: r.get(3)?,
                readable: r.get(4)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    if rows.is_empty() {
        return Ok(None);
    }
    let open_now =
        db.0.query_row(
            "SELECT is_public FROM profiles WHERE account_id = ?1",
            [account],
            |r| r.get::<_, bool>(0),
        )
        .optional()?
        .unwrap_or(false);
    for r in &mut rows {
        r.readable = r.readable.or(Some(r.epoch == 0 && open_now));
    }
    // The profile was public when its text was kept readable (an older copy: it is public now).
    let public = rows
        .iter()
        .any(|r| r.kind.split('#').next() == Some("profile") && r.readable == Some(true));
    let incident = rows.iter().map(|r| r.created_ms).min().unwrap_or(0);
    let mut seen = std::collections::HashMap::new();
    let files: Vec<MaterialFile> = rows
        .into_iter()
        .map(|copy| {
            let readable = copy.readable == Some(true);
            let part = match copy.kind.split('#').next() {
                Some("profile_avatar") => "avatar",
                Some("profile_cover") => "cover",
                _ => "bio",
            };
            let n = seen.entry(part).and_modify(|n| *n += 1).or_insert(1);
            let number = if *n > 1 {
                format!("-{n}")
            } else {
                String::new()
            };
            let ext = if readable { "bin" } else { "sealed" };
            MaterialFile {
                name: format!("{part}{number}.{ext}"),
                bytes: copy.body,
                readable,
                stored_ms: copy.created_ms,
            }
        })
        .collect();
    Ok(Some(Head {
        material: Material {
            kind: "profile".into(),
            item_id: account.into(),
            incident_ms: incident,
            account_id: Some(account.into()),
            username: None,
            public,
            files,
            left_out: 0,
        },
        media: Vec::new(),
        held: false,
        keys: Vec::new(),
    }))
}

/// The same as `gather`, for the worker: media is read one file at a time with the lock held only
/// for each read, and opened off the async threads.
async fn gather_async(s: &Shared, kind: &str, id: &str) -> rusqlite::Result<Option<Material>> {
    let head = gather_head(&lock(&s.db), kind, id)?;
    let Some(Head {
        mut material,
        media,
        held,
        keys,
    }) = head
    else {
        return Ok(None);
    };
    let mut total = material.files.iter().map(|f| f.bytes.len()).sum::<usize>();
    for (n, r) in media.into_iter().enumerate() {
        if over_budget(material.files.len(), total, r.size) {
            material.left_out += 1;
            continue;
        }
        let sealed = fetch_media(&lock(&s.db), held, &material.item_id, &r)?;
        let Some(sealed) = sealed else { continue };
        total += sealed.len();
        let keys = keys.clone();
        let file = tokio::task::spawn_blocking(move || media_file(&keys, n, &r, sealed))
            .await
            // The blocking task panicked or was cancelled.
            .map_err(|_| rusqlite::Error::UnwindingPanic)?;
        material.files.push(file);
    }
    Ok(Some(material))
}

struct Due {
    case_id: i64,
    kind: String,
    item_id: String,
    state: String,
    report_id: Option<i64>,
    attempts: i64,
    attention: bool,
}

fn next_due(db: &Db, now: i64) -> rusqlite::Result<Option<Due>> {
    db.0.query_row(
        &format!(
            "SELECT case_id, kind, item_id, state, report_id, attempts, attention FROM cybertip_cases
             WHERE state IN {WAITING} AND next_ms <= ?1 ORDER BY next_ms, case_id LIMIT 1"
        ),
        [now],
        |r| {
            Ok(Due {
                case_id: r.get(0)?,
                kind: r.get(1)?,
                item_id: r.get(2)?,
                state: r.get(3)?,
                report_id: r.get(4)?,
                attempts: r.get(5)?,
                attention: r.get::<_, i64>(6)? != 0,
            })
        },
    )
    .optional()
}

/// 1 minute, doubling, at most 6 hours.
fn backoff_ms(attempts: i64) -> i64 {
    (60_000i64 << attempts.clamp(0, 9)).min(6 * 3_600_000)
}

/// How one try ended, as it is written on the case.
struct Outcome<'a> {
    state: &'a str,
    report: Option<i64>,
    why: &'a str,
    /// Wait this long before the next try.
    wait: i64,
    /// Whether this was a try that counts towards "stuck".
    tried: bool,
    /// Needs the operator (a refused login), whatever the count.
    attention: bool,
}

impl<'a> Outcome<'a> {
    fn new(state: &'a str, why: &'a str) -> Self {
        Outcome {
            state,
            report: None,
            why,
            wait: 0,
            tried: true,
            attention: false,
        }
    }
}

fn note(db: &Db, case_id: i64, o: &Outcome, now: i64) -> rusqlite::Result<()> {
    db.0.execute(
        "UPDATE cybertip_cases SET state = ?2, report_id = ?3, last_error = ?4, next_ms = ?5,
           attempts = attempts + ?6, attention = ?7,
           done_ms = CASE WHEN ?2 IN ('sent', 'failed', 'skipped') THEN ?8 ELSE done_ms END
         WHERE case_id = ?1",
        params![
            case_id,
            o.state,
            o.report,
            o.why,
            now + o.wait,
            i64::from(o.tried),
            i64::from(o.attention),
            now
        ],
    )?;
    Ok(())
}

/// What a try came to, before it is written down.
enum Settle {
    Sent(i64),
    /// Back in the queue with no report open.
    Requeue {
        why: String,
        wait: i64,
        attention: bool,
    },
    /// The report may be finished at NCMEC: only the finish is asked for again.
    Finishing {
        report: i64,
        why: String,
        wait: i64,
        attention: bool,
    },
    Failed(String),
    Skipped(String),
}

/// A try that failed with no report left open (or none opened).
fn after_failure(d: &Due, f: Failure) -> Settle {
    match f {
        Failure::Retry(why) => Settle::Requeue {
            why,
            wait: backoff_ms(d.attempts),
            attention: false,
        },
        Failure::Restart => restart(d),
        Failure::Credentials(why) => Settle::Requeue {
            why,
            wait: 3_600_000,
            attention: true,
        },
        Failure::Rejected(why) => Settle::Failed(why),
    }
}

/// NCMEC says the report is gone (retracted, or deleted after an hour unfinished): start again,
/// after the usual wait, so a report that keeps vanishing does not loop at full speed.
fn restart(d: &Due) -> Settle {
    Settle::Requeue {
        why: "the open report was gone; starting again".into(),
        wait: backoff_ms(d.attempts),
        attention: false,
    }
}

/// A finish that did not succeed. The finish may have reached NCMEC, so unless NCMEC says the
/// report is gone, the case stays `finishing` and keeps its report number: it is never opened
/// anew. `fresh` is true when this very try opened the report (so an outright refusal is final).
fn after_finish_failure(d: &Due, report: i64, f: Failure, fresh: bool) -> Settle {
    match f {
        Failure::Retry(why) => Settle::Finishing {
            report,
            why,
            wait: backoff_ms(d.attempts.min(3)),
            attention: false,
        },
        Failure::Credentials(why) => Settle::Finishing {
            report,
            why,
            wait: 3_600_000,
            attention: true,
        },
        Failure::Restart => restart(d),
        Failure::Rejected(why) if fresh => Settle::Failed(why),
        Failure::Rejected(why) => Settle::Finishing {
            report,
            why,
            wait: 6 * 3_600_000,
            attention: true,
        },
    }
}

/// Writes a try's end into the database, with its log line, in one transaction.
fn record(db: &Db, d: &Due, settle: &Settle, now: i64) -> rusqlite::Result<()> {
    let tx = db.0.unchecked_transaction()?;
    let item = item_of(&d.item_id);
    let log = |action: &str, why: &str| crate::moderation::log(db, &d.kind, item, action, why, now);
    match settle {
        Settle::Sent(report) => {
            note(
                db,
                d.case_id,
                &Outcome {
                    report: Some(*report),
                    ..Outcome::new("sent", "")
                },
                now,
            )?;
            log("cybertip_sent", &format!("NCMEC report number {report}"))?;
        }
        Settle::Requeue {
            why,
            wait,
            attention,
        } => {
            note(
                db,
                d.case_id,
                &Outcome {
                    wait: *wait,
                    attention: *attention,
                    ..Outcome::new("queued", why)
                },
                now,
            )?;
            if *attention && !d.attention {
                log("cybertip_blocked", why)?;
            }
        }
        Settle::Finishing {
            report,
            why,
            wait,
            attention,
        } => {
            let o = Outcome {
                report: Some(*report),
                wait: *wait,
                attention: *attention,
                ..Outcome::new("finishing", why)
            };
            note(db, d.case_id, &o, now)?;
            if *attention && !d.attention {
                log("cybertip_blocked", why)?;
            }
        }
        Settle::Failed(why) => {
            note(
                db,
                d.case_id,
                &Outcome {
                    attention: true,
                    ..Outcome::new("failed", why)
                },
                now,
            )?;
            log("cybertip_failed", why)?;
        }
        Settle::Skipped(why) => {
            note(
                db,
                d.case_id,
                &Outcome {
                    tried: false,
                    ..Outcome::new("skipped", why)
                },
                now,
            )?;
            log("cybertip_skipped", why)?;
        }
    }
    tx.commit()
}

/// Works on the next case that is due. True when it did, so the caller may go straight on.
pub async fn work_once(s: &Shared, settings: &Settings, client: &Client) -> rusqlite::Result<bool> {
    let now = now_ms() as i64;
    let due = {
        let db = lock(&s.db);
        if crate::cluster::is_copy(&db.0).unwrap_or(true) {
            return Ok(false);
        }
        next_due(&db, now)?
    };
    let Some(d) = due else { return Ok(false) };
    let settle = match (d.state.as_str(), d.report_id) {
        // The finish may have gone through: ask for it again, never open another report.
        ("finishing", Some(report)) => match client.finish(report).await {
            Ok(()) => Settle::Sent(report),
            Err(f) => after_finish_failure(&d, report, f, false),
        },
        (state, previous) => {
            if let (Some(report), "open") = (previous, state) {
                // A crash left it open and unfinished: cancel it and start this case afresh.
                let _ = client.retract(report).await;
            }
            fresh(s, settings, client, &d, now).await?
        }
    };
    record(&lock(&s.db), &d, &settle, now)?;
    Ok(true)
}

/// A new report for a case: gather, open, upload, finish, writing down `open` and `finishing`
/// before the steps they stand for. If a write fails, the open report is cancelled and the error
/// goes up (the case stays as it was and is tried again).
async fn fresh(
    s: &Shared,
    settings: &Settings,
    client: &Client,
    d: &Due,
    now: i64,
) -> rusqlite::Result<Settle> {
    let Some(m) = gather_async(s, &d.kind, &d.item_id).await? else {
        return Ok(Settle::Skipped("nothing is held to send".into()));
    };
    let report = match client.open_report(settings, &m, now).await {
        Ok(r) => r,
        Err(f) => return Ok(after_failure(d, f)),
    };
    let wrote = note(
        &lock(&s.db),
        d.case_id,
        &Outcome {
            report: Some(report),
            tried: false,
            ..Outcome::new("open", "")
        },
        now,
    );
    if let Err(e) = wrote {
        let _ = client.retract(report).await;
        return Err(e);
    }
    if let Err(f) = client.upload_files(report, &m).await {
        let _ = client.retract(report).await;
        return Ok(after_failure(d, f));
    }
    let wrote = note(
        &lock(&s.db),
        d.case_id,
        &Outcome {
            report: Some(report),
            tried: false,
            ..Outcome::new("finishing", "")
        },
        now,
    );
    if let Err(e) = wrote {
        let _ = client.retract(report).await;
        return Err(e);
    }
    Ok(match client.finish(report).await {
        Ok(()) => Settle::Sent(report),
        Err(f) => {
            if matches!(f, Failure::Rejected(_)) {
                let _ = client.retract(report).await;
            }
            after_finish_failure(d, report, f, true)
        }
    })
}

/// Makes waiting cases due now with their counts cleared, and failed ones queued again. A case in
/// `finishing` stays `finishing` with its report number, so it is finished, not reported anew.
pub fn retry_all(db: &Db) -> rusqlite::Result<usize> {
    let a = db.0.execute(
        &format!(
            "UPDATE cybertip_cases SET next_ms = 0, attempts = 0, attention = 0
             WHERE state IN {WAITING}"
        ),
        [],
    )?;
    let b = db.0.execute(
        "UPDATE cybertip_cases SET state = 'queued', next_ms = 0, attempts = 0, attention = 0,
           last_error = '', report_id = NULL WHERE state = 'failed'",
        [],
    )?;
    Ok(a + b)
}

/// Starts the worker when NCMEC settings are present. With none it does nothing; with half of
/// them it says why and does nothing (`doctor` says it too).
pub fn start(s: Shared) {
    let settings = match Settings::from_env() {
        Ok(Some(x)) => x,
        Ok(None) => return,
        Err(e) => {
            eprintln!("waypoint-server: reporting to NCMEC is not started: {e}");
            return;
        }
    };
    let client = match Client::new(&settings) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("waypoint-server: reporting to NCMEC is not started: {e}");
            return;
        }
    };
    tokio::spawn(async move {
        loop {
            while work_once(&s, &settings, &client).await.unwrap_or_else(|e| {
                eprintln!("waypoint-server: a report to NCMEC could not be recorded: {e}");
                false
            }) {}
            tokio::time::sleep(std::time::Duration::from_secs(30)).await;
        }
    });
}

/// `waypoint-server cybertip status | check | retry`, on the server only.
pub fn command(config: &crate::Config, args: &[String]) -> i32 {
    let state = match crate::AppState::open(config.clone()) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            return 1;
        }
    };
    match args.first().map(String::as_str) {
        Some("status") => {
            for (_, line) in state.with_db(doctor_lines) {
                println!("{line}");
            }
            0
        }
        Some("retry") => match state.with_db(retry_all) {
            Ok(n) => {
                println!("{n} cases are due again");
                0
            }
            Err(e) => {
                eprintln!("waypoint-server: {e}");
                1
            }
        },
        Some("check") => check(),
        _ => {
            eprintln!("usage: waypoint-server cybertip status | check | retry");
            2
        }
    }
}

/// Asks NCMEC's `/status` whether the login works (nothing is sent).
fn check() -> i32 {
    let settings = match Settings::from_env() {
        Ok(Some(s)) => s,
        Ok(None) => {
            eprintln!("WAYPOINT_NCMEC_URL is not set: reporting is off");
            return 1;
        }
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    let result = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())
        .and_then(|rt| {
            let client = Client::new(&settings)?;
            rt.block_on(client.status()).map_err(|f| format!("{f:?}"))
        });
    match result {
        Ok(()) => {
            println!("ok: NCMEC accepted the login");
            0
        }
        Err(e) => {
            eprintln!("FIX: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine;

    fn key_json(id: &str, kind: &str) -> serde_json::Value {
        let b = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
        serde_json::json!({"id": id, "kind": kind, "key": b})
    }

    #[test]
    fn keys_are_found_wherever_the_post_lists_media() {
        let a = "a".repeat(32);
        let b = "b".repeat(32);
        let c = "c".repeat(32);
        let body = serde_json::json!({
            "media": [key_json(&a, "photo"), {"id": &b, "kind": "video", "key": base64::engine::general_purpose::STANDARD.encode([7u8; 32]),
                       "poster": key_json(&c, "photo")}],
            "maps": [key_json(&a, "photo")],
            "notes": [{"id": "not-an-id", "key": "AAAA"}, {"id": &"d".repeat(32), "key": "short"}],
        });
        let keys = media_keys(&serde_json::to_vec(&body).unwrap());
        let found: Vec<_> = keys
            .iter()
            .map(|k| (k.id.chars().next().unwrap(), k.ext))
            .collect();
        assert_eq!(
            found,
            [('a', "webp"), ('b', "mp4"), ('c', "webp")],
            "each id once, bad keys and ids ignored"
        );
        assert!(media_keys(b"not json").is_empty());
    }

    #[test]
    fn the_limits_count_files_bytes_and_size() {
        assert!(!over_budget(0, 0, 10));
        assert!(over_budget(MAX_FILES, 0, 10));
        assert!(over_budget(
            0,
            0,
            i64::try_from(MAX_FILE_BYTES).unwrap() + 1
        ));
        assert!(over_budget(1, MAX_TOTAL_BYTES - 5, 10));
        assert!(over_budget(0, 0, -1), "a size that is not a size is over");
    }

    #[test]
    fn the_wait_grows_and_is_capped() {
        assert_eq!(backoff_ms(0), 60_000);
        assert_eq!(backoff_ms(3), 480_000);
        assert_eq!(backoff_ms(1_000), 6 * 3_600_000);
        assert_eq!(backoff_ms(-5), 60_000);
    }
}
