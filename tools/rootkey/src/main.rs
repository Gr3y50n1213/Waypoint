//! **The collective's root key**, kept offline on two USB sticks (core/src/nodes.rs: the root key
//! signs only approval keys and revocations, by hand; its public half is built into the app).
//!
//! - `waypoint-rootkey make <stick A> <stick B>` makes a new root key in memory, locks it with a
//!   passphrase typed here (hidden), writes the locked copy to both sticks, opens both copies again
//!   to check them, and prints the public half (safe to share) to the screen and to
//!   `waypoint-root-public.txt` in the folder it was run from.
//! - `waypoint-rootkey check <file>` opens a locked copy with the passphrase and prints its public
//!   fingerprint, to check a stick still works.
//!
//! The key itself is never written anywhere but the two sticks, never printed, and never sent
//! anywhere: this tool makes no network connection. Locking is Argon2id (256 MiB, 4 passes) over
//! the passphrase with a random salt, then the core's sealing (XChaCha20-Poly1305) bound to the
//! file's header, so the cost settings cannot be changed without the file failing to open.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use argon2::{Algorithm, Argon2, Params, Version};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use waypoint_core::crypto::{self, SecretKey};
use waypoint_core::identity::{fingerprint_hex, fingerprint_words, Identity, SEED_LEN};
use zeroize::Zeroizing;

const MAGIC: &[u8; 8] = b"WPROOT1\0";
const FILE_NAME: &str = "waypoint-root.key";
const PUBLIC_FILE: &str = "waypoint-root-public.txt";
const CONTEXT: &[u8] = b"waypoint root key v1";
const SALT_LEN: usize = 16;
const HEADER_LEN: usize = 8 + 4 * 3 + SALT_LEN;

/// Argon2id cost: memory in KiB, passes, lanes.
#[derive(Clone, Copy)]
struct Cost {
    m_kib: u32,
    t: u32,
    p: u32,
}

const COST: Cost = Cost {
    m_kib: 256 * 1024,
    t: 4,
    p: 1,
};
/// The least a file may ask for, so a changed file cannot make the passphrase cheap to guess.
const MIN_COST: Cost = Cost {
    m_kib: 64 * 1024,
    t: 3,
    p: 1,
};

fn derive(passphrase: &str, salt: &[u8], c: Cost) -> Result<SecretKey, String> {
    let params = Params::new(c.m_kib, c.t, c.p, Some(32)).map_err(|e| e.to_string())?;
    let mut out = Zeroizing::new([0u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(passphrase.as_bytes(), salt, &mut out[..])
        .map_err(|e| e.to_string())?;
    Ok(SecretKey::from_bytes(*out))
}

fn header(c: Cost, salt: &[u8; SALT_LEN]) -> Vec<u8> {
    let mut h = Vec::with_capacity(HEADER_LEN);
    h.extend_from_slice(MAGIC);
    h.extend_from_slice(&c.m_kib.to_le_bytes());
    h.extend_from_slice(&c.t.to_le_bytes());
    h.extend_from_slice(&c.p.to_le_bytes());
    h.extend_from_slice(salt);
    h
}

fn aad(head: &[u8]) -> Vec<u8> {
    [CONTEXT, b"/", head].concat()
}

/// The locked file for `seed` under `passphrase`.
fn lock(seed: &[u8; SEED_LEN], passphrase: &str, c: Cost) -> Result<Vec<u8>, String> {
    let mut salt = [0u8; SALT_LEN];
    salt.copy_from_slice(&SecretKey::generate().map_err(|e| e.to_string())?.as_bytes()[..SALT_LEN]);
    let head = header(c, &salt);
    let key = derive(passphrase, &salt, c)?;
    let sealed = crypto::seal(&key, &aad(&head), seed).map_err(|e| e.to_string())?;
    Ok([head, sealed].concat())
}

/// Opens a locked file: the root key, or why not.
fn unlock(file: &[u8], passphrase: &str) -> Result<Identity, String> {
    if file.len() < HEADER_LEN || &file[..8] != MAGIC {
        return Err("this is not a Waypoint root key file".into());
    }
    let n = |i: usize| u32::from_le_bytes(file[8 + 4 * i..12 + 4 * i].try_into().unwrap());
    let c = Cost {
        m_kib: n(0),
        t: n(1),
        p: n(2),
    };
    if c.m_kib < MIN_COST.m_kib
        || c.t < MIN_COST.t
        || c.p < 1
        || c.m_kib > 4 * 1024 * 1024
        || c.t > 64
        || c.p > 16
    {
        return Err("the file's settings have been changed".into());
    }
    let (head, sealed) = file.split_at(HEADER_LEN);
    let key = derive(passphrase, &head[20..], c)?;
    let seed = Zeroizing::new(
        crypto::open(&key, &aad(head), sealed)
            .map_err(|_| "wrong passphrase, or the file is damaged".to_string())?,
    );
    let seed: &[u8; SEED_LEN] = seed[..]
        .try_into()
        .map_err(|_| "the file is damaged".to_string())?;
    Ok(Identity::from_seed(seed))
}

fn ask(prompt: &str) -> Result<Zeroizing<String>, String> {
    rpassword::prompt_password(prompt)
        .map(Zeroizing::new)
        .map_err(|e| e.to_string())
}

/// Six or more words and at least 20 characters.
fn strong_enough(p: &str) -> bool {
    p.split_whitespace().count() >= 6 && p.chars().count() >= 20
}

fn make(a: &Path, b: &Path) -> Result<(), String> {
    for d in [a, b] {
        if !d.is_dir() {
            return Err(format!(
                "{} is not a folder or drive that exists",
                d.display()
            ));
        }
        if d.join(FILE_NAME).exists() {
            return Err(format!(
                "{} already holds a root key; nothing was changed",
                d.display()
            ));
        }
    }
    if same_place(a, b) {
        return Err("stick A and stick B must be two different drives".into());
    }
    println!("Type the passphrase: six or more random words. Nothing shows as you type.");
    let p1 = ask("Passphrase: ")?;
    if !strong_enough(&p1) {
        return Err("use six or more words (at least 20 characters); nothing was changed".into());
    }
    let p2 = ask("Again, to check: ")?;
    if *p1 != *p2 {
        return Err("the two did not match; nothing was changed".into());
    }
    let seed = Zeroizing::new(*SecretKey::generate().map_err(|e| e.to_string())?.as_bytes());
    let public = Identity::from_seed(&seed).public();
    println!("Locking the key (this takes a few seconds)...");
    let file = lock(&seed, &p1, COST)?;
    for d in [a, b] {
        let path = d.join(FILE_NAME);
        let mut f = fs::File::create_new(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        f.write_all(&file)
            .and_then(|_| f.sync_all())
            .map_err(|e| format!("{}: {e}", path.display()))?;
    }
    println!("Checking both copies open with your passphrase...");
    for d in [a, b] {
        let path = d.join(FILE_NAME);
        let back = fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        let id = unlock(&back, &p1)?;
        if id.public().as_bytes() != public.as_bytes() {
            return Err(format!(
                "the copy on {} does not match; do not use it",
                d.display()
            ));
        }
        println!("  {}  ok", path.display());
    }
    let fp = public.fingerprint();
    let text = format!(
        "Waypoint root key, public half (safe to share; it goes into the app)\nfingerprint: {}\nwords: {}\npublic: {}\n",
        fingerprint_hex(&fp),
        fingerprint_words(&fp),
        B64.encode(public.as_bytes()),
    );
    fs::write(PUBLIC_FILE, &text).map_err(|e| format!("{PUBLIC_FILE}: {e}"))?;
    println!("\nDone. Both sticks hold the locked root key.\n");
    println!("fingerprint: {}", fingerprint_hex(&fp));
    println!("words:       {}", fingerprint_words(&fp));
    println!("\nThe public half was also saved to {PUBLIC_FILE} here.");
    println!("Now unplug both sticks and put them in two different safe places.");
    Ok(())
}

fn check(file: &Path) -> Result<(), String> {
    let bytes = fs::read(file).map_err(|e| format!("{}: {e}", file.display()))?;
    let p = ask("Passphrase: ")?;
    let id = unlock(&bytes, &p)?;
    let fp = id.public().fingerprint();
    println!(
        "Opens fine.\nfingerprint: {}\nwords:       {}",
        fingerprint_hex(&fp),
        fingerprint_words(&fp)
    );
    Ok(())
}

/// Whether two paths are on the same drive (Windows: the same drive letter).
fn same_place(a: &Path, b: &Path) -> bool {
    let root = |p: &Path| -> PathBuf {
        p.canonicalize()
            .unwrap_or_else(|_| p.to_path_buf())
            .components()
            .take(1)
            .collect()
    };
    a.canonicalize().ok() == b.canonicalize().ok() || root(a) == root(b)
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["make", a, b] => make(Path::new(a), Path::new(b)),
        ["check", f] => check(Path::new(f)),
        _ => Err(
            "use: waypoint-rootkey make <stick A> <stick B>   or   waypoint-rootkey check <file>"
                .into(),
        ),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("Stopped: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CHEAP: Cost = MIN_COST;
    const PASS: &str = "otter canyon lamp velvet orbit maple";

    #[test]
    fn a_locked_key_opens_only_with_its_passphrase_and_unchanged() {
        let seed = [7u8; SEED_LEN];
        let file = lock(&seed, PASS, CHEAP).unwrap();
        let want = Identity::from_seed(&seed).public();
        assert_eq!(
            unlock(&file, PASS).unwrap().public().as_bytes(),
            want.as_bytes()
        );
        assert!(unlock(&file, "otter canyon lamp velvet orbit maples").is_err());
        // Any changed byte, the cost settings included, and it does not open.
        for i in [0, 9, 20, 30, HEADER_LEN + 2, file.len() - 1] {
            let mut bad = file.clone();
            bad[i] ^= 1;
            assert!(unlock(&bad, PASS).is_err(), "byte {i}");
        }
        // Settings below the floor are refused before any work.
        let mut cheap = file.clone();
        cheap[8..12].copy_from_slice(&1024u32.to_le_bytes());
        assert!(unlock(&cheap, PASS).err().unwrap().contains("changed"));
    }

    #[test]
    fn the_file_never_holds_the_key_in_the_clear() {
        let seed = [0x5Au8; SEED_LEN];
        let file = lock(&seed, PASS, CHEAP).unwrap();
        assert!(!file.windows(SEED_LEN).any(|w| w == seed));
    }

    #[test]
    fn a_passphrase_needs_six_words() {
        assert!(strong_enough(PASS));
        assert!(!strong_enough("correct horse battery staple"));
        assert!(!strong_enough("a b c d e f"));
    }
}
