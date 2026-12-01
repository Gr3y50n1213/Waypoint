//! Lower daily limits for an account in its first days (plan-to-launch.md, Phase G): enough for
//! anyone starting out, too few for an account made to spam. Counted from what is stored
//! already (the rows' own times), so nothing new is kept about anyone. After its first three
//! days an account has only the limits everyone has.

use crate::db::Db;
use crate::routes::{ApiError, Shared};
use rusqlite::OptionalExtension;

const DAY_MS: i64 = 24 * 3_600_000;
/// How long an account counts as new.
pub const NEW_FOR_MS: i64 = 3 * DAY_MS;

/// Something a new account does a limited number of times a day.
#[derive(Clone, Copy, Debug)]
pub enum Kind {
    Post,
    Comment,
    Cheer,
    Follow,
    Conversation,
    Message,
}

impl Kind {
    /// The table, the column naming who did it, and how many a day.
    fn rule(self) -> (&'static str, &'static str, i64) {
        match self {
            Kind::Post => ("posts", "owner_id", 10),
            Kind::Comment => ("comments", "author_id", 30),
            Kind::Cheer => ("cheers", "account_id", 200),
            Kind::Follow => ("follows", "follower_id", 30),
            Kind::Conversation => ("conversations", "created_by", 10),
            Kind::Message => ("messages", "sender_id", 300),
        }
    }
}

/// Refuses one more `kind` from `account` when it is new and has done its share in the last 24
/// hours (429, with when to try again).
pub fn check(s: &Shared, db: &Db, account: &str, kind: Kind, now: i64) -> Result<(), ApiError> {
    if !s.config.new_account_limits {
        return Ok(());
    }
    match wait(db, account, kind, now)? {
        None => Ok(()),
        Some(secs) => Err(ApiError::rate_limited(
            "a new account can do this a little less in its first three days, try again later",
            secs,
        )),
    }
}

/// Seconds until `account` may do one more `kind`, or none when it may now.
fn wait(db: &Db, account: &str, kind: Kind, now: i64) -> rusqlite::Result<Option<u64>> {
    let created: Option<i64> =
        db.0.query_row(
            "SELECT created_ms FROM accounts WHERE account_id = ?1",
            [account],
            |r| r.get(0),
        )
        .optional()?;
    let Some(created) = created else {
        return Ok(None);
    };
    if now - created >= NEW_FOR_MS {
        return Ok(None);
    }
    let (table, who, per_day) = kind.rule();
    let since = now - DAY_MS;
    let (n, oldest): (i64, Option<i64>) = db.0.query_row(
        &format!(
            "SELECT COUNT(*), MIN(created_ms) FROM {table} WHERE {who} = ?1 AND created_ms > ?2"
        ),
        rusqlite::params![account, since],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    if n < per_day {
        return Ok(None);
    }
    // Free again when the oldest of today's falls out of the day, or when the account stops
    // being new, whichever comes first.
    let free_at = (oldest.unwrap_or(now) + DAY_MS).min(created + NEW_FOR_MS);
    Ok(Some(((free_at - now).max(1000) / 1000) as u64))
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 3_600_000;

    fn db() -> Db {
        let db = Db::open(std::path::Path::new(":memory:")).unwrap();
        db.create_account("acc", "maria", b"file", 1, 0).unwrap();
        db
    }

    fn cheer(db: &Db, n: i64, at: i64) {
        for i in 0..n {
            db.0.execute("INSERT INTO posts (post_id, owner_id, kind, audience, body, signature, created_ms, updated_ms) VALUES (?1, 'acc', 'note', 'public', x'00', x'00', 0, 0) ON CONFLICT DO NOTHING", [format!("p{i}-{at}")]).unwrap();
            db.0.execute(
                "INSERT INTO cheers (post_id, account_id, created_ms) VALUES (?1, 'acc', ?2)",
                rusqlite::params![format!("p{i}-{at}"), at],
            )
            .unwrap();
        }
    }

    #[test]
    fn a_new_account_waits_for_the_oldest_of_its_day_and_an_older_one_not_at_all() {
        let db = db();
        cheer(&db, 200, 10 * HOUR);
        assert_eq!(
            wait(&db, "acc", Kind::Cheer, 11 * HOUR).unwrap(),
            Some((23 * HOUR / 1000) as u64)
        );
        // A day after they were made, they no longer count.
        assert_eq!(wait(&db, "acc", Kind::Cheer, 34 * HOUR + 1).unwrap(), None);
        // Near the end of the third day, the end of being new comes first.
        cheer(&db, 200, 70 * HOUR);
        assert_eq!(
            wait(&db, "acc", Kind::Cheer, 71 * HOUR).unwrap(),
            Some((HOUR / 1000) as u64)
        );
        assert_eq!(wait(&db, "acc", Kind::Cheer, NEW_FOR_MS).unwrap(), None);
        // Other kinds have their own count; an unknown account is not limited here.
        assert_eq!(wait(&db, "acc", Kind::Comment, 71 * HOUR).unwrap(), None);
        assert_eq!(wait(&db, "nobody", Kind::Cheer, 71 * HOUR).unwrap(), None);
    }
}
