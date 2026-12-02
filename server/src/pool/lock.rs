//! The core's own lock on an item before it leaves for storage nodes (ADR 0035). The phone has
//! already sealed the item; this second seal uses a fresh random key for each version of each
//! item, kept only in the core's records. So a copy is random-looking bytes whatever it holds, two
//! versions or two items never look alike, and destroying the key makes every copy of that version
//! unreadable, even on a node that never deletes it.
//!
//! The cipher is the core's usual one (`waypoint_core::crypto`); nothing new is made here.

use waypoint_core::crypto::{self, CryptoError, SecretKey};

/// Binds a locked copy to its item and version, so one cannot be put in another's place.
fn context(item: &str, version: i64) -> Vec<u8> {
    format!("pool item v1/{item}/{version}").into_bytes()
}

/// Locks `bytes` of `item` at `version` under a new key.
pub fn lock(item: &str, version: i64, bytes: &[u8]) -> Result<(SecretKey, Vec<u8>), CryptoError> {
    let key = SecretKey::generate()?;
    let locked = crypto::seal(&key, &context(item, version), bytes)?;
    Ok((key, locked))
}

/// Opens a locked copy of `item` at `version` with the key from the core's records.
pub fn unlock(
    item: &str,
    version: i64,
    key: &SecretKey,
    locked: &[u8],
) -> Result<Vec<u8>, CryptoError> {
    crypto::open(key, &context(item, version), locked)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_locked_copy_opens_only_with_its_key_item_and_version() {
        let bytes = b"what the phone sealed".to_vec();
        let (key, locked) = lock("acc/blob", 3, &bytes).unwrap();
        assert_eq!(unlock("acc/blob", 3, &key, &locked).unwrap(), bytes);
        assert!(
            unlock("acc/blob", 4, &key, &locked).is_err(),
            "another version"
        );
        assert!(
            unlock("acc/other", 3, &key, &locked).is_err(),
            "another item"
        );
        let (other, _) = lock("acc/blob", 3, &bytes).unwrap();
        assert!(
            unlock("acc/blob", 3, &other, &locked).is_err(),
            "another key"
        );
        let mut changed = locked.clone();
        *changed.last_mut().unwrap() ^= 1;
        assert!(
            unlock("acc/blob", 3, &key, &changed).is_err(),
            "a changed copy"
        );
    }

    #[test]
    fn the_same_bytes_locked_twice_look_nothing_alike() {
        let bytes = vec![7u8; 4096];
        let (_, a) = lock("acc/blob", 1, &bytes).unwrap();
        let (_, b) = lock("acc/blob", 1, &bytes).unwrap();
        assert_ne!(a, b);
        let same = a.iter().zip(&b).filter(|(x, y)| x == y).count();
        assert!(same < a.len() / 32, "{same} bytes alike");
        assert!(
            !a.windows(32).any(|w| w == &bytes[..32]),
            "no trace of the bytes"
        );
    }
}
