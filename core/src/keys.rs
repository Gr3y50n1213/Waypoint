//! The key bundle: the random **master key** that protects all of a person's data, stored on the
//! server only in encrypted form. The password (through OPAQUE's export key) unlocks it on a
//! device; the server never has the means to.
//!
//! Because the master key is random and only *wrapped* by a password-derived key, changing the
//! password re-wraps 32 bytes instead of re-encrypting every activity (PLAN.md 4.2). A recovery
//! key adds a second wrapping of the same master key (`recovery.rs`).

use crate::crypto::{open, seal, CryptoError, SecretKey, KEY_LEN};
use hkdf::Hkdf;
use sha2::Sha256;

const BUNDLE_V1: u8 = 1;
const WRAP_LABEL: &[u8] = b"waypoint/v1/bundle-wrap-from-password";
const CONTEXT_PREFIX: &[u8] = b"waypoint/key-bundle/v1/";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum KeyError {
    /// Wrong key (so a wrong password), a different account, or tampered data. Not told apart.
    #[error("could not unlock the key bundle")]
    Unlock,
    #[error("bundle format not supported")]
    Format,
    #[error("random number generator failed")]
    Random,
}

impl From<CryptoError> for KeyError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => KeyError::Random,
            _ => KeyError::Unlock,
        }
    }
}

/// Key used to wrap the master key, derived from OPAQUE's export key with a purpose label so it
/// is never the same key as anything else derived from it.
fn wrapping_key(export_key: &[u8]) -> SecretKey {
    let hk = Hkdf::<Sha256>::new(None, export_key);
    let mut out = [0u8; KEY_LEN];
    hk.expand(WRAP_LABEL, &mut out)
        .expect("32 bytes is a valid HKDF-SHA256 output length");
    SecretKey::from_bytes(out)
}

/// Binds the bundle to one account, so it cannot be moved onto another account's record.
fn context(account_id: &str) -> Vec<u8> {
    [CONTEXT_PREFIX, account_id.as_bytes()].concat()
}

/// Makes a new master key and the encrypted bundle to store on the server.
pub fn create(export_key: &[u8], account_id: &str) -> Result<(Vec<u8>, SecretKey), KeyError> {
    let master = SecretKey::generate()?;
    let bundle = wrap(&master, export_key, account_id)?;
    Ok((bundle, master))
}

/// Wraps an existing master key (used when the password changes).
pub fn wrap(master: &SecretKey, export_key: &[u8], account_id: &str) -> Result<Vec<u8>, KeyError> {
    let sealed = seal(
        &wrapping_key(export_key),
        &context(account_id),
        master.as_bytes(),
    )?;
    let mut out = Vec::with_capacity(1 + sealed.len());
    out.push(BUNDLE_V1);
    out.extend_from_slice(&sealed);
    Ok(out)
}

/// Unlocks the master key from the bundle the server returned.
pub fn unlock(export_key: &[u8], account_id: &str, bundle: &[u8]) -> Result<SecretKey, KeyError> {
    match bundle.first() {
        Some(&BUNDLE_V1) => {}
        _ => return Err(KeyError::Format),
    }
    let plain = open(
        &wrapping_key(export_key),
        &context(account_id),
        &bundle[1..],
    )?;
    let bytes: [u8; KEY_LEN] = plain.try_into().map_err(|_| KeyError::Unlock)?;
    Ok(SecretKey::from_bytes(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXPORT: [u8; 64] = [7; 64];

    #[test]
    fn a_bundle_unlocks_with_the_same_export_key() {
        let (bundle, master) = create(&EXPORT, "acct1").unwrap();
        let again = unlock(&EXPORT, "acct1", &bundle).unwrap();
        assert_eq!(master.as_bytes(), again.as_bytes());
    }

    #[test]
    fn the_wrong_key_the_wrong_account_or_tampering_all_fail_the_same_way() {
        let (bundle, _) = create(&EXPORT, "acct1").unwrap();
        assert_eq!(
            unlock(&[8; 64], "acct1", &bundle).err(),
            Some(KeyError::Unlock)
        );
        assert_eq!(
            unlock(&EXPORT, "acct2", &bundle).err(),
            Some(KeyError::Unlock)
        );
        let mut t = bundle.clone();
        let last = t.len() - 1;
        t[last] ^= 1;
        assert_eq!(unlock(&EXPORT, "acct1", &t).err(), Some(KeyError::Unlock));
        assert_eq!(unlock(&EXPORT, "acct1", &[]).err(), Some(KeyError::Format));
        assert_eq!(
            unlock(&EXPORT, "acct1", &[9, 1, 2]).err(),
            Some(KeyError::Format)
        );
    }

    #[test]
    fn the_bundle_does_not_contain_the_master_key_in_the_clear() {
        let (bundle, master) = create(&EXPORT, "acct1").unwrap();
        let m = master.as_bytes();
        assert!(!bundle.windows(m.len()).any(|w| w == m));
    }

    #[test]
    fn changing_the_password_rewraps_the_same_master_key() {
        let (old, master) = create(&EXPORT, "acct1").unwrap();
        let new_export = [9u8; 64];
        let rewrapped = wrap(&master, &new_export, "acct1").unwrap();
        assert_ne!(old, rewrapped);
        let got = unlock(&new_export, "acct1", &rewrapped).unwrap();
        assert_eq!(got.as_bytes(), master.as_bytes());
        assert!(unlock(&EXPORT, "acct1", &rewrapped).is_err());
    }
}
