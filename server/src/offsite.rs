//! Copies of the server's backups kept somewhere other than this computer (work order stage 2):
//! each day's backup folder (database and secrets, `ops::backup`) is packed into one file, locked
//! on this computer with a backup key only the owner holds, and sent to S3-compatible storage
//! (Cloudflare R2 by default). The storage company keeps bytes it cannot open; restoring needs the
//! backup key, written down by the owner when it was made.
//!
//! Settings (all needed, from `deploy/secrets/offsite.env`, never in the repository):
//! `WAYPOINT_OFFSITE_ENDPOINT` (`https://<account>.r2.cloudflarestorage.com`),
//! `WAYPOINT_OFFSITE_BUCKET`, `WAYPOINT_OFFSITE_ACCESS_KEY`, `WAYPOINT_OFFSITE_SECRET_KEY` (an
//! API token for that bucket only), `WAYPOINT_OFFSITE_KEY` (the backup key, 64 hex characters,
//! from `waypoint-server offsite key`), and `WAYPOINT_OFFSITE_KEEP_DAYS` (30 by default).
//!
//! The whole file is locked in one piece with the core's XChaCha20-Poly1305 seal, bound to the
//! file's name, so a copy cannot be passed off as another day's. Backups bigger than
//! [`MAX_BYTES`] are refused until a streaming form is built (a small server's database is a few
//! MB).

use crate::Config;
use rusty_s3::actions::ListObjectsV2;
use rusty_s3::{Bucket, Credentials, S3Action, UrlStyle};
use std::path::Path;
use std::time::Duration;
use waypoint_core::crypto::{self, SecretKey};
use zeroize::Zeroizing;

/// The biggest backup sent in one piece.
pub const MAX_BYTES: usize = 2 << 30;
/// How long a signed request stays valid.
const SIGNED_FOR: Duration = Duration::from_secs(600);
/// Every copy's name starts with this, then the day (`YYYY-MM-DD`) and `.wpbk`.
const PREFIX: &str = "waypoint-backup-";
const MAGIC: &[u8] = b"WPBK1\n";

/// Where copies go, read from the settings; none while any setting is missing.
pub struct Offsite {
    bucket: Bucket,
    credentials: Credentials,
    key: Zeroizing<[u8; 32]>,
    keep_days: i64,
}

impl Offsite {
    pub fn from_config(c: &Config) -> Result<Option<Self>, String> {
        let (Some(endpoint), Some(bucket), Some(access), Some(secret), Some(key)) = (
            c.offsite_endpoint.as_ref(),
            c.offsite_bucket.as_ref(),
            c.offsite_access_key.as_ref(),
            c.offsite_secret_key.as_ref(),
            c.offsite_key.as_ref(),
        ) else {
            return Ok(None);
        };
        let url = endpoint
            .parse()
            .map_err(|_| "WAYPOINT_OFFSITE_ENDPOINT is not an address".to_string())?;
        let bucket = Bucket::new(url, UrlStyle::Path, bucket.clone(), "auto")
            .map_err(|e| format!("bad bucket: {e}"))?;
        Ok(Some(Offsite {
            bucket,
            credentials: Credentials::new(access.clone(), secret.clone()),
            key: parse_key(key)?,
            keep_days: c.offsite_keep_days,
        }))
    }
}

/// A new backup key, 64 hex characters, for `WAYPOINT_OFFSITE_KEY`.
pub fn new_key() -> Result<String, String> {
    let mut k = Zeroizing::new([0u8; 32]);
    getrandom::fill(&mut k[..]).map_err(|_| "random number generator failed")?;
    Ok(k.iter().map(|b| format!("{b:02x}")).collect())
}

pub(crate) fn parse_key(hex: &str) -> Result<Zeroizing<[u8; 32]>, String> {
    let hex = hex.trim();
    let bad = || {
        "WAYPOINT_OFFSITE_KEY must be 64 hex characters (waypoint-server offsite key)".to_string()
    };
    if hex.len() != 64 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(bad());
    }
    if let Some(why) = crate::secret_check::weakness(hex, 64) {
        return Err(format!("WAYPOINT_OFFSITE_KEY is too weak: {why}"));
    }
    let mut k = Zeroizing::new([0u8; 32]);
    for (i, out) in k.iter_mut().enumerate() {
        *out = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).map_err(|_| bad())?;
    }
    Ok(k)
}

/// The name a day's copy is kept under: the backup folder's name is its day.
pub fn object_name(folder: &Path) -> Result<String, String> {
    let day = folder
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or("the backup folder has no name")?;
    if day.len() != 10
        || !day.bytes().enumerate().all(|(i, b)| {
            if i == 4 || i == 7 {
                b == b'-'
            } else {
                b.is_ascii_digit()
            }
        })
    {
        return Err("the backup folder is not named by its day (YYYY-MM-DD)".into());
    }
    Ok(format!("{PREFIX}{day}.wpbk"))
}

fn context(name: &str) -> Vec<u8> {
    format!("waypoint/v1/offsite-backup/{name}").into_bytes()
}

/// Packs the files of a backup folder (not its subfolders) into one piece.
pub fn pack(folder: &Path) -> Result<Vec<u8>, String> {
    let mut entries: Vec<_> = std::fs::read_dir(folder)
        .map_err(|e| format!("cannot read {}: {e}", folder.display()))?
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .collect();
    entries.sort_by_key(|e| e.file_name());
    // Room for it all at once: growing would hold the backup in memory twice for a moment.
    let expected: u64 = entries
        .iter()
        .filter_map(|e| e.metadata().ok())
        .map(|m| m.len() + 300)
        .sum();
    let mut out = Vec::with_capacity(expected.min(MAX_BYTES as u64) as usize + MAGIC.len());
    out.extend_from_slice(MAGIC);
    for e in entries {
        let name = e.file_name().to_string_lossy().into_owned();
        let bytes = std::fs::read(e.path()).map_err(|err| format!("cannot read {name}: {err}"))?;
        if out.len() + bytes.len() > MAX_BYTES {
            return Err("the backup is too big to send in one piece".into());
        }
        out.extend_from_slice(&(name.len() as u16).to_be_bytes());
        out.extend_from_slice(name.as_bytes());
        out.extend_from_slice(&(bytes.len() as u64).to_be_bytes());
        out.extend_from_slice(&bytes);
    }
    Ok(out)
}

/// A packed backup's files, by name. Fails unless all of it is well formed.
pub(crate) fn entries(packed: &[u8]) -> Result<Vec<(&str, &[u8])>, String> {
    let bad = || "the backup file is damaged".to_string();
    let mut rest = packed.strip_prefix(MAGIC).ok_or_else(bad)?;
    let mut out = Vec::new();
    while !rest.is_empty() {
        let (n, r) = rest.split_at_checked(2).ok_or_else(bad)?;
        let n = u16::from_be_bytes([n[0], n[1]]) as usize;
        let (name, r) = r.split_at_checked(n).ok_or_else(bad)?;
        let name = std::str::from_utf8(name).map_err(|_| bad())?;
        // Only plain file names: nothing can be written outside the folder.
        if name.is_empty() || name.contains(['/', '\\']) || name == "." || name == ".." {
            return Err(bad());
        }
        let (size, r) = r.split_at_checked(8).ok_or_else(bad)?;
        let size = u64::from_be_bytes(size.try_into().map_err(|_| bad())?) as usize;
        let (bytes, r) = r.split_at_checked(size).ok_or_else(bad)?;
        out.push((name, bytes));
        rest = r;
    }
    Ok(out)
}

/// Writes the files of a packed backup into `dest` (which must be empty or new).
pub fn unpack(packed: &[u8], dest: &Path) -> Result<Vec<String>, String> {
    let files = entries(packed)?;
    std::fs::create_dir_all(dest).map_err(|e| format!("cannot make {}: {e}", dest.display()))?;
    let mut names = Vec::new();
    for (name, bytes) in files {
        // These are the server's database and secrets: readable by their owner only.
        crate::write_private(&dest.join(name), bytes)
            .map_err(|e| format!("cannot write {name}: {e}"))?;
        names.push(name.to_string());
    }
    Ok(names)
}

fn seal(key: &[u8; 32], name: &str, packed: &[u8]) -> Result<Vec<u8>, String> {
    crypto::seal(&SecretKey::from_bytes(*key), &context(name), packed)
        .map_err(|_| "locking the backup failed".to_string())
}

fn open(key: &[u8; 32], name: &str, sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>, String> {
    crypto::open(&SecretKey::from_bytes(*key), &context(name), sealed)
        .map(Zeroizing::new)
        .map_err(|_| "this backup cannot be opened with this backup key".to_string())
}

fn client() -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(600))
        .connect_timeout(Duration::from_secs(20))
        .user_agent("waypoint-server")
        .build()
        .map_err(|e| e.to_string())
}

/// What the web client said, without the address it was asking: a signed address works as a
/// password until it runs out, and this goes into the server's logs.
fn said(e: reqwest::Error) -> String {
    e.without_url().to_string()
}

/// The day (`YYYY-MM-DD`) of a copy's name, as days since 1970.
fn day_of(name: &str) -> Option<i64> {
    let day = name.strip_prefix(PREFIX)?.strip_suffix(".wpbk")?;
    let v: u32 = day.replace('-', "").parse().ok()?;
    Some(crate::maps::days_since_epoch(v))
}

impl Offsite {
    /// Locks a backup folder and sends it; then removes copies older than the keep time. Returns
    /// the name it was kept under and how many old copies went.
    pub async fn send(&self, folder: &Path) -> Result<(String, usize), String> {
        let name = object_name(folder)?;
        // Only a whole backup goes off site: a broken one would push a good copy out of the
        // keep time while being of no use (review 2026-11-17).
        crate::ops::verify_backup(folder)?;
        let packed = Zeroizing::new(pack(folder)?);
        let sealed = seal(&self.key, &name, &packed)?;
        let c = client()?;
        let url = self
            .bucket
            .put_object(Some(&self.credentials), &name)
            .sign(SIGNED_FOR);
        let r = c
            .put(url)
            .body(sealed)
            .send()
            .await
            .map_err(|e| format!("the storage did not answer: {}", said(e)))?;
        if !r.status().is_success() {
            return Err(format!("the storage refused the backup ({})", r.status()));
        }
        let removed = self.tidy().await?;
        Ok((name, removed))
    }

    /// The copies kept, oldest first.
    pub async fn list(&self) -> Result<Vec<String>, String> {
        let c = client()?;
        let mut action = self.bucket.list_objects_v2(Some(&self.credentials));
        action.with_prefix(PREFIX);
        let r = c
            .get(action.sign(SIGNED_FOR))
            .send()
            .await
            .map_err(|e| format!("the storage did not answer: {}", said(e)))?;
        if !r.status().is_success() {
            return Err(format!("the storage refused the list ({})", r.status()));
        }
        let text = r.text().await.map_err(said)?;
        let parsed =
            ListObjectsV2::parse_response(&text).map_err(|e| format!("unreadable list: {e}"))?;
        let mut names: Vec<String> = parsed
            .contents
            .into_iter()
            .map(|o| o.key)
            .filter(|k| day_of(k).is_some())
            .collect();
        names.sort();
        Ok(names)
    }

    async fn tidy(&self) -> Result<usize, String> {
        let today = crate::maps::days_since_epoch(crate::maps::day_number(crate::now_ms()));
        let c = client()?;
        let mut removed = 0;
        for name in self.list().await? {
            if day_of(&name).is_some_and(|d| today - d > self.keep_days) {
                let url = self
                    .bucket
                    .delete_object(Some(&self.credentials), &name)
                    .sign(SIGNED_FOR);
                let r = c
                    .delete(url)
                    .send()
                    .await
                    .map_err(|e| format!("the storage did not answer: {}", said(e)))?;
                if r.status().is_success() {
                    removed += 1;
                }
            }
        }
        Ok(removed)
    }

    /// Fetches a copy, opens it with the backup key and writes its files into `dest`, ready for
    /// `waypoint-server restore <dest>`.
    pub async fn fetch(&self, name: &str, dest: &Path) -> Result<Vec<String>, String> {
        if day_of(name).is_none() {
            return Err("not the name of a Waypoint backup".into());
        }
        let c = client()?;
        let url = self
            .bucket
            .get_object(Some(&self.credentials), name)
            .sign(SIGNED_FOR);
        let r = c
            .get(url)
            .send()
            .await
            .map_err(|e| format!("the storage did not answer: {}", said(e)))?;
        if !r.status().is_success() {
            return Err(format!("the storage refused the download ({})", r.status()));
        }
        let sealed = r.bytes().await.map_err(said)?;
        let packed = open(&self.key, name, &sealed)?;
        unpack(&packed, dest)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_backup_packs_locks_and_comes_back_only_with_its_key_and_name() {
        let dir =
            std::env::temp_dir().join(format!("waypoint-offsite-unit-{}", std::process::id()));
        let src = dir.join("2026-11-07");
        std::fs::create_dir_all(&src).unwrap();
        std::fs::write(src.join("waypoint.db"), b"the database").unwrap();
        std::fs::write(src.join("server-identity.bin"), [7u8; 32]).unwrap();
        let name = object_name(&src).unwrap();
        assert_eq!(name, "waypoint-backup-2026-11-07.wpbk");
        let key = parse_key(&new_key().unwrap()).unwrap();
        let sealed = seal(&key, &name, &pack(&src).unwrap()).unwrap();
        assert!(
            !sealed.windows(12).any(|w| w == b"the database"),
            "nothing readable"
        );
        let other = parse_key(&new_key().unwrap()).unwrap();
        assert!(open(&other, &name, &sealed).is_err(), "another key");
        assert!(
            open(&key, "waypoint-backup-2026-11-08.wpbk", &sealed).is_err(),
            "passed off as another day"
        );
        let back = dir.join("back");
        let names = unpack(&open(&key, &name, &sealed).unwrap(), &back).unwrap();
        assert_eq!(names, ["server-identity.bin", "waypoint.db"]);
        assert_eq!(
            std::fs::read(back.join("waypoint.db")).unwrap(),
            b"the database"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_damaged_or_hostile_file_cannot_write_outside_its_folder() {
        let dir =
            std::env::temp_dir().join(format!("waypoint-offsite-evil-{}", std::process::id()));
        let mut evil = MAGIC.to_vec();
        let name = b"../escape";
        evil.extend_from_slice(&(name.len() as u16).to_be_bytes());
        evil.extend_from_slice(name);
        evil.extend_from_slice(&1u64.to_be_bytes());
        evil.push(b'x');
        assert!(unpack(&evil, &dir).is_err());
        assert!(unpack(b"not a backup", &dir).is_err());
        assert!(!dir.parent().unwrap().join("escape").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn names_and_keys_are_checked() {
        assert!(object_name(Path::new("/backups/latest")).is_err());
        assert!(parse_key("abc").is_err());
        assert!(parse_key(&"g".repeat(64)).is_err());
        assert_eq!(day_of("waypoint-backup-1970-01-02.wpbk"), Some(1));
        assert_eq!(day_of("something-else"), None);
    }
}
