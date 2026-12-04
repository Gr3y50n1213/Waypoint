//! Everything this server holds about an account, in one download (PLAN.md, "export";
//! `GET /v1/me/export`). Sealed items come out sealed, exactly as stored: the phone holds the keys
//! and can open them. Other people's content is not included, only what links them to you (who
//! you follow, what you cheered), as the export is about your data.

use crate::db::Db;
use crate::routes::{ApiError, Shared};
use crate::{lock, now_ms};
use axum::extract::State;
use axum::http::HeaderMap;
use axum::routing::get;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::types::ValueRef;
use serde_json::{json, Map, Value};

pub fn routes() -> Router<Shared> {
    Router::new().route("/v1/me/export", get(export))
}

/// Runs a query and turns each row into an object keyed by column name. Binary values become
/// base64 text.
fn rows(db: &Db, sql: &str, id: &str) -> rusqlite::Result<Vec<Value>> {
    let mut stmt = db.0.prepare(sql)?;
    let names: Vec<String> = stmt.column_names().map(|n| n.to_string()).collect();
    let mut out = Vec::new();
    let mut q = stmt.query([id])?;
    while let Some(r) = q.next()? {
        let mut m = Map::new();
        for (i, n) in names.iter().enumerate() {
            let v = match r.get_ref(i)? {
                ValueRef::Null => Value::Null,
                ValueRef::Integer(x) => json!(x),
                ValueRef::Real(x) => json!(x),
                ValueRef::Text(t) => json!(String::from_utf8_lossy(t)),
                ValueRef::Blob(b) => json!(B64.encode(b)),
            };
            m.insert(n.clone(), v);
        }
        out.push(Value::Object(m));
    }
    Ok(out)
}

/// What the export holds, section by section. Each query takes the account id as ?1.
const SECTIONS: &[(&str, &str)] = &[
    ("account", "SELECT account_id, username, created_ms FROM accounts WHERE account_id = ?1"),
    ("profile", "SELECT display_name, bio, bio_sealed, is_public, findable, avatar, cover, updated_ms,
        photo_rev, avatar_epoch, cover_epoch, bio_locked, bio_locked_epoch, medals_shown, medals_locked,
        medals_locked_epoch, badge_club, followers_shown, following_shown, requests_shown
        FROM profiles WHERE account_id = ?1"),
    // Sealed notes left for you that your phone has not cleared yet, as stored.
    ("inbox", "SELECT id, note, created_ms FROM inbox WHERE recipient_id = ?1"),
    ("conversations_started", "SELECT conv_id, kind, created_ms FROM conversations WHERE created_by = ?1"),
    ("invite_used", "SELECT created_ms, used_ms FROM invites WHERE used_by = ?1"),
    // Keys your phone sealed for others: which group and when, not the envelopes (theirs).
    ("keys_you_sealed", "SELECT scope, epoch, created_ms FROM group_keys WHERE sealed_by = ?1"),
    ("email", "SELECT email, verified FROM account_email WHERE account_id = ?1"),
    ("devices", "SELECT device_name, created_ms, last_seen_ms FROM sessions WHERE account_id = ?1"),
    ("identity_keys", "SELECT public, claim, sealed, created_ms FROM identities WHERE account_id = ?1"),
    // The encrypted backups themselves can be large; they are listed here and fetched one by one
    // through the backup API (GET /v1/blobs/{id}).
    ("backups", "SELECT blob_id, kind, seq, size, deleted, withdrawn, updated_ms FROM blobs WHERE account_id = ?1"),
    // Since when the member has said no to backing up health data; empty when they never did.
    ("health_backup_off", "SELECT since_ms FROM health_backup_off WHERE account_id = ?1"),
    // How many times the member has said no to it.
    ("health_backup_cycles", "SELECT cycles FROM health_backup_cycles WHERE account_id = ?1"),
    ("following", "SELECT a.username, f.accepted, f.created_ms FROM follows f JOIN accounts a ON a.account_id = f.followee_id WHERE f.follower_id = ?1"),
    ("followers", "SELECT a.username, f.accepted, f.created_ms FROM follows f JOIN accounts a ON a.account_id = f.follower_id WHERE f.followee_id = ?1"),
    ("blocked", "SELECT a.username, b.created_ms FROM blocks b JOIN accounts a ON a.account_id = b.blocked_id WHERE b.blocker_id = ?1"),
    ("follower_keys", "SELECT scope, epoch, envelope, created_ms FROM group_keys WHERE member_id = ?1"),
    ("posts", "SELECT post_id, kind, audience, epoch, body, signature, created_ms, updated_ms FROM posts WHERE owner_id = ?1"),
    ("comments", "SELECT comment_id, post_id, epoch, body, signature, created_ms FROM comments WHERE author_id = ?1"),
    ("cheers", "SELECT post_id, created_ms FROM cheers WHERE account_id = ?1"),
    ("notifications", "SELECT kind, target, created_ms, read FROM notifications WHERE account_id = ?1"),
    ("clubs", "SELECT club_id, role, status, since_ms FROM club_members WHERE account_id = ?1"),
    ("events", "SELECT event_id, club_id, audience, epoch, body, starts_ms, ends_ms, created_ms FROM events WHERE owner_id = ?1"),
    ("rsvps", "SELECT event_id, status, updated_ms FROM rsvps WHERE account_id = ?1"),
    ("conversations", "SELECT conv_id, role, joined_ms, muted, receipts, read_seq FROM conv_members WHERE account_id = ?1"),
    ("messages_sent", "SELECT conv_id, seq, message_id, epoch, body, signature, created_ms FROM messages WHERE sender_id = ?1"),
    ("segments", "SELECT segment_id, name, sport, geometry, distance_m, created_ms FROM segments WHERE owner_id = ?1"),
    ("efforts", "SELECT effort_id, segment_id, elapsed_ms, day, display_name, created_ms FROM efforts WHERE account_id = ?1"),
    ("public_routes", "SELECT route_id, name, sport, body, distance_m, created_ms FROM public_routes WHERE owner_id = ?1"),
    ("challenges_made", "SELECT challenge_id, club_id, title, kind, sport, target, starts_ms, ends_ms FROM challenges WHERE owner_id = ?1"),
    ("challenge_entries", "SELECT challenge_id, display_name, value, updated_ms FROM challenge_entries WHERE account_id = ?1"),
    ("push_targets", "SELECT kind, created_ms FROM push_targets WHERE account_id = ?1"),
    ("live_shares", "SELECT share_id, created_ms, last_ms FROM live_shares WHERE owner_id = ?1"),
    ("live_updates", "SELECT u.share_id, u.seq, u.body, u.time_ms FROM live_updates u JOIN live_shares l ON l.share_id = u.share_id WHERE l.owner_id = ?1"),
    ("live_watching", "SELECT share_id FROM live_viewers WHERE viewer_id = ?1"),
    ("passkeys", "SELECT credential_id, name, alg, sign_count, created_ms, last_used_ms, public_key, bundle FROM passkeys WHERE account_id = ?1"),
    // Reports still open: a settled report no longer says who made it (moderation.rs `settle`).
    ("reports_made", "SELECT target_kind, target_id, code, created_ms, status FROM reports WHERE reporter_id = ?1"),
    ("message_stops", "SELECT a.username, m.created_ms FROM message_stops m JOIN accounts a ON a.account_id = m.sender_id WHERE m.reporter_id = ?1"),
    // What moderation did about your things, your warnings and appeals, and how your own reports
    // were judged (the right of access covers decisions about you). Never a child-safety hold that
    // is still on: it is silent until it ends. No scores, which would hint at who reported.
    ("items_acted_on", "SELECT kind, item_id, state, rule, decided, updated_ms FROM mod_items WHERE owner_id = ?1 AND child_hold = 0 AND state <> 'none'"),
    ("strikes", "SELECT kind, item_id, given_ms, cleared FROM strikes WHERE account_id = ?1"),
    ("appeals", "SELECT kind, item_id, made_ms, outcome FROM appeals WHERE account_id = ?1"),
    ("reports_record", "SELECT upheld, overturned FROM reporter_stats WHERE account_id = ?1"),
    ("efforts_flagged", "SELECT effort_id FROM effort_flags WHERE account_id = ?1"),
    // Your photos and videos: which, how big and when. The bytes are left out to keep the file
    // small; your phone has them, and each can be fetched by its id (GET /v1/media/{id}).
    ("media", "SELECT media_id, post_id, size, created_ms FROM media WHERE owner_id = ?1"),
    // The keys and records that make your account verifiable, as stored.
    ("ledger_entries", "SELECT idx, day, leaf, entry FROM ledger_entries WHERE account_id = ?1"),
    ("ledger_state", "SELECT state FROM ledger_state WHERE account_id = ?1"),
    ("ledger_label", "SELECT label FROM ledger_labels WHERE account_id = ?1"),
    ("item_versions", "SELECT kind, item_id, version, stamp, deleted, deletion FROM item_versions WHERE owner_id = ?1"),
    ("groups_started", "SELECT scope, epoch, updated_ms FROM group_scopes WHERE owner_id = ?1"),
    ("mailboxes", "SELECT mailbox, epoch, envelope, created_ms FROM mailboxes WHERE owner_id = ?1"),
    ("closed_mailboxes", "SELECT mailbox FROM closed_mailboxes WHERE owner_id = ?1"),
    ("feed_token", "SELECT epoch, hash, signature FROM feed_tokens WHERE owner_id = ?1"),
    ("trusted_devices", "SELECT device_fp FROM device_trust WHERE account_id = ?1"),
];

pub fn export_of(db: &Db, account_id: &str) -> rusqlite::Result<Value> {
    let mut m = Map::new();
    m.insert("format".into(), json!("waypoint-export-v1"));
    m.insert("exported_ms".into(), json!(now_ms()));
    for (name, sql) in SECTIONS {
        m.insert((*name).into(), Value::Array(rows(db, sql, account_id)?));
    }
    Ok(Value::Object(m))
}

/// Downloads one account may ask for in an hour: each is the whole file, built in memory.
const EXPORTS_PER_HOUR: u32 = 10;

async fn export(State(s): State<Shared>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let account = crate::ratelimit::ClientAddr(c.account_id.clone());
    crate::ratelimit::costly(&s, Some(&account), "export", EXPORTS_PER_HOUR)?;
    let db = lock(&s.db);
    Ok(Json(export_of(&db, &c.account_id)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Tables that name an account but are left out of the download on purpose.
    const LEFT_OUT: &[(&str, &str)] = &[
        (
            "held_evidence",
            "child-safety evidence: the law may restrict access while it is kept",
        ),
        (
            "child_holds",
            "no longer names anyone (reporter_id is not written)",
        ),
        (
            "hold_starters",
            "who started a hold: your reports are in reports_made",
        ),
        (
            "co_reports",
            "pairs of reporters: each row also names another member",
        ),
    ];
    const ACCOUNT_COLUMNS: &[&str] = &[
        "account_id",
        "owner_id",
        "author_id",
        "reporter_id",
        "member_id",
        "follower_id",
        "followee_id",
        "sender_id",
        "viewer_id",
        "blocker_id",
        "recipient_id",
        "created_by",
        "sealed_by",
        "signed_by",
        "used_by",
        "actor_id",
        "target_owner",
        "a",
        "b",
    ];

    #[test]
    fn every_table_that_names_an_account_is_in_the_download_or_left_out_on_purpose() {
        let dir = std::env::temp_dir().join(format!("waypoint-export-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = Db::open(&dir.join("t.db")).unwrap();
        let tables: Vec<String> = {
            let mut st = db.0.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").unwrap();
            st.query_map([], |r| r.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        let mut missing = Vec::new();
        for t in tables {
            let cols: Vec<String> = {
                let mut st =
                    db.0.prepare(&format!("SELECT name FROM pragma_table_info('{t}')"))
                        .unwrap();
                st.query_map([], |r| r.get(0))
                    .unwrap()
                    .collect::<Result<_, _>>()
                    .unwrap()
            };
            if !cols.iter().any(|c| ACCOUNT_COLUMNS.contains(&c.as_str())) {
                continue;
            }
            let exported = SECTIONS.iter().any(|(_, sql)| {
                sql.contains(&format!("FROM {t} ")) || sql.contains(&format!("JOIN {t} "))
            });
            if !exported && !LEFT_OUT.iter().any(|(n, _)| *n == t) {
                missing.push(t);
            }
        }
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
        assert!(
            missing.is_empty(),
            "add these to SECTIONS or LEFT_OUT: {missing:?}"
        );
    }

    #[test]
    fn every_section_runs() {
        let dir = std::env::temp_dir().join(format!("waypoint-export-run-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = Db::open(&dir.join("t.db")).unwrap();
        let out = export_of(&db, "nobody").unwrap();
        assert_eq!(out["ledger_entries"], json!([]));
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
