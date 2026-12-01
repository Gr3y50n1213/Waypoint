//! Profiles, follows and blocks in the database. Everything here is what a person chose to show
//! (docs/social-plan.md); nothing is an activity or a key.

use crate::db::Db;
use crate::groups::followers_scope;
use crate::photo::Kind;
use rusqlite::{params, OptionalExtension};

/// A person as another person may see them.
pub struct Person {
    pub account_id: String,
    pub username: String,
    pub display_name: String,
    pub is_public: bool,
    pub findable: bool,
    pub bio: String,
    pub photo_rev: i64,
    pub has_avatar: bool,
    pub has_cover: bool,
    /// The bio of a private profile, sealed so only the owner's devices can read it.
    pub bio_sealed: Option<Vec<u8>>,
    /// Which follower key locks each photo (0: plain, on a public profile, or none).
    pub avatar_epoch: i64,
    pub cover_epoch: i64,
    /// A private profile's bio for its approved followers, sealed with the follower key.
    pub bio_locked: Option<Vec<u8>>,
    pub bio_locked_epoch: i64,
    /// Medals shown on a public profile (JSON), or sealed for followers on a private one.
    pub medals_shown: Option<String>,
    pub medals_locked: Option<Vec<u8>>,
    pub medals_locked_epoch: i64,
    /// The club chosen to show beside the name (checked again whenever it is shown).
    pub badge_club: Option<String>,
}

/// How one person stands to another.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Relation {
    None,
    Requested,
    Following,
}

pub struct Listed {
    pub username: String,
    pub display_name: String,
    pub is_public: bool,
    pub since_ms: i64,
    /// A photo is kept for them (public profiles only), and which version.
    pub has_avatar: bool,
    pub photo_rev: i64,
}

/// Why a follow was not made.
#[derive(Debug, PartialEq, Eq)]
pub enum FollowOutcome {
    Following,
    Requested,
    TooManyFollowing,
    TooManyRequests,
}

pub const MAX_FOLLOWING: i64 = 5_000;
pub const MAX_PENDING_IN: i64 = 500;

const PERSON: &str = "SELECT a.account_id, a.username, COALESCE(p.display_name, ''),
        COALESCE(p.is_public, 0), COALESCE(p.findable, 0), COALESCE(p.bio, ''),
        COALESCE(p.photo_rev, 0), COALESCE(p.avatar IS NOT NULL, 0), COALESCE(p.cover IS NOT NULL, 0),
        p.bio_sealed, COALESCE(p.avatar_epoch, 0), COALESCE(p.cover_epoch, 0), p.bio_locked,
        COALESCE(p.bio_locked_epoch, 0), p.medals_shown, p.medals_locked, COALESCE(p.medals_locked_epoch, 0),
        p.badge_club
    FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id";

fn person(r: &rusqlite::Row<'_>) -> rusqlite::Result<Person> {
    Ok(Person {
        account_id: r.get(0)?,
        username: r.get(1)?,
        display_name: r.get(2)?,
        is_public: r.get::<_, i64>(3)? != 0,
        findable: r.get::<_, i64>(4)? != 0,
        bio: r.get(5)?,
        photo_rev: r.get(6)?,
        has_avatar: r.get::<_, i64>(7)? != 0,
        has_cover: r.get::<_, i64>(8)? != 0,
        bio_sealed: r.get(9)?,
        avatar_epoch: r.get(10)?,
        cover_epoch: r.get(11)?,
        bio_locked: r.get(12)?,
        bio_locked_epoch: r.get(13)?,
        medals_shown: r.get(14)?,
        medals_locked: r.get(15)?,
        medals_locked_epoch: r.get(16)?,
        badge_club: r.get(17)?,
    })
}

/// Escapes `%`, `_` and the escape character itself for a LIKE with `ESCAPE '\\'`.
fn like_escape(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

/// An account's published identity keys, its claim, and its seed sealed under the master key.
pub struct StoredIdentity {
    pub public: Vec<u8>,
    pub claim: Vec<u8>,
    pub sealed: Vec<u8>,
}

impl Db {
    /// Stores the identity once. False when the account already has one (keys are not replaced
    /// silently; changing them will be its own, visible step).
    pub fn put_identity(
        &self,
        account_id: &str,
        id: &StoredIdentity,
        now_ms: i64,
    ) -> rusqlite::Result<bool> {
        Ok(self.0.execute(
            "INSERT OR IGNORE INTO identities (account_id, public, claim, sealed, created_ms)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![account_id, id.public, id.claim, id.sealed, now_ms],
        )? > 0)
    }

    /// Replaces the stored identity with the one the ledger now names for the account (after
    /// its identity was rotated or reset there; the caller has checked that).
    pub fn set_identity(&self, account_id: &str, id: &StoredIdentity) -> rusqlite::Result<()> {
        self.0.execute(
            "UPDATE identities SET public = ?2, claim = ?3, sealed = ?4 WHERE account_id = ?1",
            params![account_id, id.public, id.claim, id.sealed],
        )?;
        Ok(())
    }

    pub fn identity(&self, account_id: &str) -> rusqlite::Result<Option<StoredIdentity>> {
        self.0
            .query_row(
                "SELECT public, claim, sealed FROM identities WHERE account_id = ?1",
                [account_id],
                |r| {
                    Ok(StoredIdentity {
                        public: r.get(0)?,
                        claim: r.get(1)?,
                        sealed: r.get(2)?,
                    })
                },
            )
            .optional()
    }

    pub fn person_by_name(&self, username: &str) -> rusqlite::Result<Option<Person>> {
        self.0
            .query_row(
                &format!("{PERSON} WHERE a.username = ?1"),
                [username],
                person,
            )
            .optional()
    }

    pub fn person_by_id(&self, account_id: &str) -> rusqlite::Result<Option<Person>> {
        self.0
            .query_row(
                &format!("{PERSON} WHERE a.account_id = ?1"),
                [account_id],
                person,
            )
            .optional()
    }

    /// Saves the profile's text and switches. Going private removes the stored photos (only a
    /// public profile's photos live on the server); going public accepts waiting requests.
    /// Saves a profile. A public profile's bio is public text; a private profile never keeps a
    /// readable bio (whatever an app sends), only the sealed copy: `bio_sealed` None keeps the one
    /// it has, Some(None) removes it, Some(Some(bytes)) replaces it.
    #[allow(clippy::too_many_arguments)]
    pub fn set_profile(
        &self,
        account_id: &str,
        display_name: &str,
        bio: &str,
        bio_sealed: Option<Option<&[u8]>>,
        is_public: bool,
        findable: bool,
        now_ms: i64,
    ) -> rusqlite::Result<()> {
        let replace = bio_sealed.is_some() as i64;
        let sealed = bio_sealed.flatten();
        self.0.execute(
            "INSERT INTO profiles (account_id, display_name, bio, bio_sealed, is_public, findable, updated_ms)
             VALUES (?1, ?2, CASE WHEN ?4 = 1 THEN ?3 ELSE '' END, CASE WHEN ?4 = 1 THEN NULL ELSE ?7 END, ?4, ?5, ?6)
             ON CONFLICT(account_id) DO UPDATE SET
                display_name = ?2,
                bio = CASE WHEN ?4 = 1 THEN ?3 ELSE '' END,
                bio_sealed = CASE WHEN ?4 = 1 THEN NULL WHEN ?8 = 1 THEN ?7 ELSE bio_sealed END,
                bio_locked = CASE WHEN ?4 = 1 OR ?8 = 1 THEN NULL ELSE bio_locked END,
                medals_shown = CASE WHEN ?4 = 0 THEN NULL ELSE medals_shown END,
                badge_club = CASE WHEN ?4 = 0 THEN NULL ELSE badge_club END,
                medals_locked = CASE WHEN ?4 = 1 THEN NULL ELSE medals_locked END,
                medals_locked_epoch = CASE WHEN ?4 = 1 THEN 0 ELSE medals_locked_epoch END,
                bio_locked_epoch = CASE WHEN ?4 = 1 OR ?8 = 1 THEN 0 ELSE bio_locked_epoch END,
                photo_rev = CASE WHEN (avatar IS NOT NULL AND (avatar_epoch > 0) != (?4 = 0))
                                   OR (cover IS NOT NULL AND (cover_epoch > 0) != (?4 = 0))
                                 THEN photo_rev + 1 ELSE photo_rev END,
                avatar = CASE WHEN (avatar_epoch > 0) != (?4 = 0) THEN NULL ELSE avatar END,
                cover = CASE WHEN (cover_epoch > 0) != (?4 = 0) THEN NULL ELSE cover END,
                avatar_epoch = CASE WHEN (avatar_epoch > 0) != (?4 = 0) THEN 0 ELSE avatar_epoch END,
                cover_epoch = CASE WHEN (cover_epoch > 0) != (?4 = 0) THEN 0 ELSE cover_epoch END,
                is_public = ?4, findable = ?5, updated_ms = ?6",
            params![account_id, display_name, bio, is_public as i64, findable as i64, now_ms, sealed, replace],
        )?;
        if is_public {
            self.0.execute(
                "UPDATE follows SET accepted = 1 WHERE followee_id = ?1 AND accepted = 0",
                [account_id],
            )?;
        }
        Ok(())
    }

    pub fn set_photo(
        &self,
        account_id: &str,
        kind: Kind,
        bytes: Option<&[u8]>,
        now_ms: i64,
    ) -> rusqlite::Result<()> {
        self.set_photo_locked(account_id, kind, bytes, 0, now_ms)
    }

    /// A photo, sealed with the follower key of `epoch` (0: plain).
    pub fn set_photo_locked(
        &self,
        account_id: &str,
        kind: Kind,
        bytes: Option<&[u8]>,
        epoch: i64,
        now_ms: i64,
    ) -> rusqlite::Result<()> {
        // The profile row may not exist yet.
        self.0.execute(
            "INSERT OR IGNORE INTO profiles (account_id, updated_ms) VALUES (?1, ?2)",
            params![account_id, now_ms],
        )?;
        let column = match kind {
            Kind::Avatar => "avatar",
            Kind::Cover => "cover",
        };
        self.0.execute(
            &format!(
                "UPDATE profiles SET {column} = ?2, {column}_epoch = ?4, photo_rev = photo_rev + 1, updated_ms = ?3
                 WHERE account_id = ?1"
            ),
            params![account_id, bytes, now_ms, if bytes.is_some() { epoch } else { 0 }],
        )?;
        Ok(())
    }

    pub fn photo(&self, account_id: &str, kind: Kind) -> rusqlite::Result<Option<Vec<u8>>> {
        let column = match kind {
            Kind::Avatar => "avatar",
            Kind::Cover => "cover",
        };
        self.0
            .query_row(
                &format!("SELECT {column} FROM profiles WHERE account_id = ?1"),
                [account_id],
                |r| r.get::<_, Option<Vec<u8>>>(0),
            )
            .optional()
            .map(Option::flatten)
    }

    pub fn is_blocked_either_way(&self, a: &str, b: &str) -> rusqlite::Result<bool> {
        self.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM blocks
                 WHERE (blocker_id = ?1 AND blocked_id = ?2) OR (blocker_id = ?2 AND blocked_id = ?1))",
            params![a, b],
            |r| r.get::<_, i64>(0).map(|n| n != 0),
        )
    }

    /// What the viewer has with the target: nothing, a waiting request, or a follow.
    pub fn relation(&self, viewer: &str, target: &str) -> rusqlite::Result<Relation> {
        let r: Option<i64> = self
            .0
            .query_row(
                "SELECT accepted FROM follows WHERE follower_id = ?1 AND followee_id = ?2",
                params![viewer, target],
                |r| r.get(0),
            )
            .optional()?;
        Ok(match r {
            None => Relation::None,
            Some(0) => Relation::Requested,
            Some(_) => Relation::Following,
        })
    }

    pub fn follows_me(&self, me: &str, other: &str) -> rusqlite::Result<bool> {
        Ok(self.relation(other, me)? == Relation::Following)
    }

    pub fn count_followers(&self, id: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COALESCE((SELECT followers_shown FROM profiles WHERE account_id = ?1), (SELECT COUNT(*) FROM follows WHERE followee_id = ?1 AND accepted = 1))",
            [id],
            |r| r.get(0),
        )
    }

    pub fn count_following(&self, id: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COALESCE((SELECT following_shown FROM profiles WHERE account_id = ?1), (SELECT COUNT(*) FROM follows WHERE follower_id = ?1 AND accepted = 1))",
            [id],
            |r| r.get(0),
        )
    }

    pub fn count_requests(&self, id: &str) -> rusqlite::Result<i64> {
        self.0.query_row(
            "SELECT COALESCE((SELECT requests_shown FROM profiles WHERE account_id = ?1), (SELECT COUNT(*) FROM follows WHERE followee_id = ?1 AND accepted = 0))",
            [id],
            |r| r.get(0),
        )
    }

    /// Follows at once when the target is public, otherwise leaves a request. Doing it again
    /// changes nothing.
    pub fn follow(
        &self,
        me: &str,
        target: &Person,
        now_ms: i64,
    ) -> rusqlite::Result<FollowOutcome> {
        match self.relation(me, &target.account_id)? {
            Relation::Following => return Ok(FollowOutcome::Following),
            Relation::Requested => return Ok(FollowOutcome::Requested),
            Relation::None => {}
        }
        if self.count_following(me)? >= MAX_FOLLOWING {
            return Ok(FollowOutcome::TooManyFollowing);
        }
        if !target.is_public && self.count_requests(&target.account_id)? >= MAX_PENDING_IN {
            return Ok(FollowOutcome::TooManyRequests);
        }
        self.0.execute(
            "INSERT INTO follows (follower_id, followee_id, accepted, created_ms) VALUES (?1, ?2, ?3, ?4)",
            params![me, target.account_id, target.is_public as i64, now_ms],
        )?;
        Ok(if target.is_public {
            FollowOutcome::Following
        } else {
            FollowOutcome::Requested
        })
    }

    /// Unfollows, or cancels a waiting request. Someone who leaves stops receiving new keys.
    pub fn unfollow(&self, me: &str, target: &str) -> rusqlite::Result<()> {
        self.0.execute(
            "DELETE FROM follows WHERE follower_id = ?1 AND followee_id = ?2",
            params![me, target],
        )?;
        self.leave_scope(&followers_scope(target), me, crate::now_ms() as i64)
    }

    /// Approved followers: (account id, username).
    pub fn follower_ids(&self, id: &str) -> rusqlite::Result<Vec<(String, String)>> {
        let mut stmt = self.0.prepare(
            "SELECT a.account_id, a.username FROM follows f JOIN accounts a ON a.account_id = f.follower_id
             WHERE f.followee_id = ?1 AND f.accepted = 1",
        )?;
        let rows = stmt.query_map([id], |r| Ok((r.get(0)?, r.get(1)?)))?;
        rows.collect()
    }

    /// Approves a waiting request to follow `me`. False when there was none.
    pub fn approve(&self, me: &str, follower: &str) -> rusqlite::Result<bool> {
        Ok(self.0.execute(
            "UPDATE follows SET accepted = 1 WHERE followee_id = ?1 AND follower_id = ?2 AND accepted = 0",
            params![me, follower],
        )? > 0)
    }

    /// Declines a waiting request, or removes a follower. False when there was none.
    pub fn remove_follower(
        &self,
        me: &str,
        follower: &str,
        only_pending: bool,
    ) -> rusqlite::Result<bool> {
        let sql = if only_pending {
            "DELETE FROM follows WHERE followee_id = ?1 AND follower_id = ?2 AND accepted = 0"
        } else {
            "DELETE FROM follows WHERE followee_id = ?1 AND follower_id = ?2 AND accepted = 1"
        };
        let removed = self.0.execute(sql, params![me, follower])? > 0;
        if removed && !only_pending {
            self.leave_scope(&followers_scope(me), follower, crate::now_ms() as i64)?;
        }
        Ok(removed)
    }

    pub fn block(&self, me: &str, target: &str, now_ms: i64) -> rusqlite::Result<()> {
        self.0.execute(
            "DELETE FROM follows WHERE (follower_id = ?1 AND followee_id = ?2) OR (follower_id = ?2 AND followee_id = ?1)",
            params![me, target],
        )?;
        self.0.execute(
            "INSERT OR IGNORE INTO blocks (blocker_id, blocked_id, created_ms) VALUES (?1, ?2, ?3)",
            params![me, target, now_ms],
        )?;
        self.leave_scope(&followers_scope(me), target, now_ms)?;
        self.leave_scope(&followers_scope(target), me, now_ms)
    }

    pub fn unblock(&self, me: &str, target: &str) -> rusqlite::Result<()> {
        self.0.execute(
            "DELETE FROM blocks WHERE blocker_id = ?1 AND blocked_id = ?2",
            params![me, target],
        )?;
        Ok(())
    }

    fn listed(&self, sql: &str, id: &str, limit: i64) -> rusqlite::Result<Vec<Listed>> {
        let mut stmt = self.0.prepare(sql)?;
        let rows = stmt.query_map(params![id, limit], |r| {
            Ok(Listed {
                username: r.get(0)?,
                display_name: r.get(1)?,
                is_public: r.get::<_, i64>(2)? != 0,
                since_ms: r.get(3)?,
                has_avatar: r.get::<_, i64>(4)? != 0,
                photo_rev: r.get(5)?,
            })
        })?;
        rows.collect()
    }

    pub fn list_followers(
        &self,
        id: &str,
        pending: bool,
        limit: i64,
    ) -> rusqlite::Result<Vec<Listed>> {
        let acc = if pending { 0 } else { 1 };
        self.listed(
            &format!(
                "SELECT a.username, COALESCE(p.display_name, ''), COALESCE(p.is_public, 0), f.created_ms,
                 COALESCE(p.avatar IS NOT NULL, 0), COALESCE(p.photo_rev, 0)
                 FROM follows f JOIN accounts a ON a.account_id = f.follower_id
                 LEFT JOIN profiles p ON p.account_id = a.account_id
                 WHERE f.followee_id = ?1 AND f.accepted = {acc} ORDER BY f.created_ms DESC LIMIT ?2"
            ),
            id,
            limit,
        )
    }

    pub fn list_following(&self, id: &str, limit: i64) -> rusqlite::Result<Vec<Listed>> {
        self.listed(
            "SELECT a.username, COALESCE(p.display_name, ''), COALESCE(p.is_public, 0), f.created_ms,
                 COALESCE(p.avatar IS NOT NULL, 0), COALESCE(p.photo_rev, 0)
             FROM follows f JOIN accounts a ON a.account_id = f.followee_id
             LEFT JOIN profiles p ON p.account_id = a.account_id
             WHERE f.follower_id = ?1 AND f.accepted = 1 ORDER BY f.created_ms DESC LIMIT ?2",
            id,
            limit,
        )
    }

    pub fn list_blocked(&self, id: &str, limit: i64) -> rusqlite::Result<Vec<Listed>> {
        self.listed(
            "SELECT a.username, COALESCE(p.display_name, ''), COALESCE(p.is_public, 0), b.created_ms,
                    COALESCE(p.avatar IS NOT NULL, 0), COALESCE(p.photo_rev, 0)
             FROM blocks b JOIN accounts a ON a.account_id = b.blocked_id
             LEFT JOIN profiles p ON p.account_id = a.account_id
             WHERE b.blocker_id = ?1 ORDER BY b.created_ms DESC LIMIT ?2",
            id,
            limit,
        )
    }

    /// Findable people whose username starts with `prefix`, not the searcher, and with no block
    /// either way.
    pub fn search(&self, me: &str, prefix: &str, limit: i64) -> rusqlite::Result<Vec<Listed>> {
        let mut stmt = self.0.prepare(
            "SELECT a.username, COALESCE(p.display_name, ''), p.is_public, a.created_ms,
                    p.avatar IS NOT NULL, p.photo_rev
             FROM accounts a JOIN profiles p ON p.account_id = a.account_id
             WHERE p.findable = 1 AND a.account_id != ?1 AND a.username LIKE ?2 ESCAPE '\\'
               AND NOT EXISTS (SELECT 1 FROM blocks b
                   WHERE (b.blocker_id = ?1 AND b.blocked_id = a.account_id)
                      OR (b.blocker_id = a.account_id AND b.blocked_id = ?1))
             ORDER BY a.username LIMIT ?3",
        )?;
        let pattern = format!("{}%", like_escape(prefix));
        let rows = stmt.query_map(params![me, pattern, limit], |r| {
            Ok(Listed {
                username: r.get(0)?,
                display_name: r.get(1)?,
                is_public: r.get::<_, i64>(2)? != 0,
                since_ms: r.get(3)?,
                has_avatar: r.get::<_, i64>(4)? != 0,
                photo_rev: r.get(5)?,
            })
        })?;
        rows.collect()
    }
}
