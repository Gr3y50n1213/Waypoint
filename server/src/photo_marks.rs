//! Fingerprints of public photos hidden after reports (safety review 2026-11-17, L5; ADR 0030).
//! Deleting a hidden post and posting the same photo again would otherwise start clean. When a
//! public post is hidden, the server opens its photos once (their keys are in the public post
//! body, so anyone may), keeps a 64-bit fingerprint of each (a difference hash: it cannot be
//! turned back into the picture) and forgets the picture. A new public post whose photo is
//! nearly the same is blurred for everyone, as reports would blur it, and the poster is told why
//! (notice `photo_match`). A blur gives no strike and the post stays up (tap to show), so there
//! is no appeal of it: an automatic second look would have nothing new to judge and would only be
//! a way round the blur. If the hidden post it matched is put back (an appeal, a lapsed hold), the
//! posts blurred for looking like it are unblurred (`photo_match_blurs`). The poster can still be
//! reported, and appeal a hide, as usual. Fingerprints of other photos are made, compared and
//! dropped.
//!
//! Only public photos: followers-only and club photos stay sealed from the server. Only WebP
//! (what the app writes; video stills and photos from older apps are skipped), at most
//! `MAX_SIDE` pixels a side, and only while some fingerprint is kept. A cropped, flipped or
//! repainted copy is not caught: this stops a lazy repost, not a determined one.
//!
//! Decoding costs time and memory, so it never runs inside a request or under the database
//! lock: hiding a post and storing a public post only put a job in `photo_work` (one per post,
//! so editing a post a thousand times is still one job), and one worker at a time (`work`)
//! takes the jobs, decoding with the lock released (full review 2026-11-17).

use crate::db::Db;
use crate::routes::Shared;
use crate::{lock, now_ms};
use rusqlite::{params, OptionalExtension};
use serde_json::Value;

/// Largest side decoded; larger pictures are skipped (the app sends at most 2048). The decoder's
/// own memory limit does not cover the picture, so this bounds it: 2048 x 2048 x 4 bytes.
pub const MAX_SIDE: u32 = 2048;
/// A fingerprint with fewer set (or unset) bits than this comes from a near-blank picture (flat,
/// dark or overexposed) and would match every other near-blank photo: none is kept or matched.
const MIN_DETAIL: u32 = 8;
/// Fingerprints this close (differing bits) count as the same photo.
pub const CLOSE: u32 = 6;
/// How long a fingerprint is kept.
pub const KEEP_MS: i64 = 365 * 24 * 3_600_000;

/// The difference hash of a WebP picture: its brightness on a 9 by 8 grid, each cell compared
/// with its right neighbour. None for anything that is not a still WebP within the limits.
pub fn mark(webp: &[u8]) -> Option<u64> {
    let mut d = image_webp::WebPDecoder::new(std::io::Cursor::new(webp)).ok()?;
    // Covers metadata chunks only; MAX_SIDE below bounds the picture itself.
    d.set_memory_limit((MAX_SIDE * MAX_SIDE * 4) as usize);
    let (w, h) = d.dimensions();
    if w < 9 || h < 8 || w > MAX_SIDE || h > MAX_SIDE || d.is_animated() {
        return None;
    }
    let ch = if d.has_alpha() { 4 } else { 3 };
    let mut px = vec![0u8; d.output_buffer_size()?];
    d.read_image(&mut px).ok()?;
    let (w, h) = (w as usize, h as usize);
    let mut sum = [[0u64; 9]; 8];
    let mut count = [[0u64; 9]; 8];
    for y in 0..h {
        let gy = y * 8 / h;
        for x in 0..w {
            let gx = x * 9 / w;
            let i = (y * w + x) * ch;
            let (r, g, b) = (px[i] as u64, px[i + 1] as u64, px[i + 2] as u64);
            sum[gy][gx] += (299 * r + 587 * g + 114 * b) / 1000;
            count[gy][gx] += 1;
        }
    }
    let mut bits = 0u64;
    for row in 0..8 {
        for col in 0..8 {
            let left = sum[row][col] * count[row][col + 1];
            let right = sum[row][col + 1] * count[row][col];
            bits = (bits << 1) | u64::from(left > right);
        }
    }
    let set = bits.count_ones();
    (MIN_DETAIL..=64 - MIN_DETAIL)
        .contains(&set)
        .then_some(bits)
}

/// The photos of a public post as (media id, key): those in its body's `media`, not videos.
fn photos_of(body: &[u8]) -> Vec<(String, Vec<u8>)> {
    use base64::Engine;
    let Ok(j) = serde_json::from_slice::<Value>(body) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for m in j["media"].as_array().into_iter().flatten() {
        if m["kind"].as_str() != Some("photo") {
            continue;
        }
        if let (Some(id), Some(key)) = (m["id"].as_str(), m["key"].as_str()) {
            if let Ok(k) = base64::engine::general_purpose::STANDARD.decode(key) {
                out.push((id.to_string(), k));
            }
        }
    }
    out.truncate(8);
    out
}

/// A photo as stored: (media id, key, sealed bytes).
type Sealed = (String, Vec<u8>, Vec<u8>);

/// The sealed photos of a public post. Empty for any other post.
fn sealed_photos(db: &Db, post_id: &str) -> rusqlite::Result<Vec<Sealed>> {
    let post: Option<(String, i64, Vec<u8>)> =
        db.0.query_row(
            "SELECT audience, epoch, body FROM posts WHERE post_id = ?1",
            [post_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((_, 0, body)) = post else {
        return Ok(Vec::new());
    };
    let mut out = Vec::new();
    for (id, key) in photos_of(&body) {
        let sealed: Option<Vec<u8>> =
            db.0.query_row(
                "SELECT bytes FROM media WHERE media_id = ?1 AND post_id = ?2",
                params![id, post_id],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(sealed) = sealed {
            out.push((id, key, sealed));
        }
    }
    Ok(out)
}

/// Opens and fingerprints photos; nothing else is kept.
fn marks(photos: Vec<Sealed>) -> Vec<u64> {
    photos
        .into_iter()
        .filter_map(|(id, key, sealed)| {
            let plain =
                zeroize::Zeroizing::new(waypoint_core::media::open(&id, &key, &sealed).ok()?);
            mark(&plain)
        })
        .collect()
}

/// A public post was hidden after reports: its photos' fingerprints are to be kept. Queues the
/// job with a copy of the sealed photos (no decoding here), so deleting the post before the
/// worker (`work`) runs does not lose them.
pub fn remember(db: &Db, post_id: &str, now: i64) -> rusqlite::Result<()> {
    let photos = sealed_photos(db, post_id)?;
    if photos.is_empty() {
        return Ok(());
    }
    db.0.execute(
        "INSERT OR IGNORE INTO photo_work (job, post_id, queued_ms) VALUES ('mark', ?1, ?2)",
        params![post_id, now],
    )?;
    for (id, key, sealed) in photos {
        db.0.execute(
            "INSERT OR IGNORE INTO photo_work_photos (post_id, media_id, media_key, sealed) VALUES (?1, ?2, ?3, ?4)",
            params![post_id, id, key, sealed],
        )?;
    }
    Ok(())
}

/// A public post was just stored: queues a check against the kept fingerprints, when there are
/// any (or some are about to be made). Returns whether a job was queued.
pub fn queue_check(db: &Db, post_id: &str, now: i64) -> rusqlite::Result<bool> {
    let any: bool = db.0.query_row(
        "SELECT EXISTS(SELECT 1 FROM photo_marks) OR EXISTS(SELECT 1 FROM photo_work WHERE job = 'mark')",
        [],
        |r| r.get(0),
    )?;
    if any {
        db.0.execute(
            "INSERT OR IGNORE INTO photo_work (job, post_id, queued_ms) VALUES ('check', ?1, ?2)",
            params![post_id, now],
        )?;
    }
    Ok(any)
}

/// One worker at a time in this process: a second caller returns at once and the running one
/// picks its job up.
static WORKER: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Takes queued jobs until none is left: fingerprints of hidden posts first, so a check sees
/// them. Returns how many posts were blurred. Run off the request (`spawn_blocking`).
pub fn work(s: &Shared) -> rusqlite::Result<usize> {
    run(s, false)
}

/// `work`, or with `wait` set (tests), waiting for a running worker instead of leaving the jobs
/// to it.
fn run(s: &Shared, wait: bool) -> rusqlite::Result<usize> {
    let mut blurred = 0;
    loop {
        let guard = if wait {
            WORKER.lock().unwrap_or_else(|p| p.into_inner())
        } else {
            match WORKER.try_lock() {
                Ok(g) => g,
                Err(std::sync::TryLockError::Poisoned(p)) => p.into_inner(),
                Err(std::sync::TryLockError::WouldBlock) => return Ok(blurred),
            }
        };
        while let Some((job, post_id, queued_ms, photos)) = next_job(s)? {
            let found = marks(photos);
            let db = lock(&s.db);
            let mut told = None;
            // Put back (an appeal) while its photos were being read unlocked: `forget` already
            // ran, so nothing is kept for it (review LOW 2026-11-25). A deleted post still is.
            let restored = job == "mark"
                && db
                    .0
                    .query_row(
                        "SELECT hidden = 0 FROM posts WHERE post_id = ?1",
                        [&post_id],
                        |r| r.get::<_, bool>(0),
                    )
                    .optional()?
                    .unwrap_or(false);
            if job == "mark" {
                // The year a fingerprint is kept counts from when the post was hidden.
                for m in found.iter().filter(|_| !restored) {
                    db.0.execute(
                        "INSERT OR IGNORE INTO photo_marks (mark, kind, item_id, made_ms) VALUES (?1, 'post', ?2, ?3)",
                        params![*m as i64, post_id, queued_ms],
                    )?;
                }
            } else if let Some(owner) = blur_if_matched(&db, &post_id, &found)? {
                blurred += 1;
                told = Some(owner);
            }
            drop(db);
            if let Some(owner) = told {
                crate::push::wake(s, &owner);
            }
        }
        drop(guard);
        // A job queued while this worker was finishing found the lock taken: look once more.
        let db = lock(&s.db);
        let left: bool =
            db.0.query_row("SELECT EXISTS(SELECT 1 FROM photo_work)", [], |r| r.get(0))?;
        if !left || crate::cluster::is_copy(&db.0).unwrap_or(true) {
            return Ok(blurred);
        }
    }
}

/// A queued job: what to do, the post, when it was queued, and the post's sealed photos.
type Job = (String, String, i64, Vec<Sealed>);

/// The next job, taken off the queue. None when the queue is empty or this node is a copy (the
/// primary does the work and passes the results on).
fn next_job(s: &Shared) -> rusqlite::Result<Option<Job>> {
    let db = lock(&s.db);
    if crate::cluster::is_copy(&db.0).unwrap_or(true) {
        return Ok(None);
    }
    let job: Option<(String, String, i64)> = db
        .0
        .query_row(
            "SELECT job, post_id, queued_ms FROM photo_work ORDER BY job = 'mark' DESC, queued_ms LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((job, post_id, queued_ms)) = job else {
        return Ok(None);
    };
    db.0.execute(
        "DELETE FROM photo_work WHERE job = ?1 AND post_id = ?2",
        params![job, post_id],
    )?;
    let photos = if job == "mark" {
        let photos: Vec<Sealed> = {
            let mut st = db.0.prepare(
                "SELECT media_id, media_key, sealed FROM photo_work_photos WHERE post_id = ?1",
            )?;
            let rows = st
                .query_map([&post_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
                .collect::<Result<_, _>>()?;
            rows
        };
        db.0.execute(
            "DELETE FROM photo_work_photos WHERE post_id = ?1",
            [&post_id],
        )?;
        photos
    } else {
        // A photo is decoded for a check once: its id never gets other bytes (media.rs), so a
        // post edited again and again costs one decode per photo, not one per edit.
        let mut fresh = Vec::new();
        for p in sealed_photos(&db, &post_id)? {
            let n = db.0.execute(
                "INSERT OR IGNORE INTO photo_seen (media_id, seen_ms) VALUES (?1, ?2)",
                params![p.0, now_ms() as i64],
            )?;
            if n == 1 {
                fresh.push(p);
            }
        }
        fresh
    };
    Ok(Some((job, post_id, queued_ms, photos)))
}

/// The item was put back (an appeal): its fingerprints go.
pub fn forget(db: &Db, kind: &str, id: &str) -> rusqlite::Result<()> {
    db.0.execute(
        "DELETE FROM photo_marks WHERE kind = ?1 AND item_id = ?2",
        params![kind, id],
    )?;
    if kind == "post" {
        // A job not yet done for it is dropped too.
        db.0.execute(
            "DELETE FROM photo_work WHERE job = 'mark' AND post_id = ?1",
            [id],
        )?;
        db.0.execute("DELETE FROM photo_work_photos WHERE post_id = ?1", [id])?;
        // Posts blurred only for looking like it come back unblurred.
        let blurred: Vec<String> = {
            let mut st =
                db.0.prepare("SELECT post_id FROM photo_match_blurs WHERE source_id = ?1")?;
            let rows = st
                .query_map([id], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            rows
        };
        db.0.execute("DELETE FROM photo_match_blurs WHERE source_id = ?1", [id])?;
        let now = now_ms() as i64;
        for p in blurred {
            let n = db.0.execute(
                "UPDATE mod_items SET state = 'none', decided = NULL, updated_ms = ?2
                 WHERE kind = 'post' AND item_id = ?1 AND state = 'blurred' AND decided = 'photo_match'
                   AND NOT EXISTS (SELECT 1 FROM photo_match_blurs WHERE post_id = ?1)",
                params![p, now],
            )?;
            if n == 1 {
                crate::moderation::log(
                    db,
                    "post",
                    &p,
                    "unblurred",
                    "the photo it looked like was put back",
                    now,
                )?;
            }
        }
    }
    Ok(())
}

/// Fingerprints kept a year go.
pub fn trim(db: &Db, now: i64) -> rusqlite::Result<usize> {
    db.0.execute(
        "DELETE FROM photo_seen WHERE seen_ms <= ?1",
        [now - KEEP_MS],
    )?;
    db.0.execute(
        "DELETE FROM photo_match_blurs WHERE post_id NOT IN (SELECT post_id FROM posts)",
        [],
    )?;
    // Near-blank fingerprints kept before MIN_DETAIL existed (full review 2026-11-17).
    let blank: Vec<i64> = {
        let mut st = db.0.prepare("SELECT DISTINCT mark FROM photo_marks")?;
        let rows: Vec<i64> = st.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
        rows.into_iter()
            .filter(|m| !(MIN_DETAIL..=64 - MIN_DETAIL).contains(&(*m as u64).count_ones()))
            .collect()
    };
    for m in blank {
        db.0.execute("DELETE FROM photo_marks WHERE mark = ?1", [m])?;
    }
    db.0.execute(
        "DELETE FROM photo_marks WHERE made_ms <= ?1",
        [now - KEEP_MS],
    )
}

/// A stored public post is blurred if one of its photos' fingerprints (`found`) matches one kept
/// from a post hidden after reports, and its owner is told. Returns the owner when it was
/// blurred (to wake their phone).
fn blur_if_matched(db: &Db, post_id: &str, found: &[u64]) -> rusqlite::Result<Option<String>> {
    if found.is_empty() {
        return Ok(None);
    }
    let kept: Vec<(i64, String)> = {
        let mut st =
            db.0.prepare("SELECT mark, item_id FROM photo_marks WHERE item_id != ?1")?;
        let rows = st
            .query_map([post_id], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
        rows
    };
    let mut sources: Vec<&str> = kept
        .iter()
        .filter(|(k, _)| found.iter().any(|m| (m ^ *k as u64).count_ones() <= CLOSE))
        .map(|(_, item)| item.as_str())
        .collect();
    sources.sort_unstable();
    sources.dedup();
    if sources.is_empty() {
        return Ok(None);
    }
    let Some(owner) = db.post(post_id)?.map(|p| p.owner_id) else {
        return Ok(None);
    };
    let now = now_ms() as i64;
    let n = db.0.execute(
        "INSERT INTO mod_items (kind, item_id, owner_id, state, decided, updated_ms) VALUES ('post', ?1, ?2, 'blurred', 'photo_match', ?3)
         ON CONFLICT(kind, item_id) DO UPDATE SET state = 'blurred', decided = 'photo_match', updated_ms = ?3 WHERE mod_items.state = 'none'",
        params![post_id, owner, now],
    )?;
    if n == 0 {
        return Ok(None);
    }
    for src in sources {
        db.0.execute(
            "INSERT OR IGNORE INTO photo_match_blurs (post_id, source_id) VALUES (?1, ?2)",
            params![post_id, src],
        )?;
    }
    crate::moderation::log(
        db,
        "post",
        post_id,
        "blurred",
        "a photo like one hidden after reports",
        now,
    )?;
    // Told why, with no reporter behind it to protect (it happens when the post is stored).
    let told = db.notify_decision(
        &owner,
        "photo_match",
        &format!("post:{post_id}"),
        None,
        "photo_match",
        now,
    )?;
    Ok(told.then_some(owner))
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine;

    /// A WebP picture: a diagonal gradient with a block, `shift` added to every pixel.
    fn picture(seed: u32, shift: u8) -> Vec<u8> {
        let (w, h) = (64u32, 48u32);
        let mut px = Vec::new();
        for y in 0..h {
            for x in 0..w {
                let base = ((x * 3 + y * seed) % 200) as u8;
                let block = if (x / 16 + y / 12 + seed).is_multiple_of(2) {
                    40
                } else {
                    0
                };
                let v = base.saturating_add(block).saturating_add(shift);
                px.extend_from_slice(&[v, v / 2, 255 - v]);
            }
        }
        let mut out = Vec::new();
        image_webp::WebPEncoder::new(&mut out)
            .encode(&px, w, h, image_webp::ColorType::Rgb8)
            .unwrap();
        out
    }

    #[test]
    fn the_same_photo_matches_a_lightly_changed_copy_and_not_another_photo() {
        let a = mark(&picture(1, 0)).unwrap();
        assert_eq!(mark(&picture(1, 0)), Some(a));
        assert!(
            (a ^ mark(&picture(1, 12)).unwrap()).count_ones() <= CLOSE,
            "brighter copy"
        );
        assert!(
            (a ^ mark(&picture(5, 0)).unwrap()).count_ones() > CLOSE,
            "another photo"
        );
        assert_eq!(mark(b"not a picture"), None);
        assert_eq!(mark(&[0u8; 0]), None);
    }

    fn server(tag: &str) -> Shared {
        let dir = std::env::temp_dir().join(format!("waypoint-marks-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        crate::AppState::open(crate::Config::for_tests(dir)).unwrap()
    }

    /// A post by `owner` with one photo; `epoch` 0 is public.
    fn post(s: &Shared, owner: &str, n: u8, epoch: i64, photo: &[u8]) -> String {
        let id = format!("{n:02x}").repeat(16);
        let media = format!("{:02x}", n + 100).repeat(16);
        let (key, sealed) = waypoint_core::media::seal(&media, photo).unwrap();
        let body = serde_json::json!({"text": "", "media": [{
            "id": media, "kind": "photo", "w": 64, "h": 48,
            "key": base64::engine::general_purpose::STANDARD.encode(key.as_bytes()),
        }]});
        let db = lock(&s.db);
        let audience = if epoch == 0 { "public" } else { "followers" };
        db.0.execute(
            "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms) VALUES (?1, ?2, 'note', ?3, ?4, ?5, x'00', 0, 0)",
            params![id, owner, audience, epoch, serde_json::to_vec(&body).unwrap()],
        )
        .unwrap();
        let size = sealed.len() as i64;
        db.0.execute(
            "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES (?1, ?2, ?3, ?4, ?5, 0)",
            params![media, owner, id, sealed, size],
        )
        .unwrap();
        id
    }

    /// Hidden after reports, as moderation does it: the post marked hidden, then remembered.
    fn hide_and_remember(s: &Shared, id: &str) {
        let db = lock(&s.db);
        db.0.execute("UPDATE posts SET hidden = 1 WHERE post_id = ?1", [id])
            .unwrap();
        remember(&db, id, 1).unwrap();
    }

    fn state(s: &Shared, id: &str) -> Option<String> {
        crate::moderation::state_of(&lock(&s.db), "post", id)
            .unwrap()
            .map(|(st, _)| st)
    }

    #[test]
    fn a_post_put_back_while_its_photos_were_being_read_keeps_no_fingerprint() {
        let s = server("putback");
        lock(&s.db)
            .create_account("ana", "ana", b"file", 1, 0)
            .unwrap();
        let id = post(&s, "ana", 7, 0, &picture(3, 0));
        {
            let db = lock(&s.db);
            db.0.execute("UPDATE posts SET hidden = 1 WHERE post_id = ?1", [&id])
                .unwrap();
            remember(&db, &id, 1).unwrap();
            // The appeal lands after the worker took the job: the post is shown again.
            db.0.execute("UPDATE posts SET hidden = 0 WHERE post_id = ?1", [&id])
                .unwrap();
        }
        run(&s, true).unwrap();
        let kept: i64 = lock(&s.db)
            .0
            .query_row("SELECT COUNT(*) FROM photo_marks", [], |r| r.get(0))
            .unwrap();
        assert_eq!(kept, 0);
    }

    #[test]
    fn a_hidden_public_photo_posted_again_is_blurred_and_nothing_else_is() {
        let s = server("repost");
        for a in ["ana", "bo"] {
            lock(&s.db).create_account(a, a, b"file", 1, 0).unwrap();
        }
        let hidden = post(&s, "ana", 1, 0, &picture(1, 0));
        let again = post(&s, "ana", 2, 0, &picture(1, 0));
        assert!(
            !queue_check(&lock(&s.db), &again, 1).unwrap(),
            "nothing kept yet: nothing is queued"
        );
        hide_and_remember(&s, &hidden);
        // Hiding only queues the job; the worker decodes, with the database free meanwhile.
        assert_eq!(count(&s, "photo_marks"), 0);
        assert_eq!(run(&s, true).unwrap(), 0);
        assert_eq!(count(&s, "photo_marks"), 1);
        assert_eq!(count(&s, "photo_work"), 0);
        let mark: i64 = lock(&s.db)
            .0
            .query_row("SELECT mark FROM photo_marks", [], |r| r.get(0))
            .unwrap();
        assert_ne!(mark, 0, "only a 64-bit fingerprint is kept");
        // The same photo, a little brighter, from anyone: blurred.
        let copy = post(&s, "bo", 3, 0, &picture(1, 12));
        assert!(check_new(&s, &copy).unwrap());
        assert_eq!(state(&s, &copy).as_deref(), Some("blurred"));
        // Another photo, or the same one for followers only (sealed from the server): left alone.
        let other = post(&s, "bo", 4, 0, &picture(5, 0));
        assert!(!check_new(&s, &other).unwrap());
        let sealed = post(&s, "ana", 5, 1, &picture(1, 0));
        assert!(!check_new(&s, &sealed).unwrap());
        assert_eq!(state(&s, &sealed), None);
        // Its poster is told why, once.
        let told: Vec<(String, String, Option<String>)> = {
            let db = lock(&s.db);
            let mut st = db
                .0
                .prepare("SELECT kind, target, decided FROM notifications WHERE account_id = 'bo'")
                .unwrap();
            let rows = st
                .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap();
            rows
        };
        assert_eq!(
            told,
            vec![(
                "photo_match".to_string(),
                format!("post:{copy}"),
                Some("photo_match".to_string())
            )]
        );
        // Put back on appeal: its fingerprint goes, and the post blurred for looking like it
        // comes back unblurred.
        forget(&lock(&s.db), "post", &hidden).unwrap();
        assert_eq!(state(&s, &copy).as_deref(), Some("none"));
        assert_eq!(count(&s, "photo_match_blurs"), 0);
        let later = post(&s, "ana", 6, 0, &picture(1, 0));
        assert!(!check_new(&s, &later).unwrap());
        // And after a year.
        hide_and_remember(&s, &hidden);
        run(&s, true).unwrap();
        assert_eq!(trim(&lock(&s.db), 1 + KEEP_MS).unwrap(), 1);
    }

    fn count(s: &Shared, table: &str) -> i64 {
        lock(&s.db)
            .0
            .query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    }

    /// Queues a check of a stored post and runs the worker: whether it was blurred.
    fn check_new(s: &Shared, post_id: &str) -> rusqlite::Result<bool> {
        queue_check(&lock(&s.db), post_id, 1)?;
        Ok(run(s, true)? > 0)
    }

    #[test]
    fn a_hidden_post_deleted_before_the_worker_runs_is_still_fingerprinted() {
        // Full review of the fixes: the job keeps a copy of the photos, so deleting the hidden
        // post at once does not let the same photo come back unblurred.
        let s = server("deleted-first");
        for a in ["ana", "bo"] {
            lock(&s.db).create_account(a, a, b"file", 1, 0).unwrap();
        }
        let hidden = post(&s, "ana", 1, 0, &picture(1, 0));
        hide_and_remember(&s, &hidden);
        lock(&s.db).delete_post(&hidden).unwrap();
        let copy = post(&s, "bo", 2, 0, &picture(1, 12));
        assert!(check_new(&s, &copy).unwrap());
        assert_eq!(
            count(&s, "photo_work_photos"),
            0,
            "the copies go once fingerprinted"
        );
        // Put back on appeal before the worker ran: nothing is kept.
        let other = post(&s, "ana", 3, 0, &picture(5, 0));
        hide_and_remember(&s, &other);
        forget(&lock(&s.db), "post", &other).unwrap();
        assert_eq!(
            (count(&s, "photo_work"), count(&s, "photo_work_photos")),
            (0, 0)
        );
        // A photo already checked is not decoded again when its post is edited.
        assert!(
            !check_new(&s, &copy).unwrap(),
            "already blurred, and its photo already seen"
        );
        assert_eq!(count(&s, "photo_work"), 0);
    }

    #[test]
    fn a_near_blank_photo_leaves_no_fingerprint() {
        // A flat picture would match every other flat or dark photo (full review 2026-11-17).
        let (w, h) = (64u32, 48u32);
        let mut out = Vec::new();
        image_webp::WebPEncoder::new(&mut out)
            .encode(
                &vec![20u8; (w * h * 3) as usize],
                w,
                h,
                image_webp::ColorType::Rgb8,
            )
            .unwrap();
        assert_eq!(mark(&out), None);
        assert!(mark(&picture(1, 0)).is_some());
    }

    #[test]
    fn editing_a_post_many_times_queues_one_job_and_large_pictures_are_not_decoded() {
        let s = server("flood");
        lock(&s.db)
            .create_account("ana", "ana", b"file", 1, 0)
            .unwrap();
        let hidden = post(&s, "ana", 1, 0, &picture(1, 0));
        hide_and_remember(&s, &hidden);
        let other = post(&s, "ana", 2, 0, &picture(5, 0));
        for _ in 0..1000 {
            assert!(queue_check(&lock(&s.db), &other, 1).unwrap());
        }
        assert_eq!(count(&s, "photo_work"), 2, "one mark job and one check job");
        // A picture past MAX_SIDE is skipped before its pixels are decoded.
        let side = MAX_SIDE + 8;
        let mut big = Vec::new();
        image_webp::WebPEncoder::new(&mut big)
            .encode(
                &vec![0u8; (side * 8) as usize],
                side,
                8,
                image_webp::ColorType::L8,
            )
            .unwrap();
        assert_eq!(mark(&big), None);
    }
}
