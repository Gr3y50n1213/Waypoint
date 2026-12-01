//! Group keys in the database: one scheme for every audience that shares a key (an account's
//! followers, a conversation, a private club). A **scope** names the group, for example
//! `followers/<account id>`. Each scope has a current **epoch**; for each epoch the server keeps
//! one sealed envelope per member, made and signed on the owner's phone (`core::envelope`). The
//! server cannot open them.
//!
//! When someone leaves a group, their envelopes are deleted and the scope is marked for
//! rotation: the owner's phone then makes a new epoch for those who remain, so new content is
//! unreadable to the person who left. What they already saw stays with them (PLAN.md 4.3).

use crate::db::Db;
use rusqlite::{params, OptionalExtension};

pub fn followers_scope(account_id: &str) -> String {
    format!("followers/{account_id}")
}

/// What a set of envelopes takes, for the room check before they are kept.
pub fn envelope_bytes(list: &[(String, Vec<u8>)]) -> usize {
    list.iter().map(|(_, e)| e.len()).sum()
}

pub struct ScopeState {
    /// Who started the scope; None once that account is gone.
    pub owner_id: Option<String>,
    pub epoch: i64,
    pub needs_rotation: bool,
}

pub struct Envelope {
    pub epoch: i64,
    pub envelope: Vec<u8>,
    /// Who sealed it (account id and name), to check its signature. None once that account is gone.
    pub sealed_by: Option<(String, String)>,
}

impl Db {
    pub fn scope_state(&self, scope: &str) -> rusqlite::Result<Option<ScopeState>> {
        self.0
            .query_row(
                "SELECT owner_id, epoch, needs_rotation FROM group_scopes WHERE scope = ?1",
                [scope],
                |r| {
                    Ok(ScopeState {
                        owner_id: r.get(0)?,
                        epoch: r.get(1)?,
                        needs_rotation: r.get::<_, i64>(2)? != 0,
                    })
                },
            )
            .optional()
    }

    /// Starts the next epoch of a scope with its first envelopes. False when `epoch` is not the
    /// one after the current (another device got there first).
    pub fn start_epoch(
        &self,
        scope: &str,
        owner_id: &str,
        sealed_by: &str,
        epoch: i64,
        envelopes: &[(String, Vec<u8>)],
        now_ms: i64,
    ) -> rusqlite::Result<bool> {
        let tx = self.0.unchecked_transaction()?;
        let current: i64 = tx
            .query_row(
                "SELECT epoch FROM group_scopes WHERE scope = ?1",
                [scope],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(0);
        if epoch != current + 1 {
            return Ok(false);
        }
        tx.execute(
            "INSERT INTO group_scopes (scope, owner_id, epoch, needs_rotation, updated_ms)
             VALUES (?1, ?2, ?3, 0, ?4)
             ON CONFLICT(scope) DO UPDATE SET epoch = ?3, needs_rotation = 0, updated_ms = ?4",
            params![scope, owner_id, epoch, now_ms],
        )?;
        for (member, env) in envelopes {
            tx.execute(
                "INSERT OR REPLACE INTO group_keys (scope, epoch, member_id, envelope, created_ms, sealed_by)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![scope, epoch, member, env, now_ms, sealed_by],
            )?;
        }
        tx.commit()?;
        Ok(true)
    }

    /// Adds envelopes to the current epoch (a member who joined since it started).
    pub fn add_envelopes(
        &self,
        scope: &str,
        sealed_by: &str,
        epoch: i64,
        envelopes: &[(String, Vec<u8>)],
        now_ms: i64,
    ) -> rusqlite::Result<()> {
        let tx = self.0.unchecked_transaction()?;
        for (member, env) in envelopes {
            tx.execute(
                "INSERT OR REPLACE INTO group_keys (scope, epoch, member_id, envelope, created_ms, sealed_by)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![scope, epoch, member, env, now_ms, sealed_by],
            )?;
        }
        tx.commit()
    }

    /// Every envelope a member holds in a scope, oldest epoch first.
    pub fn envelopes_for(&self, scope: &str, member_id: &str) -> rusqlite::Result<Vec<Envelope>> {
        let mut stmt = self.0.prepare(
            "SELECT k.epoch, k.envelope, k.sealed_by, a.username FROM group_keys k
             LEFT JOIN accounts a ON a.account_id = k.sealed_by
             WHERE k.scope = ?1 AND k.member_id = ?2 ORDER BY k.epoch",
        )?;
        let rows = stmt.query_map(params![scope, member_id], |r| {
            let by: Option<String> = r.get(2)?;
            let name: Option<String> = r.get(3)?;
            Ok(Envelope {
                epoch: r.get(0)?,
                envelope: r.get(1)?,
                sealed_by: by.zip(name),
            })
        })?;
        rows.collect()
    }

    /// Members holding an envelope for the given epoch.
    pub fn members_with_keys(&self, scope: &str, epoch: i64) -> rusqlite::Result<Vec<String>> {
        let mut stmt = self
            .0
            .prepare("SELECT member_id FROM group_keys WHERE scope = ?1 AND epoch = ?2")?;
        let rows = stmt.query_map(params![scope, epoch], |r| r.get(0))?;
        rows.collect()
    }

    /// Someone left the group: their envelopes go, and the scope needs a new epoch if they had
    /// any.
    pub fn leave_scope(&self, scope: &str, member_id: &str, now_ms: i64) -> rusqlite::Result<()> {
        let n = self.0.execute(
            "DELETE FROM group_keys WHERE scope = ?1 AND member_id = ?2",
            params![scope, member_id],
        )?;
        if n > 0 {
            self.0.execute(
                "UPDATE group_scopes SET needs_rotation = 1, updated_ms = ?2 WHERE scope = ?1",
                params![scope, now_ms],
            )?;
        }
        Ok(())
    }
}
