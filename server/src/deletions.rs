//! The accounts deleted lately, so that a restore does not bring them back. A backup is taken once a
//! day: restoring one would otherwise return every account deleted since.
//!
//! Only the random account number and the time are noted, in an owner-only file in the data folder.
//! Every backup carries it, the backup runner copies the newest list into each day's backup folder
//! every hour (`waypoint-server deletions <folder>`), `restore` carries it over, and the server
//! deletes anything listed that it finds when it opens. Entries go after 32 days (longer where
//! off-site copies are kept longer), when no backup old enough to hold the account is left.
//!
//! What it cannot cover: if the computer itself is lost, deletions made after the last copy left it
//! (an off-site copy or a storage pool copy, up to a day old) are not known anywhere.
//!
//! The data folder's list is changed under a lock on a file beside it: the running server, the
//! host's `admin delete` (a program of its own) and `restore` cannot lose each other's lines.

use crate::{lock, write_private, AppState, Config};
use std::collections::BTreeMap;
use std::io::ErrorKind;
use std::path::Path;

/// The list's file name, in the data folder and in a backup folder.
pub const FILE: &str = "deleted-accounts";

const DAY_MS: u64 = 86_400_000;

/// Account number to the time it was deleted.
type List = BTreeMap<String, u64>;

fn keep_ms(config: &Config) -> u64 {
    // Two days past the oldest off-site copy; never less than 32 days.
    let days = config.offsite_keep_days.saturating_add(2).clamp(32, 3650);
    days as u64 * DAY_MS
}

/// The list kept in `folder`; empty where there is none. Lines that are not "time number" are left
/// out.
fn read(folder: &Path) -> Result<List, String> {
    let bytes = match std::fs::read(folder.join(FILE)) {
        Ok(b) => b,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(List::new()),
        Err(e) => return Err(format!("cannot read {FILE}: {e}")),
    };
    // Read as bytes: a damaged one must cost its own line, not stop the server from starting.
    let text = String::from_utf8_lossy(&bytes);
    let mut list = List::new();
    for line in text.lines() {
        let mut words = line.split_ascii_whitespace();
        let (Some(at), Some(id), None) = (words.next(), words.next(), words.next()) else {
            continue;
        };
        let plain = id.len() <= 64 && id.bytes().all(|b| b.is_ascii_alphanumeric());
        if let (Ok(at), true) = (at.parse::<u64>(), plain) {
            add(&mut list, id, at);
        }
    }
    Ok(list)
}

fn add(list: &mut List, id: &str, at: u64) {
    let kept = list.entry(id.to_string()).or_insert(at);
    *kept = (*kept).max(at);
}

fn prune(list: &mut List, config: &Config, now: u64) {
    let keep = keep_ms(config);
    list.retain(|_, at| now.saturating_sub(*at) <= keep);
}

/// Writes the list as a whole: a reader sees the old one or the new one, never half of one.
fn write(folder: &Path, list: &List) -> Result<(), String> {
    let text: String = list.iter().map(|(id, at)| format!("{at} {id}\n")).collect();
    let tmp = folder.join(format!(".{FILE}.{}.part", std::process::id()));
    write_private(&tmp, text.as_bytes())
        .and_then(|()| std::fs::rename(&tmp, folder.join(FILE)))
        .map_err(|e| {
            let _ = std::fs::remove_file(&tmp);
            format!("cannot write {FILE}: {e}")
        })
}

/// Held while the data folder's list is read and written again; let go when dropped.
fn locked(folder: &Path) -> Result<std::fs::File, String> {
    let fail = |e: std::io::Error| format!("cannot lock {FILE}: {e}");
    let mut how = std::fs::OpenOptions::new();
    how.write(true).create(true).truncate(false);
    // For its owner only, like every other file in the data folder.
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut how, 0o600);
    let file = how
        .open(folder.join(format!(".{FILE}.lock")))
        .map_err(fail)?;
    file.lock().map_err(fail)?;
    Ok(file)
}

/// Notes that an account was deleted.
pub(crate) fn note(config: &Config, account_id: &str, now: u64) -> Result<(), String> {
    let _held = locked(&config.data_dir)?;
    let mut list = read(&config.data_dir)?;
    prune(&mut list, config, now);
    add(&mut list, account_id, now);
    write(&config.data_dir, &list)
}

/// Drops entries that are past keeping. Call with the database held.
pub(crate) fn tidy(config: &Config, now: u64) -> Result<(), String> {
    let _held = locked(&config.data_dir)?;
    let mut list = read(&config.data_dir)?;
    let had = list.len();
    prune(&mut list, config, now);
    if list.len() != had {
        write(&config.data_dir, &list)?;
    }
    Ok(())
}

/// For `restore`: adds what the backup's list says to the data folder's own. The server must be
/// stopped.
pub(crate) fn carry_over(backup: &Path, data_dir: &Path) -> Result<(), String> {
    let _held = locked(data_dir)?;
    let mut list = read(data_dir)?;
    for (id, at) in read(backup)? {
        add(&mut list, &id, at);
    }
    if list.is_empty() {
        return Ok(());
    }
    write(data_dir, &list)
}

/// `waypoint-server deletions <folder>`: copies the newest list into every whole backup folder in
/// `backups`, so that a restore knows of deletions made after that backup. Returns how many folders
/// changed. Only reads the data folder.
pub fn spread(config: &Config, backups: &Path) -> Result<usize, String> {
    let newest = read(&config.data_dir)?;
    let entries = std::fs::read_dir(backups)
        .map_err(|e| format!("cannot read {}: {e}", backups.display()))?;
    let now = crate::now_ms();
    let mut changed = 0;
    for entry in entries.flatten() {
        let folder = entry.path();
        let hidden = entry.file_name().to_string_lossy().starts_with('.');
        if hidden || !folder.join(crate::ops::DB_FILE).is_file() {
            continue;
        }
        let had = read(&folder)?;
        let mut all = had.clone();
        for (id, at) in &newest {
            add(&mut all, id, *at);
        }
        prune(&mut all, config, now);
        if all != had {
            write(&folder, &all)?;
            changed += 1;
        }
    }
    Ok(changed)
}

/// Deletes every listed account that the database still holds: after a restore, those the backup
/// brought back. Returns how many. A cluster's copies get deletions from the primary instead.
/// (The primary, restored from a backup, deletes again like a single server, and passes it on.)
pub(crate) fn apply(state: &AppState) -> Result<usize, String> {
    let list = read(&state.config.data_dir)?;
    if list.is_empty() {
        return Ok(0);
    }
    let still_there: Vec<String> = {
        let db = lock(&state.db);
        if crate::cluster::is_copy(&db.0).map_err(|e| e.to_string())? {
            return Ok(0);
        }
        let mut find =
            db.0.prepare("SELECT EXISTS(SELECT 1 FROM accounts WHERE account_id = ?1)")
                .map_err(|e| e.to_string())?;
        let mut found = Vec::new();
        for id in list.keys() {
            if find
                .query_row([id], |r| r.get::<_, bool>(0))
                .map_err(|e| e.to_string())?
            {
                found.push(id.clone());
            }
        }
        found
    };
    for id in &still_there {
        crate::devices::remove_account(state, id).map_err(|_| {
            format!("account {id} was deleted before and could not be deleted again; its line is in {FILE}")
        })?;
    }
    Ok(still_there.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(tag: &str) -> Config {
        let dir =
            std::env::temp_dir().join(format!("waypoint-deletions-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Config::for_tests(dir)
    }

    #[test]
    fn entries_are_kept_for_as_long_as_a_backup_may_be_and_no_longer() {
        let mut c = config("keep");
        let now = 100 * DAY_MS;
        note(&c, "old", now - 40 * DAY_MS).unwrap();
        note(&c, "recent", now - 20 * DAY_MS).unwrap();
        tidy(&c, now).unwrap();
        let kept: Vec<_> = read(&c.data_dir).unwrap().into_keys().collect();
        assert_eq!(kept, ["recent"]);
        // Off-site copies kept longer keep the entries longer.
        c.offsite_keep_days = 90;
        note(&c, "old", now - 40 * DAY_MS).unwrap();
        tidy(&c, now).unwrap();
        assert_eq!(read(&c.data_dir).unwrap().len(), 2);
    }

    #[cfg(unix)]
    #[test]
    fn every_file_the_list_leaves_is_for_its_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let c = config("modes");
        note(&c, "someone", 5).unwrap();
        let mut files = 0;
        for e in std::fs::read_dir(&c.data_dir).unwrap() {
            let e = e.unwrap();
            let mode = e.metadata().unwrap().permissions().mode();
            assert_eq!(mode & 0o077, 0, "{:?}", e.file_name());
            files += 1;
        }
        assert_eq!(files, 2, "the list and its lock");
    }

    #[test]
    fn a_bad_byte_costs_its_own_line_only() {
        let c = config("bytes");
        std::fs::write(c.data_dir.join(FILE), b"5 abc\n\xff\xfe 9\n13 def\n").unwrap();
        let ids: Vec<_> = read(&c.data_dir).unwrap().into_keys().collect();
        assert_eq!(ids, ["abc", "def"]);
    }

    #[test]
    fn damaged_lines_are_left_out_and_the_rest_kept() {
        let c = config("damaged");
        std::fs::write(
            c.data_dir.join(FILE),
            "5 abc\nnonsense\n7\n9 two words\n11 ../x\n13 def\n",
        )
        .unwrap();
        let ids: Vec<_> = read(&c.data_dir).unwrap().into_keys().collect();
        assert_eq!(ids, ["abc", "def"]);
    }
}
