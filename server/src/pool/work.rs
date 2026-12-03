//! Keeping a locked copy of the server placed (ADR 0035). Once a day the core makes the same
//! backup it always makes (`ops`), cuts it into locked parts (`part`) in the data folder's pool/
//! folder, and gives each part to up to three different operators. It keeps the newest few
//! complete copies and gives up on nodes silent for a week. Nodes are told what to do when they
//! next ask (protocol.rs).

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use rusqlite::params;
use sha2::{Digest, Sha256};
use waypoint_core::crypto::SecretKey;
use waypoint_core::identity::{fingerprint_hex, Identity};
use zeroize::Zeroizing;

use super::part::{self, Label, PART_BYTES, PIECE_MOST};
use super::place::{self, Candidate};
use super::steady::Steady;
use super::{store, wire};
use crate::db::Db;
use crate::routes::Shared;
use crate::{lock, now_ms, AppState, Config};

/// A node is given new parts only if heard from this recently.
pub const SEEN_MS: i64 = 24 * 3_600_000;
/// A node silent this long loses its parts (home computers sleep and lose power).
pub const LOST_MS: i64 = 7 * 24 * 3_600_000;
/// A part not yet fetched and checked after this long is given up.
pub const PLACING_MS: i64 = 2 * 24 * 3_600_000;
/// Complete copies kept, so that deleted things leave the pool within a few days.
pub const KEEP: usize = 3;
/// The folder in the data folder with the parts of each copy.
pub const DIR: &str = "pool";
/// Where the backup is made before it is locked, in `DIR`.
const STAGING: &str = "staging";
const DAY_MS: i64 = 86_400_000;
/// At most one copy is made or tried in this long, whatever the clock says: it is heavy work.
const BETWEEN_COPIES: Duration = Duration::from_secs(3600);

pub fn part_path(data_dir: &Path, name: &str, part: u32) -> PathBuf {
    data_dir.join(DIR).join(name).join(part.to_string())
}

/// The backup key, if one is set and usable.
pub fn backup_key(config: &Config) -> Option<Zeroizing<[u8; 32]>> {
    config
        .offsite_key
        .as_deref()
        .and_then(|k| crate::offsite::parse_key(k).ok())
}

/// Which backup key this is, without saying anything about it: the fingerprint of the recovery
/// identity made from it.
pub fn key_id(key: &[u8; 32]) -> String {
    let identity = Identity::derived(key, wire::RECOVERY_IDENTITY);
    fingerprint_hex(&identity.public().fingerprint())
}

/// "2026-12-02 14:05 UTC".
pub fn when(made_ms: i64) -> String {
    let ms = made_ms.max(0) as u64;
    let day = crate::maps::day_number(ms);
    let minute = ms / 60_000 % 1440;
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02} UTC",
        day / 10_000,
        day / 100 % 100,
        day % 100,
        minute / 60,
        minute % 60
    )
}

/// Makes a locked copy unless the newest one made with the present key is from the day (UTC) of
/// `now`. Returns its name when it made one.
pub fn make_copy(state: &AppState, now: u64) -> Result<Option<String>, String> {
    let config = &state.config;
    let key = backup_key(config).ok_or("the storage pool needs WAYPOINT_OFFSITE_KEY")?;
    let id = key_id(&key);
    let at = i64::try_from(now).map_err(|_| "the clock is wrong")?;
    // The staging folder holds the secrets unlocked: one left by a run that was stopped goes now.
    let staging = config.data_dir.join(DIR).join(STAGING);
    let _ = std::fs::remove_dir_all(&staging);
    let (have, bytes) = {
        let db = lock(&state.db);
        let have = store::backups(&db).map_err(|e| e.to_string())?;
        (have, database_bytes(&db).map_err(|e| e.to_string())?)
    };
    let today = at.div_euclid(DAY_MS);
    let newest = have.iter().find(|b| b.key_id == id);
    if newest.is_some_and(|b| b.made_ms.div_euclid(DAY_MS) == today) {
        return Ok(None);
    }
    // A later copy must sort after every earlier one, whatever the clock said then or says now.
    let order = have
        .iter()
        .filter_map(|b| part::order_of(&b.name))
        .max()
        .map_or(at, |n| at.max(n.saturating_add(1)));
    // Said before the heavy work, not after it.
    if bytes > crate::offsite::MAX_BYTES as u64 {
        return Err("the database is too big for the storage pool (2 GiB)".into());
    }
    let name = part::copy_name(order).ok_or("a name for the copy could not be made")?;
    let made = lock_parts(config, &SecretKey::from_bytes(*key), &staging, &name);
    let _ = std::fs::remove_dir_all(&staging);
    let recorded = made.and_then(|(parts, size)| {
        store::add_backup(&lock(&state.db), &name, &id, parts, size, at).map_err(|e| e.to_string())
    });
    if let Err(e) = recorded {
        let _ = std::fs::remove_dir_all(config.data_dir.join(DIR).join(&name));
        return Err(e);
    }
    Ok(Some(name))
}

fn database_bytes(db: &Db) -> rusqlite::Result<u64> {
    db.0.query_row(
        "SELECT (page_count - freelist_count) * page_size
         FROM pragma_page_count(), pragma_freelist_count(), pragma_page_size()",
        [],
        |r| r.get::<_, i64>(0).map(|n| n.max(0) as u64),
    )
}

/// Backs the server up into `folder` and writes the locked parts. Returns how many parts and
/// their bytes.
fn lock_parts(
    config: &Config,
    key: &SecretKey,
    folder: &Path,
    name: &str,
) -> Result<(u32, u64), String> {
    crate::ops::backup_into(config, folder)?;
    crate::ops::verify_backup(folder)?;
    let packed = Zeroizing::new(crate::offsite::pack(folder)?);
    let parts = u32::try_from(packed.len().div_ceil(PART_BYTES))
        .ok()
        .filter(|&n| n > 0 && n <= part::MOST_PARTS)
        .ok_or("the backup is too big for the storage pool")?;
    let dir = config.data_dir.join(DIR).join(name);
    std::fs::create_dir_all(&dir).map_err(|e| format!("cannot make {}: {e}", dir.display()))?;
    let mut size = 0;
    for (i, chunk) in (0..parts).zip(packed.chunks(PART_BYTES)) {
        let label = Label {
            name: name.to_string(),
            part: i,
            parts,
        };
        let piece = part::lock(key, &label, chunk).map_err(|_| "locking the backup failed")?;
        size += piece.len() as u64;
        crate::write_private(&dir.join(i.to_string()), &piece)
            .map_err(|e| format!("cannot write a part: {e}"))?;
    }
    Ok((parts, size))
}

/// One round of placing, with the present key's id. Nothing is given up unless the core has been
/// up and steady for a while (`settled`, see steady.rs). Returns how many new parts were given to
/// nodes.
pub fn plan(
    db: &Db,
    data_dir: &Path,
    key_id: &str,
    now: i64,
    settled: bool,
) -> rusqlite::Result<usize> {
    store::tidy(db, now)?;
    if settled {
        give_up_on_stalled_copies(db, now)?;
    }
    retire(db, data_dir, key_id, now)?;
    sweep(db, data_dir)?;
    let mut nodes = candidates(db, now)?;
    // No more copies are asked for than there are operators to take them.
    let mut operators: Vec<&str> = nodes.iter().map(|n| n.0.operator.as_str()).collect();
    operators.sort_unstable();
    operators.dedup();
    let target = place::COPIES.min(operators.len());
    let mut planned = 0;
    // Only copies made with the present key are placed.
    for b in store::backups(db)?
        .into_iter()
        .filter(|b| b.key_id == key_id)
    {
        for i in 0..b.parts {
            // A copy whose files this computer does not have (records from a restored backup) is
            // kept on its nodes but cannot be placed anew.
            let Ok(meta) = std::fs::metadata(part_path(data_dir, &b.name, i)) else {
                continue;
            };
            let holders = holders(db, &b.name, i)?;
            let want = target.saturating_sub(holders.len());
            if want == 0 {
                continue;
            }
            let taken: Vec<&str> = holders.iter().map(String::as_str).collect();
            let seed: [u8; 32] = Sha256::digest(format!("{}/{i}", b.name)).into();
            let offered: Vec<Candidate> = nodes.iter().map(|n| n.0.clone()).collect();
            for n in place::place(&seed, meta.len(), &offered, &taken, want) {
                let piece = random_hex()?;
                if store::add_copy(db, &b.name, i, &piece, &nodes[n].1, now)? {
                    nodes[n].0.free = nodes[n].0.free.saturating_sub(meta.len());
                    planned += 1;
                }
            }
        }
    }
    Ok(planned)
}

/// Keeps the newest `KEEP` complete copies made with the present key, newest by the order they were
/// made in, not by the clock. A copy still being placed is kept while there is no complete one
/// newer than it. Copies locked with an earlier key are kept, in the same way, until the present
/// key has a complete copy.
fn retire(db: &Db, data_dir: &Path, key_id: &str, now: i64) -> rusqlite::Result<()> {
    let all = store::backups(db)?;
    let replaced = all.iter().any(|b| b.key_id == key_id && b.complete());
    let (mut present, mut earlier) = (Kept::default(), Kept::default());
    for b in all {
        let keep = if b.key_id == key_id {
            present.keep(b.complete())
        } else {
            !replaced && earlier.keep(b.complete())
        };
        if !keep {
            store::remove_backup(db, &b.name, now)?;
            // Left over files only waste room; the next round removes them.
            let _ = std::fs::remove_dir_all(data_dir.join(DIR).join(&b.name));
        }
    }
    Ok(())
}

/// How many copies of one kind have been kept, going from the newest.
#[derive(Default)]
struct Kept {
    complete: usize,
    partial: usize,
}

impl Kept {
    fn keep(&mut self, complete: bool) -> bool {
        if complete {
            self.complete += 1;
            self.complete <= KEEP
        } else {
            self.partial += 1;
            self.complete == 0 && self.partial <= KEEP
        }
    }
}

/// Removes folders of parts that no record names: a copy that failed part way, or one made after
/// the backup that was restored.
fn sweep(db: &Db, data_dir: &Path) -> rusqlite::Result<()> {
    let known = store::backups(db)?;
    let Ok(entries) = std::fs::read_dir(data_dir.join(DIR)) else {
        return Ok(());
    };
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if part::order_of(&name).is_some() && !known.iter().any(|b| b.name == name) {
            let _ = std::fs::remove_dir_all(e.path());
        }
    }
    Ok(())
}

fn random_hex() -> rusqlite::Result<String> {
    let mut b = [0u8; 32];
    getrandom::fill(&mut b).map_err(|_| rusqlite::Error::InvalidQuery)?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

/// Parts on nodes silent for a week, and parts never fetched and checked in two days.
fn give_up_on_stalled_copies(db: &Db, now: i64) -> rusqlite::Result<()> {
    let mut st = db.0.prepare(
        "SELECT c.piece_id FROM pool_copies c JOIN pool_nodes n ON n.node_id = c.node_id
         LEFT JOIN pool_seen s ON s.node_id = c.node_id
         WHERE (COALESCE(s.seen_ms, n.decided_ms, n.asked_ms) <= ?1 AND c.placed_ms <= ?1)
            OR (c.state = 'placing' AND c.placed_ms <= ?2)",
    )?;
    let lost: Vec<String> = st
        .query_map([now - LOST_MS, now - PLACING_MS], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for piece in lost {
        store::lose_copy(db, &piece, now)?;
    }
    Ok(())
}

/// Approved nodes heard from recently, with their ids, room (less what is already on its way to
/// them) and operator.
fn candidates(db: &Db, now: i64) -> rusqlite::Result<Vec<(Candidate, Vec<u8>)>> {
    let mut st = db.0.prepare(
        "SELECT n.node_id, n.operator, MIN(s.free, n.offered) - ?2 * (
             SELECT COUNT(*) FROM pool_copies c WHERE c.node_id = n.node_id AND c.state = 'placing')
         FROM pool_nodes n JOIN pool_seen s ON s.node_id = n.node_id
         WHERE n.state = 'approved' AND s.seen_ms >= ?1 AND s.free > 0",
    )?;
    let rows = st.query_map(params![now - SEEN_MS, PIECE_MOST as i64], |r| {
        let id: Vec<u8> = r.get(0)?;
        let mut fixed = [0u8; 32];
        let n = id.len().min(32);
        fixed[..n].copy_from_slice(&id[..n]);
        let operator: String = r.get(1)?;
        Ok((
            Candidate {
                id: fixed,
                operator: store::operator_key(&operator),
                free: r.get::<_, i64>(2)?.max(0) as u64,
            },
            id,
        ))
    })?;
    rows.collect()
}

/// The operators already holding or about to hold a part.
fn holders(db: &Db, name: &str, part: u32) -> rusqlite::Result<Vec<String>> {
    let mut st = db.0.prepare(
        "SELECT n.operator FROM pool_copies c JOIN pool_nodes n ON n.node_id = c.node_id
         WHERE c.name = ?1 AND c.part = ?2",
    )?;
    let rows = st.query_map(params![name, part], |r| {
        r.get::<_, String>(0).map(|o| store::operator_key(&o))
    })?;
    rows.collect()
}

/// How the pool is doing: approved and waiting nodes, and the complete copies made with the
/// present key.
#[derive(Debug, PartialEq, Eq)]
pub struct Health {
    pub approved: i64,
    pub waiting: i64,
    pub complete: usize,
    /// The time of day the newest of them was made.
    pub newest_complete: Option<i64>,
}

pub fn health(db: &Db, key_id: Option<&str>) -> rusqlite::Result<Health> {
    let n = |sql: &str| db.0.query_row(sql, [], |r| r.get::<_, i64>(0));
    let complete: Vec<_> = store::backups(db)?
        .into_iter()
        .filter(|b| b.complete() && Some(b.key_id.as_str()) == key_id)
        .collect();
    Ok(Health {
        approved: n("SELECT COUNT(*) FROM pool_nodes WHERE state = 'approved'")?,
        waiting: n("SELECT COUNT(*) FROM pool_nodes WHERE state = 'pending'")?,
        complete: complete.len(),
        newest_complete: complete.first().map(|b| b.made_ms),
    })
}

/// Runs a round every minute when the pool is on.
pub fn start(s: Shared) {
    // Unlocked files left by a run that was stopped part way, whether or not the pool is still on.
    let _ = std::fs::remove_dir_all(s.config.data_dir.join(DIR).join(STAGING));
    if !super::protocol::on(&s) {
        if s.config.pool {
            eprintln!(
                "waypoint-server: the storage pool is off: it needs a usable WAYPOINT_OFFSITE_KEY and does not work in a cluster yet"
            );
        }
        return;
    }
    let Some(id) = backup_key(&s.config).map(|k| key_id(&k)) else {
        return;
    };
    tokio::spawn(async move {
        let mut steady = Steady::new(Instant::now(), now_ms());
        let mut last_try: Option<Instant> = None;
        loop {
            tokio::time::sleep(Duration::from_secs(60)).await;
            // One reading of the clock for the check and for what the round gives up: a jump while
            // a copy is being made cannot slip between them.
            let at = now_ms();
            let settled = steady.settled(Instant::now(), at);
            // While recovering from a restore the records may be old: nothing is made or placed.
            if store::in_recovery(&s.config.data_dir) {
                continue;
            }
            let (state, id) = (s.clone(), id.clone());
            let may_make = last_try.is_none_or(|t| t.elapsed() >= BETWEEN_COPIES);
            // Backing up, locking and reading files: not on the threads that serve requests.
            let round = tokio::task::spawn_blocking(move || {
                // Whether a copy was made or tried.
                let tried = may_make
                    && match make_copy(&state, now_ms()) {
                        Ok(made) => made.is_some(),
                        Err(e) => {
                            eprintln!(
                                "waypoint-server: the storage pool could not make a copy: {e}"
                            );
                            true
                        }
                    };
                let planned = plan(
                    &lock(&state.db),
                    &state.config.data_dir,
                    &id,
                    at as i64,
                    settled,
                );
                (tried, planned)
            });
            match round.await {
                Ok((tried, planned)) => {
                    if tried {
                        last_try = Some(Instant::now());
                    }
                    if let Err(e) = planned {
                        eprintln!("waypoint-server: the storage pool could not plan: {e}");
                    }
                }
                Err(e) => {
                    last_try = Some(Instant::now());
                    eprintln!("waypoint-server: the storage pool round stopped: {e}");
                }
            }
        }
    });
}
