//! What a host runs from the command line: backups, a health check for Docker, `doctor`, and
//! numbers about the server. Nothing here shows or exports any person's data in the clear (there
//! is none to show: content is end-to-end encrypted), and `stats` gives counts only.

use crate::{Config, StartError};
use rusqlite::Connection;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

pub const DB_FILE: &str = "waypoint.db";
pub const SECRET_FILE: &str = "opaque-setup.bin";
pub const SERVER_KEY_FILE: &str = "server-identity.bin";
/// The ledger's name key (server/src/ledger.rs). Losing it means names can no longer be
/// labelled the same way, so it is backed up with the other secrets.
pub const NAME_KEY_FILE: &str = "name-key.bin";

/// Where the last backup's outcome is kept, in the data folder (the server and the backup job
/// both see it): when the last good one was made, and the last failure, for `doctor`, `stats`
/// and the owner's review page. Times, a folder name and an error line only.
pub const BACKUP_STATUS_FILE: &str = "backup-status.json";
/// The same for the copies sent off site: without it, copies that stop going out would be
/// noticed only on the day one is needed.
pub const OFFSITE_STATUS_FILE: &str = "offsite-status.json";

/// Copies the database (a consistent snapshot, taken while the server runs) and the secret
/// files into a new folder. Without the OPAQUE secret no one could log in again, so it is
/// always copied with the database. The folder must not exist yet.
///
/// Everything is written to a hidden `.<name>.partial` folder beside it, checked
/// ([verify_backup]) and only then renamed into place, so a failed backup (a full disk, an I/O
/// error, a crash part way) leaves no folder behind: it is never counted as that day's backup,
/// never sent off site, and the next run tries again (review 2026-11-17). The outcome is noted
/// in [BACKUP_STATUS_FILE].
pub fn backup(config: &Config, dest: &Path) -> Result<Vec<PathBuf>, String> {
    if dest.exists() {
        return Err(format!(
            "{} already exists; choose a new folder",
            dest.display()
        ));
    }
    let name = dest
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .ok_or_else(|| format!("{} is not a folder name", dest.display()))?;
    let partial = dest.with_file_name(format!(".{name}.partial"));
    // Half-made folders an earlier day's killed run left behind are this program's own: they
    // would otherwise stay for ever as an extra copy of the database and secrets, never rotated
    // (review 2026-11-25, server LOW 9).
    if let Some(parent) = dest.parent() {
        if let Ok(entries) = std::fs::read_dir(parent) {
            for e in entries.flatten() {
                let n = e.file_name().to_string_lossy().into_owned();
                if n.starts_with('.') && n.ends_with(".partial") && e.path().is_dir() {
                    let _ = std::fs::remove_dir_all(e.path());
                }
            }
        }
    }
    let made = backup_into(config, &partial).and_then(|files| {
        verify_backup(&partial)?;
        std::fs::rename(&partial, dest)
            .map_err(|e| format!("cannot put the backup in place: {e}"))?;
        Ok(files
            .iter()
            .filter_map(|f| f.file_name())
            .map(|f| dest.join(f))
            .collect::<Vec<_>>())
    });
    if made.is_err() {
        let _ = std::fs::remove_dir_all(&partial);
    }
    note_backup(config, &name, made.as_ref().err());
    made
}

pub(crate) fn backup_into(config: &Config, dest: &Path) -> Result<Vec<PathBuf>, String> {
    // A partial folder left by a run that was killed is begun again.
    if dest.exists() {
        std::fs::remove_dir_all(dest)
            .map_err(|e| format!("cannot clear {}: {e}", dest.display()))?;
    }
    std::fs::create_dir_all(dest).map_err(|e| format!("cannot create {}: {e}", dest.display()))?;
    let db = config.data_dir.join(DB_FILE);
    let conn = Connection::open(&db).map_err(|e| format!("cannot open the database: {e}"))?;
    let target = dest.join(DB_FILE);
    conn.execute("VACUUM INTO ?1", [target.to_string_lossy()])
        .map_err(|e| format!("snapshot failed: {e}"))?;
    let mut written = vec![target];
    // The list of deleted accounts goes with every backup (deletions.rs).
    for name in [
        SECRET_FILE,
        SERVER_KEY_FILE,
        NAME_KEY_FILE,
        crate::deletions::FILE,
    ] {
        let from = config.data_dir.join(name);
        if from.exists() {
            let to = dest.join(name);
            // Read and write rather than copy: copying also tries to copy the file's permissions,
            // which a Windows folder shared into Docker refuses (the secret then arrived empty).
            let bytes = std::fs::read(&from).map_err(|e| format!("cannot read {name}: {e}"))?;
            // Owner-only where the file system allows it (security check 2026-11-17, L7).
            crate::write_private(&to, &bytes).map_err(|e| format!("cannot write {name}: {e}"))?;
            if std::fs::metadata(&to).map(|m| m.len()).unwrap_or(0) != bytes.len() as u64 {
                return Err(format!("{name} did not copy whole"));
            }
            written.push(to);
        }
    }
    Ok(written)
}

/// Whether [folder] holds a backup that can be restored: the database opens and passes SQLite's
/// own check, and every secret (the login secret, the server's key and the name key) is there
/// and not empty (review 2026-11-25, server LOW 9). Off-site copies refuse a folder that fails
/// it.
pub fn verify_backup(folder: &Path) -> Result<(), String> {
    let db = folder.join(DB_FILE);
    if !db.is_file() {
        return Err(format!(
            "{} has no {DB_FILE}; this is not a whole backup",
            folder.display()
        ));
    }
    let conn = Connection::open_with_flags(&db, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
        .map_err(|e| format!("the backup's database does not open: {e}"))?;
    let check: String = conn
        .query_row("PRAGMA quick_check", [], |r| r.get(0))
        .map_err(|e| format!("the backup's database cannot be checked: {e}"))?;
    if check != "ok" {
        return Err(format!("the backup's database is damaged: {check}"));
    }
    for name in [SECRET_FILE, SERVER_KEY_FILE, NAME_KEY_FILE] {
        if std::fs::metadata(folder.join(name))
            .map(|m| m.len())
            .unwrap_or(0)
            == 0
        {
            return Err(format!(
                "{} has no {name}; this is not a whole backup",
                folder.display()
            ));
        }
    }
    Ok(())
}

/// The last backup's outcome, as [BACKUP_STATUS_FILE] keeps it.
#[derive(Debug, Default, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct BackupStatus {
    /// When the last good backup was made, and its folder's name.
    pub ok_ms: Option<u64>,
    pub ok_folder: Option<String>,
    /// When the last backup failed, and why (a file system or database error, nobody's data).
    pub failed_ms: Option<u64>,
    pub error: Option<String>,
}

impl BackupStatus {
    /// Whether the newest attempt failed, or the last good backup is older than two days.
    pub fn needs_attention(&self, now_ms: u64) -> bool {
        let stale = match self.ok_ms {
            Some(ok) => now_ms.saturating_sub(ok) > 2 * 86_400_000,
            None => true,
        };
        stale || self.failed_last()
    }

    fn failed_last(&self) -> bool {
        match (self.failed_ms, self.ok_ms) {
            (Some(f), Some(o)) => f > o,
            (Some(_), None) => true,
            _ => false,
        }
    }

    /// One plain line about it, for `doctor` and the review page.
    pub fn line(&self, now_ms: u64) -> String {
        self.line_as("backup", now_ms)
    }

    /// The same, saying `what` was made or sent.
    pub fn line_as(&self, what: &str, now_ms: u64) -> String {
        let ago = |ms: u64| {
            let h = now_ms.saturating_sub(ms) / 3_600_000;
            if h < 48 {
                format!("{h} hours ago")
            } else {
                format!("{} days ago", h / 24)
            }
        };
        let mut out = match (self.ok_ms, &self.ok_folder) {
            (Some(ms), Some(f)) => format!("last good {what} {} ({f})", ago(ms)),
            (Some(ms), None) => format!("last good {what} {}", ago(ms)),
            _ => format!("no good {what} made yet"),
        };
        if let (Some(f), true) = (self.failed_ms, self.failed_last()) {
            out += &format!(
                "; the last one FAILED {}: {}",
                ago(f),
                self.error.as_deref().unwrap_or("no reason given")
            );
        }
        out
    }
}

/// The last backup's outcome on this server, if a backup has ever run.
pub fn backup_status(config: &Config) -> Option<BackupStatus> {
    read_status(config, BACKUP_STATUS_FILE)
}

fn read_status(config: &Config, file: &str) -> Option<BackupStatus> {
    let bytes = std::fs::read(config.data_dir.join(file)).ok()?;
    serde_json::from_slice(&bytes).ok()
}

/// Notes how sending the day's off-site copy went.
pub fn note_offsite(config: &Config, name: &str, error: Option<&String>) {
    note(config, OFFSITE_STATUS_FILE, name, error);
}

/// The last off-site copy's outcome, if one was ever tried.
pub fn offsite_status(config: &Config) -> Option<BackupStatus> {
    read_status(config, OFFSITE_STATUS_FILE)
}

/// How many days a safety copy made before an update is kept: no longer than the privacy policy
/// lets any copy of the server live.
const SAFETY_COPY_DAYS: i64 = 30;

/// Removes the safety copies made before updates and rebuilds (`before-*`, `pre-*` and `post-*`
/// folders) older than that, going by the date in their name: notes of deleted accounts are
/// written into every copy, so a folder's own time says nothing. Only a folder holding a server
/// file is removed, never a link; the daily copies are the backup runner's to remove. Returns the
/// names removed.
pub fn prune_safety_copies(backups: &Path, now_ms: u64) -> Result<Vec<String>, String> {
    let today = crate::maps::days_since_epoch(crate::maps::day_number(now_ms));
    let entries = std::fs::read_dir(backups)
        .map_err(|e| format!("cannot read {}: {e}", backups.display()))?;
    let mut removed = Vec::new();
    for entry in entries.flatten() {
        if !entry.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        let Some(made) = safety_copy_day(&name) else {
            continue;
        };
        let folder = entry.path();
        let ours = [DB_FILE, SECRET_FILE, SERVER_KEY_FILE, NAME_KEY_FILE]
            .iter()
            .any(|f| folder.join(f).is_file());
        if !ours || today - made <= SAFETY_COPY_DAYS {
            continue;
        }
        std::fs::remove_dir_all(&folder).map_err(|e| format!("cannot remove {name}: {e}"))?;
        removed.push(name);
    }
    Ok(removed)
}

/// The day a safety copy's name says it was made, as days since 1970.
fn safety_copy_day(name: &str) -> Option<i64> {
    if !["before-", "pre-", "post-"]
        .iter()
        .any(|p| name.starts_with(p))
    {
        return None;
    }
    let date: u32 = name
        .split('-')
        .rev()
        .find(|part| part.len() == 8 && part.bytes().all(|b| b.is_ascii_digit()))?
        .parse()
        .ok()?;
    let (year, month, day) = (date / 10_000, date / 100 % 100, date % 100);
    ((2020..2100).contains(&year) && (1..=12).contains(&month) && (1..=31).contains(&day))
        .then(|| crate::maps::days_since_epoch(date))
}

fn note_backup(config: &Config, folder: &str, error: Option<&String>) {
    note(config, BACKUP_STATUS_FILE, folder, error);
}

fn note(config: &Config, file: &str, folder: &str, error: Option<&String>) {
    let mut s = read_status(config, file).unwrap_or_default();
    let now = crate::now_ms();
    match error {
        None => {
            s.ok_ms = Some(now);
            s.ok_folder = Some(folder.to_string());
        }
        Some(e) => {
            s.failed_ms = Some(now);
            s.error = Some(e.chars().take(300).collect());
        }
    }
    if let Ok(bytes) = serde_json::to_vec(&s) {
        let path = config.data_dir.join(file);
        let tmp = config.data_dir.join(format!("{file}.part"));
        if crate::write_private(&tmp, &bytes).is_ok() {
            let _ = std::fs::rename(&tmp, &path);
        }
    }
}

/// Whether a file a backup must hold can be used, from what looking for it `found`. A backup the
/// server's user may not read is said to be just that, so nobody throws a good one away as broken.
fn backup_file(from: &Path, name: &str, found: std::io::Result<bool>) -> Result<(), String> {
    match found {
        Ok(true) => Ok(()),
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(format!(
            "cannot read {} ({e}); the user the server runs as must be able to read the folder",
            from.display()
        )),
        _ => Err(format!(
            "{} has no {name}; this is not a Waypoint backup",
            from.display()
        )),
    }
}

/// Puts a backup folder back into an empty data folder. Refuses to overwrite anything: stop the
/// server and move the old data aside first. Everyone has to sign in again afterwards.
pub fn restore(config: &Config, from: &Path) -> Result<(), String> {
    for name in [DB_FILE, SECRET_FILE] {
        let found = std::fs::metadata(from.join(name)).map(|m| m.is_file());
        backup_file(from, name, found)?;
    }
    std::fs::create_dir_all(&config.data_dir)
        .map_err(|e| format!("cannot create the data folder: {e}"))?;
    // The journals too: one left by a database that was moved aside would be read into the
    // restored one.
    let journals = ["-wal", "-shm", "-journal"].map(|end| format!("{DB_FILE}{end}"));
    let files = [DB_FILE, SECRET_FILE, SERVER_KEY_FILE, NAME_KEY_FILE];
    for name in files.into_iter().chain(journals.iter().map(String::as_str)) {
        if config.data_dir.join(name).exists() {
            return Err(format!(
                "{} already holds {name}; stop the server and move the old data aside first",
                config.data_dir.display()
            ));
        }
    }
    // Accounts deleted since this backup was taken are deleted again when the server next opens
    // the database: what this folder already knows of them, and what the backup carries.
    // Done first: if it fails, nothing has been restored and the command can simply be run again.
    crate::deletions::carry_over(from, &config.data_dir)?;
    for name in files {
        let src = from.join(name);
        if src.exists() {
            // Owner-only, whatever the source's permissions; read and write rather than copy,
            // as in backup_into.
            let bytes = std::fs::read(&src).map_err(|e| format!("cannot read {name}: {e}"))?;
            crate::write_private(&config.data_dir.join(name), &bytes)
                .map_err(|e| format!("cannot copy {name}: {e}"))?;
        }
    }
    if let Err(e) = settle_restored(&config.data_dir.join(DB_FILE)) {
        // Taken away again, so the command can be run with another backup.
        for name in files.into_iter().chain(journals.iter().map(String::as_str)) {
            let _ = std::fs::remove_file(config.data_dir.join(name));
        }
        return Err(e);
    }
    // An older backup does not know about pool copies made since: no drop orders until the
    // operator says this is the data they meant (ADR 0035).
    crate::pool::store::start_recovery(&config.data_dir)
        .map_err(|e| format!("cannot mark the storage pool as recovering: {e}"))?;
    // Requests from storage nodes captured before the restore must not work again.
    raise_pool_counters(&config.data_dir.join(DB_FILE))
        .map_err(|e| format!("cannot protect the storage pool's counters: {e}"))?;
    Ok(())
}

/// Checks the restored database and ends every sign-in in it. A backup is from the past: it
/// holds sessions ended since, and trusts the keys of devices removed since, so each phone signs
/// in with the password (or a passkey) again.
fn settle_restored(db: &Path) -> Result<(), String> {
    let damaged = |e: rusqlite::Error| format!("the backup's database cannot be used: {e}");
    let conn = Connection::open(db).map_err(damaged)?;
    let check: String = conn
        .query_row("PRAGMA quick_check", [], |r| r.get(0))
        .map_err(damaged)?;
    if check != "ok" {
        return Err(format!("the backup's database is damaged: {check}"));
    }
    for table in ["sessions", "device_trust"] {
        let there: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1)",
                [table],
                |r| r.get(0),
            )
            .map_err(damaged)?;
        if there {
            conn.execute(&format!("DELETE FROM {table}"), [])
                .map_err(damaged)?;
        }
    }
    Ok(())
}

/// The doctor's line on the storage pool: bad when it is on and the newest complete copy made with
/// the present key is more than two days old, and when it is off while nodes are in it or asking
/// (as after a recovery that did not put the setting back: nothing new is being kept).
fn pool_line(config: &Config, db: &crate::db::Db) -> (bool, String) {
    let now = crate::now_ms() as i64;
    let present = crate::pool::work::backup_key(config).map(|k| crate::pool::work::key_id(&k));
    let h = match crate::pool::work::health(db, present.as_deref()) {
        Ok(h) => h,
        Err(e) => {
            return (
                false,
                format!("storage pool: its records cannot be read ({e})"),
            )
        }
    };
    let day = |ms: i64| ms.div_euclid(86_400_000);
    // A copy dated after today means a clock is or was wrong: that is not "fresh" either.
    let fresh = h
        .newest_complete
        .is_some_and(|made| (0..=2).contains(&(day(now) - day(made))));
    let idle = !config.pool && h.approved + h.waiting > 0;
    (
        if config.pool { fresh } else { !idle },
        format!(
            "storage pool ({}): {} approved nodes, {} waiting; {} complete copies of the server, newest {}{}",
            if config.pool { "on" } else { "off" },
            h.approved,
            h.waiting,
            h.complete,
            h.newest_complete
                .map_or_else(|| "none yet".to_string(), crate::pool::work::when),
            if idle {
                "; no new copies are made until WAYPOINT_POOL=on is set (or block the nodes)"
            } else if config.pool {
                "; keep the backup key written down away from this server, or no copy can be opened"
            } else {
                ""
            }
        ),
    )
}

/// Raises every storage node's request counter to now (a node's counter is at least the time).
fn raise_pool_counters(db: &Path) -> rusqlite::Result<()> {
    let c = Connection::open(db)?;
    let has: i64 = c.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'pool_seen'",
        [],
        |r| r.get(0),
    )?;
    if has > 0 {
        let now = i64::try_from(crate::now_ms()).unwrap_or(i64::MAX);
        c.execute("UPDATE pool_seen SET counter = MAX(counter, ?1)", [now])?;
    }
    Ok(())
}

/// One line per check: (passed, what was checked).
pub fn doctor(config: &Config) -> Vec<(bool, String)> {
    let mut out = Vec::new();
    let dir = &config.data_dir;
    let probe = dir.join(".doctor-probe");
    let writable = std::fs::create_dir_all(dir).is_ok()
        && std::fs::write(&probe, b"ok").is_ok()
        && std::fs::remove_file(&probe).is_ok();
    out.push((
        writable,
        format!("data folder {} is writable", dir.display()),
    ));
    if let Some(url) = &config.smtp_url {
        out.push((
            crate::email::sends_safely(url),
            "email: WAYPOINT_SMTP_URL encrypts what it sends (smtps:// or ?tls=required)".into(),
        ));
    }
    let mut fingerprint = None;
    match crate::AppState::open(config.clone()) {
        Ok(state) => {
            fingerprint = Some(waypoint_core::identity::fingerprint_hex(
                &state.server_key.public().fingerprint(),
            ));
            out.push((true, "database and server secrets open".into()));
        }
        Err(e) => out.push((false, format!("cannot start: {e}"))),
    }
    if let Some(free) = free_space_mb(dir) {
        out.push((
            free >= 1024,
            format!("{free} MB free where the data is kept (keep at least 1024)"),
        ));
    }
    let secret = dir.join(SECRET_FILE).is_file();
    out.push((
        secret,
        format!("{SECRET_FILE} exists (back it up: without it no one can log in)"),
    ));
    let now = crate::now_ms();
    // 2026-01-01; a clock before that is wrong and breaks session expiry.
    out.push((now > 1_767_225_600_000, "the clock looks right".into()));
    match &config.public_url {
        Some(u) => out.push((
            u.starts_with("https://"),
            format!("public address {u} uses https"),
        )),
        None => out.push((
            false,
            "WAYPOINT_PUBLIC_URL is not set (profile links need it)".into(),
        )),
    }
    if let (Some(u), Some(mine)) = (&config.public_url, &fingerprint) {
        out.push(match public_fingerprint(u) {
            Ok(theirs) if &theirs == mine => (true, format!("{u} reaches this server (same server key)")),
            Ok(_) => (false, format!("{u} reaches a DIFFERENT Waypoint server: stop the old one or point the tunnel here")),
            Err(e) => (false, format!("{u} cannot be reached from here: {e}")),
        });
    }
    if let Some(b) = backup_status(config) {
        out.push((!b.needs_attention(now), b.line(now)));
    }
    if let Some(o) = offsite_status(config) {
        out.push((!o.needs_attention(now), o.line_as("off-site copy", now)));
    }
    // Read-only: a missing database must not be created by looking at it.
    if let Ok(conn) = Connection::open_with_flags(
        dir.join(DB_FILE),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    ) {
        let db = crate::db::Db(conn);
        out.extend(crate::cybertip_cases::doctor_lines(&db));
        // Said only when the pool is on or was used: otherwise there is nothing to say. On with no
        // nodes is said too: nothing is kept anywhere then.
        let nodes = crate::pool::store::nodes(&db).map_or(0, |n| n.len());
        if config.pool && crate::pool::work::backup_key(config).is_none() {
            out.push((
                false,
                "storage pool: on, but WAYPOINT_OFFSITE_KEY is missing or not usable, so nothing is kept".into(),
            ));
        } else if config.pool || nodes > 0 {
            out.push(pool_line(config, &db));
        }
        if nodes > 0 && crate::pool::store::in_recovery(dir) {
            out.push((
                false,
                "the storage pool is in recovery after a restore: nothing is made or deleted until `waypoint-server pool resume`".into(),
            ));
        }
    }
    out.push((
        !config.bind.starts_with("0.0.0.0") || config.client_address_header().is_some(),
        format!(
            "listening on {}{}",
            config.bind,
            match (&config.client_ip_header, config.trust_cloudflare) {
                (Some(h), _) => format!(" behind a front proxy (client address from {h})"),
                (None, true) => " behind Cloudflare".to_string(),
                (None, false) => String::new(),
            }
        ),
    ));
    out
}

/// The server key fingerprint the public address answers with, from its signed manifest.
fn public_fingerprint(url: &str) -> Result<String, String> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())?;
    rt.block_on(async {
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(10))
            .build()
            .map_err(|e| e.to_string())?;
        let r = client
            .get(format!("{}/v1/manifest", url.trim_end_matches('/')))
            .send()
            .await
            .map_err(|e| format!("no answer ({e})"))?;
        if !r.status().is_success() {
            return Err(format!("it answered {}", r.status()));
        }
        let v: serde_json::Value = r
            .json()
            .await
            .map_err(|_| "its answer is not a Waypoint manifest".to_string())?;
        let body: serde_json::Value = v["signed_body"]
            .as_str()
            .and_then(|b| serde_json::from_str(b).ok())
            .unwrap_or(serde_json::Value::Null);
        body["server_fingerprint"]
            .as_str()
            .map(str::to_string)
            .ok_or_else(|| "its answer is not a Waypoint manifest".to_string())
    })
}

/// Free and total bytes of the disk holding `dir` (Linux and macOS, so in Docker too).
#[cfg(unix)]
pub(crate) fn disk_space(dir: &Path) -> Option<(u64, u64)> {
    let st = rustix::fs::statvfs(dir).ok()?;
    Some((st.f_bavail * st.f_frsize, st.f_blocks * st.f_frsize))
}

#[cfg(not(unix))]
pub(crate) fn disk_space(_dir: &Path) -> Option<(u64, u64)> {
    None
}

/// Free space in megabytes on the disk holding `dir`.
fn free_space_mb(dir: &Path) -> Option<u64> {
    disk_space(dir).map(|(free, _)| free / 1_048_576)
}

/// Counts only: how many accounts, sessions, stored items, and how much space. No names.
pub fn stats(config: &Config) -> Result<Vec<(String, i64)>, StartError> {
    let conn = Connection::open(config.data_dir.join(DB_FILE)).map_err(StartError::Db)?;
    let mut out = Vec::new();
    for (label, sql) in STAT_QUERIES {
        let n: i64 = conn.query_row(sql, [], |r| r.get(0)).unwrap_or(0);
        out.push((label.to_string(), n));
    }
    if let Some(ok) = backup_status(config).and_then(|b| b.ok_ms) {
        out.push((
            "hours since the last good backup".to_string(),
            (crate::now_ms().saturating_sub(ok) / 3_600_000) as i64,
        ));
    }
    Ok(out)
}

const STAT_QUERIES: &[(&str, &str)] = &[
    ("accounts", "SELECT COUNT(*) FROM accounts"),
    ("sessions (devices)", "SELECT COUNT(*) FROM sessions"),
    (
        "stored items",
        "SELECT COUNT(*) FROM blobs WHERE deleted = 0",
    ),
    (
        "stored bytes",
        "SELECT COALESCE(SUM(size), 0) FROM blobs WHERE deleted = 0",
    ),
    (
        "public profiles",
        "SELECT COUNT(*) FROM profiles WHERE is_public = 1",
    ),
    ("follows", "SELECT COUNT(*) FROM follows WHERE accepted = 1"),
    (
        "child-safety reports waiting to be sent",
        "SELECT COUNT(*) FROM cybertip_cases WHERE state IN ('queued', 'open', 'finishing')",
    ),
    (
        "child-safety reports sent",
        "SELECT COUNT(*) FROM cybertip_cases WHERE state = 'sent'",
    ),
];

/// For Docker's health check: asks the running server for /v1/health over plain HTTP on its own
/// address. True when it answers "ok".
pub fn health_check(bind: &str) -> bool {
    let addr = bind.replace("0.0.0.0", "127.0.0.1");
    let Ok(mut s) = std::net::TcpStream::connect(&addr) else {
        return false;
    };
    let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(3)));
    let req = format!("GET /v1/health HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n");
    if s.write_all(req.as_bytes()).is_err() {
        return false;
    }
    let mut reply = String::new();
    let _ = s.read_to_string(&mut reply);
    reply.starts_with("HTTP/1.1 200") && reply.ends_with("ok")
}

/// Every table and column that still holds `needle` (an account id, for example), as
/// "table.column: count". Used to check that deleting an account leaves nothing of it behind.
pub fn rows_mentioning(db: &crate::db::Db, needle: &str) -> Vec<String> {
    let mut out = Vec::new();
    let tables: Vec<String> = match db
        .0
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
    {
        Ok(mut st) => st
            .query_map([], |r| r.get(0))
            .and_then(|rows| rows.collect())
            .unwrap_or_default(),
        Err(_) => return vec!["cannot list tables".into()],
    };
    for t in tables {
        let cols: Vec<String> = match db
            .0
            .prepare(&format!("SELECT name FROM pragma_table_info('{t}')"))
        {
            Ok(mut st) => st
                .query_map([], |r| r.get(0))
                .and_then(|rows| rows.collect())
                .unwrap_or_default(),
            Err(_) => continue,
        };
        for c in cols {
            let n: i64 =
                db.0.query_row(
                    &format!("SELECT COUNT(*) FROM {t} WHERE instr(CAST({c} AS TEXT), ?1) > 0"),
                    [needle],
                    |r| r.get(0),
                )
                .unwrap_or(0);
            if n > 0 {
                out.push(format!("{t}.{c}: {n}"));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A data folder inside a folder of the test's own, where its backups go too: a backup clears
    /// half-made folders beside its destination, so tests must not share that place (they did, and
    /// one now and then deleted another's backup while it was being made).
    fn config(tag: &str) -> Config {
        let root = std::env::temp_dir().join(format!("waypoint-ops-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        Config::for_tests(root.join("data"))
    }

    #[test]
    fn a_backup_that_may_not_be_read_is_not_called_broken() {
        let from = Path::new("restore-from");
        let denied = Err(std::io::ErrorKind::PermissionDenied.into());
        let said = backup_file(from, DB_FILE, denied).unwrap_err();
        assert!(said.contains("cannot read restore-from"), "{said}");
        assert!(!said.contains("not a Waypoint backup"), "{said}");
        let missing = Err(std::io::ErrorKind::NotFound.into());
        for found in [missing, Ok(false)] {
            let said = backup_file(from, DB_FILE, found).unwrap_err();
            assert!(said.contains("not a Waypoint backup"), "{said}");
        }
        assert!(backup_file(from, DB_FILE, Ok(true)).is_ok());
    }

    #[test]
    fn a_failed_backup_leaves_no_folder_is_noted_and_the_next_one_counts() {
        let c = config("failed");
        // No login secret yet: the copy is not a whole backup.
        std::fs::create_dir_all(&c.data_dir).unwrap();
        let dest = c.data_dir.with_extension("day");
        let _ = std::fs::remove_dir_all(&dest);
        let partial = dest.with_file_name(format!(
            ".{}.partial",
            dest.file_name().unwrap().to_string_lossy()
        ));
        assert!(backup(&c, &dest).is_err());
        assert!(!dest.exists(), "never counted as that day's backup");
        assert!(!partial.exists(), "nothing half-made is left behind");
        assert!(
            verify_backup(&dest).is_err(),
            "nothing there to send off site"
        );
        let now = crate::now_ms();
        let s = backup_status(&c).unwrap();
        assert!(s.needs_attention(now));
        assert!(s.line(now).contains("FAILED"), "{}", s.line(now));

        // Once the server has its secrets, the same folder name is tried again and works.
        drop(crate::AppState::open(c.clone()).unwrap());
        backup(&c, &dest).unwrap();
        verify_backup(&dest).unwrap();
        let s = backup_status(&c).unwrap();
        assert!(!s.needs_attention(crate::now_ms()), "{s:?}");
        assert!(!s.line(crate::now_ms()).contains("FAILED"));
        // A copy without the name key (or the server's key) is not whole either.
        let saved = std::fs::read(dest.join(NAME_KEY_FILE)).unwrap();
        std::fs::remove_file(dest.join(NAME_KEY_FILE)).unwrap();
        assert!(verify_backup(&dest).unwrap_err().contains(NAME_KEY_FILE));
        std::fs::write(dest.join(NAME_KEY_FILE), saved).unwrap();
        verify_backup(&dest).unwrap();
        // A half-made folder from an earlier day goes with the next backup.
        let stale = dest.with_file_name(".2020-01-01.partial");
        std::fs::create_dir_all(&stale).unwrap();
        let next = dest.with_extension("next");
        let _ = std::fs::remove_dir_all(&next);
        backup(&c, &next).unwrap();
        assert!(!stale.exists(), "the stale half-made folder is gone");
        let _ = std::fs::remove_dir_all(&next);
        // A damaged copy is refused.
        std::fs::write(
            dest.join(DB_FILE),
            b"not a database at all, just some bytes",
        )
        .unwrap();
        assert!(verify_backup(&dest).is_err());
        let _ = std::fs::remove_dir_all(&dest);
    }

    #[test]
    fn off_site_copies_that_stop_are_flagged() {
        let c = config("offsite-status");
        std::fs::create_dir_all(&c.data_dir).unwrap();
        assert!(
            offsite_status(&c).is_none(),
            "nothing to say before the first try"
        );
        let said = |c: &Config| {
            doctor(c)
                .into_iter()
                .find(|(_, line)| line.contains("off-site copy"))
        };
        assert!(said(&c).is_none(), "nor where off-site copies are not used");
        note_offsite(&c, "waypoint-backup-2026-12-01.wpbk", None);
        let now = crate::now_ms();
        let s = offsite_status(&c).expect("noted");
        assert!(!s.needs_attention(now));
        assert!(
            s.needs_attention(now + 3 * 86_400_000),
            "none for three days"
        );
        assert!(
            said(&c).is_some_and(|(ok, line)| ok && line.starts_with("last good off-site copy"))
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
        let why = "the storage refused the backup (403)".to_string();
        note_offsite(&c, "waypoint-backup-2026-12-02.wpbk", Some(&why));
        assert!(said(&c)
            .is_some_and(|(ok, line)| !ok && line.contains("FAILED") && line.contains("403")));
        assert!(
            backup_status(&c).is_none(),
            "kept apart from the backups on this computer"
        );
    }

    #[test]
    fn safety_copies_go_after_thirty_days_and_nothing_else_does() {
        let c = config("prune");
        let backups = c.data_dir.with_extension("backups");
        let _ = std::fs::remove_dir_all(&backups);
        let make = |name: &str, file: &str| {
            std::fs::create_dir_all(backups.join(name)).unwrap();
            std::fs::write(backups.join(name).join(file), b"x").unwrap();
        };
        // 2026-12-03 12:00 UTC.
        let now = 1_796_299_200_000_u64;
        make("before-update-20261101-0900", DB_FILE);
        make("pre-docker-20261102-1846", DB_FILE);
        make("post-ledger-20261102", NAME_KEY_FILE);
        make("before-thirty-20261103", DB_FILE);
        make("before-recent-20261201", DB_FILE);
        make("2020-01-01", DB_FILE);
        make("before-no-date", DB_FILE);
        make("before-a-date-20261399", DB_FILE);
        make("pre-holiday-20200101", "photo.jpg");
        make("keep-20200101", DB_FILE);
        std::fs::write(backups.join("before-file-20200101"), b"x").unwrap();
        let mut removed = prune_safety_copies(&backups, now).unwrap();
        removed.sort();
        assert_eq!(
            removed,
            [
                "before-update-20261101-0900",
                "post-ledger-20261102",
                "pre-docker-20261102-1846"
            ]
        );
        for gone in &removed {
            assert!(!backups.join(gone).exists(), "{gone}");
        }
        for kept in [
            "before-thirty-20261103",
            "before-recent-20261201",
            "2020-01-01",
            "before-no-date",
            "before-a-date-20261399",
            "pre-holiday-20200101",
            "keep-20200101",
            "before-file-20200101",
        ] {
            assert!(backups.join(kept).exists(), "{kept}");
        }
        let _ = std::fs::remove_dir_all(&backups);
    }

    #[test]
    fn an_old_good_backup_needs_attention() {
        let day = 86_400_000;
        let s = BackupStatus {
            ok_ms: Some(0),
            ok_folder: Some("2026-01-01".into()),
            ..Default::default()
        };
        assert!(!s.needs_attention(day));
        assert!(s.needs_attention(3 * day));
        assert!(s.line(3 * day).contains("3 days ago"));
    }

    /// A restore goes back in time: sign-ins ended since the backup was taken must not come back,
    /// nor a removed device's key.
    #[test]
    fn a_restore_signs_everyone_out_and_forgets_which_device_keys_may_sign_in() {
        let c = config("restore-sessions");
        let state = crate::AppState::open(c.clone()).unwrap();
        {
            let db = crate::lock(&state.db);
            db.create_account("acc", "maria", b"file", 1, 0).unwrap();
            db.put_session(
                &[7; 32],
                "acc",
                1,
                i64::MAX,
                "phone",
                "password",
                Some(&[8; 32]),
            )
            .unwrap();
            db.trust_device("acc", &[8; 32]).unwrap();
            db.0.execute(
                "INSERT INTO push_targets (target_id, account_id, token_hash, kind, endpoint, created_ms)
                 VALUES ('t', 'acc', ?1, 'fcm', 'phone', 1)",
                rusqlite::params![[7u8; 32]],
            )
            .unwrap();
        }
        drop(state);
        let dest = c.data_dir.with_extension("bak");
        let _ = std::fs::remove_dir_all(&dest);
        backup(&c, &dest).unwrap();
        let fresh = config("restore-sessions-to");
        restore(&fresh, &dest).unwrap();
        let conn = Connection::open(fresh.data_dir.join(DB_FILE)).unwrap();
        let count = |table: &str| -> i64 {
            conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
                .unwrap()
        };
        assert_eq!(
            (
                count("accounts"),
                count("sessions"),
                count("device_trust"),
                count("push_targets")
            ),
            (1, 0, 0, 0),
            "nothing is pushed to a phone that was signed out"
        );
    }

    /// A journal left beside a database that was moved aside would be read into the restored one,
    /// and a damaged backup is found out before the server is started on it.
    #[test]
    fn a_restore_refuses_a_left_over_journal_and_a_damaged_backup() {
        let c = config("restore-refused");
        drop(crate::AppState::open(c.clone()).unwrap());
        let dest = c.data_dir.with_extension("bak");
        let _ = std::fs::remove_dir_all(&dest);
        backup(&c, &dest).unwrap();
        let fresh = config("restore-refused-to");
        std::fs::create_dir_all(&fresh.data_dir).unwrap();
        for left in [format!("{DB_FILE}-wal"), format!("{DB_FILE}-shm")] {
            std::fs::write(fresh.data_dir.join(&left), b"old").unwrap();
            assert!(restore(&fresh, &dest).unwrap_err().contains(&left));
            std::fs::remove_file(fresh.data_dir.join(&left)).unwrap();
        }
        std::fs::write(dest.join(DB_FILE), vec![5u8; 8192]).unwrap();
        assert!(restore(&fresh, &dest).is_err());
        assert!(
            !fresh.data_dir.join(DB_FILE).exists() && !fresh.data_dir.join(SECRET_FILE).exists(),
            "nothing is left that would stop a restore from a good backup"
        );
    }

    #[test]
    fn a_backup_holds_the_database_and_secrets_and_restores_into_an_empty_folder() {
        let c = config("backup");
        let state = crate::AppState::open(c.clone()).unwrap();
        crate::lock(&state.db)
            .create_account("acc", "maria", b"file", 1, 0)
            .unwrap();
        drop(state);
        let dest = c.data_dir.with_extension("bak");
        let _ = std::fs::remove_dir_all(&dest);
        let files = backup(&c, &dest).unwrap();
        assert!(files.iter().any(|f| f.ends_with(DB_FILE)));
        assert!(files.iter().any(|f| f.ends_with(SECRET_FILE)));
        assert!(
            backup(&c, &dest).is_err(),
            "never overwrites an older backup"
        );

        // Restoring over live data is refused; into an empty folder it works.
        assert!(restore(&c, &dest).is_err());
        let fresh = config("restored");
        restore(&fresh, &dest).unwrap();
        let state = crate::AppState::open(fresh.clone()).unwrap();
        assert!(crate::lock(&state.db)
            .account_by_username("maria")
            .unwrap()
            .is_some());
        // Same OPAQUE secret, so old password files still work.
        assert_eq!(
            std::fs::read(c.data_dir.join(SECRET_FILE)).unwrap(),
            std::fs::read(fresh.data_dir.join(SECRET_FILE)).unwrap()
        );
        assert!(restore(&fresh, &c.data_dir.join("nothing-here")).is_err());
    }

    #[test]
    fn stats_are_counts_only() {
        let c = config("stats");
        let state = crate::AppState::open(c.clone()).unwrap();
        crate::lock(&state.db)
            .create_account("acc", "maria", b"file", 1, 0)
            .unwrap();
        drop(state);
        let s = stats(&c).unwrap();
        assert_eq!(s.iter().find(|(k, _)| k == "accounts").unwrap().1, 1);
        assert!(s.iter().all(|(k, _)| !k.contains("maria")));
    }

    #[test]
    fn doctor_reports_each_check() {
        let mut c = config("doctor");
        c.public_url = Some("http://wp.example.org".into());
        let r = doctor(&c);
        assert!(r.iter().any(|(ok, t)| *ok && t.contains("writable")));
        assert!(
            r.iter().any(|(ok, t)| !*ok && t.contains("https")),
            "plain http is flagged"
        );
    }
}
