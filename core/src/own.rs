//! Small things only the account's own devices may read, such as the bio of a private profile
//! (security audit 2026-11-07, H1). Sealed with the account's master key and bound to the account
//! and to a named purpose, so a sealed value cannot be moved to another account or read as
//! something else. The server keeps the sealed bytes and cannot open them.

use crate::crypto::{self, SecretKey};

/// What a sealed value may be for; anything else is refused.
pub const PURPOSES: &[&str] = &["profile-bio"];

#[derive(Debug, PartialEq, Eq)]
pub enum OwnError {
    UnknownPurpose,
    Seal,
    Open,
}

fn context(purpose: &str, account_id: &str) -> Result<Vec<u8>, OwnError> {
    if !PURPOSES.contains(&purpose) {
        return Err(OwnError::UnknownPurpose);
    }
    Ok(format!("waypoint/v1/own/{purpose}/{account_id}").into_bytes())
}

pub fn seal(
    master: &SecretKey,
    account_id: &str,
    purpose: &str,
    plain: &[u8],
) -> Result<Vec<u8>, OwnError> {
    crypto::seal(master, &context(purpose, account_id)?, plain).map_err(|_| OwnError::Seal)
}

pub fn open(
    master: &SecretKey,
    account_id: &str,
    purpose: &str,
    sealed: &[u8],
) -> Result<Vec<u8>, OwnError> {
    crypto::open(master, &context(purpose, account_id)?, sealed).map_err(|_| OwnError::Open)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(b: u8) -> SecretKey {
        SecretKey::from_bytes([b; 32])
    }

    #[test]
    fn only_the_same_account_and_purpose_open_it() {
        let sealed = seal(&key(1), "acc1", "profile-bio", b"early runs").unwrap();
        assert_eq!(
            open(&key(1), "acc1", "profile-bio", &sealed).unwrap(),
            b"early runs"
        );
        assert_eq!(
            open(&key(2), "acc1", "profile-bio", &sealed),
            Err(OwnError::Open),
            "another key"
        );
        assert_eq!(
            open(&key(1), "acc2", "profile-bio", &sealed),
            Err(OwnError::Open),
            "moved to another account"
        );
        assert!(
            !sealed.windows(10).any(|w| w == b"early runs"),
            "nothing readable"
        );
    }

    #[test]
    fn unknown_purposes_are_refused() {
        assert_eq!(
            seal(&key(1), "acc1", "anything", b"x"),
            Err(OwnError::UnknownPurpose)
        );
        assert_eq!(
            open(&key(1), "acc1", "anything", b"x"),
            Err(OwnError::UnknownPurpose)
        );
    }
}
