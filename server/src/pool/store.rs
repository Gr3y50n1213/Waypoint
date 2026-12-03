//! The core's records of the storage pool (ADR 0035): storage nodes and the owner's decision
//! about each, the locked copies of the server backup being kept, which node holds which part, and
//! the drop orders still owed.
//!
//! After a restore the pool is in **recovery** (a marker file in the data folder): no orders are
//! given until the operator says the restored data is the one they meant.

use std::path::Path;

use rusqlite::{params, OptionalExtension};
use waypoint_core::identity::PublicIdentity;

use crate::db::Db;

/// The least room a node may offer (PLAN.md 6.1's floor for a storage node; to be tuned).
pub const MIN_OFFERED: u64 = 20 << 30;
/// The most nodes waiting for a decision, so asking cannot fill the database.
pub const MOST_PENDING: i64 = 100;
/// The marker file in the data folder that keeps the pool in recovery.
const RECOVERY_FILE: &str = "pool-recovery";

/// What came of a node asking to join.
#[derive(Debug, PartialEq, Eq)]
pub enum Asked {
    /// Waiting for the project to decide (also when it asked before).
    Pending,
    Approved,
    Blocked,
    /// Not recorded, with the plain reason.
    Refused(&'static str),
}

fn node_id(key: &PublicIdentity) -> Vec<u8> {
    key.fingerprint().to_vec()
}

/// Two operator names that differ only in case, spaces, punctuation or invisible characters are
/// the same operator: placement never puts two copies with one.
pub fn operator_key(name: &str) -> String {
    name.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn valid_operator(name: &str) -> bool {
    name.chars().count() <= 80
        && !operator_key(name).is_empty()
        && name
            .chars()
            .all(|c| c.is_alphanumeric() || matches!(c, ' ' | '-' | '_' | '.' | '\''))
}

/// Records a node asking to join. Asking again changes nothing it said: what the project sees is
/// what it approves.
pub fn ask(
    db: &Db,
    public_key: &[u8],
    operator: &str,
    offered: u64,
    now: i64,
) -> rusqlite::Result<Asked> {
    let Ok(key) = PublicIdentity::from_bytes(public_key) else {
        return Ok(Asked::Refused("that is not a node key"));
    };
    let operator = operator.trim();
    if !valid_operator(operator) {
        return Ok(Asked::Refused(
            "say who runs the node: letters and digits, at most 80 characters",
        ));
    }
    if !(MIN_OFFERED..=1 << 50).contains(&offered) {
        return Ok(Asked::Refused("offer at least 20 GB"));
    }
    let id = node_id(&key);
    let state: Option<String> =
        db.0.query_row(
            "SELECT state FROM pool_nodes WHERE node_id = ?1",
            [&id],
            |r| r.get(0),
        )
        .optional()?;
    match state.as_deref() {
        Some("approved") => Ok(Asked::Approved),
        Some("blocked") => Ok(Asked::Blocked),
        Some(_) => Ok(Asked::Pending),
        None => {
            let pending: i64 = db.0.query_row(
                "SELECT COUNT(*) FROM pool_nodes WHERE state = 'pending'",
                [],
                |r| r.get(0),
            )?;
            if pending >= MOST_PENDING {
                return Ok(Asked::Refused(
                    "too many nodes are waiting; try again later",
                ));
            }
            db.0.execute(
                "INSERT INTO pool_nodes (node_id, public_key, operator, offered, asked_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![id, key.as_bytes(), operator, offered as i64, now],
            )?;
            Ok(Asked::Pending)
        }
    }
}

/// Approves a node (also one blocked before), under the operator name the project knows it by
/// when one is given. False when there is no such node or the name is not usable.
pub fn approve(db: &Db, id: &[u8], operator: Option<&str>, now: i64) -> rusqlite::Result<bool> {
    let operator = operator.map(str::trim);
    if operator.is_some_and(|o| !valid_operator(o)) {
        return Ok(false);
    }
    let n = db.0.execute(
        "UPDATE pool_nodes SET state = 'approved', decided_ms = ?2, operator = COALESCE(?3, operator)
         WHERE node_id = ?1",
        params![id, now, operator],
    )?;
    Ok(n > 0)
}

/// Blocks a node: its parts stop counting (they will be placed again elsewhere) and it is told to
/// drop them, though a blocked node may not obey; it cannot open them. False when there is no such
/// node.
pub fn block(db: &Db, id: &[u8], now: i64) -> rusqlite::Result<bool> {
    let tx = db.0.unchecked_transaction()?;
    let n = tx.execute(
        "UPDATE pool_nodes SET state = 'blocked', decided_ms = ?2 WHERE node_id = ?1",
        params![id, now],
    )?;
    tx.execute(
        "INSERT OR IGNORE INTO pool_drops (piece_id, node_id, since_ms)
         SELECT piece_id, node_id, ?2 FROM pool_copies WHERE node_id = ?1",
        params![id, now],
    )?;
    tx.execute("DELETE FROM pool_copies WHERE node_id = ?1", [id])?;
    tx.commit()?;
    Ok(n > 0)
}

/// Removes a waiting or blocked node and everything kept about it. False for an approved node
/// (block it first) or none.
pub fn forget(db: &Db, id: &[u8]) -> rusqlite::Result<bool> {
    let tx = db.0.unchecked_transaction()?;
    let n = tx.execute(
        "DELETE FROM pool_nodes WHERE node_id = ?1 AND state <> 'approved'",
        [id],
    )?;
    if n > 0 {
        for table in ["pool_seen", "pool_drops", "pool_copies"] {
            tx.execute(&format!("DELETE FROM {table} WHERE node_id = ?1"), [id])?;
        }
    }
    tx.commit()?;
    Ok(n > 0)
}

/// Forgets nodes that asked and were never decided, after a week, and drop orders no node has
/// taken in 90 days.
pub fn tidy(db: &Db, now: i64) -> rusqlite::Result<()> {
    let week = now - 7 * 24 * 3_600_000;
    db.0.execute(
        "DELETE FROM pool_seen WHERE node_id IN (
           SELECT node_id FROM pool_nodes WHERE state = 'pending' AND asked_ms <= ?1)",
        [week],
    )?;
    db.0.execute(
        "DELETE FROM pool_nodes WHERE state = 'pending' AND asked_ms <= ?1",
        [week],
    )?;
    db.0.execute(
        "DELETE FROM pool_drops WHERE since_ms > 0 AND since_ms <= ?1",
        [now - 90 * 24 * 3_600_000],
    )?;
    Ok(())
}

/// A node as the operator's list shows it.
#[derive(Debug)]
pub struct NodeRow {
    pub id: Vec<u8>,
    pub operator: String,
    pub offered: i64,
    pub state: String,
    pub asked_ms: i64,
    /// Copies it holds or is to hold.
    pub copies: i64,
}

pub fn nodes(db: &Db) -> rusqlite::Result<Vec<NodeRow>> {
    let mut st = db.0.prepare(
        "SELECT n.node_id, n.operator, n.offered, n.state, n.asked_ms,
                (SELECT COUNT(*) FROM pool_copies c WHERE c.node_id = n.node_id)
         FROM pool_nodes n ORDER BY n.state, n.asked_ms",
    )?;
    let rows = st.query_map([], |r| {
        Ok(NodeRow {
            id: r.get(0)?,
            operator: r.get(1)?,
            offered: r.get(2)?,
            state: r.get(3)?,
            asked_ms: r.get(4)?,
            copies: r.get(5)?,
        })
    })?;
    rows.collect()
}

/// A locked copy of the server backup as the pool knows it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Backup {
    pub name: String,
    /// Which backup key locked it.
    pub key_id: String,
    pub parts: u32,
    pub made_ms: i64,
    /// Parts held and checked on at least one node.
    pub held: u32,
}

impl Backup {
    /// Every part is somewhere: this copy could be recovered.
    pub fn complete(&self) -> bool {
        self.held >= self.parts
    }
}

/// Records a new copy of the server backup.
pub fn add_backup(
    db: &Db,
    name: &str,
    key_id: &str,
    parts: u32,
    size: u64,
    now: i64,
) -> rusqlite::Result<()> {
    let size = i64::try_from(size).unwrap_or(i64::MAX);
    db.0.execute(
        "INSERT INTO pool_backups (name, key_id, parts, size, made_ms) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![name, key_id, parts, size, now],
    )?;
    Ok(())
}

/// The copies, newest first (names start with the time).
pub fn backups(db: &Db) -> rusqlite::Result<Vec<Backup>> {
    let mut st = db.0.prepare(
        "SELECT b.name, b.key_id, b.parts, b.made_ms,
                (SELECT COUNT(DISTINCT c.part) FROM pool_copies c
                 WHERE c.name = b.name AND c.state = 'held')
         FROM pool_backups b ORDER BY b.name DESC",
    )?;
    let rows = st.query_map([], |r| {
        Ok(Backup {
            name: r.get(0)?,
            key_id: r.get(1)?,
            parts: r.get(2)?,
            made_ms: r.get(3)?,
            held: r.get(4)?,
        })
    })?;
    rows.collect()
}

/// Takes a copy out of the pool: its nodes are told to drop their parts.
pub fn remove_backup(db: &Db, name: &str, now: i64) -> rusqlite::Result<()> {
    let tx = db.0.unchecked_transaction()?;
    tx.execute(
        "INSERT OR IGNORE INTO pool_drops (piece_id, node_id, since_ms)
         SELECT piece_id, node_id, ?2 FROM pool_copies WHERE name = ?1",
        params![name, now],
    )?;
    tx.execute("DELETE FROM pool_copies WHERE name = ?1", [name])?;
    tx.execute("DELETE FROM pool_backups WHERE name = ?1", [name])?;
    tx.commit()
}

/// Records that `node_id` is to hold part `part` of a copy: only for an approved node that has
/// none of that part yet.
pub fn add_copy(
    db: &Db,
    name: &str,
    part: u32,
    piece_id: &str,
    node_id: &[u8],
    now: i64,
) -> rusqlite::Result<bool> {
    let n = db.0.execute(
        "INSERT OR IGNORE INTO pool_copies (piece_id, name, part, node_id, placed_ms)
         SELECT ?3, ?1, ?2, ?4, ?5
         WHERE EXISTS (SELECT 1 FROM pool_backups WHERE name = ?1 AND ?2 < parts)
           AND EXISTS (SELECT 1 FROM pool_nodes WHERE node_id = ?4 AND state = 'approved')",
        params![name, part, piece_id, node_id, now],
    )?;
    Ok(n == 1)
}

/// A node passed a check of one of its copies: the copy counts.
pub fn copy_checked(db: &Db, piece_id: &str, node_id: &[u8], now: i64) -> rusqlite::Result<bool> {
    let n = db.0.execute(
        "UPDATE pool_copies SET state = 'held', checked_ms = ?3 WHERE piece_id = ?1 AND node_id = ?2",
        params![piece_id, node_id, now],
    )?;
    Ok(n == 1)
}

/// A copy is gone or wrong: it stops counting and its node is told to drop what is left.
pub fn lose_copy(db: &Db, piece_id: &str, now: i64) -> rusqlite::Result<bool> {
    let tx = db.0.unchecked_transaction()?;
    tx.execute(
        "INSERT OR IGNORE INTO pool_drops (piece_id, node_id, since_ms)
         SELECT piece_id, node_id, ?2 FROM pool_copies WHERE piece_id = ?1",
        params![piece_id, now],
    )?;
    let n = tx.execute("DELETE FROM pool_copies WHERE piece_id = ?1", [piece_id])?;
    tx.commit()?;
    Ok(n == 1)
}

/// The pieces `node_id` is ordered to drop. None while the pool is in recovery.
pub fn drops_for(
    db: &Db,
    data_dir: &Path,
    node_id: &[u8],
    limit: i64,
) -> rusqlite::Result<Vec<String>> {
    if in_recovery(data_dir) {
        return Ok(Vec::new());
    }
    let mut st = db.0.prepare(
        "SELECT piece_id FROM pool_drops WHERE node_id = ?1 ORDER BY since_ms, piece_id LIMIT ?2",
    )?;
    let rows = st.query_map(params![node_id, limit], |r| r.get(0))?;
    rows.collect()
}

/// A node says it has dropped a piece. Only its own order is cleared.
pub fn dropped(db: &Db, node_id: &[u8], piece_id: &str) -> rusqlite::Result<bool> {
    let n = db.0.execute(
        "DELETE FROM pool_drops WHERE piece_id = ?1 AND node_id = ?2",
        params![piece_id, node_id],
    )?;
    Ok(n == 1)
}

pub fn in_recovery(data_dir: &Path) -> bool {
    data_dir.join(RECOVERY_FILE).exists()
}

/// Puts the pool in recovery (a restore does this).
pub fn start_recovery(data_dir: &Path) -> std::io::Result<()> {
    std::fs::write(
        data_dir.join(RECOVERY_FILE),
        b"restored: run `waypoint-server pool resume` once this data is the one you meant\n",
    )
}

/// The operator says the restored data is right: drop orders go out again.
pub fn end_recovery(data_dir: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(data_dir.join(RECOVERY_FILE)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}
