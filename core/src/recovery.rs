//! The recovery key: a second way to unlock the master key when the password is forgotten
//! (PLAN.md 4.2, option 1). It is random, shown to the person once as text to save, and never
//! sent to the server.
//!
//! From the recovery key the phone derives two independent values with HKDF and different labels:
//! - a **wrapping key** that seals a second copy of the master key (the recovery bundle), and
//! - an **auth token** that proves to the server "I hold the recovery key" so it lets a new
//!   password be set. The server stores only the SHA-256 of the auth token.
//!
//! Using the recovery key shows the auth token to the server once, so after a recovery the phone
//! always makes a new recovery key (`docs/api/account-protocol.md`). The token cannot be turned
//! back into the recovery key, so the server still cannot open the bundle.

use crate::crypto::{open, seal, CryptoError, SecretKey, KEY_LEN};
use hkdf::Hkdf;
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

const BUNDLE_V1: u8 = 1;
const WRAP_LABEL: &[u8] = b"waypoint/v1/bundle-wrap-from-recovery";
const AUTH_LABEL: &[u8] = b"waypoint/v1/recovery-auth";
const CONTEXT_PREFIX: &[u8] = b"waypoint/recovery-bundle/v1/";
/// Crockford base32: no I, L, O or U, so it is hard to misread.
const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
/// Two bytes of checksum after the key catch almost every typo.
const CHECK_LEN: usize = 2;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum RecoveryError {
    /// The typed recovery key has a wrong character, a missing one, or a typo.
    #[error("that recovery key is not valid; check each group")]
    BadText,
    /// The key is valid but does not open this account's recovery bundle.
    #[error("that recovery key does not belong to this account")]
    WrongKey,
    #[error("random number generator failed")]
    Random,
}

impl From<CryptoError> for RecoveryError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => RecoveryError::Random,
            _ => RecoveryError::WrongKey,
        }
    }
}

/// A recovery key. Wiped from memory when dropped.
pub struct RecoveryKey(Zeroizing<[u8; KEY_LEN]>);

impl RecoveryKey {
    pub fn generate() -> Result<Self, RecoveryError> {
        let mut k = [0u8; KEY_LEN];
        getrandom::fill(&mut k).map_err(|_| RecoveryError::Random)?;
        Ok(RecoveryKey(Zeroizing::new(k)))
    }

    /// The text to show and save: 11 groups of 5 characters, for example
    /// `7KQ2M-...`. The last characters carry a checksum.
    pub fn to_text(&self) -> String {
        let mut bytes = Vec::with_capacity(KEY_LEN + CHECK_LEN);
        bytes.extend_from_slice(&self.0[..]);
        bytes.extend_from_slice(&checksum(&self.0[..]));
        let chars = encode(&bytes);
        chars
            .as_bytes()
            .chunks(5)
            .map(|c| std::str::from_utf8(c).expect("ASCII"))
            .collect::<Vec<_>>()
            .join("-")
    }

    /// Reads a typed or pasted recovery key. Upper or lower case, spaces and dashes are ignored,
    /// and the easily confused letters O, I and L are read as 0, 1 and 1.
    pub fn from_text(text: &str) -> Result<Self, RecoveryError> {
        let cleaned: String = text
            .chars()
            .filter(|c| !c.is_whitespace() && *c != '-')
            .map(|c| match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                other => other,
            })
            .collect();
        let bytes = decode(&cleaned).ok_or(RecoveryError::BadText)?;
        if bytes.len() != KEY_LEN + CHECK_LEN {
            return Err(RecoveryError::BadText);
        }
        let (key, check) = bytes.split_at(KEY_LEN);
        if checksum(key) != check {
            return Err(RecoveryError::BadText);
        }
        let mut k = [0u8; KEY_LEN];
        k.copy_from_slice(key);
        Ok(RecoveryKey(Zeroizing::new(k)))
    }

    fn derive(&self, label: &[u8]) -> Zeroizing<[u8; KEY_LEN]> {
        let hk = Hkdf::<Sha256>::new(None, &self.0[..]);
        let mut out = Zeroizing::new([0u8; KEY_LEN]);
        hk.expand(label, &mut out[..])
            .expect("32 bytes is a valid HKDF-SHA256 output length");
        out
    }

    /// Sent to the server only when recovering, to prove the key is held.
    pub fn auth_token(&self) -> Zeroizing<[u8; KEY_LEN]> {
        self.derive(AUTH_LABEL)
    }

    /// What the server stores to check an auth token later.
    pub fn check_value(&self) -> [u8; 32] {
        check_of(&self.auth_token()[..])
    }

    /// Seals a second copy of the master key under this recovery key.
    pub fn wrap(&self, master: &SecretKey, account_id: &str) -> Result<Vec<u8>, RecoveryError> {
        let key = SecretKey::from_bytes(*self.derive(WRAP_LABEL));
        let sealed = seal(&key, &context(account_id), master.as_bytes())?;
        let mut out = Vec::with_capacity(1 + sealed.len());
        out.push(BUNDLE_V1);
        out.extend_from_slice(&sealed);
        Ok(out)
    }

    /// Opens the recovery bundle the server returned.
    pub fn unlock(&self, account_id: &str, bundle: &[u8]) -> Result<SecretKey, RecoveryError> {
        if bundle.first() != Some(&BUNDLE_V1) {
            return Err(RecoveryError::WrongKey);
        }
        let key = SecretKey::from_bytes(*self.derive(WRAP_LABEL));
        let plain = open(&key, &context(account_id), &bundle[1..])?;
        let bytes: [u8; KEY_LEN] = plain.try_into().map_err(|_| RecoveryError::WrongKey)?;
        Ok(SecretKey::from_bytes(bytes))
    }
}

/// The server's check of an auth token: SHA-256. Shared so the server and the phone agree.
pub fn check_of(auth_token: &[u8]) -> [u8; 32] {
    Sha256::digest(auth_token).into()
}

fn context(account_id: &str) -> Vec<u8> {
    [CONTEXT_PREFIX, account_id.as_bytes()].concat()
}

fn checksum(key: &[u8]) -> [u8; CHECK_LEN] {
    let d = Sha256::digest([b"waypoint/v1/recovery-checksum".as_slice(), key].concat());
    [d[0], d[1]]
}

fn encode(bytes: &[u8]) -> String {
    let mut out = String::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    for &b in bytes {
        acc = (acc << 8) | b as u32;
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            out.push(ALPHABET[((acc >> bits) & 31) as usize] as char);
        }
    }
    if bits > 0 {
        out.push(ALPHABET[((acc << (5 - bits)) & 31) as usize] as char);
    }
    out
}

fn decode(text: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in text.bytes() {
        let v = ALPHABET.iter().position(|&a| a == c)? as u32;
        acc = (acc << 5) | v;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    // The spare bits at the end are zero in every key the app writes. Requiring that means a
    // typo in the last character cannot go unnoticed by landing only on those bits.
    if acc != 0 {
        return None;
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_text_form_round_trips_and_is_easy_to_read() {
        let k = RecoveryKey::generate().unwrap();
        let text = k.to_text();
        assert_eq!(text.split('-').count(), 11, "{text}");
        assert!(text.split('-').all(|g| g.len() == 5));
        assert!(!text.contains(['I', 'L', 'O', 'U']));
        let back = RecoveryKey::from_text(&text).unwrap();
        assert_eq!(back.0[..], k.0[..]);
        // Lower case, spaces instead of dashes, and look-alike letters still work.
        let messy = text.to_lowercase().replace('-', " ").replace('0', "o");
        assert_eq!(RecoveryKey::from_text(&messy).unwrap().0[..], k.0[..]);
    }

    #[test]
    fn a_change_that_only_touches_the_spare_end_bits_is_refused() {
        // 55 characters hold 275 bits; the key and checksum use 272, so the last character has
        // three spare bits. Setting any of them must not read as the same key.
        for _ in 0..20 {
            let k = RecoveryKey::generate().unwrap();
            let text = k.to_text();
            let last = text.chars().last().unwrap();
            let v = ALPHABET.iter().position(|&a| a as char == last).unwrap();
            assert_eq!(v & 0b111, 0, "written keys have zero spare bits");
            for spare in 1..8usize {
                let changed = ALPHABET[v | spare] as char;
                let t = format!("{}{}", &text[..text.len() - 1], changed);
                assert_eq!(
                    RecoveryKey::from_text(&t).err(),
                    Some(RecoveryError::BadText)
                );
            }
        }
    }

    #[test]
    fn typos_and_missing_characters_are_caught() {
        let k = RecoveryKey::generate().unwrap();
        let text = k.to_text();
        let mut caught = 0;
        for i in (0..text.len()).filter(|i| text.as_bytes()[*i] != b'-') {
            let mut t = text.clone().into_bytes();
            t[i] = if t[i] == b'2' { b'3' } else { b'2' };
            if RecoveryKey::from_text(std::str::from_utf8(&t).unwrap()).is_err() {
                caught += 1;
            }
        }
        // A 16-bit checksum misses about 1 in 65,000 typos; all 55 here must be caught.
        assert_eq!(caught, 55);
        assert_eq!(
            RecoveryKey::from_text(&text[..text.len() - 1]).err(),
            Some(RecoveryError::BadText)
        );
        assert_eq!(
            RecoveryKey::from_text("not a key").err(),
            Some(RecoveryError::BadText)
        );
    }

    #[test]
    fn the_recovery_bundle_opens_only_with_its_key_and_account() {
        let k = RecoveryKey::generate().unwrap();
        let master = SecretKey::generate().unwrap();
        let bundle = k.wrap(&master, "acct1").unwrap();
        let got = k.unlock("acct1", &bundle).unwrap();
        assert_eq!(got.as_bytes(), master.as_bytes());
        let other = RecoveryKey::generate().unwrap();
        assert_eq!(
            other.unlock("acct1", &bundle).err(),
            Some(RecoveryError::WrongKey)
        );
        assert_eq!(
            k.unlock("acct2", &bundle).err(),
            Some(RecoveryError::WrongKey)
        );
        // A password bundle cannot be passed off as a recovery bundle or the other way round.
        let pw_bundle = crate::keys::wrap(&master, &[7u8; 64], "acct1").unwrap();
        assert!(k.unlock("acct1", &pw_bundle).is_err());
    }

    #[test]
    fn the_auth_token_and_check_reveal_neither_the_key_nor_the_wrapping_key() {
        let k = RecoveryKey::generate().unwrap();
        let token = k.auth_token();
        assert_ne!(token[..], k.0[..]);
        assert_ne!(token[..], k.derive(WRAP_LABEL)[..]);
        assert_eq!(k.check_value(), check_of(&token[..]));
        assert_ne!(k.check_value()[..], token[..]);
    }
}
