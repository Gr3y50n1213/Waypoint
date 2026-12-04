//! Moderation that runs itself (ADR 0028, ADR 0029, plan-g3-moderation.md). Nobody reviews
//! reported content: every report leads to an automatic outcome. A report is a signal weighed by
//! the reporter's trust; an item's score blurs it, then hides it; strikes fade; the owner of what
//! was hidden may appeal once, and the second look counts only trusted reporters. On unless the
//! host sets `WAYPOINT_MODERATION=off`. Nothing about addresses or devices is used or kept.
//!
//! What a hide does, by kind (safety review H5, H6):
//! - posts, comments, shared routes, segments, segment efforts and challenges: hidden for
//!   everyone, a strike for the poster, who is told (`moderation`) and may appeal;
//! - a profile: its photos, cover and bio are cleared, with a strike (`moderation_profile`);
//! - a club or an event: hidden (not listed, not joinable, not shown outside it), no strike; its
//!   owner is told (`moderation_club`, `moderation_event`) and may appeal;
//! - a message: the server cannot read it. The reporter and the sender stop messaging each other
//!   at once (the reporter can lift it), and reports from three independent members about one
//!   sender within 30 days give the sender one strike (`moderation_messages`). Nothing else.
//!
//! Ring limits (safety review M6): a hide needs three different reporters; each counts at most
//! 1.0 toward a hide or an appeal; reporters who keep reporting together count as one and earn
//! no credit. Reports settle (M7): once their item is decided, who made them is forgotten.
//!
//! Child safety (safety review 2026-11-17, C1): one qualifying child-safety report hides and
//! holds the item for 30 days only, with no strike and nothing sent anywhere. The hold lapses by
//! itself unless three independent qualifying members agree in that time; a lapsed hold counts
//! nothing against the poster. A reporter starts at most two holds a month, and one whose holds
//! lapse twice loses the fast path for 180 days.

use crate::db::Db;
use crate::routes::{ApiError, Shared};
use crate::{lock, now_ms};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use rusqlite::{params, OptionalExtension};
use serde::Serialize;

const DAY_MS: i64 = 24 * 3_600_000;
/// Reason codes a report may carry. Anything else (or none, from an older app) is "other".
pub const CODES: &[&str] = &[
    "spam",
    "harassment",
    "danger",
    "private",
    "sexual",
    "child",
    "other",
];
/// How long a strike counts.
pub const STRIKE_MS: i64 = 90 * DAY_MS;
/// How long after a hide its poster may appeal.
pub const APPEAL_MS: i64 = 30 * DAY_MS;
/// Reports from accounts this new, this close together, count as one.
const PILE_NEW_MS: i64 = 7 * DAY_MS;
const PILE_WINDOW_MS: i64 = 10 * 60_000;
/// All reports from new accounts together add at most this much to an item: new accounts alone
/// can blur nothing at the usual thresholds; long-standing members must agree.
const NEW_CAP: f64 = 1.0;
/// Reasons the phone check looks for (nudity for "sexual", violence and gore for "danger"); its
/// answer on other reports is not kept.
pub const CHECKED_CODES: &[&str] = &["sexual", "danger"];
/// Each counted report whose reporter's phone check agreed adds this much (ADR 0028 decision 3,
/// the phone's advisory signal; owner 2026-11-16) ...
const PHONE_EACH: f64 = 0.5;
/// ... and all of them together at most this: under the blur threshold, so a modified app can
/// never blur anything alone, and only from members past the new-account week.
const PHONE_CAP: f64 = 1.0;
/// Only reporters at least this trusted count on an appeal.
const APPEAL_WEIGHT: f64 = 0.8;
/// A hide needs reports from at least this many different reporters, whatever their weights
/// (safety review M6) ...
const HIDE_QUORUM: usize = 3;
/// ... and each reporter counts at most this much toward a hide or an appeal; trust beyond it
/// (from reports that held) only speeds up a blur.
const EACH_CAP: f64 = 1.0;
/// Credit for a report that held only when the poster had been a member this long when it was
/// made: a ring cannot farm trust on throwaway posters.
const CREDIT_POSTER_AGE_MS: i64 = 30 * DAY_MS;
/// Two reporters who reported the same items together this often ...
const CO_REPORT_TIMES: i64 = 3;
/// ... within this long count as one reporter (`co_reporters`).
const CO_REPORT_MS: i64 = 90 * DAY_MS;
/// Kinds treated like a post: past the hide score they are hidden for everyone, with a strike
/// for the poster, who may appeal.
const LIKE_POSTS: &[&str] = &["post", "comment", "route", "segment", "effort", "challenge"];
/// Kinds a child-safety report can hold (the ones that can carry pictures). A profile's photos
/// and bio are copied into the evidence store and cleared (`hold_profile`).
const HOLDABLE: &[&str] = &["post", "comment", "profile"];
/// Message reports about one sender count together over this long ...
const MESSAGE_WINDOW_MS: i64 = 30 * DAY_MS;
/// ... and give the sender a strike only from this many independent reporters.
const MESSAGE_QUORUM: usize = 3;
/// A child-safety report from someone at least this trusted hides the item at once ...
const CHILD_WEIGHT: f64 = 0.5;
/// ... and a member for at least this long, with no active strike. (The earlier "two upheld
/// reports" was dropped, as the safety review proposed: it could be farmed, and it kept honest
/// members out.)
const CHILD_AGE_MS: i64 = 30 * DAY_MS;
/// How long one report holds an item before the hold lapses by itself.
pub const HOLD_MS: i64 = 30 * DAY_MS;
/// Independent qualifying reporters needed within the hold for it to stay.
const HOLD_QUORUM: usize = 3;
/// Accounts made closer together than this count as one when telling independent reporters.
const SAME_WEEK_MS: i64 = 7 * DAY_MS;
/// Holds one reporter may start in 30 days; past that, a hold waits for a second reporter.
const HOLDS_PER_MONTH: i64 = 2;
/// A reporter whose holds lapsed this often loses the fast path ...
const LAPSES_TO_BAR: i64 = 2;
/// ... for this long after the latest.
const BAR_MS: i64 = 180 * DAY_MS;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/appeals/{kind}/{id}", post(appeal))
        .route("/v1/me/standing", get(standing))
}

/// Whether the reporter can see the item: only then does the report count toward its score.
/// Called before the database is locked (the visibility checks lock it themselves).
pub fn reporter_can_see(s: &Shared, c: &crate::routes::Caller, kind: &str, id: &str) -> bool {
    if !s.config.moderation {
        return false;
    }
    match kind {
        "post" => crate::posts::visible_post(s, c, id).is_ok() || could_see_held(s, c, "post", id),
        "comment" => {
            let post: Option<String> = lock(&s.db)
                .0
                .query_row(
                    "SELECT post_id FROM comments WHERE comment_id = ?1",
                    [id],
                    |r| r.get(0),
                )
                .optional()
                .ok()
                .flatten();
            post.is_some_and(|p| crate::posts::visible_post(s, c, &p).is_ok())
                || could_see_held(s, c, "comment", id)
        }
        _ => others_can_see(&lock(&s.db), &c.account_id, kind, id).unwrap_or(false),
    }
}

/// The same for every kind but posts and comments.
fn others_can_see(db: &Db, me: &str, kind: &str, id: &str) -> rusqlite::Result<bool> {
    let exists = |sql: &str| -> rusqlite::Result<bool> {
        db.0.query_row(sql, params![id, me], |r| r.get::<_, i64>(0))
            .map(|n| n != 0)
    };
    match kind {
        "route" => exists("SELECT EXISTS(SELECT 1 FROM public_routes WHERE route_id = ?1 AND hidden = 0 AND ?2 IS NOT NULL)"),
        "segment" => exists("SELECT EXISTS(SELECT 1 FROM segments WHERE segment_id = ?1 AND hidden = 0 AND ?2 IS NOT NULL)"),
        "effort" => exists(
            "SELECT EXISTS(SELECT 1 FROM efforts e JOIN segments g ON g.segment_id = e.segment_id
                           WHERE e.effort_id = ?1 AND e.hidden = 0 AND g.hidden = 0 AND ?2 IS NOT NULL)",
        ),
        "challenge" => exists(
            "SELECT EXISTS(SELECT 1 FROM challenges c WHERE c.challenge_id = ?1 AND c.hidden = 0
                           AND (c.club_id IS NULL OR EXISTS(SELECT 1 FROM club_members m WHERE m.club_id = c.club_id AND m.account_id = ?2 AND m.status = 'active')))",
        ),
        "club" => exists(
            "SELECT EXISTS(SELECT 1 FROM clubs c WHERE c.club_id = ?1 AND ((c.is_public = 1 AND c.hidden = 0)
                           OR EXISTS(SELECT 1 FROM club_members m WHERE m.club_id = c.club_id AND m.account_id = ?2 AND m.status = 'active')))",
        ),
        "event" => db.event_visible_to(me, id),
        // A public profile anyone could see; a private one only its approved followers.
        "profile" => match db.person_by_name(id)? {
            Some(p) if p.account_id != me && !db.is_blocked_either_way(me, &p.account_id)? => {
                Ok(p.is_public || db.relation(me, &p.account_id)? == crate::social::Relation::Following)
            }
            _ => Ok(false),
        },
        // Only someone in the conversation saw the message, and never its own sender.
        "message" => exists(
            "SELECT EXISTS(SELECT 1 FROM messages g JOIN conv_members m ON m.conv_id = g.conv_id AND m.account_id = ?2
                           WHERE g.message_id = ?1 AND g.sender_id != ?2)",
        ),
        _ => Ok(false),
    }
}

/// A report of a message stops its reporter and its sender messaging each other, at once and
/// whatever moderation says (safety review H6): direct conversations between them refuse new
/// messages and neither can start one with the other. Only the reporter can lift it
/// (`DELETE /v1/message-stops/{username}`). Only from someone in the conversation.
pub fn stop_messages(db: &Db, reporter: &str, message_id: &str, now: i64) -> rusqlite::Result<()> {
    db.0.execute(
        "INSERT INTO message_stops (reporter_id, sender_id, created_ms)
         SELECT ?1, g.sender_id, ?3 FROM messages g JOIN conv_members m ON m.conv_id = g.conv_id AND m.account_id = ?1
         WHERE g.message_id = ?2 AND g.sender_id != ?1
         ON CONFLICT DO NOTHING",
        params![reporter, message_id, now],
    )?;
    Ok(())
}

/// A held post is hidden from everyone, yet members who saw it before (it is still on their
/// phone) may add their report to the hold's count: they could see it but for the hold. Once it
/// was deleted (its owner deleted the account, or the post under a held comment went), only its
/// copy in the evidence store is left, and who could see it can no longer be checked: a report
/// of it still counts toward keeping the hold, never by its own author (full review
/// 2026-11-17). Keeping it longer is the safe side; the post stays gone either way.
fn could_see_held(s: &Shared, c: &crate::routes::Caller, kind: &str, id: &str) -> bool {
    let db = lock(&s.db);
    if !held(&db, kind, id).unwrap_or(false) {
        return false;
    }
    let copied: Option<String> =
        db.0.query_row(
            "SELECT author_id FROM held_evidence WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| r.get(0),
        )
        .optional()
        .ok()
        .flatten();
    if let Some(author) = copied {
        return author != c.account_id;
    }
    if kind != "post" {
        return false;
    }
    match db.post(id) {
        Ok(Some(mut p)) => {
            p.hidden = false;
            p.owner_id != c.account_id && db.may_see_with(&c.account_id, &p, false).unwrap_or(false)
        }
        _ => false,
    }
}

/// Whether an item is held as child-safety evidence: nobody but the owner may delete it then.
pub fn held(db: &Db, kind: &str, id: &str) -> rusqlite::Result<bool> {
    Ok(state_of(db, kind, id)?.is_some_and(|(_, h)| h))
}

/// Whether this post or comment id once belonged to an item a child-safety hold was on, or that
/// the evidence store keeps. Such an id is never used again, by anyone: a new item under it could
/// be copied over the evidence when it is deleted (audit 2026-12-01). The hold's own row stays
/// after the hold ends, so the id stays retired.
pub fn id_retired(db: &Db, kind: &str, id: &str) -> rusqlite::Result<bool> {
    db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM child_holds WHERE kind = ?1 AND item_id = ?2)
             OR EXISTS(SELECT 1 FROM held_evidence WHERE kind = ?1 AND item_id = ?2)
             OR EXISTS(SELECT 1 FROM mod_items WHERE kind = ?1 AND item_id = ?2 AND child_hold = 1)",
        params![kind, id],
        |r| r.get(0),
    )
}

/// Whether deleting the post [post_id] would destroy held evidence: the post itself or a
/// comment under it is held (deleting a post deletes its comments and media). Deleting now copies
/// a held comment out first (`keep_held_comments`), so only the tests still ask this.
#[cfg(test)]
pub fn post_or_comment_held(db: &Db, post_id: &str) -> rusqlite::Result<bool> {
    if held(db, "post", post_id)? {
        return Ok(true);
    }
    db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM mod_items m JOIN comments c ON c.comment_id = m.item_id
                       WHERE m.kind = 'comment' AND m.child_hold = 1 AND c.post_id = ?1)",
        [post_id],
        |r| r.get(0),
    )
}

/// Copies the held comments under [post_id] into the evidence store, so the post itself can go
/// (safety review L6): the hold keeps the comment as it was, sealed, and the post's owner is not
/// stopped by a stranger's comment. Run in the same transaction as the deletion. Returns how many.
pub fn keep_held_comments(db: &Db, post_id: &str, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "INSERT OR IGNORE INTO held_evidence
           (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
         SELECT 'comment', c.comment_id, c.post_id, c.author_id, c.epoch, c.body, c.signature, c.created_ms, ?2
         FROM comments c JOIN mod_items m ON m.kind = 'comment' AND m.item_id = c.comment_id
         WHERE c.post_id = ?1 AND m.child_hold = 1",
        params![post_id, now],
    )
}

/// Before an account is deleted (compliance review 2.5): its held posts with their photos, its
/// held comments, and held comments under its posts go into the evidence store, sealed as they
/// were. Run in the deletion's transaction. Returns how many posts and comments were copied.
pub fn keep_held_of_account(db: &Db, account: &str, now: i64) -> rusqlite::Result<usize> {
    let posts = db.0.execute(
        "INSERT OR IGNORE INTO held_evidence
           (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
         SELECT 'post', p.post_id, p.post_id, p.owner_id, p.epoch, p.body, p.signature, p.created_ms, ?2
         FROM posts p JOIN mod_items m ON m.kind = 'post' AND m.item_id = p.post_id
         WHERE p.owner_id = ?1 AND m.child_hold = 1",
        params![account, now],
    )?;
    db.0.execute(
        "INSERT OR IGNORE INTO held_media (media_id, post_id, bytes, size, created_ms, copied_ms)
         SELECT d.media_id, d.post_id, d.bytes, d.size, d.created_ms, ?2
         FROM media d JOIN held_evidence e ON e.kind = 'post' AND e.item_id = d.post_id
         WHERE d.owner_id = ?1",
        params![account, now],
    )?;
    let comments = db.0.execute(
        "INSERT OR IGNORE INTO held_evidence
           (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
         SELECT 'comment', c.comment_id, c.post_id, c.author_id, c.epoch, c.body, c.signature, c.created_ms, ?2
         FROM comments c JOIN mod_items m ON m.kind = 'comment' AND m.item_id = c.comment_id
         WHERE m.child_hold = 1
           AND (c.author_id = ?1 OR c.post_id IN (SELECT post_id FROM posts WHERE owner_id = ?1))",
        params![account, now],
    )?;
    Ok(posts + comments)
}

/// Before a club is deleted (independent review 2026-11-25, S1): its held posts with their
/// photos, and held comments under any of its posts, go into the evidence store, sealed as they
/// were, so deleting a club cannot destroy what a hold keeps. Nothing is refused and nothing is
/// said, so the delete does not reveal a hold. Run in the deletion's transaction, with `scope`
/// the club posts' audience ("club:<id>"). Returns how many posts and comments were copied.
pub fn keep_held_of_club(db: &Db, scope: &str, now: i64) -> rusqlite::Result<usize> {
    let posts = db.0.execute(
        "INSERT OR IGNORE INTO held_evidence
           (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
         SELECT 'post', p.post_id, p.post_id, p.owner_id, p.epoch, p.body, p.signature, p.created_ms, ?2
         FROM posts p JOIN mod_items m ON m.kind = 'post' AND m.item_id = p.post_id
         WHERE p.audience = ?1 AND m.child_hold = 1",
        params![scope, now],
    )?;
    db.0.execute(
        "INSERT OR IGNORE INTO held_media (media_id, post_id, bytes, size, created_ms, copied_ms)
         SELECT d.media_id, d.post_id, d.bytes, d.size, d.created_ms, ?2
         FROM media d JOIN posts p ON p.post_id = d.post_id
           JOIN mod_items m ON m.kind = 'post' AND m.item_id = p.post_id
         WHERE p.audience = ?1 AND m.child_hold = 1",
        params![scope, now],
    )?;
    let comments = db.0.execute(
        "INSERT OR IGNORE INTO held_evidence
           (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms)
         SELECT 'comment', c.comment_id, c.post_id, c.author_id, c.epoch, c.body, c.signature, c.created_ms, ?2
         FROM comments c JOIN mod_items m ON m.kind = 'comment' AND m.item_id = c.comment_id
         WHERE m.child_hold = 1
           AND c.post_id IN (SELECT post_id FROM posts WHERE audience = ?1)",
        params![scope, now],
    )?;
    Ok(posts + comments)
}

/// A child-safety hold on a profile: its bio, avatar and cover are copied into the evidence
/// store as they are (sealed ones stay sealed), then cleared from the profile at once, so nobody
/// sees them and its owner cannot destroy them. The owner may put up new ones, checked as usual;
/// a copy already kept is never replaced by a later one. Kept by account id, never by username,
/// which a new account may take once this one is gone. Whether a copy can be read as it is gets
/// settled now (`readable`), so a later switch to private or a deleted account changes nothing.
fn hold_profile(db: &Db, account: &str, now: i64) -> rusqlite::Result<()> {
    let taken: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM held_evidence WHERE item_id = ?1 AND kind LIKE 'profile%')",
        [account],
        |r| r.get(0),
    )?;
    let later = if taken {
        format!("#{now}")
    } else {
        String::new()
    };
    for (kind, body, epoch, readable) in [
        (
            "profile",
            "CAST(COALESCE(bio_locked, bio_sealed, bio) AS BLOB)",
            "bio_locked_epoch",
            "is_public AND bio_locked IS NULL AND bio_sealed IS NULL",
        ),
        (
            "profile_avatar",
            "avatar",
            "avatar_epoch",
            "avatar_epoch = 0",
        ),
        ("profile_cover", "cover", "cover_epoch", "cover_epoch = 0"),
    ] {
        db.0.execute(
            &format!(
                "INSERT OR IGNORE INTO held_evidence
                   (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms, readable)
                 SELECT ?1, ?2, '', account_id, {epoch}, {body}, x'', updated_ms, ?4, {readable}
                 FROM profiles WHERE account_id = ?3 AND {body} IS NOT NULL"
            ),
            params![format!("{kind}{later}"), account, account, now],
        )?;
    }
    crate::safety::clear_profile_media(db, account)
}

/// Whether there is anything on the profile for a hold to take down.
fn profile_has_content(db: &Db, account: &str) -> rusqlite::Result<bool> {
    db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM profiles WHERE account_id = ?1 AND (avatar IS NOT NULL
           OR cover IS NOT NULL OR bio != '' OR bio_sealed IS NOT NULL OR bio_locked IS NOT NULL))",
        [account],
        |r| r.get(0),
    )
}

/// Evidence rows of a held item: a profile's are its bio, avatar and cover.
const EVIDENCE_OF: &str = "(kind = ?1 OR (?1 = 'profile' AND kind LIKE 'profile%'))";

/// How long the evidence store keeps a copy whose hold was confirmed (18 U.S.C. 2258A(h)).
pub const EVIDENCE_MS: i64 = 365 * DAY_MS;

/// How long a settled report is kept (it no longer names its reporter), and the moderation log.
/// The times the privacy policy states ("How long"), decided 2026-11-17 under the owner's
/// delegation: long enough for a second look and for the patterns the scores use, no longer.
pub const REPORT_KEEP_MS: i64 = 365 * DAY_MS;
pub const LOG_KEEP_MS: i64 = 730 * DAY_MS;

/// Deletes settled reports a year after they settled (on every node: reports are node-local).
fn trim_reports(db: &Db, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "DELETE FROM reports WHERE settled_ms IS NOT NULL AND settled_ms <= ?1",
        [now - REPORT_KEEP_MS],
    )
}

/// Deletes moderation log lines two years old (on the primary: the log is copied), except for
/// anything still held or kept in the evidence store.
fn trim_log(db: &Db, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "DELETE FROM mod_log WHERE at_ms <= ?1
           AND NOT EXISTS (SELECT 1 FROM mod_items m WHERE m.kind = mod_log.kind AND m.item_id = mod_log.item_id AND m.child_hold = 1)
           AND NOT EXISTS (SELECT 1 FROM held_evidence e WHERE e.kind = mod_log.kind AND e.item_id = mod_log.item_id)",
        [now - LOG_KEEP_MS],
    )
}

/// Purges copies kept a year whose hold is no longer running (held, or confirmed and not yet a
/// year past its confirmation), with their photos.
fn purge_evidence(db: &Db, now: i64) -> rusqlite::Result<usize> {
    let gone = db.0.execute(
        "DELETE FROM held_evidence WHERE copied_ms <= ?1 AND NOT EXISTS (
           SELECT 1 FROM child_holds h WHERE h.item_id = held_evidence.item_id AND h.outcome IN ('held', 'confirmed')
             AND h.kind = CASE WHEN held_evidence.kind LIKE 'profile%' THEN 'profile' ELSE held_evidence.kind END)",
        [now - EVIDENCE_MS],
    )?;
    db.0.execute(
        "DELETE FROM held_media WHERE NOT EXISTS (
           SELECT 1 FROM held_evidence e WHERE e.kind = 'post' AND e.item_id = held_media.post_id)",
        [],
    )?;
    Ok(gone)
}

/// The refusal for changing or removing what a child-safety hold keeps as evidence.
pub fn kept() -> crate::routes::ApiError {
    crate::routes::ApiError::new(
        axum::http::StatusCode::FORBIDDEN,
        "this post is kept while a report about it is settled",
    )
}

/// Who an item belongs to: who is told, gets any strike, and may appeal. A club's is its owner;
/// a message's its sender, as noted on its reports when they were made, so they still count
/// after both sides clear the chat (full review 2026-11-17); a profile's its account (a profile
/// is reported by username and kept by account id, safety.rs `report`).
pub fn owner_of(db: &Db, kind: &str, id: &str) -> rusqlite::Result<Option<String>> {
    let sql = match kind {
        "post" => "SELECT owner_id FROM posts WHERE post_id = ?1",
        "comment" => "SELECT author_id FROM comments WHERE comment_id = ?1",
        "route" => "SELECT owner_id FROM public_routes WHERE route_id = ?1",
        "segment" => "SELECT owner_id FROM segments WHERE segment_id = ?1",
        "effort" => "SELECT account_id FROM efforts WHERE effort_id = ?1",
        "challenge" => "SELECT owner_id FROM challenges WHERE challenge_id = ?1",
        "event" => "SELECT owner_id FROM events WHERE event_id = ?1",
        "club" => "SELECT account_id FROM club_members WHERE club_id = ?1 AND role = 'owner' AND status = 'active'",
        "profile" => "SELECT account_id FROM accounts WHERE account_id = ?1",
        "message" => {
            "SELECT COALESCE((SELECT sender_id FROM messages WHERE message_id = ?1),
                             (SELECT r.target_owner FROM reports r JOIN accounts a ON a.account_id = r.target_owner
                              WHERE r.target_kind = 'message' AND r.target_id = ?1 LIMIT 1))"
        }
        _ => return Ok(None),
    };
    Ok(db
        .0
        .query_row(sql, [id], |r| r.get::<_, Option<String>>(0))
        .optional()?
        .flatten())
}

/// Active strikes: given in the last 90 days and not cleared.
pub fn active_strikes(db: &Db, account: &str, now: i64) -> rusqlite::Result<i64> {
    db.0.query_row(
        "SELECT COUNT(*) FROM strikes WHERE account_id = ?1 AND cleared = 0 AND given_ms > ?2",
        params![account, now - STRIKE_MS],
        |r| r.get(0),
    )
}

/// The reporter's weight now (ADR 0028, decision 1), before the poster-blocked-you halving.
pub fn reporter_weight(db: &Db, reporter: &str, now: i64) -> rusqlite::Result<f64> {
    let created: Option<i64> =
        db.0.query_row(
            "SELECT created_ms FROM accounts WHERE account_id = ?1",
            [reporter],
            |r| r.get(0),
        )
        .optional()?;
    let Some(created) = created else {
        return Ok(0.05);
    };
    let days = ((now - created) as f64 / DAY_MS as f64).max(0.0);
    let base = if days < 7.0 || active_strikes(db, reporter, now)? > 0 {
        0.2
    } else {
        0.2 + 0.8 * ((days - 7.0) / 83.0).min(1.0)
    };
    let (upheld, overturned): (i64, i64) =
        db.0.query_row(
            "SELECT upheld, overturned FROM reporter_stats WHERE account_id = ?1",
            [reporter],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?
        .unwrap_or((0, 0));
    let w = base * 1.25f64.powi(upheld.min(20) as i32) * 0.5f64.powi(overturned.min(20) as i32);
    Ok(w.clamp(0.05, 2.0))
}

/// One report as it counts toward an item's score.
struct Signal {
    reporter: String,
    weight: f64,
    at: i64,
    new_account: bool,
    /// Their phone check agreed (on any of their counted reports of this item).
    phone: bool,
}

/// An item's score from its reports (decisions 1 to 3, with the ring limits of safety review M6).
struct Score {
    /// Toward hiding, and the second look: each reporter counts at most `EACH_CAP`.
    hide: f64,
    /// The same at full weight: trust beyond `EACH_CAP` only speeds up a blur.
    full: f64,
    /// The phone check's advisory part: only ever toward a blur.
    phone: f64,
    /// Different reporters: reporters who keep reporting together count once, and so does each
    /// pile-on of new accounts.
    reporters: usize,
    /// The reports that counted, one per reporter.
    signals: Vec<Signal>,
}

impl Score {
    fn blur(&self) -> f64 {
        self.full + self.phone
    }

    /// Enough to hide: the hide score, from at least three different reporters.
    fn hides(&self, hide_at: f64) -> bool {
        self.hide >= hide_at && self.reporters >= HIDE_QUORUM
    }
}

/// The item's score from its reports made at or after `since`. `min_weight` leaves out less
/// trusted reporters (an appeal's second look). The phone part never lifts an item to hidden and
/// never counts on appeal (security check 2026-11-17, L1), so apps that always say yes cannot
/// make a hide cheaper.
fn score(
    db: &Db,
    kind: &str,
    id: &str,
    owner: &str,
    min_weight: f64,
    since: i64,
    now: i64,
) -> rusqlite::Result<Score> {
    let mut stmt = db.0.prepare(
        "SELECT r.reporter_id, r.weight, r.created_ms, a.created_ms, COALESCE(r.phone_check, 0) FROM reports r
         JOIN accounts a ON a.account_id = r.reporter_id
         WHERE r.target_kind = ?1 AND r.target_id = ?2 AND r.status NOT IN ('dismissed', 'overturned') AND r.weight IS NOT NULL
           AND r.created_ms >= ?3
         ORDER BY r.created_ms",
    )?;
    let rows: Vec<(String, f64, i64, i64, i64)> = stmt
        .query_map(params![kind, id, since], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<Result<_, _>>()?;
    let mut signals: Vec<Signal> = Vec::new();
    for (reporter, weight, at, joined, phone) in rows {
        let phone = phone == 1;
        if weight < min_weight || reporter == owner {
            continue;
        }
        // One person counts once per item, at their highest weight.
        if let Some(s) = signals.iter_mut().find(|s| s.reporter == reporter) {
            s.weight = s.weight.max(weight);
            s.phone |= phone;
            continue;
        }
        // And once per poster in 30 days: an earlier report of theirs on another of this
        // poster's items already counted.
        let earlier: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM reports r JOIN mod_items m ON m.kind = r.target_kind AND m.item_id = r.target_id
             WHERE r.reporter_id = ?1 AND m.owner_id = ?2 AND NOT (r.target_kind = ?3 AND r.target_id = ?4)
               AND r.status NOT IN ('dismissed', 'overturned') AND r.weight IS NOT NULL AND r.created_ms < ?5 AND r.created_ms > ?5 - ?6",
            params![reporter, owner, kind, id, at, 30 * DAY_MS],
            |r| r.get(0),
        )?;
        if earlier > 0 {
            continue;
        }
        signals.push(Signal {
            reporter,
            weight,
            at,
            new_account: at - joined < PILE_NEW_MS,
            phone,
        });
    }
    // Pile-ons: new accounts reporting within ten minutes of the one before count as one, and
    // all new accounts together add at most NEW_CAP.
    let (mut hide, mut full) = (0.0, 0.0);
    let (mut new_hide, mut new_full, mut piles) = (0.0, 0.0, 0);
    let mut members: Vec<&str> = Vec::new();
    let mut pile: Option<(i64, f64)> = None;
    for s in &signals {
        if !s.new_account {
            hide += s.weight.min(EACH_CAP);
            full += s.weight;
            members.push(&s.reporter);
            continue;
        }
        match pile {
            Some((last, best)) if s.at - last <= PILE_WINDOW_MS => {
                pile = Some((s.at, best.max(s.weight)))
            }
            Some((_, best)) => {
                new_hide += best.min(EACH_CAP);
                new_full += best;
                piles += 1;
                pile = Some((s.at, s.weight));
            }
            None => pile = Some((s.at, s.weight)),
        }
    }
    if let Some((_, best)) = pile {
        new_hide += best.min(EACH_CAP);
        new_full += best;
        piles += 1;
    }
    // The phone check's advisory signal: established members only, capped.
    let agreeing = signals.iter().filter(|s| s.phone && !s.new_account).count() as f64;
    Ok(Score {
        hide: hide + f64::min(new_hide, NEW_CAP),
        full: full + f64::min(new_full, NEW_CAP),
        phone: f64::min(agreeing * PHONE_EACH, PHONE_CAP),
        reporters: groups(db, &members, now)? + piles,
        signals,
    })
}

/// Whether two reporters keep reporting together: the same items, three times or more in 90
/// days (safety review M6). They then count as one reporter toward a hide and a hold, and get no
/// credit for reports that held.
fn co_reporters(db: &Db, a: &str, b: &str, now: i64) -> rusqlite::Result<bool> {
    let (x, y) = if a < b { (a, b) } else { (b, a) };
    let n: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM co_reports WHERE a = ?1 AND b = ?2 AND at_ms > ?3",
        params![x, y, now - CO_REPORT_MS],
        |r| r.get(0),
    )?;
    Ok(n >= CO_REPORT_TIMES)
}

/// How many groups these reporters form when those who keep reporting together are one (and so
/// is anyone joined to the group through another of them).
fn groups(db: &Db, people: &[&str], now: i64) -> rusqlite::Result<usize> {
    fn root(group: &mut [usize], mut i: usize) -> usize {
        while group[i] != i {
            group[i] = group[group[i]];
            i = group[i];
        }
        i
    }
    let mut group: Vec<usize> = (0..people.len()).collect();
    for i in 0..people.len() {
        for j in i + 1..people.len() {
            if co_reporters(db, people[i], people[j], now)? {
                let (a, b) = (root(&mut group, i), root(&mut group, j));
                group[a] = b;
            }
        }
    }
    Ok((0..people.len())
        .filter(|&i| root(&mut group, i) == i)
        .count())
}

/// Notes that a reporter reported the same item as others (once per item, with the time but
/// not the item), so reporters who keep reporting together can be told apart from independent
/// ones. Dropped after 90 days (`settle_due`).
fn note_co_reports(
    db: &Db,
    report_id: &str,
    reporter: &str,
    kind: &str,
    id: &str,
    owner: &str,
    now: i64,
) -> rusqlite::Result<()> {
    let before: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND reporter_id = ?3 AND report_id != ?4",
        params![kind, id, reporter, report_id],
        |r| r.get(0),
    )?;
    if before > 0 || reporter == owner {
        return Ok(());
    }
    let mut stmt = db.0.prepare(
        "SELECT DISTINCT reporter_id FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND reporter_id IS NOT NULL
           AND reporter_id != ?3 AND reporter_id != ?4 AND weight IS NOT NULL AND status NOT IN ('dismissed', 'overturned')",
    )?;
    let others: Vec<String> = stmt
        .query_map(params![kind, id, reporter, owner], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for o in others {
        let (a, b) = if reporter < o.as_str() {
            (reporter, o.as_str())
        } else {
            (o.as_str(), reporter)
        };
        db.0.execute(
            "INSERT INTO co_reports (a, b, at_ms) VALUES (?1, ?2, ?3)",
            params![a, b, now],
        )?;
    }
    Ok(())
}

/// Credit for reports that held (an upheld report: more weight next time). Only reports that
/// counted, never the poster's own; only when the poster had been a member for 30 days when the
/// report was made, so a ring cannot farm trust on throwaway posters; and never for reporters
/// who keep reporting together with another reporter of the item.
fn credit(
    db: &Db,
    kind: &str,
    id: &str,
    owner: &str,
    signals: &[Signal],
    now: i64,
) -> rusqlite::Result<()> {
    let joined: Option<i64> =
        db.0.query_row(
            "SELECT created_ms FROM accounts WHERE account_id = ?1",
            [owner],
            |r| r.get(0),
        )
        .optional()?;
    let Some(joined) = joined else { return Ok(()) };
    for s in signals {
        if s.at - joined < CREDIT_POSTER_AGE_MS {
            continue;
        }
        let mut ring = false;
        for o in signals {
            if o.reporter != s.reporter && co_reporters(db, &s.reporter, &o.reporter, now)? {
                ring = true;
                break;
            }
        }
        if ring {
            continue;
        }
        db.0.execute(
            "INSERT INTO reporter_stats (account_id, upheld) VALUES (?1, 1) ON CONFLICT(account_id) DO UPDATE SET upheld = upheld + 1",
            [&s.reporter],
        )?;
        db.0.execute(
            "UPDATE reports SET credited = 1 WHERE target_kind = ?1 AND target_id = ?2 AND reporter_id = ?3",
            params![kind, id, s.reporter],
        )?;
    }
    Ok(())
}

/// Notes the owner's own suspending or lifting, so the automatic lifting never undoes it.
pub fn note_owner_suspension(
    db: &Db,
    account: &str,
    suspended: bool,
    now: i64,
) -> rusqlite::Result<()> {
    let action = if suspended {
        "owner_suspended"
    } else {
        "owner_unsuspended"
    };
    log(db, "account", account, action, "the owner", now)
}

pub(crate) fn log(
    db: &Db,
    kind: &str,
    id: &str,
    action: &str,
    why: &str,
    now: i64,
) -> rusqlite::Result<()> {
    db.0.execute(
        "INSERT INTO mod_log (at_ms, kind, item_id, action, why) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![now, kind, id, action, why],
    )?;
    Ok(())
}

/// The state an item is in: none, blurred or hidden, and whether a child-safety hold is on it.
pub fn state_of(db: &Db, kind: &str, id: &str) -> rusqlite::Result<Option<(String, bool)>> {
    db.0.query_row(
        "SELECT state, child_hold FROM mod_items WHERE kind = ?1 AND item_id = ?2",
        params![kind, id],
        |r| Ok((r.get(0)?, r.get::<_, i64>(1)? != 0)),
    )
    .optional()
}

/// When the item was last hidden (or its hold lapsed, leaving it hidden); 0 if never.
fn last_hide_ms(db: &Db, kind: &str, id: &str) -> rusqlite::Result<i64> {
    db.0.query_row(
        "SELECT COALESCE(MAX(at_ms), 0) FROM mod_log WHERE kind = ?1 AND item_id = ?2 AND action IN ('hidden', 'hold_lapsed')",
        params![kind, id],
        |r| r.get(0),
    )
}

/// Weighs a report just stored (its row is `report_id`): a child-safety hold starts at once;
/// anything else is acted on at a random moment within the hour (`schedule`). Returns the
/// accounts to wake with a notification. Does nothing while moderation is off.
pub fn on_report(
    s: &Shared,
    db: &Db,
    report_id: &str,
    can_see: bool,
    now: i64,
) -> Result<Vec<String>, ApiError> {
    if !s.config.moderation || !can_see {
        return Ok(Vec::new());
    }
    let (reporter, kind, id, code): (String, String, String, String) = db.0.query_row(
        "SELECT reporter_id, target_kind, target_id, code FROM reports WHERE report_id = ?1",
        [report_id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
    )?;
    let Some(owner) = owner_of(db, &kind, &id)? else {
        // Gone, but held as evidence (its owner deleted the account): a child-safety report
        // still counts toward keeping the hold (full review 2026-11-17).
        if code == "child" && held(db, &kind, &id)? {
            let w = reporter_weight(db, &reporter, now)?;
            db.0.execute(
                "UPDATE reports SET weight = ?2 WHERE report_id = ?1",
                params![report_id, w],
            )?;
            if child_qualifies(db, &reporter, w, now)? {
                db.0.execute(
                    "UPDATE reports SET child_ok = 1 WHERE report_id = ?1",
                    [report_id],
                )?;
            }
            confirm_if_agreed(db, &kind, &id, now)?;
        }
        return Ok(Vec::new());
    };
    let mut w = reporter_weight(db, &reporter, now)?;
    // Someone the poster blocked counts half.
    let blocked: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM blocks WHERE blocker_id = ?1 AND blocked_id = ?2",
        params![owner, reporter],
        |r| r.get(0),
    )?;
    if blocked > 0 {
        w *= 0.5;
    }
    db.0.execute(
        "UPDATE reports SET weight = ?2 WHERE report_id = ?1",
        params![report_id, w],
    )?;
    db.0.execute(
        "INSERT INTO mod_items (kind, item_id, owner_id, updated_ms) VALUES (?1, ?2, ?3, ?4) ON CONFLICT DO NOTHING",
        params![kind, id, owner, now],
    )?;
    note_co_reports(db, report_id, &reporter, &kind, &id, &owner, now)?;
    let (_, held) = state_of(db, &kind, &id)?.unwrap_or(("none".into(), false));
    let wake = Vec::new();
    if kind == "message" {
        // Never hidden or held: the server cannot read it. Only the sender's strike (`evaluate`).
        return schedule(s, db, &kind, &id, now);
    }
    if code == "child" && reporter != owner && HOLDABLE.contains(&kind.as_str()) {
        // Never left to scores, and never more than a hold on one person's word: hidden at once
        // and kept for 30 days, no strike, nothing sent anywhere, and the poster is not told.
        let qualifies = child_qualifies(db, &reporter, w, now)?;
        if qualifies {
            db.0.execute(
                "UPDATE reports SET child_ok = 1 WHERE report_id = ?1",
                [report_id],
            )?;
        }
        if held {
            // A profile is emptied, not hidden, so its owner can put things up again while the
            // hold stands: another qualifying member's first report of it empties it again,
            // keeping what was there.
            if kind == "profile"
                && qualifies
                && first_child_report(db, report_id, &reporter, &kind, &id)?
                && may_start_hold(db, &reporter, &kind, &id, now)?
                && profile_has_content(db, &owner)?
            {
                hold_profile(db, &owner, now)?;
                log(
                    db,
                    &kind,
                    &id,
                    "child_hold",
                    "another member's report: what was put up since was taken down too",
                    now,
                )?;
                crate::cybertip_cases::more_kept(db, &kind, &id, now)?;
            }
            confirm_if_agreed(db, &kind, &id, now)?;
            return Ok(wake);
        }
        if qualifies && may_start_hold(db, &reporter, &kind, &id, now)? {
            if kind == "profile" {
                hold_profile(db, &owner, now)?;
            } else {
                crate::safety::set_hidden(db, &s.server_key, &kind, &id, true)
                    .map_err(|_| ApiError::internal())?;
                if kind == "post" {
                    crate::photo_marks::remember(db, &id, now)?;
                }
            }
            db.0.execute(
                "UPDATE mod_items SET state = 'hidden', child_hold = 1, updated_ms = ?3 WHERE kind = ?1 AND item_id = ?2",
                params![kind, id, now],
            )?;
            db.0.execute(
                "INSERT INTO child_holds (kind, item_id, started_ms, until_ms, owner_id) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![kind, id, now, now + HOLD_MS, owner],
            )?;
            // Who started it stays on this node, apart from the hold (cluster.rs NODE_LOCAL).
            db.0.execute(
                "INSERT INTO hold_starters (hold_id, reporter_id) VALUES (?1, ?2)",
                params![db.0.last_insert_rowid(), reporter],
            )?;
            log(
                db,
                &kind,
                &id,
                "child_hold",
                "a child-safety report from a member in good standing; lapses in 30 days",
                now,
            )?;
            confirm_if_agreed(db, &kind, &id, now)?;
            return Ok(wake);
        }
    }
    schedule(s, db, &kind, &id, now)
}

/// Whether this is the reporter's first child-safety report of the item.
fn first_child_report(
    db: &Db,
    report_id: &str,
    reporter: &str,
    kind: &str,
    id: &str,
) -> rusqlite::Result<bool> {
    db.0.query_row(
        "SELECT NOT EXISTS(SELECT 1 FROM reports WHERE reporter_id = ?1 AND target_kind = ?2
           AND target_id = ?3 AND code = 'child' AND report_id != ?4)",
        params![reporter, kind, id, report_id],
        |r| r.get(0),
    )
}

/// Weighs the item at once, or, with a delay set (`moderation_delay_ms`, an hour), at a random
/// moment within it (safety review L2): the moment of a blur, a hide or its notice then does not
/// point to whoever reported last. The first report since the item was last weighed picks the
/// moment; later ones wait for it, so they are acted on together.
fn schedule(s: &Shared, db: &Db, kind: &str, id: &str, now: i64) -> Result<Vec<String>, ApiError> {
    let delay = s.config.moderation_delay_ms;
    if delay <= 0 {
        return evaluate(s, db, kind, id, now);
    }
    let mut b = [0u8; 8];
    getrandom::fill(&mut b).map_err(|_| ApiError::internal())?;
    let at = now + (u64::from_le_bytes(b) % delay as u64) as i64;
    db.0.execute(
        "UPDATE mod_items SET due_ms = COALESCE(due_ms, ?3) WHERE kind = ?1 AND item_id = ?2",
        params![kind, id, at],
    )?;
    Ok(Vec::new())
}

/// Weighs every item whose moment has come (`schedule`) and acts on it. Run every minute while
/// a delay is set. Returns the accounts to wake.
pub fn act_due(s: &Shared, db: &Db, now: i64) -> Result<Vec<String>, ApiError> {
    let mut stmt = db
        .0
        .prepare("SELECT kind, item_id FROM mod_items WHERE due_ms IS NOT NULL AND due_ms <= ?1")?;
    let due: Vec<(String, String)> = stmt
        .query_map([now], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    let mut wake = Vec::new();
    for (kind, id) in due {
        db.0.execute(
            "UPDATE mod_items SET due_ms = NULL WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
        )?;
        wake.extend(evaluate(s, db, &kind, &id, now)?);
    }
    Ok(wake)
}

/// Weighs an item's reports as they are now and acts on its score: blurred, then past the hide
/// score from three different reporters, acted on by kind (`act`). Messages go to
/// `judge_messages`. Returns the accounts to wake.
fn evaluate(s: &Shared, db: &Db, kind: &str, id: &str, now: i64) -> Result<Vec<String>, ApiError> {
    // Gone meanwhile: nothing to act on.
    let Some(owner) = owner_of(db, kind, id)? else {
        return Ok(Vec::new());
    };
    if kind == "message" {
        return judge_messages(s, db, &owner, now);
    }
    let (state, held) = state_of(db, kind, id)?.unwrap_or(("none".into(), false));
    if held {
        return Ok(Vec::new());
    }
    // Already hidden: more reports change nothing now; the owner's appeal counts them. A profile
    // is different: it was cleared, not hidden, so reports made since count toward clearing
    // again (new photos may be as bad).
    let since = match (state.as_str(), kind) {
        ("hidden", "profile") => last_hide_ms(db, kind, id)? + 1,
        ("hidden", _) => return Ok(Vec::new()),
        _ => 0,
    };
    let sc = score(db, kind, id, &owner, 0.0, since, now)?;
    db.0.execute(
        "UPDATE mod_items SET score = ?3, updated_ms = ?4 WHERE kind = ?1 AND item_id = ?2",
        params![kind, id, sc.blur(), now],
    )?;
    if sc.hides(s.config.hide_at) {
        return act(s, db, kind, id, &owner, &sc, since, now);
    }
    // Blurred for a photo match and now by reports too: the reports' blur stays even if the
    // matched post is put back.
    if sc.blur() >= s.config.blur_at && state == "blurred" {
        db.0.execute(
            "UPDATE mod_items SET decided = 'reports' WHERE kind = ?1 AND item_id = ?2 AND decided = 'photo_match'",
            params![kind, id],
        )?;
    }
    if sc.blur() >= s.config.blur_at && state == "none" && LIKE_POSTS.contains(&kind) {
        db.0.execute(
            "UPDATE mod_items SET state = 'blurred' WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
        )?;
        log(
            db,
            kind,
            id,
            "blurred",
            &format!("score {:.2}", sc.blur()),
            now,
        )?;
    }
    Ok(Vec::new())
}

/// The reason code the counted reports of an item gave most weight to: the rule its owner is
/// told. None when nothing counted.
fn rule_of(db: &Db, kind: &str, id: &str, since: i64) -> rusqlite::Result<Option<String>> {
    db.0.query_row(
        "SELECT code FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND weight IS NOT NULL AND settled_ms IS NULL
           AND status NOT IN ('dismissed', 'overturned') AND created_ms >= ?3
         GROUP BY code ORDER BY SUM(weight) DESC, code LIMIT 1",
        params![kind, id, since],
        |r| r.get(0),
    )
    .optional()
}

/// Acts on an item past the hide score (safety review H5, H6), by kind; see the module notes.
/// Returns the accounts to wake.
#[allow(clippy::too_many_arguments)]
fn act(
    s: &Shared,
    db: &Db,
    kind: &str,
    id: &str,
    owner: &str,
    sc: &Score,
    since: i64,
    now: i64,
) -> Result<Vec<String>, ApiError> {
    let (notice, strike) = match kind {
        "profile" => {
            crate::safety::clear_profile_media(db, owner)?;
            ("moderation_profile", true)
        }
        "club" | "event" => {
            crate::safety::set_hidden(db, &s.server_key, kind, id, true)
                .map_err(|_| ApiError::internal())?;
            (
                if kind == "club" {
                    "moderation_club"
                } else {
                    "moderation_event"
                },
                false,
            )
        }
        _ => {
            crate::safety::set_hidden(db, &s.server_key, kind, id, true)
                .map_err(|_| ApiError::internal())?;
            if kind == "post" {
                // The same photo posted again is blurred (L5).
                crate::photo_marks::remember(db, id, now)?;
            }
            ("moderation", true)
        }
    };
    let rule = rule_of(db, kind, id, since)?;
    if kind == "profile" && since > 0 {
        // Cleared again: the reports behind the earlier clearing are done, and this clearing may
        // be appealed afresh.
        db.0.execute(
            "UPDATE reports SET reporter_id = NULL, revealed = NULL, settled_ms = ?4,
                    status = CASE status WHEN 'open' THEN 'settled' ELSE status END
             WHERE target_kind = ?1 AND target_id = ?2 AND created_ms < ?3 AND settled_ms IS NULL",
            params![kind, id, since, now],
        )?;
        db.0.execute(
            "DELETE FROM appeals WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
        )?;
    }
    db.0.execute(
        "UPDATE mod_items SET state = 'hidden', rule = ?3, decided = 'reports' WHERE kind = ?1 AND item_id = ?2",
        params![kind, id, rule],
    )?;
    if strike {
        db.0.execute(
            "INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES (?1, ?2, ?3, ?4)",
            params![owner, kind, id, now],
        )?;
    }
    credit(db, kind, id, owner, &sc.signals, now)?;
    log(
        db,
        kind,
        id,
        "hidden",
        &format!("score {:.2} from {} reporters", sc.hide, sc.reporters),
        now,
    )?;
    let target = format!("{kind}:{id}");
    let mut wake = Vec::new();
    if db.notify_decision(owner, notice, &target, rule.as_deref(), "reports", now)? {
        wake.push(owner.to_string());
    }
    // Each reporter who counted learns the outcome and the rule, and nothing about anyone else.
    for sig in &sc.signals {
        if sig.reporter != owner
            && db.notify_decision(
                &sig.reporter,
                "report_upheld",
                &target,
                rule.as_deref(),
                "reports",
                now,
            )?
        {
            wake.push(sig.reporter.clone());
        }
    }
    if strike {
        enforce(db, owner, now)?;
    }
    Ok(wake)
}

/// Message reports (safety review H6). The server cannot read messages, so it never hides one
/// and never holds one. When members in the conversations, three or more of them independent
/// (`independent`: not made in the same week, not reporting together), have reported this
/// sender's messages within 30 days, together past the hide score (each at most `EACH_CAP`),
/// the sender gets one strike. The reports that counted are gathered under one case
/// (`messages`, a new id), so the strike can be appealed like a post and they never count again.
/// No credit is given for them: nobody can check a message report.
fn judge_messages(s: &Shared, db: &Db, sender: &str, now: i64) -> Result<Vec<String>, ApiError> {
    let mut stmt = db.0.prepare(
        "SELECT r.reporter_id, MAX(r.weight), a.created_ms FROM reports r
         JOIN accounts a ON a.account_id = r.reporter_id
         WHERE r.target_kind = 'message' AND r.target_owner = ?1 AND r.reporter_id != ?1 AND r.created_ms > ?2
           AND r.weight IS NOT NULL AND r.settled_ms IS NULL AND r.status NOT IN ('dismissed', 'overturned')
         GROUP BY r.reporter_id",
    )?;
    let rows: Vec<(String, f64, i64)> = stmt
        .query_map(params![sender, now - MESSAGE_WINDOW_MS], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?))
        })?
        .collect::<Result<_, _>>()?;
    let total: f64 = rows.iter().map(|r| r.1.min(EACH_CAP)).sum();
    let people: Vec<(String, i64)> = rows.iter().map(|r| (r.0.clone(), r.2)).collect();
    if total < s.config.hide_at || independent(db, people, now)? < MESSAGE_QUORUM {
        return Ok(Vec::new());
    }
    // Each reporter is later told about a message they reported themselves (one of theirs).
    let mut stmt = db.0.prepare(
        "SELECT reporter_id, MIN(target_id) FROM reports
         WHERE target_kind = 'message' AND created_ms > ?2 AND weight IS NOT NULL AND settled_ms IS NULL
           AND status NOT IN ('dismissed', 'overturned') AND reporter_id != ?1 AND target_owner = ?1
         GROUP BY reporter_id",
    )?;
    let theirs: Vec<(String, String)> = stmt
        .query_map(params![sender, now - MESSAGE_WINDOW_MS], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })?
        .collect::<Result<_, _>>()?;
    let case: String =
        db.0.query_row("SELECT lower(hex(randomblob(16)))", [], |r| r.get(0))?;
    db.0.execute(
        "UPDATE reports SET target_kind = 'messages', target_id = ?3
         WHERE target_kind = 'message' AND created_ms > ?2 AND weight IS NOT NULL AND settled_ms IS NULL
           AND status NOT IN ('dismissed', 'overturned') AND reporter_id != ?1 AND target_owner = ?1",
        params![sender, now - MESSAGE_WINDOW_MS, case],
    )?;
    let rule = rule_of(db, "messages", &case, 0)?;
    db.0.execute(
        "INSERT INTO mod_items (kind, item_id, owner_id, state, rule, decided, updated_ms) VALUES ('messages', ?1, ?2, 'hidden', ?3, 'reports', ?4)",
        params![case, sender, rule, now],
    )?;
    db.0.execute(
        "INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES (?1, 'messages', ?2, ?3)",
        params![sender, case, now],
    )?;
    log(
        db,
        "messages",
        &case,
        "hidden",
        &format!("message reports from {} members", rows.len()),
        now,
    )?;
    let mut wake = Vec::new();
    if db.notify_decision(
        sender,
        "moderation_messages",
        &format!("messages:{case}"),
        rule.as_deref(),
        "reports",
        now,
    )? {
        wake.push(sender.to_string());
    }
    for (reporter, message) in theirs {
        if db.notify_decision(
            &reporter,
            "report_upheld",
            &format!("message:{message}"),
            rule.as_deref(),
            "reports",
            now,
        )? {
            wake.push(reporter);
        }
    }
    enforce(db, sender, now)?;
    Ok(wake)
}

/// Whether a child-safety report from [reporter], counted at weight [w], may start a hold or
/// count toward keeping one: a member for 30 days, weight 0.5 or more, no active strike, and not
/// barred after two lapsed holds (for 180 days after the latest).
fn child_qualifies(db: &Db, reporter: &str, w: f64, now: i64) -> rusqlite::Result<bool> {
    let joined: i64 = db.0.query_row(
        "SELECT created_ms FROM accounts WHERE account_id = ?1",
        [reporter],
        |r| r.get(0),
    )?;
    if w < CHILD_WEIGHT || now - joined < CHILD_AGE_MS || active_strikes(db, reporter, now)? > 0 {
        return Ok(false);
    }
    let (lapses, latest): (i64, i64) = db.0.query_row(
        "SELECT COUNT(*), COALESCE(MAX(h.ended_ms), 0) FROM child_holds h JOIN hold_starters s ON s.hold_id = h.hold_id
         WHERE s.reporter_id = ?1 AND h.outcome = 'lapsed'",
        [reporter],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    Ok(!(lapses >= LAPSES_TO_BAR && now - latest < BAR_MS))
}

/// Whether [reporter] may start a hold on this item now: once per item, and at most two in 30
/// days unless another qualifying member has reported the same item as well.
fn may_start_hold(
    db: &Db,
    reporter: &str,
    kind: &str,
    id: &str,
    now: i64,
) -> rusqlite::Result<bool> {
    let before: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM child_holds h JOIN hold_starters s ON s.hold_id = h.hold_id
         WHERE s.reporter_id = ?1 AND h.kind = ?2 AND h.item_id = ?3",
        params![reporter, kind, id],
        |r| r.get(0),
    )?;
    if before > 0 {
        return Ok(false);
    }
    let recent: i64 = db.0.query_row(
        "SELECT COUNT(*) FROM child_holds h JOIN hold_starters s ON s.hold_id = h.hold_id
         WHERE s.reporter_id = ?1 AND h.started_ms > ?2",
        params![reporter, now - 30 * DAY_MS],
        |r| r.get(0),
    )?;
    if recent < HOLDS_PER_MONTH {
        return Ok(true);
    }
    let others: i64 = db.0.query_row(
        "SELECT COUNT(DISTINCT reporter_id) FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND code = 'child'
           AND child_ok = 1 AND reporter_id != ?3 AND status NOT IN ('dismissed', 'overturned')",
        params![kind, id, reporter],
        |r| r.get(0),
    )?;
    Ok(others > 0)
}

/// How many of these reporters (account, when it was made) are independent of each other: no
/// two made within the same week, and no two who keep reporting together (`co_reporters`,
/// safety review M6). Earliest first, a reporter counts when independent of every one counted
/// before. (Invite chains cannot be told yet: only the server's owner makes invite codes. If
/// members ever can, accounts from one chain must count once here as well.)
fn independent(db: &Db, mut people: Vec<(String, i64)>, now: i64) -> rusqlite::Result<usize> {
    people.sort_by_key(|p| p.1);
    let mut counted: Vec<(String, i64)> = Vec::new();
    for p in people {
        let mut free = true;
        for c in &counted {
            if (p.1 - c.1).abs() < SAME_WEEK_MS || co_reporters(db, &p.0, &c.0, now)? {
                free = false;
                break;
            }
        }
        if free {
            counted.push(p);
        }
    }
    Ok(counted.len())
}

/// Keeps an open hold on the item once three independent qualifying members have reported it
/// within the hold's 30 days. No strike; the case for the report to NCMEC is made here
/// (`cybertip_cases::enqueue`, ADR 0034). True when the item's hold is now kept.
fn confirm_if_agreed(db: &Db, kind: &str, id: &str, now: i64) -> rusqlite::Result<bool> {
    let open: Option<(i64, i64, Option<String>)> = db
        .0
        .query_row(
            "SELECT hold_id, until_ms, owner_id FROM child_holds WHERE kind = ?1 AND item_id = ?2 AND outcome = 'held'
             ORDER BY started_ms LIMIT 1",
            params![kind, id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((hold, until, owner)) = open else {
        return Ok(false);
    };
    // The owner is the hold's own note of it, so the reports still count after the owner
    // deleted the account (full review 2026-11-17).
    let mut stmt = db.0.prepare(
        "SELECT a.account_id, a.created_ms FROM accounts a WHERE a.account_id IN (
           SELECT r.reporter_id FROM reports r
           WHERE r.target_kind = ?1 AND r.target_id = ?2 AND r.code = 'child' AND r.child_ok = 1
             AND r.status NOT IN ('dismissed', 'overturned') AND r.created_ms <= ?3
             AND r.reporter_id IS NOT NULL AND r.reporter_id IS NOT ?4)",
    )?;
    let people: Vec<(String, i64)> = stmt
        .query_map(params![kind, id, until, owner], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })?
        .collect::<Result<_, _>>()?;
    if independent(db, people, now)? < HOLD_QUORUM {
        return Ok(false);
    }
    db.0.execute(
        // Kept a year from now, as the law requires, and no longer (close_confirmed).
        "UPDATE child_holds SET outcome = 'confirmed', until_ms = ?2 WHERE hold_id = ?1",
        params![hold, now + EVIDENCE_MS],
    )?;
    log(
        db,
        kind,
        id,
        "child_hold_kept",
        "three independent members' child-safety reports",
        now,
    )?;
    // The report to NCMEC is made from here and nowhere earlier (ADR 0034): one qualifying
    // report holds and hides, three independent ones are what the server acts on as knowledge.
    crate::cybertip_cases::enqueue(db, kind, id, now)?;
    Ok(true)
}

/// Ends every confirmed child-safety hold a year after it was confirmed: kept as long as the law
/// requires (the one-year preservation of a reported item, 18 U.S.C. 2258A(h)) and no longer
/// (owner, 2026-11-25, open question 52). The item's hold mark goes, so the usual clean-up then
/// drops who reported it, who started the hold and, with the evidence purge, its copy. Holds
/// confirmed before they carried their end get a year from now, never less. Returns how many.
fn close_confirmed(db: &Db, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "UPDATE child_holds SET until_ms = ?1 WHERE outcome = 'confirmed' AND until_ms IS NULL",
        [now + EVIDENCE_MS],
    )?;
    let mut stmt = db.0.prepare(
        "SELECT hold_id, kind, item_id FROM child_holds WHERE outcome = 'confirmed' AND until_ms <= ?1",
    )?;
    let due: Vec<(i64, String, String)> = stmt
        .query_map([now], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    for (hold, kind, id) in &due {
        db.0.execute(
            "UPDATE child_holds SET outcome = 'closed', ended_ms = ?2 WHERE hold_id = ?1",
            params![hold, now],
        )?;
        let still: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM child_holds WHERE kind = ?1 AND item_id = ?2 AND outcome IN ('held', 'confirmed')",
            params![kind, id],
            |r| r.get(0),
        )?;
        if still == 0 {
            db.0.execute(
                "UPDATE mod_items SET child_hold = 0, updated_ms = ?3 WHERE kind = ?1 AND item_id = ?2",
                params![kind, id, now],
            )?;
        }
    }
    Ok(due.len())
}

/// Lifts every child-safety hold whose 30 days have passed without three independent members
/// agreeing. The item stays hidden, and its poster is told (`hold_lapsed`: "Your post was hidden
/// after a report. You can delete it or ask for a second look.") and may now delete it or
/// appeal; the hold gave no strike, leaves no record against the poster, and nothing is sent.
/// Returns how many lapsed. The server's upkeep ([`start_upkeep`]) runs `lapse_holds_telling`.
#[cfg(test)]
fn lapse_holds(db: &Db, now: i64) -> rusqlite::Result<usize> {
    Ok(lapse_holds_telling(db, now)?.len())
}

/// The same, returning the posters told (to wake their phones).
fn lapse_holds_telling(db: &Db, now: i64) -> rusqlite::Result<Vec<String>> {
    let mut stmt = db.0.prepare(
        "SELECT hold_id, kind, item_id FROM child_holds WHERE outcome = 'held' AND until_ms <= ?1",
    )?;
    let due: Vec<(i64, String, String)> = stmt
        .query_map([now], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    let mut told = Vec::new();
    for (hold, kind, id) in due {
        if confirm_if_agreed(db, &kind, &id, now)? {
            continue;
        }
        db.0.execute(
            "UPDATE child_holds SET outcome = 'lapsed', ended_ms = ?2 WHERE hold_id = ?1",
            params![hold, now],
        )?;
        let still: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM child_holds WHERE kind = ?1 AND item_id = ?2 AND outcome IN ('held', 'confirmed')",
            params![kind, id],
            |r| r.get(0),
        )?;
        if still == 0 {
            db.0.execute(
                "UPDATE mod_items SET child_hold = 0, updated_ms = ?3 WHERE kind = ?1 AND item_id = ?2",
                params![kind, id, now],
            )?;
            // A copy kept because its post was deleted (L6) goes with the hold; the comment
            // itself went with the post, so there is nothing left to tell its author about.
            let copied = db.0.execute(
                &format!("DELETE FROM held_evidence WHERE {EVIDENCE_OF} AND item_id = ?2"),
                params![kind, id],
            )? > 0
                && kind != "profile";
            if kind == "post" {
                db.0.execute("DELETE FROM held_media WHERE post_id = ?1", [&id])?;
                // Fingerprints stay only while the post is still hidden after reports.
                let hidden: bool = db.0.query_row(
                    "SELECT EXISTS(SELECT 1 FROM mod_items WHERE kind = 'post' AND item_id = ?1 AND state = 'hidden')",
                    [&id],
                    |r| r.get(0),
                )?;
                if !hidden {
                    crate::photo_marks::forget(db, "post", &id)?;
                }
            }
            log(
                db,
                &kind,
                &id,
                "hold_lapsed",
                "30 days without three independent members agreeing",
                now,
            )?;
            // The poster learns that it was hidden after a report and under which rule (the
            // child-safety one), never who reported.
            let owner: Option<String> =
                db.0.query_row(
                    "SELECT owner_id FROM mod_items WHERE kind = ?1 AND item_id = ?2",
                    params![kind, id],
                    |r| r.get(0),
                )
                .optional()?
                .flatten();
            db.0.execute(
                "UPDATE mod_items SET rule = 'child', decided = 'hold' WHERE kind = ?1 AND item_id = ?2",
                params![kind, id],
            )?;
            if let Some(owner) = owner.filter(|_| !copied) {
                db.notify_decision(
                    &owner,
                    "hold_lapsed",
                    &format!("{kind}:{id}"),
                    Some("child"),
                    "hold",
                    now,
                )?;
                told.push(owner);
            }
        }
    }
    Ok(told)
}

// ---- settling reports (safety review M7) ----

/// A report nothing happened to settles after this long anyway.
pub const SETTLE_MS: i64 = 90 * DAY_MS;

/// The hide, or lapsed hold, that opened an item's time to appeal: the latest one, if any.
const LAST_HIDE_SQL: &str =
    "COALESCE((SELECT MAX(l.at_ms) FROM mod_log l WHERE l.kind = m.kind AND l.item_id = m.item_id
                                AND l.action IN ('hidden', 'hold_lapsed')), 0)";

/// Settles every open report of an item: who made it and anything they revealed are dropped,
/// and only its item, code, weight and time stay. Credit or a penalty for the reporter was given
/// when the item was hidden or put back, so nothing more is counted here. Child-safety reports
/// keep their reporter while a hold on the item is on.
pub fn settle(db: &Db, kind: &str, id: &str, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "UPDATE reports SET reporter_id = NULL, revealed = NULL, settled_ms = ?3,
                status = CASE status WHEN 'open' THEN 'settled' ELSE status END
         WHERE target_kind = ?1 AND target_id = ?2 AND settled_ms IS NULL
           AND NOT (code = 'child' AND EXISTS (SELECT 1 FROM mod_items m WHERE m.kind = ?1 AND m.item_id = ?2 AND m.child_hold = 1))",
        params![kind, id, now],
    )
}

/// Settles what is due (run hourly, on every node: reports stay on the node that took them):
/// - reports of an item hidden 30 days ago or more (its time to appeal is over);
/// - any report 90 days old, unless its item is held or still within its time to appeal;
/// - who started a child-safety hold, 180 days after the hold ended (the reporter's limits
///   need it no longer);
/// - which reporters reported together, after 90 days (`co_reports`).
#[cfg(test)]
pub fn settle_due(db: &Db, now: i64) -> rusqlite::Result<usize> {
    Ok(settle_due_telling(db, now, true)?.0)
}

/// The same; with `tell`, each reporter whose report settles with nothing done about its item
/// (not hidden, blurred or held) first gets `report_no_action`, once per item, naming nobody.
/// Returns how many settled and the reporters told. A copy in a cluster tells nobody.
fn settle_due_telling(db: &Db, now: i64, tell: bool) -> rusqlite::Result<(usize, Vec<String>)> {
    let mut told = Vec::new();
    if tell {
        let mut stmt = db.0.prepare(
            "SELECT DISTINCT r.reporter_id, r.target_kind, r.target_id FROM reports r
             WHERE r.settled_ms IS NULL AND r.reporter_id IS NOT NULL AND r.created_ms <= ?1 - ?2
               AND NOT EXISTS (SELECT 1 FROM mod_items m WHERE m.kind = r.target_kind AND m.item_id = r.target_id AND m.state != 'none')",
        )?;
        let quiet: Vec<(String, String, String)> = stmt
            .query_map(params![now, SETTLE_MS], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })?
            .collect::<Result<_, _>>()?;
        for (reporter, kind, id) in quiet {
            if db.notify_decision(
                &reporter,
                "report_no_action",
                &format!("{kind}:{id}"),
                None,
                "reports",
                now,
            )? {
                told.push(reporter);
            }
        }
    }
    let mut n = db.0.execute(
        &format!(
            "UPDATE reports SET reporter_id = NULL, revealed = NULL, settled_ms = ?1,
                    status = CASE status WHEN 'open' THEN 'settled' ELSE status END
             WHERE settled_ms IS NULL AND EXISTS (
               SELECT 1 FROM mod_items m WHERE m.kind = reports.target_kind AND m.item_id = reports.target_id
                 AND m.state = 'hidden' AND m.child_hold = 0 AND {LAST_HIDE_SQL} <= ?1 - ?2)"
        ),
        params![now, APPEAL_MS],
    )?;
    n += db.0.execute(
        &format!(
            "UPDATE reports SET reporter_id = NULL, revealed = NULL, settled_ms = ?1,
                    status = CASE status WHEN 'open' THEN 'settled' ELSE status END
             WHERE settled_ms IS NULL AND created_ms <= ?1 - ?3 AND NOT EXISTS (
               SELECT 1 FROM mod_items m WHERE m.kind = reports.target_kind AND m.item_id = reports.target_id
                 AND (m.child_hold = 1 OR (m.state = 'hidden' AND {LAST_HIDE_SQL} > ?1 - ?2)))"
        ),
        params![now, APPEAL_MS, SETTLE_MS],
    )?;
    db.0.execute(
        "DELETE FROM co_reports WHERE at_ms <= ?1",
        [now - CO_REPORT_MS],
    )?;
    db.0.execute(
        "DELETE FROM hold_starters WHERE hold_id IN (
           SELECT hold_id FROM child_holds WHERE ended_ms IS NOT NULL AND ended_ms <= ?1)",
        [now - BAR_MS],
    )?;
    // A closed confirmed hold keeps nothing of who started it (open question 52).
    db.0.execute(
        "DELETE FROM hold_starters WHERE hold_id IN (
           SELECT hold_id FROM child_holds WHERE outcome = 'closed')",
        [],
    )?;
    Ok((n, told))
}

/// Runs the upkeep every hour: reports settle on every node; while moderation is on, holds lapse
/// and suspensions from faded strikes lift on time, not only when someone signs in. A copy in a
/// cluster leaves those to the primary, which passes the changes on.
pub fn start_upkeep(s: Shared) {
    crate::cybertip_cases::start(s.clone());
    if s.config.moderation && s.config.moderation_delay_ms > 0 {
        // Blurs and hides waiting for their moment (`schedule`), every minute.
        let s = s.clone();
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(std::time::Duration::from_secs(60)).await;
                let wake = {
                    let db = lock(&s.db);
                    if crate::cluster::is_copy(&db.0).unwrap_or(true) {
                        continue;
                    }
                    act_due(&s, &db, now_ms() as i64).unwrap_or_else(|e| {
                        eprintln!("waypoint-server: moderation could not act ({e:?})");
                        Vec::new()
                    })
                };
                for account in wake {
                    crate::push::wake(&s, &account);
                }
            }
        });
    }
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(std::time::Duration::from_secs(3600)).await;
            let wake = {
                let db = lock(&s.db);
                upkeep(&s, &db, now_ms() as i64).unwrap_or_else(|e| {
                    eprintln!("waypoint-server: moderation upkeep failed: {e}");
                    Vec::new()
                })
            };
            for account in wake {
                crate::push::wake(&s, &account);
            }
            // Fingerprint jobs left by a busy moment or a restart.
            let w = s.clone();
            let _ = tokio::task::spawn_blocking(move || crate::photo_marks::work(&w)).await;
        }
    });
}

/// Notes a tidying step that failed; it is tried again at the next upkeep.
fn logged<T>(what: &str, done: rusqlite::Result<T>) {
    if let Err(e) = done {
        eprintln!("waypoint-server: upkeep, {what}: {e}");
    }
}

/// One round of the upkeep. Returns the accounts to wake with a notification.
fn upkeep(s: &Shared, db: &Db, now: i64) -> rusqlite::Result<Vec<String>> {
    let copy = crate::cluster::is_copy(&db.0).unwrap_or(true);
    let (_, mut told) = settle_due_telling(db, now, !copy)?;
    trim_reports(db, now)?;
    if let Err(e) = crate::deletions::tidy(&s.config, now.max(0) as u64) {
        eprintln!("waypoint-server: the list of deletions could not be tidied: {e}");
    }
    if !copy {
        // What has run out goes on time, not only when someone next signs in, uploads or shares:
        // sign-ins past their end, photos whose post never came, live shares gone quiet.
        // One of these failing (a busy database) must not put off the holds and evidence below.
        logged("ended sign-ins", db.purge_expired(now));
        logged("unused photos", db.clear_orphans(None, now));
        logged("quiet live shares", crate::live::tidy(db, now));
        close_confirmed(db, now)?;
        purge_evidence(db, now)?;
        trim_log(db, now)?;
        crate::photo_marks::trim(db, now)?;
        db.0.execute(
            "DELETE FROM media_spent WHERE spent_ms < ?1",
            [now - crate::photo_marks::KEEP_MS],
        )?;
    }
    if !s.config.moderation || copy {
        return Ok(told);
    }
    told.extend(lapse_holds_telling(db, now)?);
    lift_suspensions(db, now)?;
    Ok(told)
}

/// What active strikes allow an account to do now (decision 4).
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Standing {
    Good,
    /// Two: posts to followers only, for 7 days from the latest strike.
    FollowersOnly,
    /// Three: one post a day, for 14 days.
    OnePostADay,
    /// Four or more: suspended until fewer than four count.
    Suspended,
}

pub fn standing_of(db: &Db, account: &str, now: i64) -> rusqlite::Result<Standing> {
    let n = active_strikes(db, account, now)?;
    let latest: i64 = db.0.query_row(
        "SELECT COALESCE(MAX(given_ms), 0) FROM strikes WHERE account_id = ?1 AND cleared = 0",
        [account],
        |r| r.get(0),
    )?;
    Ok(match n {
        2 if now - latest < 7 * DAY_MS => Standing::FollowersOnly,
        3 if now - latest < 14 * DAY_MS => Standing::OnePostADay,
        n if n >= 4 => Standing::Suspended,
        _ => Standing::Good,
    })
}

/// Suspends for four or more active strikes, until fewer than four count ([`lift_suspensions`]:
/// strikes fade after 90 days, and a won appeal clears one). Nobody is left to lift a suspension
/// by hand (ADR 0029), so five strikes no longer wait for the owner: they simply take longer to
/// fade below four.
fn enforce(db: &Db, account: &str, now: i64) -> rusqlite::Result<()> {
    if standing_of(db, account, now)? == Standing::Suspended {
        db.0.execute(
            "UPDATE accounts SET suspended = 1 WHERE account_id = ?1",
            [account],
        )?;
        db.0.execute("DELETE FROM sessions WHERE account_id = ?1", [account])?;
        let n = active_strikes(db, account, now)?;
        log(
            db,
            "account",
            account,
            "suspended",
            &format!("{n} active strikes"),
            now,
        )?;
    }
    Ok(())
}

/// Refuses a new post the poster's standing does not allow: 403 for a public post while posts
/// go to followers only, 429 past one a day. While moderation is off, nothing is refused.
pub fn check_post(
    s: &Shared,
    db: &Db,
    account: &str,
    audience: &str,
    was: Option<&str>,
    now: i64,
) -> Result<(), ApiError> {
    if !s.config.moderation || was == Some("public") || (was.is_some() && audience != "public") {
        // Changing a post that stays as it was shown is never refused.
        return Ok(());
    }
    match standing_of(db, account, now)? {
        Standing::FollowersOnly if audience == "public" => Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "after two warnings, your posts go to followers only for a week",
        )),
        Standing::OnePostADay if was.is_none() => {
            let today: i64 = db.0.query_row(
                "SELECT COUNT(*) FROM posts WHERE owner_id = ?1 AND created_ms > ?2",
                params![account, now - DAY_MS],
                |r| r.get(0),
            )?;
            if today >= 1 {
                Err(ApiError::rate_limited(
                    "after three warnings, one post a day for two weeks",
                    3600,
                ))
            } else {
                Ok(())
            }
        }
        _ => Ok(()),
    }
}

/// Lifts suspensions that came from strikes once the account is back under four active ones
/// (strikes fade, or an appeal cleared one). An older server's five-strike suspension
/// (`suspended_owner`) lifts the same way; only the owner's own suspension by command, for a
/// legal order, waits for the owner. Run with the server's upkeep.
pub fn lift_suspensions(db: &Db, now: i64) -> rusqlite::Result<usize> {
    let mut stmt = db.0.prepare(
        "SELECT a.account_id FROM accounts a WHERE a.suspended = 1
           AND (SELECT l.action FROM mod_log l WHERE l.kind = 'account' AND l.item_id = a.account_id
                  AND l.action IN ('suspended', 'suspended_owner', 'owner_suspended', 'owner_unsuspended', 'unsuspended')
                ORDER BY l.id DESC LIMIT 1) IN ('suspended', 'suspended_owner')",
    )?;
    let ids: Vec<String> = stmt
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut lifted = 0;
    for id in ids {
        if active_strikes(db, &id, now)? < 4 {
            db.0.execute(
                "UPDATE accounts SET suspended = 0 WHERE account_id = ?1",
                [&id],
            )?;
            log(db, "account", &id, "unsuspended", "strikes faded", now)?;
            lifted += 1;
        }
    }
    Ok(lifted)
}

// ---- appeals ----

#[derive(Serialize)]
struct AppealOut {
    /// "restored" or "kept"; "waiting" only while a child-safety hold is on (the appeal is not
    /// used up and may be made once the hold lapses). Nothing waits for a person (ADR 0029).
    outcome: &'static str,
}

async fn appeal(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((kind, id)): Path<(String, String)>,
) -> Result<Json<AppealOut>, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let none = || ApiError::new(StatusCode::NOT_FOUND, "nothing to appeal");
    if !s.config.moderation {
        return Err(none());
    }
    let now = now_ms() as i64;
    let db = lock(&s.db);
    // The owner is unset once their account is deleted while a hold keeps the item's row
    // (independent review 2026-11-25, S5): nothing to appeal then, the same answer as any other.
    let item: Option<(Option<String>, String, bool)> =
        db.0.query_row(
            "SELECT owner_id, state, child_hold FROM mod_items WHERE kind = ?1 AND item_id = ?2",
            params![kind, id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? != 0)),
        )
        .optional()?;
    let Some((owner, state, held)) = item else {
        return Err(none());
    };
    if owner.as_deref() != Some(c.account_id.as_str()) || state != "hidden" {
        return Err(none());
    }
    if held {
        // A child-safety hold ends by time or by more members' reports, never by an appeal; the
        // appeal is not used up, and may be made once the hold has lapsed.
        return Ok(Json(AppealOut { outcome: "waiting" }));
    }
    let last: Option<(i64, String)> = db
        .0
        .query_row(
            "SELECT at_ms, action FROM mod_log WHERE kind = ?1 AND item_id = ?2 AND action IN ('hidden', 'child_hold', 'hold_lapsed')
             ORDER BY id DESC LIMIT 1",
            params![kind, id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let Some((hidden_at, how)) = last else {
        // Hidden by the owner by hand: their decision, not this one's.
        return Err(none());
    };
    // After a lapsed hold nobody is left to take a split: the item stays hidden only if
    // long-standing members' reports alone would hide it.
    let lapsed = how == "hold_lapsed";
    if now - hidden_at > APPEAL_MS {
        return Err(ApiError::new(
            StatusCode::GONE,
            "the time to appeal has passed",
        ));
    }
    let tx = db.0.unchecked_transaction()?;
    let made = db.0.execute(
        "INSERT INTO appeals (kind, item_id, account_id, made_ms) VALUES (?1, ?2, ?3, ?4) ON CONFLICT DO NOTHING",
        params![kind, id, c.account_id, now],
    )?;
    if made == 0 {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "this was appealed already",
        ));
    }
    // The second look: only long-standing members' reports, each at most EACH_CAP, and the
    // same three different reporters a hide needs.
    let second = score(&db, &kind, &id, &c.account_id, APPEAL_WEIGHT, 0, now)?;
    let (outcome, undo) = if second.hides(s.config.hide_at) {
        ("kept", None)
    } else if lapsed {
        // After a lapsed hold the item stays hidden only if long-standing members' reports alone
        // would hide it; otherwise it comes back and its reports are overturned.
        ("restored", Some(Undo::Overturn))
    } else if second.signals.is_empty() {
        // Nobody long-standing reported it: too little to judge either way. It comes back, and
        // nobody is overturned (in a young community that would punish honest new reporters).
        ("restored", Some(Undo::Withdraw { blurred: false }))
    } else if second.full >= s.config.blur_at {
        // A split: long-standing members' reports reach a blur but not a hide. It comes back
        // blurred, and nobody is overturned.
        (
            "restored",
            Some(Undo::Withdraw {
                blurred: kind == "post",
            }),
        )
    } else {
        ("restored", Some(Undo::Overturn))
    };
    db.0.execute(
        "UPDATE appeals SET outcome = ?3 WHERE kind = ?1 AND item_id = ?2",
        params![kind, id, outcome],
    )?;
    log(
        &db,
        &kind,
        &id,
        &format!("appeal_{outcome}"),
        "second look",
        now,
    )?;
    let mut told: Vec<String> = Vec::new();
    match undo {
        Some(undo) => {
            told = restore(&s, &db, &kind, &id, undo, now)?;
            // A strike cleared may end a suspension at once: the appeal-only session that made
            // this appeal then works fully again.
            lift_suspensions(&db, now)?;
        }
        // Decided: the reports have done their work.
        None => {
            settle(&db, &kind, &id, now)?;
        }
    }
    tx.commit()?;
    drop(db);
    for account in told {
        crate::push::wake(&s, &account);
    }
    Ok(Json(AppealOut { outcome }))
}

/// How putting an item back treats its reporters.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Undo {
    /// The second look found too little: each reporter is overturned (their weight halves).
    Overturn,
    /// Put back without judging the reporters; only the credit given at the hide is taken back.
    /// `blurred`: it comes back blurred.
    Withdraw { blurred: bool },
}

/// Puts an item back: shown again (or blurred), the strike its hide gave cleared, the credit
/// its reporters got taken back, and with `Undo::Overturn` each reporter marked as overturned.
/// Its reports then settle.
fn restore(
    s: &Shared,
    db: &Db,
    kind: &str,
    id: &str,
    undo: Undo,
    now: i64,
) -> Result<Vec<String>, ApiError> {
    let hidden_at = last_hide_ms(db, kind, id)?;
    // An item deleted meanwhile has nothing to show again; its strike is still cleared.
    let _ = crate::safety::set_hidden(db, &s.server_key, kind, id, false);
    crate::photo_marks::forget(db, kind, id)?;
    let state = if undo == (Undo::Withdraw { blurred: true }) {
        "blurred"
    } else {
        "none"
    };
    db.0.execute(
        "UPDATE mod_items SET state = ?3, child_hold = 0, updated_ms = ?4 WHERE kind = ?1 AND item_id = ?2",
        params![kind, id, state, now],
    )?;
    db.0.execute(
        "UPDATE strikes SET cleared = 1 WHERE kind = ?1 AND item_id = ?2 AND given_ms >= ?3",
        params![kind, id, hidden_at],
    )?;
    db.0.execute(
        "UPDATE reporter_stats SET upheld = MAX(upheld - 1, 0) WHERE account_id IN (
           SELECT DISTINCT reporter_id FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND credited = 1 AND reporter_id IS NOT NULL)",
        params![kind, id],
    )?;
    db.0.execute(
        "UPDATE reports SET credited = 0 WHERE target_kind = ?1 AND target_id = ?2",
        params![kind, id],
    )?;
    if undo == Undo::Overturn {
        db.0.execute(
            "INSERT INTO reporter_stats (account_id, overturned) SELECT DISTINCT reporter_id, 1 FROM reports
             WHERE target_kind = ?1 AND target_id = ?2 AND reporter_id IS NOT NULL AND weight IS NOT NULL
               AND settled_ms IS NULL AND status != 'dismissed'
             ON CONFLICT(account_id) DO UPDATE SET overturned = overturned + 1",
            params![kind, id],
        )?;
        db.0.execute(
            "UPDATE reports SET status = 'overturned' WHERE target_kind = ?1 AND target_id = ?2 AND status != 'dismissed'",
            params![kind, id],
        )?;
    }
    let why = if undo == Undo::Overturn {
        "appeal: the second look found too little"
    } else {
        "appeal: too little to judge the reporters"
    };
    log(db, kind, id, "restored", why, now)?;
    // Its reporters learn that, in the end, nothing was done (decided on appeal), naming nobody.
    // A message case is told without its id, which means nothing to them.
    let target = if kind == "messages" {
        "messages".to_string()
    } else {
        format!("{kind}:{id}")
    };
    let mut stmt = db.0.prepare(
        "SELECT DISTINCT reporter_id FROM reports WHERE target_kind = ?1 AND target_id = ?2 AND reporter_id IS NOT NULL AND settled_ms IS NULL",
    )?;
    let reporters: Vec<String> = stmt
        .query_map(params![kind, id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut told = Vec::new();
    for r in reporters {
        if db.notify_decision(&r, "report_no_action", &target, None, "appeal", now)? {
            told.push(r);
        }
    }
    settle(db, kind, id, now)?;
    Ok(told)
}

// ---- standing ----

#[derive(Serialize)]
struct StrikeOut {
    kind: String,
    id: String,
    /// The community-rule code that decided it (the reason code the reports that hid it gave most
    /// weight to, such as "harassment"), when known.
    rule: Option<String>,
    /// How it was decided: "reports" (weighted member reports).
    decided: String,
    given_ms: i64,
    /// When it stops counting.
    ends_ms: i64,
    /// Until when it may be appealed, if it still may.
    appeal_until_ms: Option<i64>,
}

/// Something of yours that reports hid (or cleared), with or without a strike.
#[derive(Serialize)]
struct HiddenOut {
    kind: String,
    id: String,
    /// The community-rule code that decided it ("child" after a lapsed child-safety hold).
    rule: Option<String>,
    /// How it was decided: "reports" (weighted member reports) or "hold" (a child-safety hold
    /// that lapsed, leaving it hidden).
    decided: String,
    hidden_ms: i64,
    /// Whether it gave a strike (clubs, events and lapsed holds do not).
    strike: bool,
    /// Until when it may be appealed, if it still may.
    appeal_until_ms: Option<i64>,
}

#[derive(Serialize)]
struct StandingOut {
    /// "good", "followers_only", "one_post_a_day" or "suspended".
    standing: &'static str,
    strikes: Vec<StrikeOut>,
    /// Everything of yours hidden by reports in the last 90 days, appealable or not.
    hidden: Vec<HiddenOut>,
}

async fn standing(
    State(s): State<Shared>,
    headers: HeaderMap,
) -> Result<Json<StandingOut>, ApiError> {
    let c = crate::routes::authenticate_appeal_only(&s, &headers)?;
    let now = now_ms() as i64;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT st.kind, st.item_id, st.given_ms, (SELECT COUNT(*) FROM appeals a WHERE a.kind = st.kind AND a.item_id = st.item_id),
                (SELECT m.rule FROM mod_items m WHERE m.kind = st.kind AND m.item_id = st.item_id),
                (SELECT m.decided FROM mod_items m WHERE m.kind = st.kind AND m.item_id = st.item_id)
         FROM strikes st WHERE st.account_id = ?1 AND st.cleared = 0 AND st.given_ms > ?2 ORDER BY st.given_ms",
    )?;
    let strikes = stmt
        .query_map(params![c.account_id, now - STRIKE_MS], |r| {
            let given: i64 = r.get(2)?;
            let appealed: i64 = r.get(3)?;
            Ok(StrikeOut {
                kind: r.get(0)?,
                id: r.get(1)?,
                rule: r.get(4)?,
                decided: r
                    .get::<_, Option<String>>(5)?
                    .unwrap_or_else(|| "reports".into()),
                given_ms: given,
                ends_ms: given + STRIKE_MS,
                appeal_until_ms: (appealed == 0 && now - given <= APPEAL_MS)
                    .then_some(given + APPEAL_MS),
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    let standing = match standing_of(&db, &c.account_id, now)? {
        Standing::Good => "good",
        Standing::FollowersOnly => "followers_only",
        Standing::OnePostADay => "one_post_a_day",
        Standing::Suspended => "suspended",
    };
    let mut stmt = db.0.prepare(&format!(
        "SELECT m.kind, m.item_id, m.rule, {LAST_HIDE_SQL},
                (SELECT l.action FROM mod_log l WHERE l.kind = m.kind AND l.item_id = m.item_id AND l.action IN ('hidden', 'hold_lapsed') ORDER BY l.id DESC LIMIT 1),
                EXISTS(SELECT 1 FROM strikes st WHERE st.kind = m.kind AND st.item_id = m.item_id AND st.cleared = 0),
                EXISTS(SELECT 1 FROM appeals a WHERE a.kind = m.kind AND a.item_id = m.item_id),
                m.decided
         FROM mod_items m WHERE m.owner_id = ?1 AND m.state = 'hidden' AND m.child_hold = 0 AND {LAST_HIDE_SQL} > ?2
         ORDER BY 4"
    ))?;
    let hidden = stmt
        .query_map(params![c.account_id, now - STRIKE_MS], |r| {
            let at: i64 = r.get(3)?;
            let how: Option<String> = r.get(4)?;
            let appealed = r.get::<_, i64>(6)? != 0;
            let lapsed = how.as_deref() == Some("hold_lapsed");
            let rule: Option<String> = r.get(2)?;
            let decided: Option<String> = r.get(7)?;
            Ok(HiddenOut {
                kind: r.get(0)?,
                id: r.get(1)?,
                // An item hidden before these were kept: told from how it was hidden.
                rule: if lapsed {
                    rule.or_else(|| Some("child".into()))
                } else {
                    rule
                },
                decided: decided.unwrap_or_else(|| {
                    if lapsed {
                        "hold".into()
                    } else {
                        "reports".into()
                    }
                }),
                hidden_ms: at,
                strike: r.get::<_, i64>(5)? != 0,
                appeal_until_ms: (!appealed && now - at <= APPEAL_MS).then_some(at + APPEAL_MS),
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(Json(StandingOut {
        standing,
        strikes,
        hidden,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn db() -> Db {
        Db::open(std::path::Path::new(":memory:")).unwrap()
    }

    fn account(db: &Db, id: &str, created: i64) {
        db.create_account(id, id, b"file", 1, created).unwrap();
    }

    fn reported(db: &Db, reporter: &str, item: &str, weight: f64, at: i64) {
        db.0.execute(
            "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code, weight)
             VALUES (lower(hex(randomblob(16))), ?1, 'post', ?2, 'x', ?3, 'spam', ?4)",
            params![reporter, item, at, weight],
        )
        .unwrap();
    }

    const NOW: i64 = 400 * DAY_MS;

    #[test]
    fn trust_grows_with_age_and_with_reports_that_held() {
        let db = db();
        account(&db, "new", NOW - DAY_MS);
        account(&db, "mid", NOW - 48 * DAY_MS);
        account(&db, "old", NOW - 200 * DAY_MS);
        assert!((reporter_weight(&db, "new", NOW).unwrap() - 0.2).abs() < 1e-9);
        assert!((reporter_weight(&db, "old", NOW).unwrap() - 1.0).abs() < 1e-9);
        let mid = reporter_weight(&db, "mid", NOW).unwrap();
        assert!(mid > 0.55 && mid < 0.65, "about halfway: {mid}");
        db.0.execute(
            "INSERT INTO reporter_stats (account_id, upheld) VALUES ('old', 10)",
            [],
        )
        .unwrap();
        assert!(
            (reporter_weight(&db, "old", NOW).unwrap() - 2.0).abs() < 1e-9,
            "capped at 2"
        );
        db.0.execute(
            "UPDATE reporter_stats SET upheld = 0, overturned = 9 WHERE account_id = 'old'",
            [],
        )
        .unwrap();
        assert!(
            (reporter_weight(&db, "old", NOW).unwrap() - 0.05).abs() < 1e-9,
            "floor 0.05"
        );
        // A reporter with an active strike of their own counts as new.
        db.0.execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES ('mid', 'post', 'x', ?1)", [NOW - DAY_MS]).unwrap();
        assert!((reporter_weight(&db, "mid", NOW).unwrap() - 0.2).abs() < 1e-9);
    }

    #[test]
    fn long_standing_members_add_up_and_a_crowd_of_new_ones_counts_once() {
        let db = db();
        account(&db, "poster", NOW - 300 * DAY_MS);
        for i in 0..50 {
            account(&db, &format!("new{i}"), NOW - DAY_MS);
            reported(&db, &format!("new{i}"), "p1", 0.2, NOW + i * 1000);
        }
        let crowd = score(&db, "post", "p1", "poster", 0.0, 0, NOW).unwrap();
        assert!(
            (crowd.full - 0.2).abs() < 1e-9,
            "fifty new accounts at once: {}",
            crowd.full
        );
        assert_eq!(crowd.reporters, 1, "one pile-on is one reporter");
        account(&db, "a", NOW - 300 * DAY_MS);
        account(&db, "b", NOW - 300 * DAY_MS);
        reported(&db, "a", "p1", 1.0, NOW);
        reported(&db, "b", "p1", 1.0, NOW);
        reported(&db, "b", "p1", 1.5, NOW + 5);
        let s = score(&db, "post", "p1", "poster", 0.0, 0, NOW).unwrap();
        assert!(
            (s.full - 2.7).abs() < 1e-9,
            "1.0 + 1.5 (b at its highest) + 0.2: {}",
            s.full
        );
        assert!(
            (s.hide - 2.2).abs() < 1e-9,
            "toward a hide each counts at most 1.0: {}",
            s.hide
        );
        assert_eq!(s.reporters, 3);
        // The second look counts only trusted reporters.
        let second = score(&db, "post", "p1", "poster", APPEAL_WEIGHT, 0, NOW).unwrap();
        assert!((second.full - 2.5).abs() < 1e-9 && (second.hide - 2.0).abs() < 1e-9);
        // A new crowd an hour later is a second pile-on.
        for i in 0..3 {
            account(&db, &format!("late{i}"), NOW - DAY_MS);
            reported(&db, &format!("late{i}"), "p1", 0.2, NOW + 3_600_000 + i);
        }
        let s = score(&db, "post", "p1", "poster", 0.0, 0, NOW).unwrap();
        assert!((s.full - 2.9).abs() < 1e-9);
        assert_eq!(s.reporters, 4, "two members and two pile-ons");
    }

    #[test]
    fn a_held_comment_keeps_its_post_from_being_deleted() {
        // Security check 2026-11-17, M2: deleting a post deletes its comments and photos.
        let db = db();
        account(&db, "ana", 0);
        for p in ["p1", "p2"] {
            db.0.execute(
                "INSERT INTO posts (post_id, owner_id, kind, audience, body, signature, created_ms, updated_ms) VALUES (?1, 'ana', 'note', 'public', x'00', x'00', 0, 0)",
                [p],
            )
            .unwrap();
        }
        db.0.execute("INSERT INTO comments (comment_id, post_id, author_id, body, signature, created_ms) VALUES ('c1', 'p2', 'ana', x'01', x'01', 0)", []).unwrap();
        assert!(!post_or_comment_held(&db, "p1").unwrap());
        assert!(!post_or_comment_held(&db, "p2").unwrap());
        db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES ('comment', 'c1', 'ana', 1, 0)", []).unwrap();
        assert!(
            post_or_comment_held(&db, "p2").unwrap(),
            "a held comment under it"
        );
        db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES ('post', 'p1', 'ana', 1, 0)", []).unwrap();
        assert!(post_or_comment_held(&db, "p1").unwrap(), "held itself");
    }

    #[test]
    fn settled_reports_go_after_a_year_and_the_log_after_two_except_what_is_held() {
        let db = db();
        account(&db, "ana", 0);
        let year = REPORT_KEEP_MS;
        for (id, settled) in [
            ("r-old", Some(NOW - year - DAY_MS)),
            ("r-new", Some(NOW - DAY_MS)),
            ("r-open", None),
        ] {
            db.0.execute(
                "INSERT INTO reports (report_id, target_kind, target_id, reason, created_ms, settled_ms) VALUES (?1, 'post', 'p1', '', 0, ?2)",
                params![id, settled],
            )
            .unwrap();
        }
        assert_eq!(trim_reports(&db, NOW).unwrap(), 1);
        let left: Vec<String> = {
            let mut st =
                db.0.prepare("SELECT report_id FROM reports ORDER BY report_id")
                    .unwrap();
            st.query_map([], |r| r.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        assert_eq!(
            left,
            ["r-new", "r-open"],
            "an open report (a running hold's) is never trimmed"
        );
        let old = NOW - LOG_KEEP_MS - DAY_MS;
        for item in ["p1", "p2", "p3"] {
            log(&db, "post", item, "hidden", "test", old).unwrap();
        }
        log(&db, "post", "p1", "restored", "test", NOW).unwrap();
        db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES ('post', 'p2', 'ana', 1, 0)", []).unwrap();
        db.0.execute(
            "INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms) VALUES ('post', 'p3', 'p3', 'ana', 0, x'00', x'00', 0, 0)",
            [],
        )
        .unwrap();
        assert_eq!(
            trim_log(&db, NOW).unwrap(),
            1,
            "only p1's old line: p2 is held, p3 is evidence"
        );
        let lines: i64 =
            db.0.query_row("SELECT COUNT(*) FROM mod_log", [], |r| r.get(0))
                .unwrap();
        assert_eq!(lines, 3);
    }

    #[test]
    fn deleting_an_account_keeps_what_a_hold_keeps_for_a_year_and_nothing_else() {
        // Compliance review 2.5: an account's deletion cannot destroy child-safety evidence.
        let db = db();
        account(&db, "ana", 0);
        account(&db, "bo", 0);
        for p in ["p1", "p2"] {
            db.0.execute(
                "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms) VALUES (?1, 'ana', 'note', 'public', 2, x'00', x'0a', 7, 7)",
                [p],
            )
            .unwrap();
            db.0.execute(
                "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES (?1, 'ana', ?2, x'ffd8', 2, 7)",
                params![format!("m-{p}"), p],
            )
            .unwrap();
        }
        // Held: ana's post p1, ana's comment on bo's post, and bo's comment under ana's p2.
        db.0.execute(
            "INSERT INTO posts (post_id, owner_id, kind, audience, body, signature, created_ms, updated_ms) VALUES ('q1', 'bo', 'note', 'public', x'00', x'00', 0, 0)",
            [],
        )
        .unwrap();
        for (c, post, author) in [("c1", "q1", "ana"), ("c2", "p2", "bo"), ("c3", "p2", "ana")] {
            db.0.execute(
                "INSERT INTO comments (comment_id, post_id, author_id, body, signature, created_ms) VALUES (?1, ?2, ?3, x'01', x'01', 0)",
                params![c, post, author],
            )
            .unwrap();
        }
        for (kind, item) in [("post", "p1"), ("comment", "c1"), ("comment", "c2")] {
            db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES (?1, ?2, 'ana', 1, 0)", params![kind, item]).unwrap();
            db.0.execute("INSERT INTO child_holds (kind, item_id, started_ms, outcome) VALUES (?1, ?2, 0, 'confirmed')", params![kind, item]).unwrap();
        }
        db.delete_account("ana").unwrap();
        let kept = |sql: &str| -> Vec<String> {
            let mut st = db.0.prepare(sql).unwrap();
            st.query_map([], |r| r.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        assert_eq!(
            kept("SELECT item_id FROM held_evidence ORDER BY item_id"),
            ["c1", "c2", "p1"],
            "held only, not p2 or c3"
        );
        assert_eq!(
            kept("SELECT media_id FROM held_media"),
            ["m-p1"],
            "the held post's photo, not p2's"
        );
        assert!(
            kept("SELECT post_id FROM posts WHERE owner_id = 'ana'").is_empty(),
            "the account's things are gone"
        );
        let body: (i64, Vec<u8>) =
            db.0.query_row(
                "SELECT epoch, signature FROM held_evidence WHERE item_id = 'p1'",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(body, (2, vec![0x0a]), "sealed exactly as it was");
        // A year on, a confirmed hold's copies are purged with their photos; a running hold keeps its.
        db.0.execute(
            "UPDATE child_holds SET outcome = 'held' WHERE item_id = 'c2'",
            [],
        )
        .unwrap();
        let now = crate::now_ms() as i64 + EVIDENCE_MS + DAY_MS;
        assert_eq!(
            purge_evidence(&db, now).unwrap(),
            0,
            "kept while the confirmed holds run"
        );
        // Confirmed long enough ago: they close, and their copies go.
        db.0.execute(
            "UPDATE child_holds SET until_ms = 0 WHERE outcome = 'confirmed'",
            [],
        )
        .unwrap();
        assert_eq!(close_confirmed(&db, now).unwrap(), 2);
        assert_eq!(purge_evidence(&db, now).unwrap(), 2);
        assert_eq!(kept("SELECT item_id FROM held_evidence"), ["c2"]);
        assert!(kept("SELECT media_id FROM held_media").is_empty());
    }

    #[test]
    fn a_confirmed_hold_is_kept_a_year_after_confirmation_and_then_nothing_of_it() {
        // Owner, 2026-11-25 (open question 52): as long as the law requires, no longer.
        let db = db();
        db.create_account("rae", "rae", b"f", 1, 0).unwrap();
        db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('post', 'p9', NULL, 'hidden', 1, 0)", []).unwrap();
        db.0.execute("INSERT INTO child_holds (hold_id, kind, item_id, started_ms, outcome) VALUES (7, 'post', 'p9', 0, 'held')", []).unwrap();
        db.0.execute(
            "INSERT INTO hold_starters (hold_id, reporter_id) VALUES (7, 'rae')",
            [],
        )
        .unwrap();
        db.0.execute("INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code) VALUES ('r9', 'rae', 'post', 'p9', '', 0, 'child')", []).unwrap();
        db.0.execute("INSERT INTO held_evidence (kind, item_id, post_id, author_id, epoch, body, signature, created_ms, copied_ms) VALUES ('post', 'p9', 'p9', 'gone', 1, x'01', x'01', 0, 0)", []).unwrap();
        // Confirmed at T: kept a year from then.
        const T: i64 = 1_000 * DAY_MS;
        db.0.execute(
            "UPDATE child_holds SET outcome = 'confirmed', until_ms = ?1 WHERE hold_id = 7",
            [T + EVIDENCE_MS],
        )
        .unwrap();
        let count = |sql: &str| -> i64 { db.0.query_row(sql, [], |r| r.get(0)).unwrap() };
        let before = T + EVIDENCE_MS - DAY_MS;
        assert_eq!(close_confirmed(&db, before).unwrap(), 0);
        assert_eq!(
            purge_evidence(&db, before).unwrap(),
            0,
            "the copy is kept the year"
        );
        settle_due(&db, before).unwrap();
        assert_eq!(
            count("SELECT COUNT(*) FROM reports WHERE reporter_id IS NOT NULL"),
            1
        );
        // A year after confirmation: nothing of it is kept.
        let after = T + EVIDENCE_MS + 1;
        assert_eq!(close_confirmed(&db, after).unwrap(), 1);
        assert_eq!(
            count("SELECT child_hold FROM mod_items WHERE item_id = 'p9'"),
            0
        );
        purge_evidence(&db, after).unwrap();
        settle_due(&db, after).unwrap();
        assert_eq!(
            count("SELECT COUNT(*) FROM held_evidence"),
            0,
            "the copy is gone"
        );
        assert_eq!(
            count("SELECT COUNT(*) FROM hold_starters"),
            0,
            "who started it is gone"
        );
        assert_eq!(
            count("SELECT COUNT(*) FROM reports WHERE reporter_id IS NOT NULL"),
            0,
            "the report no longer says who sent it"
        );
        // Holds confirmed before they carried an end get a year from now.
        db.0.execute("INSERT INTO child_holds (kind, item_id, started_ms, outcome) VALUES ('post', 'p8', 0, 'confirmed')", []).unwrap();
        close_confirmed(&db, after).unwrap();
        assert_eq!(
            count("SELECT until_ms FROM child_holds WHERE item_id = 'p8'"),
            after + EVIDENCE_MS
        );
    }

    #[test]
    fn a_strangers_held_comment_is_kept_by_itself_and_the_post_can_go() {
        // Safety review 2026-11-17, L6: the hold keeps the comment, not the post around it.
        let db = db();
        account(&db, "ana", 0);
        account(&db, "bo", 0);
        db.0.execute(
            "INSERT INTO posts (post_id, owner_id, kind, audience, body, signature, created_ms, updated_ms) VALUES ('p1', 'ana', 'note', 'public', x'00', x'00', 0, 0)",
            [],
        )
        .unwrap();
        for (c, body) in [("c1", "x'01'"), ("c2", "x'02'")] {
            db.0.execute(
                &format!("INSERT INTO comments (comment_id, post_id, author_id, epoch, body, signature, created_ms) VALUES ('{c}', 'p1', 'bo', 3, {body}, x'aa', 5)"),
                [],
            )
            .unwrap();
        }
        db.0.execute("INSERT INTO mod_items (kind, item_id, owner_id, child_hold, updated_ms) VALUES ('comment', 'c1', 'bo', 1, 0)", []).unwrap();
        db.0.execute("INSERT INTO child_holds (kind, item_id, started_ms, until_ms) VALUES ('comment', 'c1', 0, ?1)", [NOW]).unwrap();
        assert!(
            !held(&db, "post", "p1").unwrap(),
            "the post itself is not held: its owner may delete it"
        );
        assert_eq!(
            keep_held_comments(&db, "p1", NOW).unwrap(),
            1,
            "only the held comment is copied"
        );
        db.delete_post("p1").unwrap();
        let comments: i64 =
            db.0.query_row("SELECT COUNT(*) FROM comments", [], |r| r.get(0))
                .unwrap();
        assert_eq!(comments, 0, "the comments went with the post");
        let kept: (String, String, i64, Vec<u8>, Vec<u8>, i64) = db
            .0
            .query_row(
                "SELECT post_id, author_id, epoch, body, signature, created_ms FROM held_evidence WHERE kind = 'comment' AND item_id = 'c1'",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)),
            )
            .unwrap();
        assert_eq!(
            kept,
            ("p1".into(), "bo".into(), 3, vec![1], vec![0xaa], 5),
            "kept exactly as it was, still sealed"
        );
        // The hold lapses: the copy goes with it, and nobody is told about a comment that is gone.
        assert_eq!(lapse_holds(&db, NOW).unwrap(), 0, "nobody to tell");
        let left: i64 =
            db.0.query_row("SELECT COUNT(*) FROM held_evidence", [], |r| r.get(0))
                .unwrap();
        assert_eq!(left, 0);
        let told: i64 =
            db.0.query_row("SELECT COUNT(*) FROM notifications", [], |r| r.get(0))
                .unwrap();
        assert_eq!(told, 0);
    }

    #[test]
    fn the_phone_check_adds_a_little_from_members_and_never_blurs_alone() {
        let db = db();
        account(&db, "poster", NOW - 300 * DAY_MS);
        let agreed = |who: &str, item: &str, weight: f64| {
            db.0.execute(
                "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code, weight, phone_check)
                 VALUES (lower(hex(randomblob(16))), ?1, 'post', ?2, 'x', ?3, 'danger', ?4, 1)",
                params![who, item, NOW, weight],
            )
            .unwrap();
        };
        // Many members whose (perhaps modified) apps all say yes, with the lowest weight: the
        // phone part stops at PHONE_CAP, and the total stays under the blur threshold of 1.5.
        for i in 0..6 {
            account(&db, &format!("m{i}"), NOW - 300 * DAY_MS);
            agreed(&format!("m{i}"), "p3", 0.05);
        }
        let sc = score(&db, "post", "p3", "poster", 0.0, 0, NOW).unwrap();
        let s = sc.blur();
        assert!(
            (s - (0.3 + PHONE_CAP)).abs() < 1e-9,
            "six at 0.05 plus the capped phone part: {s}"
        );
        assert!(s < 1.5);
        assert!(
            (sc.hide - 0.3).abs() < 1e-9,
            "never toward hiding or appeals"
        );
        // One trusted member and their phone agreeing: blurred sooner (1.0 + 0.5).
        account(&db, "trusted", NOW - 300 * DAY_MS);
        agreed("trusted", "p4", 1.0);
        assert!(
            (score(&db, "post", "p4", "poster", 0.0, 0, NOW)
                .unwrap()
                .blur()
                - 1.5)
                .abs()
                < 1e-9
        );
        // New accounts' phone answers add nothing.
        account(&db, "fresh", NOW - DAY_MS);
        agreed("fresh", "p5", 0.2);
        assert!(
            (score(&db, "post", "p5", "poster", 0.0, 0, NOW)
                .unwrap()
                .blur()
                - 0.2)
                .abs()
                < 1e-9
        );
    }

    #[test]
    fn new_accounts_alone_add_at_most_one_whatever_their_spacing() {
        let db = db();
        account(&db, "poster", NOW - 300 * DAY_MS);
        for i in 0..15 {
            account(&db, &format!("n{i}"), NOW - DAY_MS);
            reported(&db, &format!("n{i}"), "p2", 0.2, NOW + i * 11 * 60_000);
        }
        let s = score(&db, "post", "p2", "poster", 0.0, 0, NOW).unwrap();
        assert!((s.hide - NEW_CAP).abs() < 1e-9 && (s.full - NEW_CAP).abs() < 1e-9);
    }

    #[test]
    fn the_owners_own_suspension_is_never_lifted_by_fading_strikes() {
        let db = db();
        account(&db, "ana", 0);
        for _ in 0..4 {
            db.0.execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES ('ana', 'post', 'x', ?1)", [NOW]).unwrap();
        }
        enforce(&db, "ana", NOW).unwrap();
        // The owner lifts it, then suspends by hand again.
        db.0.execute(
            "UPDATE accounts SET suspended = 1 WHERE account_id = 'ana'",
            [],
        )
        .unwrap();
        note_owner_suspension(&db, "ana", true, NOW + 1).unwrap();
        db.0.execute("UPDATE strikes SET cleared = 1", []).unwrap();
        assert_eq!(lift_suspensions(&db, NOW + 2).unwrap(), 0);
        assert!(db.is_suspended("ana").unwrap());
    }

    // ---- child-safety holds (safety review 2026-11-17, C1) ----

    /// A server with moderation on, in a folder of its own.
    fn server(tag: &str) -> Shared {
        let dir = std::env::temp_dir().join(format!("waypoint-mod-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut c = crate::Config::for_tests(dir);
        c.moderation = true;
        crate::AppState::open(c).unwrap()
    }

    fn public_post(s: &Shared, owner: &str, id: &str) {
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO posts (post_id, owner_id, kind, audience, body, signature, created_ms, updated_ms) VALUES (?1, ?2, 'note', 'public', x'00', x'00', 0, 0)",
                params![id, owner],
            )
            .unwrap();
    }

    /// Stores a report and weighs it, as the report endpoint does.
    fn report_as(s: &Shared, reporter: &str, item: &str, code: &str, at: i64) {
        let db = lock(&s.db);
        let id: String = db
            .0
            .query_row(
                "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code)
                 VALUES (lower(hex(randomblob(16))), ?1, 'post', ?2, 'x', ?3, ?4) RETURNING report_id",
                params![reporter, item, at, code],
                |r| r.get(0),
            )
            .unwrap();
        on_report(s, &db, &id, true, at).unwrap();
    }

    fn is_hidden(s: &Shared, item: &str) -> bool {
        lock(&s.db).post(item).unwrap().unwrap().hidden
    }

    fn is_held(s: &Shared, item: &str) -> bool {
        held(&lock(&s.db), "post", item).unwrap()
    }

    fn strikes_of(s: &Shared, account: &str) -> i64 {
        lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM strikes WHERE account_id = ?1",
                [account],
                |r| r.get(0),
            )
            .unwrap()
    }

    fn notices_of(s: &Shared, account: &str) -> i64 {
        lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM notifications WHERE account_id = ?1",
                [account],
                |r| r.get(0),
            )
            .unwrap()
    }

    #[test]
    fn one_child_report_holds_for_thirty_days_and_then_lapses_with_nothing_against_the_poster() {
        let s = server("hold-lapse");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "rep", NOW - 300 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "rep", "p1", "child", NOW);
        assert!(is_hidden(&s, "p1"), "hidden at once");
        assert!(is_held(&s, "p1"), "kept as evidence");
        assert_eq!(strikes_of(&s, "poster"), 0, "no strike");
        assert_eq!(notices_of(&s, "poster"), 0, "the poster is not told");
        assert!(
            post_or_comment_held(&lock(&s.db), "p1").unwrap(),
            "cannot be deleted while held"
        );

        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + HOLD_MS - 1).unwrap(),
            0,
            "not before 30 days"
        );
        assert!(is_held(&s, "p1"));
        assert_eq!(lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap(), 1);
        assert!(!is_held(&s, "p1"), "the hold lapses by itself");
        assert!(
            is_hidden(&s, "p1"),
            "still out of sight, for the poster to delete or appeal"
        );
        assert!(
            !post_or_comment_held(&lock(&s.db), "p1").unwrap(),
            "the poster may delete it now"
        );
        assert_eq!(
            notices(&s, "poster"),
            vec![("hold_lapsed".to_string(), "post:p1".to_string())],
            "and is told: hidden after a report"
        );
        assert_eq!(
            notice_rule(&s, "poster", "hold_lapsed"),
            (Some("child".into()), Some("hold".into())),
            "under the child-safety rule, by a hold"
        );
        assert_eq!(
            strikes_of(&s, "poster"),
            0,
            "a lapsed hold counts nothing against the poster"
        );
        let against: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM mod_log WHERE kind = 'account' AND item_id = 'poster'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(against, 0, "no record against the poster");
        assert_eq!(
            standing_of(&lock(&s.db), "poster", NOW + HOLD_MS).unwrap(),
            Standing::Good
        );
        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + 2 * HOLD_MS).unwrap(),
            0,
            "once"
        );
    }

    #[test]
    fn three_independent_members_keep_a_hold_but_new_or_same_week_accounts_do_not() {
        let s = server("hold-kept");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        // Three accounts made in the same week count as one.
        for r in ["a", "b", "c"] {
            account(&lock(&s.db), r, NOW - 200 * DAY_MS);
        }
        // A new account never qualifies, however many.
        account(&lock(&s.db), "fresh", NOW - 2 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "child", NOW);
        report_as(&s, "b", "p1", "child", NOW + DAY_MS);
        report_as(&s, "c", "p1", "child", NOW + DAY_MS);
        report_as(&s, "fresh", "p1", "child", NOW + DAY_MS);
        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap(),
            1,
            "one ring made in one week is one voice"
        );
        assert!(!is_held(&s, "p1"));

        let s = server("hold-kept-2");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "child", NOW);
        report_as(&s, "b", "p1", "child", NOW + DAY_MS);
        // A report after the 30 days does not count.
        report_as(&s, "c", "p1", "child", NOW + HOLD_MS + 1);
        assert_eq!(lapse_holds(&lock(&s.db), NOW + HOLD_MS + 2).unwrap(), 1);

        let s = server("hold-kept-3");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "child", NOW);
        report_as(&s, "b", "p1", "child", NOW + DAY_MS);
        report_as(&s, "c", "p1", "child", NOW + 2 * DAY_MS);
        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + 3 * HOLD_MS).unwrap(),
            0,
            "kept: three independent members agreed"
        );
        assert!(is_held(&s, "p1") && is_hidden(&s, "p1"));
        assert_eq!(strikes_of(&s, "poster"), 0, "still no strike");
        assert_eq!(notices_of(&s, "poster"), 0, "and nothing sent");
    }

    #[test]
    fn a_hold_can_still_be_confirmed_after_its_poster_deletes_the_account() {
        // Full review 2026-11-17: deleting the account must not leave a running hold impossible
        // to confirm (so its evidence purged at 30 days).
        let s = server("hold-after-delete");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        public_post(&s, "poster", "p1");
        lock(&s.db)
            .0
            .execute("INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES ('m1', 'poster', 'p1', x'ffd8', 2, 7)", [])
            .unwrap();
        report_as(&s, "a", "p1", "child", NOW);
        lock(&s.db).delete_account("poster").unwrap();
        let row: (Option<String>, i64) = lock(&s.db)
            .0
            .query_row(
                "SELECT owner_id, child_hold FROM mod_items WHERE kind = 'post' AND item_id = 'p1'",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(row, (None, 1), "the hold's row stays, without its owner");
        // Members who saw it can still report it: only the evidence copy is left.
        let caller = |who: &str| crate::routes::Caller {
            account_id: who.into(),
            username: who.into(),
            token_hash: Vec::new(),
            login_ms: NOW,
            via: "password".into(),
            device: None,
        };
        assert!(reporter_can_see(&s, &caller("b"), "post", "p1"));
        assert!(
            !reporter_can_see(&s, &caller("b"), "post", "nope"),
            "not something never held"
        );
        report_as(&s, "b", "p1", "child", NOW + DAY_MS);
        report_as(&s, "c", "p1", "child", NOW + 2 * DAY_MS);
        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + 3 * HOLD_MS).unwrap(),
            0,
            "kept: three independent members agreed"
        );
        let db = lock(&s.db);
        let outcome: String =
            db.0.query_row(
                "SELECT outcome FROM child_holds WHERE item_id = 'p1'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(outcome, "confirmed");
        let kept: (i64, i64) = db
            .0
            .query_row("SELECT (SELECT COUNT(*) FROM held_evidence WHERE item_id = 'p1'), (SELECT COUNT(*) FROM held_media)", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .unwrap();
        assert_eq!(kept, (1, 1), "the post and its photo are kept as evidence");
    }

    #[test]
    fn a_reporter_starts_at_most_two_holds_a_month_and_loses_the_fast_path_after_two_lapses() {
        let s = server("hold-limits");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "rep", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "other", NOW - 100 * DAY_MS);
        for p in ["p1", "p2", "p3", "p4"] {
            public_post(&s, "poster", p);
        }
        report_as(&s, "rep", "p1", "child", NOW);
        report_as(&s, "rep", "p2", "child", NOW + 1);
        report_as(&s, "rep", "p3", "child", NOW + 2);
        assert!(is_held(&s, "p1") && is_held(&s, "p2"));
        assert!(
            !is_held(&s, "p3") && !is_hidden(&s, "p3"),
            "a third in a month waits for a second reporter"
        );
        report_as(&s, "other", "p3", "child", NOW + 3);
        assert!(is_held(&s, "p3"), "the second reporter starts it");
        // The first two lapse: the reporter loses the fast path for 180 days.
        assert_eq!(lapse_holds(&lock(&s.db), NOW + HOLD_MS + 10).unwrap(), 3);
        report_as(&s, "rep", "p4", "child", NOW + 40 * DAY_MS);
        assert!(
            !is_held(&s, "p4") && !is_hidden(&s, "p4"),
            "barred after two lapsed holds"
        );
        let s2 = &s;
        let later = NOW + HOLD_MS + 10 + BAR_MS;
        public_post(s2, "poster", "p5");
        report_as(s2, "rep", "p5", "child", later);
        assert!(is_held(s2, "p5"), "back after 180 days");
        // Never the poster's own post, and never twice on one item by the same reporter.
        account(&lock(&s.db), "me", NOW - 300 * DAY_MS);
        public_post(&s, "me", "mine");
        report_as(&s, "me", "mine", "child", later);
        assert!(!is_held(&s, "mine"));
    }

    #[test]
    fn a_child_report_from_someone_with_a_strike_or_low_weight_never_holds() {
        let s = server("hold-standing");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "struck", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "young", NOW - 20 * DAY_MS);
        lock(&s.db)
            .0
            .execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES ('struck', 'post', 'x', ?1)", [NOW - DAY_MS])
            .unwrap();
        public_post(&s, "poster", "p1");
        report_as(&s, "struck", "p1", "child", NOW);
        report_as(&s, "young", "p1", "child", NOW);
        assert!(!is_held(&s, "p1") && !is_hidden(&s, "p1"));
    }

    #[tokio::test]
    async fn an_appeal_waits_while_held_and_decides_by_itself_once_the_hold_lapsed() {
        let s = server("hold-appeal");
        let now = now_ms() as i64;
        account(&lock(&s.db), "poster", now - 300 * DAY_MS);
        account(&lock(&s.db), "rep", now - 300 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "rep", "p1", "child", now - HOLD_MS - DAY_MS);
        lock(&s.db)
            .put_session(
                &crate::routes::token_hash("tok"),
                "poster",
                now,
                now + DAY_MS,
                "",
                "password",
                None,
            )
            .unwrap();
        let mut headers = HeaderMap::new();
        headers.insert(
            axum::http::header::AUTHORIZATION,
            "Bearer tok".parse().unwrap(),
        );
        let ask = || {
            appeal(
                State(s.clone()),
                headers.clone(),
                Path(("post".to_string(), "p1".to_string())),
            )
        };
        assert_eq!(
            ask().await.unwrap().0.outcome,
            "waiting",
            "held: the appeal waits"
        );
        let used: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM appeals", [], |r| r.get(0))
            .unwrap();
        assert_eq!(used, 0, "and is not used up");
        assert_eq!(lapse_holds(&lock(&s.db), now - DAY_MS).unwrap(), 1);
        // One member's report alone cannot keep it hidden on a second look: it comes back.
        assert_eq!(ask().await.unwrap().0.outcome, "restored");
        assert!(!is_hidden(&s, "p1"));
        assert_eq!(strikes_of(&s, "poster"), 0);
    }

    // ---- ring limits (safety review M6) ----

    fn server_with(tag: &str, hide_at: f64) -> Shared {
        let dir = std::env::temp_dir().join(format!("waypoint-mod-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut c = crate::Config::for_tests(dir);
        c.moderation = true;
        c.hide_at = hide_at;
        crate::AppState::open(c).unwrap()
    }

    fn upheld(s: &Shared, who: &str, n: i64) {
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO reporter_stats (account_id, upheld) VALUES (?1, ?2) ON CONFLICT(account_id) DO UPDATE SET upheld = ?2",
                params![who, n],
            )
            .unwrap();
    }

    fn upheld_of(s: &Shared, who: &str) -> (i64, i64) {
        lock(&s.db)
            .0
            .query_row(
                "SELECT upheld, overturned FROM reporter_stats WHERE account_id = ?1",
                [who],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .unwrap()
            .unwrap_or((0, 0))
    }

    fn state(s: &Shared, item: &str) -> String {
        state_of(&lock(&s.db), "post", item)
            .unwrap()
            .map(|x| x.0)
            .unwrap_or_default()
    }

    #[test]
    fn a_hide_needs_three_different_reporters_whatever_their_weights() {
        let s = server("quorum");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for r in ["a", "b", "c"] {
            account(&lock(&s.db), r, NOW - 300 * DAY_MS);
        }
        // Two reporters at the top weight (2.0 each, 4.0 together): blurred, never hidden.
        upheld(&s, "a", 10);
        upheld(&s, "b", 10);
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "spam", NOW);
        report_as(&s, "b", "p1", "spam", NOW + 1);
        assert!(!is_hidden(&s, "p1"), "two reporters never hide");
        assert_eq!(
            state(&s, "p1"),
            "blurred",
            "their weight still speeds up a blur"
        );
        assert_eq!(strikes_of(&s, "poster"), 0);
        // A third, different reporter: 1.0 + 1.0 + 1.0 reaches the hide score.
        report_as(&s, "c", "p1", "spam", NOW + 2);
        assert!(is_hidden(&s, "p1"));
        assert_eq!(strikes_of(&s, "poster"), 1);
    }

    #[test]
    fn reporters_who_keep_reporting_together_count_once_and_earn_no_credit() {
        let s = server("co-report");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for r in ["a", "b", "c", "d"] {
            account(&lock(&s.db), r, NOW - 300 * DAY_MS);
        }
        // a and b reported the same items together twice before (the third is this one).
        for p in ["x1", "x2"] {
            account(&lock(&s.db), &format!("o{p}"), NOW - 300 * DAY_MS);
            public_post(&s, &format!("o{p}"), p);
            report_as(&s, "a", p, "spam", NOW - DAY_MS);
            report_as(&s, "b", p, "spam", NOW - DAY_MS);
        }
        assert!(
            !co_reporters(&lock(&s.db), "a", "b", NOW).unwrap(),
            "twice is not yet a pattern"
        );
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "spam", NOW);
        report_as(&s, "b", "p1", "spam", NOW + 1);
        assert!(
            co_reporters(&lock(&s.db), "a", "b", NOW).unwrap(),
            "three items together"
        );
        report_as(&s, "c", "p1", "spam", NOW + 2);
        assert!(
            !is_hidden(&s, "p1"),
            "a, b and c are two reporters, not three"
        );
        report_as(&s, "d", "p1", "spam", NOW + 3);
        assert!(is_hidden(&s, "p1"), "a third independent reporter");
        assert_eq!(upheld_of(&s, "a").0, 0, "no credit for reporting together");
        assert_eq!(upheld_of(&s, "b").0, 0);
        assert_eq!(upheld_of(&s, "c").0, 1);
        assert_eq!(upheld_of(&s, "d").0, 1);
        // The pattern fades after 90 days, and the notes about it go.
        assert!(!co_reporters(&lock(&s.db), "a", "b", NOW + CO_REPORT_MS).unwrap());
        settle_due(&lock(&s.db), NOW + CO_REPORT_MS + 10).unwrap();
        let left: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM co_reports", [], |r| r.get(0))
            .unwrap();
        assert_eq!(left, 0);
    }

    #[test]
    fn no_credit_for_hiding_a_poster_under_a_month_old() {
        let s = server("credit-age");
        account(&lock(&s.db), "fresh", NOW - 20 * DAY_MS);
        for r in ["a", "b", "c"] {
            account(&lock(&s.db), r, NOW - 300 * DAY_MS);
        }
        public_post(&s, "fresh", "p1");
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_as(&s, r, "p1", "spam", NOW + i as i64);
        }
        assert!(is_hidden(&s, "p1"), "hidden all the same");
        assert!(
            ["a", "b", "c"].iter().all(|r| upheld_of(&s, r).0 == 0),
            "but nobody farms trust on it"
        );
    }

    #[test]
    fn co_reporters_count_once_toward_keeping_a_child_safety_hold() {
        let s = server("hold-ring");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        for _ in 0..3 {
            lock(&s.db)
                .0
                .execute(
                    "INSERT INTO co_reports (a, b, at_ms) VALUES ('a', 'b', ?1)",
                    [NOW - DAY_MS],
                )
                .unwrap();
        }
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "child", NOW);
        report_as(&s, "b", "p1", "child", NOW + DAY_MS);
        report_as(&s, "c", "p1", "child", NOW + 2 * DAY_MS);
        assert_eq!(
            lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap(),
            1,
            "a and b are one voice: the hold lapses"
        );
    }

    #[tokio::test]
    async fn a_split_second_look_brings_the_post_back_blurred_and_takes_back_only_the_credit() {
        // Lower hide score so two members and a pile-on of new accounts can hide.
        let s = server_with("appeal-split", 2.0);
        let now = now_ms() as i64;
        account(&lock(&s.db), "poster", now - 300 * DAY_MS);
        account(&lock(&s.db), "a", now - 300 * DAY_MS);
        account(&lock(&s.db), "b", now - 300 * DAY_MS);
        account(&lock(&s.db), "n", now - DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "spam", now - 3);
        report_as(&s, "b", "p1", "spam", now - 2);
        report_as(&s, "n", "p1", "spam", now - 1);
        assert!(is_hidden(&s, "p1"), "2.2 from three reporters");
        assert_eq!(upheld_of(&s, "a").0, 1);
        lock(&s.db)
            .put_session(
                &crate::routes::token_hash("tok2"),
                "poster",
                now,
                now + DAY_MS,
                "",
                "password",
                None,
            )
            .unwrap();
        let mut headers = HeaderMap::new();
        headers.insert(
            axum::http::header::AUTHORIZATION,
            "Bearer tok2".parse().unwrap(),
        );
        let out = appeal(
            State(s.clone()),
            headers,
            Path(("post".to_string(), "p1".to_string())),
        )
        .await
        .unwrap();
        // The second look: a and b only (2.0, but two reporters): not kept, yet a blur.
        assert_eq!(out.0.outcome, "restored");
        assert!(!is_hidden(&s, "p1"));
        assert_eq!(state(&s, "p1"), "blurred");
        assert_eq!(
            standing_of(&lock(&s.db), "poster", now).unwrap(),
            Standing::Good
        );
        let cleared: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM strikes WHERE cleared = 0", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(cleared, 0, "the strike is cleared");
        assert_eq!(
            upheld_of(&s, "a"),
            (0, 0),
            "credit taken back, nobody overturned"
        );
        assert!(
            report_rows(&s, "p1").iter().all(|r| r.0.is_none()),
            "decided: the reports settle"
        );
    }

    // ---- what a hide does, by kind (safety review H5, H6) ----

    /// Stores a report of any kind and weighs it, as the report endpoint does.
    fn report_kind(s: &Shared, reporter: &str, kind: &str, item: &str, code: &str, at: i64) {
        let db = lock(&s.db);
        if kind == "message" {
            stop_messages(&db, reporter, item, at).unwrap();
        }
        let id: String = db
            .0
            .query_row(
                "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms, code, target_owner)
                 VALUES (lower(hex(randomblob(16))), ?1, ?2, ?3, '', ?4, ?5,
                         CASE ?2 WHEN 'message' THEN (SELECT sender_id FROM messages WHERE message_id = ?3)
                                 WHEN 'profile' THEN ?3 END) RETURNING report_id",
                params![reporter, kind, item, at, code],
                |r| r.get(0),
            )
            .unwrap();
        on_report(s, &db, &id, true, at).unwrap();
    }

    /// Three long-standing members made in different months.
    fn three_members(s: &Shared) {
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
    }

    fn notices(s: &Shared, account: &str) -> Vec<(String, String)> {
        let db = lock(&s.db);
        let mut stmt = db
            .0
            .prepare("SELECT kind, target FROM notifications WHERE account_id = ?1 ORDER BY id")
            .unwrap();
        stmt.query_map([account], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    }

    fn fill_profile(s: &Shared, public: bool, avatar: u8) {
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO profiles (account_id, display_name, bio, is_public, findable, avatar)
                 VALUES ('pat', 'Pat', 'hi', ?1, 1, ?2)
                 ON CONFLICT(account_id) DO UPDATE SET bio = 'hi', is_public = ?1, avatar = ?2",
                params![public, vec![avatar]],
            )
            .unwrap();
    }

    fn avatar_of_pat(s: &Shared) -> Option<Vec<u8>> {
        lock(&s.db)
            .0
            .query_row(
                "SELECT avatar FROM profiles WHERE account_id = 'pat'",
                [],
                |r| r.get(0),
            )
            .unwrap()
    }

    /// A profile is emptied, not hidden, so its owner can put things up again while the hold
    /// stands. Another member's report empties it again and keeps that too.
    #[test]
    fn a_held_profile_filled_again_is_emptied_again_by_another_member_and_both_are_kept() {
        let s = server("profile-again");
        for who in ["pat", "rep", "two"] {
            account(&lock(&s.db), who, NOW - 300 * DAY_MS);
        }
        fill_profile(&s, true, 1);
        report_kind(&s, "rep", "profile", "pat", "child", NOW);
        assert_eq!(avatar_of_pat(&s), None);

        fill_profile(&s, true, 9);
        report_kind(&s, "rep", "profile", "pat", "child", NOW + 1);
        assert_eq!(
            avatar_of_pat(&s),
            Some(vec![9]),
            "one each, not again and again"
        );
        report_kind(&s, "two", "profile", "pat", "child", NOW + 2);
        assert_eq!(avatar_of_pat(&s), None, "emptied again");

        let material = crate::cybertip_cases::gather(&lock(&s.db), "profile", "pat")
            .unwrap()
            .unwrap();
        let mut avatars: Vec<Vec<u8>> = material
            .files
            .iter()
            .filter(|f| f.name.starts_with("avatar"))
            .map(|f| f.bytes.clone())
            .collect();
        avatars.sort();
        assert_eq!(avatars, [vec![1u8], vec![9u8]], "neither copy replaced");
        let mut names: Vec<&str> = material.files.iter().map(|f| f.name.as_str()).collect();
        let all = names.len();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), all, "no two files share a name");

        lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap();
        let left: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM held_evidence", [], |r| r.get(0))
            .unwrap();
        assert_eq!(left, 0, "without three members every copy goes");
    }

    /// The report may already be made when the owner puts something up again: what is then taken
    /// down is reported too, in a case of its own.
    #[test]
    fn what_is_taken_down_after_the_report_was_made_is_reported_too() {
        let s = server("profile-after-sent");
        // Made in different months: three of them are enough to keep a hold.
        for (i, who) in ["pat", "rep", "two", "three", "four", "five"]
            .iter()
            .enumerate()
        {
            account(&lock(&s.db), who, NOW - (400 - 40 * i as i64) * DAY_MS);
        }
        fill_profile(&s, true, 1);
        for (i, who) in ["rep", "two", "three"].into_iter().enumerate() {
            report_kind(&s, who, "profile", "pat", "child", NOW + i as i64);
        }
        let cases = || -> Vec<(String, String)> {
            let db = lock(&s.db);
            let mut st =
                db.0.prepare("SELECT item_id, state FROM cybertip_cases ORDER BY case_id")
                    .unwrap();
            st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(cases(), [("pat".to_string(), "queued".to_string())]);
        lock(&s.db)
            .0
            .execute("UPDATE cybertip_cases SET state = 'sent'", [])
            .unwrap();

        fill_profile(&s, true, 9);
        report_kind(&s, "four", "profile", "pat", "child", NOW + 10);
        assert_eq!(avatar_of_pat(&s), None);
        let after = cases();
        assert_eq!(after.len(), 2);
        assert_eq!(after[1].1, "queued");
        let follow = crate::cybertip_cases::gather(&lock(&s.db), "profile", &after[1].0)
            .unwrap()
            .expect("the follow-up has something to send");
        assert_eq!(follow.account_id.as_deref(), Some("pat"));
        assert!(follow
            .files
            .iter()
            .any(|f| f.name.starts_with("avatar") && f.bytes == [9u8]));

        // A case still waiting takes later copies along: no third case.
        fill_profile(&s, true, 7);
        report_kind(&s, "five", "profile", "pat", "child", NOW + 20);
        assert_eq!(cases().len(), 2);
    }

    /// What can be read is settled when the copy is taken: a later switch to private, or the
    /// account going, must not turn a public photo into an "encrypted" one.
    #[test]
    fn a_held_profiles_files_stay_readable_as_they_were_when_copied() {
        for (public, bio_readable) in [(true, true), (false, false)] {
            let s = server(if public {
                "readable-public"
            } else {
                "readable-private"
            });
            for who in ["pat", "rep"] {
                account(&lock(&s.db), who, NOW - 300 * DAY_MS);
            }
            fill_profile(&s, public, 1);
            if !public {
                // A private profile's report comes from someone who can see it.
                lock(&s.db)
                    .0
                    .execute(
                        "UPDATE profiles SET findable = 1 WHERE account_id = 'pat'",
                        [],
                    )
                    .unwrap();
            }
            report_kind(&s, "rep", "profile", "pat", "child", NOW);
            lock(&s.db)
                .0
                .execute("DELETE FROM profiles WHERE account_id = 'pat'", [])
                .unwrap();
            let material = crate::cybertip_cases::gather(&lock(&s.db), "profile", "pat")
                .unwrap()
                .unwrap();
            let readable = |start: &str| {
                material
                    .files
                    .iter()
                    .find(|f| f.name.starts_with(start))
                    .unwrap()
                    .readable
            };
            assert!(readable("avatar"), "a photo with no key is plain");
            assert_eq!(readable("bio"), bio_readable);
            assert_eq!(material.public, public);
        }
    }

    #[test]
    fn a_child_safety_report_on_a_profile_keeps_its_photos_sealed_and_clears_them_at_once() {
        let s = server("profile-hold");
        account(&lock(&s.db), "pat", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "rep", NOW - 300 * DAY_MS);
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO profiles (account_id, display_name, bio, is_public, findable, avatar, cover, avatar_epoch) VALUES ('pat', 'Pat', 'hi', 1, 1, x'01', x'02', 4)
                 ON CONFLICT(account_id) DO UPDATE SET bio = 'hi', is_public = 1, avatar = x'01', cover = x'02', avatar_epoch = 4",
                [],
            )
            .unwrap();
        report_kind(&s, "rep", "profile", "pat", "child", NOW);
        let photos: (bool, bool, String) = lock(&s.db)
            .0
            .query_row("SELECT avatar IS NOT NULL, cover IS NOT NULL, bio FROM profiles WHERE account_id = 'pat'", [], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })
            .unwrap();
        assert_eq!(
            photos,
            (false, false, String::new()),
            "cleared at once, on one qualifying report"
        );
        let kept: Vec<(String, i64, Vec<u8>)> = {
            let db = lock(&s.db);
            let mut st = db.0.prepare("SELECT kind, epoch, body FROM held_evidence WHERE item_id = 'pat' ORDER BY kind").unwrap();
            st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        assert_eq!(
            kept,
            [
                ("profile".to_string(), 0, b"hi".to_vec()),
                ("profile_avatar".to_string(), 4, vec![1]),
                ("profile_cover".to_string(), 0, vec![2])
            ],
            "kept exactly as they were"
        );
        assert!(held(&lock(&s.db), "profile", "pat").unwrap());
        assert_eq!(strikes_of(&s, "pat"), 0, "no strike");
        assert_eq!(
            notices_of(&s, "pat"),
            0,
            "the owner is not told while it holds"
        );
        // Thirty days without three independent members agreeing: the copies go, the owner is told.
        lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap();
        let left: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM held_evidence", [], |r| r.get(0))
            .unwrap();
        assert_eq!(left, 0);
        assert_eq!(
            notices(&s, "pat"),
            vec![("hold_lapsed".to_string(), "profile:pat".to_string())]
        );
    }

    #[test]
    fn a_reported_profile_loses_its_photos_cover_and_bio_with_a_strike_and_again_if_new_ones_are_reported(
    ) {
        let s = server("profile");
        account(&lock(&s.db), "pat", NOW - 300 * DAY_MS);
        three_members(&s);
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO profiles (account_id, display_name, bio, is_public, findable, avatar, cover) VALUES ('pat', 'Pat', 'bad words', 1, 1, x'01', x'02')
                 ON CONFLICT(account_id) DO UPDATE SET display_name = 'Pat', bio = 'bad words', is_public = 1, avatar = x'01', cover = x'02'",
                [],
            )
            .unwrap();
        let profile = |s: &Shared| -> (String, String, bool, bool) {
            lock(&s.db)
                .0
                .query_row("SELECT display_name, bio, avatar IS NOT NULL, cover IS NOT NULL FROM profiles WHERE account_id = 'pat'", [], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                })
                .unwrap()
        };
        report_kind(&s, "a", "profile", "pat", "sexual", NOW);
        report_kind(&s, "b", "profile", "pat", "sexual", NOW + 1);
        assert_eq!(
            profile(&s),
            ("Pat".into(), "bad words".into(), true, true),
            "two reporters change nothing"
        );
        report_kind(&s, "c", "profile", "pat", "sexual", NOW + 2);
        assert_eq!(
            profile(&s),
            ("Pat".into(), String::new(), false, false),
            "photos, cover and bio cleared; the name stays"
        );
        assert_eq!(strikes_of(&s, "pat"), 1);
        assert_eq!(
            notices(&s, "pat"),
            vec![("moderation_profile".to_string(), "profile:pat".to_string())]
        );
        let rule: Option<String> = lock(&s.db)
            .0
            .query_row(
                "SELECT rule FROM mod_items WHERE kind = 'profile'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(
            rule.as_deref(),
            Some("sexual"),
            "the member is told which rule"
        );
        // New photos, reported again by three others: cleared again, a second strike.
        lock(&s.db)
            .0
            .execute(
                "UPDATE profiles SET avatar = x'03' WHERE account_id = 'pat'",
                [],
            )
            .unwrap();
        for (r, age) in [("d", 290), ("e", 190), ("f", 90)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        report_kind(&s, "d", "profile", "pat", "sexual", NOW + DAY_MS);
        report_kind(&s, "e", "profile", "pat", "sexual", NOW + DAY_MS + 1);
        assert!(profile(&s).2, "the earlier reports do not count twice");
        report_kind(&s, "f", "profile", "pat", "sexual", NOW + DAY_MS + 2);
        assert!(!profile(&s).2);
        assert_eq!(strikes_of(&s, "pat"), 2);
    }

    #[test]
    fn a_reported_club_or_event_is_hidden_without_a_strike_and_its_owner_is_told() {
        let s = server("club-event");
        account(&lock(&s.db), "olga", NOW - 300 * DAY_MS);
        three_members(&s);
        {
            let db = lock(&s.db);
            db.0.execute(
                "INSERT INTO clubs (club_id, public_key, name, is_public, join_policy, created_ms, updated_ms) VALUES ('k1', x'00', 'Club', 1, 'open', 0, 0)",
                [],
            )
            .unwrap();
            db.0.execute("INSERT INTO club_members (club_id, account_id, role, status, since_ms) VALUES ('k1', 'olga', 'owner', 'active', 0)", []).unwrap();
            db.0.execute(
                "INSERT INTO events (event_id, owner_id, audience, body, starts_ms, ends_ms, created_ms) VALUES ('e1', 'olga', 'public', x'00', 0, 0, 0)",
                [],
            )
            .unwrap();
        }
        // Different reporters for each: one person counts once per owner in 30 days.
        for (r, age) in [("d", 290), ("e", 190), ("f", 90)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_kind(&s, r, "club", "k1", "harassment", NOW + i as i64);
        }
        for (i, r) in ["d", "e", "f"].iter().enumerate() {
            report_kind(&s, r, "event", "e1", "spam", NOW + 10 + i as i64);
        }
        let hidden = |sql: &str| {
            lock(&s.db)
                .0
                .query_row(sql, [], |r| r.get::<_, i64>(0))
                .unwrap()
        };
        assert_eq!(hidden("SELECT hidden FROM clubs WHERE club_id = 'k1'"), 1);
        assert_eq!(hidden("SELECT hidden FROM events WHERE event_id = 'e1'"), 1);
        assert_eq!(
            strikes_of(&s, "olga"),
            0,
            "no strike for a club or an event"
        );
        assert_eq!(
            notices(&s, "olga"),
            vec![
                ("moderation_club".to_string(), "club:k1".to_string()),
                ("moderation_event".to_string(), "event:e1".to_string())
            ]
        );
        // A hidden club is no longer listed or open to anyone outside it.
        assert!(!others_can_see(&lock(&s.db), "a", "club", "k1").unwrap());
        assert!(
            others_can_see(&lock(&s.db), "olga", "club", "k1").unwrap(),
            "its members still see it"
        );
    }

    #[test]
    fn a_shared_route_is_treated_like_a_post() {
        let s = server("route");
        account(&lock(&s.db), "rob", NOW - 300 * DAY_MS);
        three_members(&s);
        lock(&s.db)
            .0
            .execute(
                "INSERT INTO public_routes (route_id, owner_id, name, sport, body, distance_m, min_lat, min_lon, max_lat, max_lon, created_ms)
                 VALUES ('r1', 'rob', 'Loop', 'run', x'00', 1000, 0, 0, 0, 0, 0)",
                [],
            )
            .unwrap();
        assert!(others_can_see(&lock(&s.db), "a", "route", "r1").unwrap());
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_kind(&s, r, "route", "r1", "spam", NOW + i as i64);
        }
        let hidden: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT hidden FROM public_routes WHERE route_id = 'r1'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(hidden, 1);
        assert_eq!(strikes_of(&s, "rob"), 1);
        assert_eq!(
            notices(&s, "rob"),
            vec![("moderation".to_string(), "route:r1".to_string())]
        );
    }

    #[test]
    fn message_reports_stop_the_pair_at_once_and_three_independent_members_give_the_sender_one_strike(
    ) {
        let s = server("messages");
        account(&lock(&s.db), "sam", NOW - 300 * DAY_MS);
        three_members(&s);
        account(&lock(&s.db), "out", NOW - 300 * DAY_MS);
        {
            let db = lock(&s.db);
            db.0.execute(
                "INSERT INTO conversations (conv_id, kind, created_ms) VALUES ('g1', 'group', 0)",
                [],
            )
            .unwrap();
            for m in ["sam", "a", "b", "c"] {
                db.0.execute("INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES ('g1', ?1, 'member', 0)", [m]).unwrap();
            }
            for (i, m) in ["m1", "m2", "m3"].iter().enumerate() {
                db.0.execute(
                    "INSERT INTO messages (conv_id, seq, message_id, sender_id, epoch, body, signature, created_ms) VALUES ('g1', ?1, ?2, 'sam', 1, x'00', x'00', 0)",
                    params![i as i64 + 1, m],
                )
                .unwrap();
            }
        }
        // Only someone in the conversation saw it, never its sender.
        assert!(others_can_see(&lock(&s.db), "a", "message", "m1").unwrap());
        assert!(!others_can_see(&lock(&s.db), "out", "message", "m1").unwrap());
        assert!(!others_can_see(&lock(&s.db), "sam", "message", "m1").unwrap());
        report_kind(&s, "a", "message", "m1", "harassment", NOW);
        assert!(
            lock(&s.db).messages_stopped("sam", "a").unwrap(),
            "stopped both ways, at once"
        );
        assert!(!lock(&s.db).messages_stopped("sam", "b").unwrap());
        report_kind(&s, "b", "message", "m2", "harassment", NOW + DAY_MS);
        assert_eq!(strikes_of(&s, "sam"), 0, "two reporters are not enough");
        let hidden = |s: &Shared| {
            lock(&s.db)
                .0
                .query_row(
                    "SELECT COUNT(*) FROM mod_items WHERE state != 'none'",
                    [],
                    |r| r.get::<_, i64>(0),
                )
                .unwrap()
        };
        assert_eq!(hidden(&s), 0, "a message is never hidden or held");
        report_kind(&s, "c", "message", "m3", "child", NOW + 2 * DAY_MS);
        assert_eq!(
            strikes_of(&s, "sam"),
            1,
            "three independent members: one strike"
        );
        let notes = notices(&s, "sam");
        assert_eq!(notes.len(), 1);
        assert_eq!(notes[0].0, "moderation_messages");
        assert!(
            lock(&s.db)
                .0
                .query_row("SELECT COUNT(*) FROM child_holds", [], |r| r
                    .get::<_, i64>(0))
                .unwrap()
                == 0,
            "never a hold"
        );
        // The reports that counted are one case now, and never count again.
        let case = notes[0].1.strip_prefix("messages:").unwrap().to_string();
        let gathered: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM reports WHERE target_kind = 'messages' AND target_id = ?1",
                [&case],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(gathered, 3);
        account(&lock(&s.db), "d", NOW - 50 * DAY_MS);
        lock(&s.db).0.execute("INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES ('g1', 'd', 'member', 0)", []).unwrap();
        report_kind(&s, "d", "message", "m1", "harassment", NOW + 3 * DAY_MS);
        assert_eq!(
            strikes_of(&s, "sam"),
            1,
            "a fourth reporter alone gives nothing more"
        );
    }

    #[test]
    fn message_reports_still_count_after_both_sides_clear_the_chat() {
        // Full review 2026-11-17: the sender is noted on each report, so clearing the chat (both
        // sides, or everyone leaving) cannot avoid the strike.
        let dir = std::env::temp_dir().join(format!("waypoint-mod-{}-cleared", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut c = crate::Config::for_tests(dir);
        c.moderation = true;
        c.moderation_delay_ms = 3_600_000;
        let s = crate::AppState::open(c).unwrap();
        account(&lock(&s.db), "sam", NOW - 300 * DAY_MS);
        three_members(&s);
        {
            let db = lock(&s.db);
            for (i, r) in ["a", "b", "c"].iter().enumerate() {
                let conv = format!("g{i}");
                db.0.execute("INSERT INTO conversations (conv_id, kind, created_ms) VALUES (?1, 'direct', 0)", [&conv]).unwrap();
                for m in ["sam", r] {
                    db.0.execute("INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES (?1, ?2, 'member', 0)", params![conv, m]).unwrap();
                }
                db.0.execute(
                    "INSERT INTO messages (conv_id, seq, message_id, sender_id, epoch, body, signature, created_ms) VALUES (?1, 1, ?2, 'sam', 1, x'00', x'00', 0)",
                    params![conv, format!("m{i}")],
                )
                .unwrap();
            }
        }
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_kind(
                &s,
                r,
                "message",
                &format!("m{i}"),
                "harassment",
                NOW + i as i64 * DAY_MS,
            );
        }
        assert_eq!(strikes_of(&s, "sam"), 0, "weighed later");
        {
            let db = lock(&s.db);
            db.0.execute_batch(
                "DELETE FROM messages; DELETE FROM conv_members; DELETE FROM conversations;",
            )
            .unwrap();
        }
        act_due(&s, &lock(&s.db), NOW + 3 * DAY_MS).unwrap();
        assert_eq!(
            strikes_of(&s, "sam"),
            1,
            "the chats are gone, the strike is given"
        );
        assert_eq!(notices(&s, "sam").len(), 1);
    }

    #[test]
    fn message_reports_from_members_made_the_same_week_give_nothing() {
        let s = server("messages-ring");
        account(&lock(&s.db), "sam", NOW - 300 * DAY_MS);
        {
            let db = lock(&s.db);
            db.0.execute(
                "INSERT INTO conversations (conv_id, kind, created_ms) VALUES ('g1', 'group', 0)",
                [],
            )
            .unwrap();
            db.0.execute("INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES ('g1', 'sam', 'member', 0)", []).unwrap();
            db.0.execute(
                "INSERT INTO messages (conv_id, seq, message_id, sender_id, epoch, body, signature, created_ms) VALUES ('g1', 1, 'm1', 'sam', 1, x'00', x'00', 0)",
                [],
            )
            .unwrap();
        }
        for r in ["x", "y", "z"] {
            account(&lock(&s.db), r, NOW - 200 * DAY_MS);
            lock(&s.db).0.execute("INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES ('g1', ?1, 'member', 0)", [r]).unwrap();
            report_kind(&s, r, "message", "m1", "harassment", NOW);
        }
        assert_eq!(
            strikes_of(&s, "sam"),
            0,
            "accounts made in one week are one voice"
        );
    }

    #[test]
    fn hides_and_their_notices_wait_for_a_random_moment_within_the_hour() {
        // Safety review L2: the moment of a hide must not point to whoever reported last.
        let dir = std::env::temp_dir().join(format!("waypoint-mod-{}-delay", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let mut c = crate::Config::for_tests(dir);
        c.moderation = true;
        c.moderation_delay_ms = 3_600_000;
        let s = crate::AppState::open(c).unwrap();
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        three_members(&s);
        public_post(&s, "poster", "p1");
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_as(&s, r, "p1", "spam", NOW + i as i64);
        }
        assert!(!is_hidden(&s, "p1"), "not at once");
        assert_eq!(notices_of(&s, "poster"), 0);
        let due: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT due_ms FROM mod_items WHERE item_id = 'p1'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            (NOW..NOW + 3_600_000).contains(&due),
            "picked by the first report, within the hour: {due}"
        );
        assert!(
            act_due(&s, &lock(&s.db), due - 1).unwrap().is_empty(),
            "not before its moment"
        );
        assert!(!is_hidden(&s, "p1"));
        let mut woken = act_due(&s, &lock(&s.db), NOW + 3_600_000).unwrap();
        woken.sort();
        assert_eq!(
            woken,
            ["a", "b", "c", "poster"],
            "then all together: the poster, and the reporters told the outcome"
        );
        assert!(is_hidden(&s, "p1"));
        assert_eq!(strikes_of(&s, "poster"), 1);
        assert_eq!(notices_of(&s, "poster"), 1);
        assert!(
            act_due(&s, &lock(&s.db), NOW + 7_200_000)
                .unwrap()
                .is_empty(),
            "once"
        );
        // A child-safety hold still acts at once (and tells nobody).
        account(&lock(&s.db), "poster2", NOW - 300 * DAY_MS);
        public_post(&s, "poster2", "p2");
        report_as(&s, "a", "p2", "child", NOW + 10);
        assert!(is_held(&s, "p2") && is_hidden(&s, "p2"));
    }

    /// (rule, decided) on an account's notice of this kind.
    fn notice_rule(s: &Shared, account: &str, kind: &str) -> (Option<String>, Option<String>) {
        lock(&s.db)
            .0
            .query_row(
                "SELECT rule, decided FROM notifications WHERE account_id = ?1 AND kind = ?2",
                params![account, kind],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap()
    }

    #[test]
    fn reporters_learn_the_outcome_and_the_rule_and_nothing_about_each_other() {
        let s = server("tell");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "other", NOW - 300 * DAY_MS);
        three_members(&s);
        account(&lock(&s.db), "d", NOW - 250 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "a", "p1", "harassment", NOW);
        report_as(&s, "b", "p1", "harassment", NOW + 1);
        report_as(&s, "c", "p1", "spam", NOW + 2);
        assert!(is_hidden(&s, "p1"));
        // The poster: which rule, and how it was decided; never who.
        assert_eq!(
            notice_rule(&s, "poster", "moderation"),
            (Some("harassment".into()), Some("reports".into()))
        );
        // Each counted reporter: the outcome and the rule that decided it (not the one they chose).
        for r in ["a", "b", "c"] {
            assert_eq!(
                notices(&s, r),
                vec![("report_upheld".to_string(), "post:p1".to_string())]
            );
            assert_eq!(
                notice_rule(&s, r, "report_upheld"),
                (Some("harassment".into()), Some("reports".into()))
            );
        }
        let actors: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM notifications WHERE actor_id IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(actors, 0, "no notice names anyone");
        // A report nothing came of: the reporter is told when it settles, before it is forgotten.
        public_post(&s, "other", "p2");
        report_as(&s, "d", "p2", "spam", NOW);
        assert_eq!(
            settle_due(&lock(&s.db), NOW + SETTLE_MS).unwrap(),
            4,
            "p2's, and p1's (its time to appeal is over)"
        );
        assert_eq!(
            notices(&s, "d"),
            vec![("report_no_action".to_string(), "post:p2".to_string())]
        );
        assert_eq!(
            notice_rule(&s, "d", "report_no_action"),
            (None, Some("reports".into()))
        );
        assert!(report_rows(&s, "p2")[0].0.is_none());
        // A hidden item's reports settle without another notice: its reporters were told already.
        assert_eq!(notices(&s, "a").len(), 1);
    }

    // ---- settling reports (safety review M7) ----

    /// (reporter, revealed, weight, settled) of one report.
    type ReportRow = (Option<String>, Option<Vec<u8>>, Option<f64>, Option<i64>);

    fn report_rows(s: &Shared, item: &str) -> Vec<ReportRow> {
        let db = lock(&s.db);
        let mut stmt = db.0.prepare("SELECT reporter_id, revealed, weight, settled_ms FROM reports WHERE target_id = ?1").unwrap();
        stmt.query_map([item], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    }

    #[test]
    fn a_report_nothing_happened_to_settles_after_ninety_days_and_forgets_its_reporter() {
        let s = server("settle-quiet");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "rep", NOW - 300 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "rep", "p1", "spam", NOW);
        lock(&s.db)
            .0
            .execute("UPDATE reports SET revealed = x'01'", [])
            .unwrap();
        assert_eq!(
            settle_due(&lock(&s.db), NOW + SETTLE_MS - 1).unwrap(),
            0,
            "not before 90 days"
        );
        assert_eq!(report_rows(&s, "p1")[0].0.as_deref(), Some("rep"));
        assert_eq!(settle_due(&lock(&s.db), NOW + SETTLE_MS).unwrap(), 1);
        let (who, seen, weight, settled) = report_rows(&s, "p1").remove(0);
        assert!(
            who.is_none() && seen.is_none(),
            "who made it and what they revealed are gone"
        );
        assert!(
            weight.is_some() && settled == Some(NOW + SETTLE_MS),
            "the weight and the time stay"
        );
        assert_eq!(
            settle_due(&lock(&s.db), NOW + 2 * SETTLE_MS).unwrap(),
            0,
            "once"
        );
    }

    #[test]
    fn a_held_items_child_reports_keep_their_reporter_while_the_hold_is_on() {
        let s = server("settle-held");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        for (r, age) in [("a", 300), ("b", 200), ("c", 100)] {
            account(&lock(&s.db), r, NOW - age * DAY_MS);
        }
        public_post(&s, "poster", "p1");
        for (i, r) in ["a", "b", "c"].iter().enumerate() {
            report_as(&s, r, "p1", "child", NOW + i as i64 * DAY_MS);
        }
        // Kept by three independent members: still held long after 90 days.
        assert_eq!(lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap(), 0);
        settle_due(&lock(&s.db), NOW + 2 * SETTLE_MS).unwrap();
        assert!(
            report_rows(&s, "p1").iter().all(|r| r.0.is_some()),
            "kept while the hold is on"
        );
        // The hold's starter is on its own node-local table, not on the copied hold.
        let starters: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM hold_starters", [], |r| r.get(0))
            .unwrap();
        let copied: i64 = lock(&s.db)
            .0
            .query_row(
                "SELECT COUNT(*) FROM child_holds WHERE reporter_id IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!((starters, copied), (1, 0));
    }

    #[test]
    fn a_lapsed_holds_starter_is_forgotten_after_its_bar_and_its_reports_after_the_appeal_time() {
        let s = server("settle-lapsed");
        account(&lock(&s.db), "poster", NOW - 300 * DAY_MS);
        account(&lock(&s.db), "rep", NOW - 300 * DAY_MS);
        public_post(&s, "poster", "p1");
        report_as(&s, "rep", "p1", "child", NOW);
        assert_eq!(lapse_holds(&lock(&s.db), NOW + HOLD_MS).unwrap(), 1);
        // Hidden after the lapse: the poster may appeal for 30 days, so the reports wait.
        settle_due(&lock(&s.db), NOW + HOLD_MS + APPEAL_MS - 1).unwrap();
        assert!(report_rows(&s, "p1")[0].0.is_some());
        settle_due(&lock(&s.db), NOW + HOLD_MS + APPEAL_MS).unwrap();
        assert!(
            report_rows(&s, "p1")[0].0.is_none(),
            "settled once the time to appeal is over"
        );
        let starters = |at: i64| {
            settle_due(&lock(&s.db), at).unwrap();
            lock(&s.db)
                .0
                .query_row("SELECT COUNT(*) FROM hold_starters", [], |r| {
                    r.get::<_, i64>(0)
                })
                .unwrap()
        };
        assert_eq!(
            starters(NOW + HOLD_MS + BAR_MS - 1),
            1,
            "kept while it can still bar the reporter"
        );
        assert_eq!(starters(NOW + HOLD_MS + BAR_MS), 0);
    }

    #[test]
    fn report_text_is_never_kept_and_old_text_is_cleared_on_start() {
        let dir = std::env::temp_dir().join(format!("waypoint-mod-text-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("db.sqlite");
        {
            let db = Db::open(&path).unwrap();
            account(&db, "rep", 0);
            db.0.execute(
                "INSERT INTO reports (report_id, reporter_id, target_kind, target_id, reason, created_ms) VALUES ('r1', 'rep', 'post', 'p1', 'what they typed', 0)",
                [],
            )
            .unwrap();
        }
        let db = Db::open(&path).unwrap();
        let reason: String =
            db.0.query_row("SELECT reason FROM reports", [], |r| r.get(0))
                .unwrap();
        assert_eq!(reason, "");
        drop(db);
        Db::open(&path).unwrap();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn five_strikes_no_longer_wait_for_the_owner_and_lift_as_they_fade() {
        let db = db();
        account(&db, "ana", 0);
        for d in [10, 9, 8, 7, 6] {
            db.0.execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES ('ana', 'post', 'x', ?1)", [NOW - d * DAY_MS]).unwrap();
        }
        enforce(&db, "ana", NOW).unwrap();
        assert!(db.is_suspended("ana").unwrap());
        assert_eq!(lift_suspensions(&db, NOW).unwrap(), 0, "five count");
        // The two oldest fade: three left, lifted with no one deciding.
        assert_eq!(lift_suspensions(&db, NOW + 82 * DAY_MS).unwrap(), 1);
        assert!(!db.is_suspended("ana").unwrap());
        // An older server's five-strike suspension lifts the same way.
        db.0.execute(
            "UPDATE accounts SET suspended = 1 WHERE account_id = 'ana'",
            [],
        )
        .unwrap();
        log(
            &db,
            "account",
            "ana",
            "suspended_owner",
            "5 active strikes",
            NOW + 83 * DAY_MS,
        )
        .unwrap();
        assert_eq!(lift_suspensions(&db, NOW + 84 * DAY_MS).unwrap(), 1);
    }

    #[test]
    fn strikes_set_what_an_account_may_do_and_fade() {
        let db = db();
        account(&db, "ana", 0);
        let strike = |at: i64| {
            db.0.execute("INSERT INTO strikes (account_id, kind, item_id, given_ms) VALUES ('ana', 'post', 'x', ?1)", [at]).unwrap();
        };
        strike(NOW - 10 * DAY_MS);
        assert_eq!(standing_of(&db, "ana", NOW).unwrap(), Standing::Good);
        strike(NOW - DAY_MS);
        assert_eq!(
            standing_of(&db, "ana", NOW).unwrap(),
            Standing::FollowersOnly
        );
        assert_eq!(
            standing_of(&db, "ana", NOW + 7 * DAY_MS).unwrap(),
            Standing::Good,
            "for a week"
        );
        strike(NOW);
        assert_eq!(standing_of(&db, "ana", NOW).unwrap(), Standing::OnePostADay);
        strike(NOW);
        assert_eq!(standing_of(&db, "ana", NOW).unwrap(), Standing::Suspended);
        enforce(&db, "ana", NOW).unwrap();
        assert!(db.is_suspended("ana").unwrap());
        // The first strike fades after 90 days: three left, the suspension lifts.
        assert_eq!(lift_suspensions(&db, NOW + 81 * DAY_MS).unwrap(), 1);
        assert!(!db.is_suspended("ana").unwrap());
    }

    #[test]
    fn what_has_run_out_goes_within_the_hour_with_nobody_there() {
        let s = server("hourly-sweep");
        let now = now_ms() as i64;
        let day = DAY_MS;
        account(&lock(&s.db), "ana", now - 90 * day);
        public_post(&s, "ana", "p1");
        let db = lock(&s.db);
        let run = |sql: &str| db.0.execute(sql, []).unwrap();
        run(&format!("INSERT INTO sessions (token_hash, account_id, created_ms, expires_ms) VALUES (x'01', 'ana', 0, {}), (x'02', 'ana', 0, {})", now - 1, now + day));
        // Photos: one whose post never came, one still young, one whose post is there.
        run(&format!("INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES ('lost', 'ana', 'none', x'00', 1, {}), ('young', 'ana', 'none', x'00', 1, {}), ('kept', 'ana', 'p1', x'00', 1, 0)", now - 2 * day, now - 1000));
        run(&format!("INSERT INTO live_shares (share_id, owner_id, created_ms, last_ms) VALUES ('quiet', 'ana', 0, {}), ('on', 'ana', 0, {})", now - day, now - 1000));
        upkeep(&s, &db, now).unwrap();
        let left = |sql: &str| -> Vec<String> {
            let mut q = db.0.prepare(sql).unwrap();
            let r = q.query_map([], |r| r.get(0)).unwrap();
            r.collect::<Result<_, _>>().unwrap()
        };
        assert_eq!(left("SELECT hex(token_hash) FROM sessions"), ["02"]);
        assert_eq!(
            left("SELECT media_id FROM media ORDER BY media_id"),
            ["kept", "young"]
        );
        assert_eq!(left("SELECT share_id FROM live_shares"), ["on"]);
    }
}
