//! **The cluster** (plan-d3.md, D3): the project's nodes as one. One primary takes writes in
//! order; every write is captured as the rows it changed (whatever handler made it), numbered in
//! the write log `(term, seq)`, and applied in that order on every other node. This file is stage
//! 1: capturing, numbering and applying. Shipping between nodes, majority acknowledgement and
//! forwarding come next.
//!
//! **How changes are captured:** a trigger on every copied table notes which row changed (its
//! table and key) in `cluster_changes` (plain SQL, no extension or native build needed). When a
//! request lets go of the database, each noted row is read as it now is and the batch becomes the
//! next log entry (postcard, values exactly as SQLite holds them), in one transaction with clearing
//! the notes. A node applying the log writes with upserts and deletes by primary key, with the
//! triggers quiet and foreign keys off, so applying records nothing and applying twice changes
//! nothing. Each entry keeps its own term; a copy checks entries it already holds are the same.
//!
//! What stays on each node and is never copied: the cluster's own bookkeeping. A copy's own small
//! changes (when a sign-in was last used) are not sent anywhere; the primary's win.

use rusqlite::types::Value;
use rusqlite::{params, params_from_iter, Connection, OptionalExtension};
use serde_json::Value as Json;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Mutex, MutexGuard};

use crate::db::Db;

/// The database with the cluster's lock. `term` 0: a single node, nothing recorded (today).
pub struct ClusterDb {
    db: Mutex<Db>,
    term: AtomicI64,
    /// The newest log entry written here, for the senders to send on.
    newest: AtomicI64,
    wrote: tokio::sync::Notify,
    /// A copy of a primary (its triggers are in place but nothing it does is logged).
    pub(crate) copying: std::sync::atomic::AtomicBool,
}

impl ClusterDb {
    pub fn new(db: Db) -> Self {
        ClusterDb {
            db: Mutex::new(db),
            term: AtomicI64::new(0),
            newest: AtomicI64::new(0),
            wrote: tokio::sync::Notify::new(),
            copying: std::sync::atomic::AtomicBool::new(false),
        }
    }

    /// Makes this node the primary for `term` (a term never goes back).
    pub fn make_primary(&self, term: i64) -> Result<(), String> {
        let g = self.db.lock().unwrap_or_else(|e| e.into_inner());
        init(&g.0).map_err(|e| e.to_string())?;
        let (_, seq) = applied(&g.0).map_err(|e| e.to_string())?;
        let have = promised(&g.0).map_err(|e| e.to_string())?;
        if term < have.max(1) {
            return Err(format!("term {term} is older than {have}"));
        }
        // Recorded before any write, so a restart can never take writes for an older term.
        promise(&g.0, term).map_err(|e| e.to_string())?;
        set_copy(&g.0, false).map_err(|e| e.to_string())?;
        self.newest.store(seq, Ordering::SeqCst);
        self.term.store(term, Ordering::SeqCst);
        self.copying.store(false, Ordering::SeqCst);
        Ok(())
    }

    /// Stops writing the log: this node now copies another.
    pub fn step_down(&self) {
        self.term.store(0, Ordering::SeqCst);
        self.copying.store(true, Ordering::SeqCst);
    }

    pub fn term(&self) -> i64 {
        self.term.load(Ordering::SeqCst)
    }

    pub fn newest(&self) -> i64 {
        self.newest.load(Ordering::SeqCst)
    }

    /// Resolves at the next logged write.
    pub async fn written(&self) {
        self.wrote.notified().await
    }
}

/// The database while one request holds it. On a primary, what it changed becomes the next log
/// entry when it lets go.
pub struct DbGuard<'a> {
    g: MutexGuard<'a, Db>,
    owner: &'a ClusterDb,
    /// The connection's change count when it was taken: nothing to do if it has not moved.
    start: u64,
}

impl std::ops::Deref for DbGuard<'_> {
    type Target = Db;
    fn deref(&self) -> &Db {
        &self.g
    }
}

impl std::ops::DerefMut for DbGuard<'_> {
    fn deref_mut(&mut self) -> &mut Db {
        &mut self.g
    }
}

impl Drop for DbGuard<'_> {
    fn drop(&mut self) {
        if self.g.0.total_changes() == self.start {
            return;
        }
        let term = self.owner.term();
        if term == 0 {
            // A copy: its own small changes (a sign-in's last use) are not logged or sent.
            if self.owner.copying.load(Ordering::SeqCst) {
                let _ = forget_changes(&self.g.0);
            }
            return;
        }
        // A failure here must never pass silently: the change is made but not logged, so the
        // node stops taking writes until it is looked at (the log is the cluster's truth).
        let logged = log_changes(&self.g.0, term, crate::now_ms() as i64);
        match logged {
            Ok(Some(seq)) => {
                self.owner.newest.store(seq, Ordering::SeqCst);
                self.owner.wrote.notify_waiters();
                let _ = WROTE.try_with(|w| w.set(w.get().max(seq)));
            }
            Ok(None) => {}
            Err(e) => {
                // Term 0 on a node in a cluster: its gate refuses writes from now on.
                eprintln!("waypoint-server: a write could not be logged for the cluster ({e:?}); writes stop");
                self.owner.term.store(0, Ordering::SeqCst);
            }
        }
    }
}

impl crate::Lockable for ClusterDb {
    type Guard<'a> = DbGuard<'a>;
    fn guard(&self) -> DbGuard<'_> {
        let g = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let start = g.0.total_changes();
        DbGuard {
            g,
            owner: self,
            start,
        }
    }
}

tokio::task_local! {
    /// The newest log entry the current request wrote, so its answer can wait until a majority
    /// holds it (stage 3).
    pub static WROTE: std::cell::Cell<i64>;
}
use serde::{Deserialize, Serialize};

/// Tables each node keeps for itself (besides the cluster's own). The project's nodes are one
/// service, so a sign-in on one is good on all (a write passed on to the primary carries it), and
/// they share the password and name secrets (`opaque-setup.bin`, `name-key.bin`); each keeps its
/// own node key for signing what it sends.
///
/// What says who reported whom stays on the node that took the report (ADR 0028 decision 7,
/// safety review M7): the reports, who started each child-safety hold, which reporters keep
/// reporting together, and the message stops a report set. Only what was decided (scores,
/// states, strikes, holds, verdicts, the log) is copied. The cost: a node that takes over as
/// primary scores from the reports it took itself.
pub const NODE_LOCAL: &[&str] = &[
    "reports",
    "hold_starters",
    "co_reports",
    "message_stops",
    "photo_work",
    "photo_work_photos",
    "photo_seen",
    // Storage nodes' request counters and last contact (pool/protocol.rs).
    "pool_seen",
];

/// Drops the change notes on node-local tables that an older node may have set up when it still
/// copied them, so nothing about reports goes into the log again.
pub fn drop_local_triggers(conn: &Connection) -> rusqlite::Result<()> {
    for table in NODE_LOCAL {
        for when in ["insert", "update", "delete"] {
            conn.execute_batch(&format!(
                "DROP TRIGGER IF EXISTS \"cluster_{when}_{table}\";"
            ))?;
        }
    }
    Ok(())
}
const OWN: &[&str] = &[
    "cluster_log",
    "cluster_state",
    "cluster_changes",
    "cluster_quiet",
];

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS cluster_log (
    seq        INTEGER PRIMARY KEY,
    term       INTEGER NOT NULL,
    changeset  BLOB NOT NULL,
    created_ms INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS cluster_state (
    k TEXT PRIMARY KEY,
    v INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS cluster_changes (
    id  INTEGER PRIMARY KEY AUTOINCREMENT,
    tbl TEXT NOT NULL,
    pk  TEXT NOT NULL
);
-- One row while a node applies the log: the triggers then record nothing.
CREATE TABLE IF NOT EXISTS cluster_quiet (one INTEGER PRIMARY KEY);";

#[derive(Debug, PartialEq, Eq)]
pub enum ClusterError {
    /// A log entry out of order: not the next one this node expects.
    OutOfOrder {
        have: i64,
        got: i64,
    },
    /// An entry from an older term than one already applied (a replay, or an old primary).
    OldTerm {
        have: i64,
        got: i64,
    },
    /// This node holds a different entry at a number the primary sent: it is no longer a copy of
    /// the primary and needs a fresh copy from a backup.
    Diverged {
        seq: i64,
    },
    /// A change this node cannot read (not a log entry of this layout).
    Malformed,
    Db(String),
}

impl From<rusqlite::Error> for ClusterError {
    fn from(e: rusqlite::Error) -> Self {
        ClusterError::Db(e.to_string())
    }
}

/// A value as SQLite holds it.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
enum Val {
    Null,
    Int(i64),
    Real(f64),
    Text(String),
    Blob(Vec<u8>),
}

impl From<Value> for Val {
    fn from(v: Value) -> Self {
        match v {
            Value::Null => Val::Null,
            Value::Integer(i) => Val::Int(i),
            Value::Real(f) => Val::Real(f),
            Value::Text(t) => Val::Text(t),
            Value::Blob(b) => Val::Blob(b),
        }
    }
}

impl From<&Val> for Value {
    fn from(v: &Val) -> Self {
        match v {
            Val::Null => Value::Null,
            Val::Int(i) => Value::Integer(*i),
            Val::Real(f) => Value::Real(*f),
            Val::Text(t) => Value::Text(t.clone()),
            Val::Blob(b) => Value::Blob(b.clone()),
        }
    }
}

/// One changed row: its key, and the row as it now is (none: it is gone).
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
struct Change {
    tbl: String,
    pk: Vec<Val>,
    row: Option<Vec<(String, Val)>>,
}

fn copied_tables(conn: &Connection) -> rusqlite::Result<Vec<String>> {
    let mut stmt = conn.prepare(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    )?;
    let names: Vec<String> = stmt
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(names
        .into_iter()
        .filter(|n| !NODE_LOCAL.contains(&n.as_str()) && !OWN.contains(&n.as_str()))
        .collect())
}

/// (columns, primary key columns in key order) of a table.
fn columns(conn: &Connection, table: &str) -> rusqlite::Result<(Vec<String>, Vec<String>)> {
    let mut stmt = conn.prepare(&format!(
        "SELECT name, pk FROM pragma_table_info('{table}') ORDER BY cid"
    ))?;
    let mut cols = Vec::new();
    let mut pk = Vec::new();
    for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))? {
        let (name, pos) = row?;
        if pos > 0 {
            pk.push((pos, name.clone()));
        }
        cols.push(name);
    }
    pk.sort();
    Ok((cols, pk.into_iter().map(|(_, n)| n).collect()))
}

/// The key of a row as JSON the trigger can build (`[type, value]` per key column, blobs in hex):
/// keys are small, the rows themselves are read in Rust at logging time.
fn key_json(side: &str, pk: &[String]) -> String {
    let parts: Vec<String> = pk
        .iter()
        .map(|c| {
            format!(
                "json_array(typeof({side}.\"{c}\"), CASE typeof({side}.\"{c}\") WHEN 'blob' THEN hex({side}.\"{c}\") ELSE {side}.\"{c}\" END)"
            )
        })
        .collect();
    format!("json_array({})", parts.join(", "))
}

/// Creates the schema and a trigger on every copied table (again on each start, so tables and
/// columns added since are covered). Each trigger notes only which row changed.
pub fn init(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(SCHEMA)?;
    drop_local_triggers(conn)?;
    for table in copied_tables(conn)? {
        let (_, pk) = columns(conn, &table)?;
        if pk.is_empty() {
            continue;
        }
        let quiet = "WHEN NOT EXISTS (SELECT 1 FROM cluster_quiet)";
        let mut sql = String::new();
        for (when, sides) in [
            ("INSERT", vec!["NEW"]),
            ("UPDATE", vec!["OLD", "NEW"]),
            ("DELETE", vec!["OLD"]),
        ] {
            let name = format!("cluster_{}_{}", when.to_lowercase(), table);
            let body: String = sides
                .iter()
                .map(|side| {
                    format!(
                        "INSERT INTO cluster_changes (tbl, pk) VALUES ('{table}', {});",
                        key_json(side, &pk)
                    )
                })
                .collect();
            sql.push_str(&format!(
                "DROP TRIGGER IF EXISTS {name};
                 CREATE TRIGGER {name} AFTER {when} ON \"{table}\" {quiet} BEGIN {body} END;"
            ));
        }
        conn.execute_batch(&sql)?;
    }
    Ok(())
}

/// Drops the triggers and notes: a node leaving the cluster (or a backup of one started alone).
pub fn uninstall(conn: &Connection) -> rusqlite::Result<()> {
    let mut stmt = conn.prepare(
        "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'cluster_%'",
    )?;
    let names: Vec<String> = stmt
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for n in names {
        conn.execute_batch(&format!("DROP TRIGGER IF EXISTS \"{n}\";"))?;
    }
    conn.execute_batch("DELETE FROM cluster_changes; DELETE FROM cluster_state;")
}

/// Whether this database was ever part of a cluster.
pub fn installed(conn: &Connection) -> rusqlite::Result<bool> {
    Ok(conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'cluster_%' LIMIT 1",
            [],
            |_| Ok(()),
        )
        .optional()?
        .is_some())
}

fn json_val(j: &Json) -> Result<Val, ClusterError> {
    let bad = || ClusterError::Malformed;
    let a = j.as_array().ok_or_else(bad)?;
    let (ty, v) = (
        a.first().and_then(Json::as_str).ok_or_else(bad)?,
        a.get(1).ok_or_else(bad)?,
    );
    Ok(match ty {
        "null" => Val::Null,
        "integer" => Val::Int(v.as_i64().ok_or_else(bad)?),
        "real" => Val::Real(v.as_f64().ok_or_else(bad)?),
        "text" => Val::Text(v.as_str().ok_or_else(bad)?.to_string()),
        "blob" => Val::Blob(hex_decode(v.as_str().ok_or_else(bad)?).ok_or_else(bad)?),
        _ => return Err(bad()),
    })
}

fn hex_decode(s: &str) -> Option<Vec<u8>> {
    if !s.len().is_multiple_of(2) {
        return None;
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(s.get(i..i + 2)?, 16).ok())
        .collect()
}

fn where_pk(pk: &[String]) -> String {
    pk.iter()
        .enumerate()
        .map(|(i, c)| format!("\"{c}\" = ?{}", i + 1))
        .collect::<Vec<_>>()
        .join(" AND ")
}

/// The rows changed since the last call, read as they now are, as one log entry, written to the
/// log with the next number in the same transaction that clears exactly the notes it read. None:
/// nothing changed. All of it happens or none of it does.
pub fn log_changes(conn: &Connection, term: i64, now_ms: i64) -> Result<Option<i64>, ClusterError> {
    let tx = conn.unchecked_transaction()?;
    let notes: Vec<(i64, String, String)> = {
        let mut stmt = tx.prepare("SELECT id, tbl, pk FROM cluster_changes ORDER BY id")?;
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        rows.collect::<Result<_, _>>()?
    };
    let Some(last_id) = notes.last().map(|n| n.0) else {
        return Ok(None);
    };
    let mut seen = std::collections::BTreeSet::new();
    let mut changes = Vec::new();
    for (_, tbl, pk_json) in &notes {
        // A note left on a node-local table before it became one is never sent.
        if NODE_LOCAL.contains(&tbl.as_str()) || !seen.insert((tbl.clone(), pk_json.clone())) {
            continue;
        }
        let parsed: Vec<Json> =
            serde_json::from_str(pk_json).map_err(|_| ClusterError::Malformed)?;
        let pk: Vec<Val> = parsed.iter().map(json_val).collect::<Result<_, _>>()?;
        let (cols, pk_cols) = columns(&tx, tbl)?;
        let quoted: Vec<String> = cols.iter().map(|c| format!("\"{c}\"")).collect();
        let keys: Vec<Value> = pk.iter().map(Value::from).collect();
        let row: Option<Vec<Value>> = tx
            .query_row(
                &format!(
                    "SELECT {} FROM \"{tbl}\" WHERE {}",
                    quoted.join(", "),
                    where_pk(&pk_cols)
                ),
                params_from_iter(keys),
                |r| (0..cols.len()).map(|i| r.get::<_, Value>(i)).collect(),
            )
            .optional()?;
        changes.push(Change {
            tbl: tbl.clone(),
            pk,
            row: row.map(|vals| {
                cols.iter()
                    .cloned()
                    .zip(vals.into_iter().map(Val::from))
                    .collect()
            }),
        });
    }
    let bytes = postcard::to_allocvec(&changes).map_err(|_| ClusterError::Malformed)?;
    let (_, seq) = applied(&tx)?;
    let next = seq + 1;
    tx.execute(
        "INSERT INTO cluster_log (seq, term, changeset, created_ms) VALUES (?1, ?2, ?3, ?4)",
        params![next, term, bytes, now_ms],
    )?;
    set_state(&tx, "seq", next)?;
    set_state(&tx, "term", term)?;
    tx.execute("DELETE FROM cluster_changes WHERE id <= ?1", [last_id])?;
    tx.commit()?;
    Ok(Some(next))
}

/// Clears what changed without logging it (a copy's own small changes).
pub fn forget_changes(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute("DELETE FROM cluster_changes", [])?;
    Ok(())
}

/// A column name from a log entry, checked against the table's own columns before it goes into
/// SQL (entries come from another node, so nothing in them is trusted as SQL).
fn known<'a>(cols: &'a [String], name: &str) -> Result<&'a str, ClusterError> {
    cols.iter()
        .find(|c| c.as_str() == name)
        .map(String::as_str)
        .ok_or(ClusterError::Malformed)
}

fn apply_change(conn: &Connection, tables: &[String], c: &Change) -> Result<(), ClusterError> {
    // An older primary may still send report rows: this node keeps its own and skips them.
    if NODE_LOCAL.contains(&c.tbl.as_str()) {
        return Ok(());
    }
    let table = tables
        .iter()
        .find(|t| **t == c.tbl)
        .ok_or(ClusterError::Malformed)?;
    let (cols, pk_cols) = columns(conn, table)?;
    if c.pk.len() != pk_cols.len() || pk_cols.is_empty() {
        return Err(ClusterError::Malformed);
    }
    let keys: Vec<Value> = c.pk.iter().map(Value::from).collect();
    match &c.row {
        None => {
            conn.execute(
                &format!("DELETE FROM \"{table}\" WHERE {}", where_pk(&pk_cols)),
                params_from_iter(keys),
            )?;
        }
        Some(row) => {
            let mut names = Vec::with_capacity(row.len());
            for (n, _) in row {
                let n = known(&cols, n)?;
                if names.contains(&n) {
                    return Err(ClusterError::Malformed);
                }
                names.push(n);
            }
            let vals: Vec<Value> = row.iter().map(|(_, v)| Value::from(v)).collect();
            // The row's key must be the key the entry names.
            let row_key: Vec<Value> = pk_cols
                .iter()
                .map(|k| {
                    names
                        .iter()
                        .position(|n| n == k)
                        .map(|i| vals[i].clone())
                        .ok_or(ClusterError::Malformed)
                })
                .collect::<Result<_, _>>()?;
            if row_key != keys {
                return Err(ClusterError::Malformed);
            }
            let quoted: Vec<String> = names.iter().map(|n| format!("\"{n}\"")).collect();
            let marks: Vec<String> = (1..=names.len()).map(|i| format!("?{i}")).collect();
            let set: Vec<String> = names
                .iter()
                .filter(|n| !pk_cols.iter().any(|k| k == *n))
                .map(|n| format!("\"{n}\" = excluded.\"{n}\""))
                .collect();
            let conflict = pk_cols
                .iter()
                .map(|k| format!("\"{k}\""))
                .collect::<Vec<_>>()
                .join(", ");
            let action = if set.is_empty() {
                "NOTHING".to_string()
            } else {
                format!("UPDATE SET {}", set.join(", "))
            };
            conn.execute(
                &format!(
                    "INSERT INTO \"{table}\" ({}) VALUES ({}) ON CONFLICT({conflict}) DO {action}",
                    quoted.join(", "),
                    marks.join(", ")
                ),
                params_from_iter(vals),
            )?;
        }
    }
    Ok(())
}

fn state(conn: &Connection, k: &str) -> rusqlite::Result<i64> {
    Ok(conn
        .query_row("SELECT v FROM cluster_state WHERE k = ?1", [k], |r| {
            r.get(0)
        })
        .optional()?
        .unwrap_or(0))
}

fn set_state(conn: &Connection, k: &str, v: i64) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO cluster_state (k, v) VALUES (?1, ?2) ON CONFLICT(k) DO UPDATE SET v = ?2",
        params![k, v],
    )?;
    Ok(())
}

/// The last log entry this node holds: `(term, seq)`.
pub fn applied(conn: &Connection) -> rusqlite::Result<(i64, i64)> {
    Ok((state(conn, "term")?, state(conn, "seq")?))
}

/// The term this node has promised (a primary records it before taking writes, so a restart can
/// never go back to an older one).
pub fn promised(conn: &Connection) -> rusqlite::Result<i64> {
    Ok(state(conn, "promised")?.max(state(conn, "term")?))
}

pub fn promise(conn: &Connection, term: i64) -> rusqlite::Result<()> {
    set_state(conn, "promised", term)
}

/// Whether this node copies a primary (kept in the database, so the command line knows too).
pub fn is_copy(conn: &Connection) -> rusqlite::Result<bool> {
    if !installed(conn)? {
        return Ok(false);
    }
    Ok(state(conn, "copy")? == 1)
}

pub fn set_copy(conn: &Connection, copy: bool) -> rusqlite::Result<()> {
    set_state(conn, "copy", copy as i64)
}

/// The term of the entry this node holds at `seq` (None: none kept, trimmed or never there).
pub fn term_at(conn: &Connection, seq: i64) -> rusqlite::Result<Option<i64>> {
    conn.query_row("SELECT term FROM cluster_log WHERE seq = ?1", [seq], |r| {
        r.get(0)
    })
    .optional()
}

/// On another node: takes the primary's entry `seq` of `term`, whose previous entry has
/// `prev_term`. An entry already held is checked to be the same one (same term); a held entry
/// with a different term, or a previous entry that differs, means this node is no longer a copy.
/// Entries come strictly in order, never from an older term, all of each or none, applied with
/// foreign keys off (the primary's cascades come as their own changes).
pub fn apply(
    conn: &Connection,
    term: i64,
    seq: i64,
    prev_term: i64,
    changeset: &[u8],
    now_ms: i64,
) -> Result<(), ClusterError> {
    let (have_term, have_seq) = applied(conn)?;
    if seq <= have_seq {
        return match term_at(conn, seq)? {
            Some(t) if t != term => Err(ClusterError::Diverged { seq }),
            _ => Err(ClusterError::OutOfOrder {
                have: have_seq,
                got: seq,
            }),
        };
    }
    if term < have_term {
        return Err(ClusterError::OldTerm {
            have: have_term,
            got: term,
        });
    }
    if seq != have_seq + 1 {
        return Err(ClusterError::OutOfOrder {
            have: have_seq,
            got: seq,
        });
    }
    if seq > 1 {
        if let Some(t) = term_at(conn, seq - 1)? {
            if t != prev_term {
                return Err(ClusterError::Diverged { seq: seq - 1 });
            }
        }
    }
    let changes: Vec<Change> = if changeset.is_empty() {
        Vec::new()
    } else {
        postcard::from_bytes(changeset).map_err(|_| ClusterError::Malformed)?
    };
    let tables = copied_tables(conn)?;
    conn.execute_batch("PRAGMA foreign_keys = OFF;")?;
    let result = (|| -> Result<(), ClusterError> {
        let tx = conn.unchecked_transaction()?;
        tx.execute("INSERT OR IGNORE INTO cluster_quiet (one) VALUES (1)", [])?;
        for c in &changes {
            apply_change(&tx, &tables, c)?;
        }
        tx.execute("DELETE FROM cluster_quiet", [])?;
        tx.execute(
            "INSERT INTO cluster_log (seq, term, changeset, created_ms) VALUES (?1, ?2, ?3, ?4)",
            params![seq, term, changeset, now_ms],
        )?;
        set_state(&tx, "seq", seq)?;
        set_state(&tx, "term", term)?;
        tx.commit()?;
        Ok(())
    })();
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;
    result
}

/// Whether an entry touched a table (for refreshing what is kept in memory).
pub fn touches(changeset: &[u8], table: &str) -> bool {
    postcard::from_bytes::<Vec<Change>>(changeset).is_ok_and(|v| v.iter().any(|c| c.tbl == table))
}

/// How long log entries are kept once every node holds them (a day: enough for a node that was
/// away briefly; a longer absence starts from a backup). Deleted data leaves the log with them.
pub const KEEP_MS: i64 = 24 * 3600 * 1000;

/// Drops log entries every node holds (`held_by_all`) that are older than `before_ms`, keeping
/// the newest one (it is what the next entry is checked against).
pub fn trim(conn: &Connection, held_by_all: i64, before_ms: i64) -> rusqlite::Result<usize> {
    let (_, newest) = applied(conn)?;
    conn.execute(
        "DELETE FROM cluster_log WHERE seq <= ?1 AND seq < ?3 AND created_ms < ?2",
        params![held_by_all, before_ms, newest],
    )
}

/// Log entries after `seq`, oldest first, at most `limit` entries and about `max_bytes` (at least
/// one): `(term, seq, changeset)`.
pub fn since(
    conn: &Connection,
    seq: i64,
    limit: i64,
) -> rusqlite::Result<Vec<(i64, i64, Vec<u8>)>> {
    since_bytes(conn, seq, limit, usize::MAX)
}

pub fn since_bytes(
    conn: &Connection,
    seq: i64,
    limit: i64,
    max_bytes: usize,
) -> rusqlite::Result<Vec<(i64, i64, Vec<u8>)>> {
    let mut stmt = conn.prepare(
        "SELECT term, seq, changeset FROM cluster_log WHERE seq > ?1 ORDER BY seq LIMIT ?2",
    )?;
    let mut out = Vec::new();
    let mut size = 0usize;
    for row in stmt.query_map(params![seq, limit], |r| {
        Ok((r.get(0)?, r.get(1)?, r.get::<_, Vec<u8>>(2)?))
    })? {
        let row = row?;
        size += row.2.len();
        if !out.is_empty() && size > max_bytes {
            break;
        }
        out.push(row);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn node(name: &str) -> (Db, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!("wp-cluster-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = Db::open(&dir.join("waypoint.db")).unwrap();
        init(&db.0).unwrap();
        (db, dir)
    }

    fn rows(db: &Db, sql: &str) -> Vec<String> {
        let mut stmt = db.0.prepare(sql).unwrap();
        stmt.query_map([], |r| r.get::<_, String>(0))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    }

    /// Everything the primary logged since the copy's last entry, applied on the copy.
    fn ship(primary: &Db, copy: &Db) {
        let (_, have) = applied(&copy.0).unwrap();
        let mut prev = term_at(&primary.0, have).unwrap().unwrap_or(0);
        for (term, seq, cs) in since(&primary.0, have, 1000).unwrap() {
            apply(&copy.0, term, seq, prev, &cs, 0).unwrap();
            prev = term;
        }
    }

    fn write(primary: &Db, copy: &Db, sql: &str) {
        primary.0.execute_batch(sql).unwrap();
        log_changes(&primary.0, 1, 0).unwrap();
        ship(primary, copy);
    }

    const ACC: &str = "INSERT INTO accounts (account_id, username, password_file, kdf_version, created_ms) VALUES";

    #[test]
    fn a_write_on_the_primary_is_the_same_on_a_copy_sign_ins_included() {
        let (a, da) = node("a");
        let (b, db_) = node("b");
        write(&a, &b, &format!("{ACC} ('acc1', 'ana', x'00ff', 1, 1);
                       INSERT INTO sessions (token_hash, account_id, created_ms, expires_ms) VALUES (x'01', 'acc1', 1, 2);"));
        write(
            &a,
            &b,
            "UPDATE accounts SET username = 'anna' WHERE account_id = 'acc1';",
        );
        write(&a, &b, &format!("{ACC} ('acc2', 'ben', x'00', 1, 1); DELETE FROM accounts WHERE account_id = 'acc2';"));
        assert_eq!(
            rows(&b, "SELECT username || hex(password_file) FROM accounts"),
            vec!["anna00FF"]
        );
        assert_eq!(
            rows(&b, "SELECT hex(token_hash) FROM sessions"),
            vec!["01"],
            "a sign-in is good on every node"
        );
        assert_eq!(applied(&b.0).unwrap(), (1, 3));
        // Applying notes nothing on the copy.
        assert_eq!(log_changes(&b.0, 1, 0).unwrap(), None);
        let _ = (std::fs::remove_dir_all(da), std::fs::remove_dir_all(db_));
    }

    #[test]
    fn values_copy_exactly_and_a_large_value_stays_small_on_the_way() {
        let (a, da) = node("v");
        let (b, db_) = node("w");
        for d in [&a, &b] {
            d.0.execute(
                "CREATE TABLE IF NOT EXISTS t_vals (k INTEGER PRIMARY KEY, x REAL, b BLOB)",
                [],
            )
            .unwrap();
            init(&d.0).unwrap();
        }
        let big = vec![7u8; 3_000_000];
        a.0.execute(
            "INSERT INTO t_vals (k, x, b) VALUES (1, 0.30000000000000004, ?1)",
            [&big],
        )
        .unwrap();
        // Changing another column later sends the row as it now is, once.
        a.0.execute("UPDATE t_vals SET x = 0.1 + 0.2 WHERE k = 1", [])
            .unwrap();
        log_changes(&a.0, 1, 0).unwrap();
        let entries = since(&a.0, 0, 10).unwrap();
        assert!(
            entries[0].2.len() < big.len() + 10_000,
            "binary, not hex: {}",
            entries[0].2.len()
        );
        ship(&a, &b);
        let (x, n): (f64, i64) =
            b.0.query_row("SELECT x, length(b) FROM t_vals WHERE k = 1", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .unwrap();
        assert_eq!(
            x.to_bits(),
            (0.1f64 + 0.2).to_bits(),
            "a real number survives to the last bit"
        );
        assert_eq!(n, 3_000_000);
        let _ = (std::fs::remove_dir_all(da), std::fs::remove_dir_all(db_));
    }

    #[test]
    fn entries_apply_only_in_order_and_never_from_an_older_term() {
        let (a, da) = node("c");
        let (b, db_) = node("d");
        a.0.execute(&format!("{ACC} ('x', 'xan', x'00', 1, 1)"), [])
            .unwrap();
        log_changes(&a.0, 2, 0).unwrap();
        let (t, s, cs) = since(&a.0, 0, 1).unwrap().remove(0);
        assert_eq!(
            apply(&b.0, t, 2, 0, &cs, 0),
            Err(ClusterError::OutOfOrder { have: 0, got: 2 })
        );
        apply(&b.0, t, s, 0, &cs, 0).unwrap();
        assert_eq!(
            apply(&b.0, 1, 2, 2, &[], 0),
            Err(ClusterError::OldTerm { have: 2, got: 1 })
        );
        assert_eq!(
            apply(&b.0, t, s, 0, &cs, 0),
            Err(ClusterError::OutOfOrder { have: 1, got: 1 }),
            "never applied twice"
        );
        let _ = (std::fs::remove_dir_all(da), std::fs::remove_dir_all(db_));
    }

    #[test]
    fn a_copy_holding_a_different_entry_at_the_same_number_is_told_apart() {
        let (b, db_) = node("dv");
        apply(&b.0, 1, 1, 0, &[], 0).unwrap();
        // The new primary's entry 1 is from term 2: not the one B holds.
        assert_eq!(
            apply(&b.0, 2, 1, 0, &[], 0),
            Err(ClusterError::Diverged { seq: 1 })
        );
        // Entry 2 says its previous entry was from term 2; B's is from term 1.
        assert_eq!(
            apply(&b.0, 2, 2, 2, &[], 0),
            Err(ClusterError::Diverged { seq: 1 })
        );
        let _ = std::fs::remove_dir_all(db_);
    }

    #[test]
    fn an_entry_naming_a_table_column_or_key_this_node_does_not_have_is_refused_whole() {
        let (b, db_) = node("e");
        let one = |c: Change| postcard::to_allocvec(&vec![c]).unwrap();
        let t = |s: &str| Val::Text(s.into());
        let cases = vec![
            one(Change {
                tbl: "accounts".into(),
                pk: vec![t("x")],
                row: Some(vec![
                    ("account_id".into(), t("x")),
                    ("username = 1; --".into(), t("y")),
                ]),
            }),
            one(Change {
                tbl: "sqlite_master".into(),
                pk: vec![t("accounts")],
                row: None,
            }),
            one(Change {
                tbl: "cluster_state".into(),
                pk: vec![t("seq")],
                row: None,
            }),
            one(Change {
                tbl: "accounts".into(),
                pk: vec![t("x"), t("y")],
                row: None,
            }),
            one(Change {
                tbl: "accounts".into(),
                pk: vec![t("x")],
                row: Some(vec![("account_id".into(), t("other"))]),
            }),
            b"not postcard".to_vec(),
        ];
        for cs in cases {
            assert_eq!(apply(&b.0, 1, 1, 0, &cs, 0), Err(ClusterError::Malformed));
        }
        assert_eq!(applied(&b.0).unwrap(), (0, 0), "nothing applied");
        let _ = std::fs::remove_dir_all(db_);
    }

    #[test]
    fn real_writes_through_the_server_code_copy_exactly() {
        let (a, da) = node("f");
        let (b, db_) = node("g");
        write(&a, &b, &format!("{ACC} ('acc1', 'ana', x'00', 1, 1);"));
        a.set_profile("acc1", "Ana", "Hello", None, true, true, 5)
            .unwrap();
        log_changes(&a.0, 1, 0).unwrap();
        ship(&a, &b);
        let dump = |d: &Db| {
            rows(
                d,
                "SELECT display_name || '|' || bio || '|' || is_public FROM profiles",
            )
        };
        assert_eq!(dump(&a), dump(&b));
        assert_eq!(dump(&b), vec!["Ana|Hello|1"]);
        let _ = (std::fs::remove_dir_all(da), std::fs::remove_dir_all(db_));
    }

    #[test]
    fn the_log_keeps_what_any_node_still_lacks_anything_recent_and_the_newest() {
        let (a, da) = node("t");
        for i in 0..5 {
            a.0.execute(&format!("{ACC} ('x{i}', 'n{i}', x'00', 1, 1)"), [])
                .unwrap();
            log_changes(&a.0, 1, i * 1000).unwrap();
        }
        assert_eq!(trim(&a.0, 3, 2500).unwrap(), 3);
        assert_eq!(
            since(&a.0, 0, 10)
                .unwrap()
                .iter()
                .map(|e| e.1)
                .collect::<Vec<_>>(),
            vec![4, 5]
        );
        assert_eq!(trim(&a.0, 5, i64::MAX).unwrap(), 1, "the newest stays");
        assert_eq!(since(&a.0, 0, 10).unwrap().len(), 1);
        let _ = std::fs::remove_dir_all(da);
    }
}
