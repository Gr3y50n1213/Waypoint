//! Narrow crypto interface (ADR 0002). All other modules go through this one.
//!
//! Format of a sealed blob: `[version: 1 byte][nonce: 24 bytes][ciphertext || tag]`.
//! XChaCha20-Poly1305 with a fresh random 192-bit nonce per message. The version byte and
//! a caller-supplied context string are bound as authenticated data, so a blob cannot be
//! opened under a different version, purpose or object ID.

use chacha20poly1305::aead::array::Array;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::XChaCha20Poly1305;
use zeroize::Zeroize;

pub const KEY_LEN: usize = 32;
const NONCE_LEN: usize = 24;
const TAG_LEN: usize = 16;
const FORMAT_V1: u8 = 1;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum CryptoError {
    #[error("random number generator failed")]
    Random,
    #[error("encryption failed")]
    Seal,
    /// Wrong key, wrong context, tampered data, or unsupported format. Deliberately not
    /// distinguished, so callers cannot build an oracle out of the error.
    #[error("decryption failed")]
    Open,
}

/// A 256-bit secret key that is wiped from memory when dropped.
pub struct SecretKey([u8; KEY_LEN]);

impl SecretKey {
    pub fn from_bytes(bytes: [u8; KEY_LEN]) -> Self {
        Self(bytes)
    }

    /// Generates a fresh random key from the operating system's CSPRNG.
    pub fn generate() -> Result<Self, CryptoError> {
        let mut k = [0u8; KEY_LEN];
        getrandom::fill(&mut k).map_err(|_| CryptoError::Random)?;
        Ok(Self(k))
    }

    /// The raw bytes, for wrapping one key under another. Crate-private on purpose: key material
    /// does not leave the core except through the sealed formats.
    /// The raw key bytes. Only for the platform layer to hand to the OS keystore, which keeps the
    /// master key across restarts; never for logging or sending anywhere.
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl Drop for SecretKey {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

// Never print key material.
impl std::fmt::Debug for SecretKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SecretKey(<redacted>)")
    }
}

fn full_aad(context: &[u8]) -> Vec<u8> {
    let mut aad = Vec::with_capacity(context.len() + 1);
    aad.push(FORMAT_V1);
    aad.extend_from_slice(context);
    aad
}

/// Raw XChaCha20-Poly1305 with caller-chosen nonce and AAD. Exposed to this module and
/// its tests only, so the known-answer test can exercise the exact primitive we use.
fn aead_encrypt(
    key: &[u8; KEY_LEN],
    nonce: &[u8; NONCE_LEN],
    aad: &[u8],
    msg: &[u8],
) -> Result<Vec<u8>, CryptoError> {
    XChaCha20Poly1305::new(&Array(*key))
        .encrypt(&Array(*nonce), Payload { msg, aad })
        .map_err(|_| CryptoError::Seal)
}

fn aead_decrypt(
    key: &[u8; KEY_LEN],
    nonce: &[u8; NONCE_LEN],
    aad: &[u8],
    ct: &[u8],
) -> Result<Vec<u8>, CryptoError> {
    XChaCha20Poly1305::new(&Array(*key))
        .decrypt(&Array(*nonce), Payload { msg: ct, aad })
        .map_err(|_| CryptoError::Open)
}

/// Encrypts `plaintext` under `key`, binding `context` (e.g. `b"activity/<id>"`).
pub fn seal(key: &SecretKey, context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let mut nonce = [0u8; NONCE_LEN];
    getrandom::fill(&mut nonce).map_err(|_| CryptoError::Random)?;
    let ct = aead_encrypt(&key.0, &nonce, &full_aad(context), plaintext)?;
    let mut out = Vec::with_capacity(1 + NONCE_LEN + ct.len());
    out.push(FORMAT_V1);
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&ct);
    Ok(out)
}

/// The size `len` bytes are padded to, so a sealed thing's size says little about its content:
/// Padme (Nikitin et al., "Reducing Metadata Leakage from Encrypted Files and Communication with
/// PURBs", 2019) rounds up to a value with few significant bits, at most about 12% larger, and
/// nothing is smaller than 256 bytes (a short message looks like any other short message).
pub fn padded_len(len: usize) -> usize {
    let len = len.max(256);
    let e = usize::BITS - 1 - len.leading_zeros();
    let s = usize::BITS - e.leading_zeros();
    let last_bits = e.saturating_sub(s);
    let mask = (1usize << last_bits) - 1;
    (len + mask) & !mask
}

/// The length first, then the bytes, then zeros up to [padded_len].
pub fn pad(plain: &[u8]) -> Vec<u8> {
    let total = padded_len(4 + plain.len());
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(&(plain.len() as u32).to_le_bytes());
    out.extend_from_slice(plain);
    out.resize(total, 0);
    out
}

/// The bytes [pad] wrapped.
pub fn unpad(padded: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let head: [u8; 4] = padded
        .get(..4)
        .and_then(|h| h.try_into().ok())
        .ok_or(CryptoError::Open)?;
    let len = u32::from_le_bytes(head) as usize;
    padded
        .get(4..)
        .and_then(|rest| rest.get(..len))
        .map(<[u8]>::to_vec)
        .ok_or(CryptoError::Open)
}

/// Whether `b` has the layout [`seal`] makes (for a server that cannot open it).
pub fn looks_sealed(b: &[u8]) -> bool {
    b.len() >= 1 + NONCE_LEN + TAG_LEN && b[0] == FORMAT_V1
}

/// Decrypts a blob produced by [`seal`] with the same key and context.
pub fn open(key: &SecretKey, context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, CryptoError> {
    if sealed.len() < 1 + NONCE_LEN + TAG_LEN || sealed[0] != FORMAT_V1 {
        return Err(CryptoError::Open);
    }
    let mut nonce = [0u8; NONCE_LEN];
    nonce.copy_from_slice(&sealed[1..1 + NONCE_LEN]);
    aead_decrypt(&key.0, &nonce, &full_aad(context), &sealed[1 + NONCE_LEN..])
}

#[cfg(test)]
mod tests {
    use super::*;

    // draft-irtf-cfrg-xchacha, Appendix A.1 (same vector as the upstream crate's tests).
    const KEY: [u8; 32] = [
        0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x8b, 0x8c, 0x8d, 0x8e,
        0x8f, 0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b, 0x9c, 0x9d,
        0x9e, 0x9f,
    ];
    const NONCE: [u8; 24] = [
        0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x4b, 0x4c, 0x4d, 0x4e,
        0x4f, 0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57,
    ];
    const AAD: [u8; 12] = [
        0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7,
    ];
    const PLAINTEXT: &[u8] = b"Ladies and Gentlemen of the class of '99: \
        If I could offer you only one tip for the future, sunscreen would be it.";
    const CIPHERTEXT_AND_TAG: [u8; 130] = [
        0xbd, 0x6d, 0x17, 0x9d, 0x3e, 0x83, 0xd4, 0x3b, 0x95, 0x76, 0x57, 0x94, 0x93, 0xc0, 0xe9,
        0x39, 0x57, 0x2a, 0x17, 0x00, 0x25, 0x2b, 0xfa, 0xcc, 0xbe, 0xd2, 0x90, 0x2c, 0x21, 0x39,
        0x6c, 0xbb, 0x73, 0x1c, 0x7f, 0x1b, 0x0b, 0x4a, 0xa6, 0x44, 0x0b, 0xf3, 0xa8, 0x2f, 0x4e,
        0xda, 0x7e, 0x39, 0xae, 0x64, 0xc6, 0x70, 0x8c, 0x54, 0xc2, 0x16, 0xcb, 0x96, 0xb7, 0x2e,
        0x12, 0x13, 0xb4, 0x52, 0x2f, 0x8c, 0x9b, 0xa4, 0x0d, 0xb5, 0xd9, 0x45, 0xb1, 0x1b, 0x69,
        0xb9, 0x82, 0xc1, 0xbb, 0x9e, 0x3f, 0x3f, 0xac, 0x2b, 0xc3, 0x69, 0x48, 0x8f, 0x76, 0xb2,
        0x38, 0x35, 0x65, 0xd3, 0xff, 0xf9, 0x21, 0xf9, 0x66, 0x4c, 0x97, 0x63, 0x7d, 0xa9, 0x76,
        0x88, 0x12, 0xf6, 0x15, 0xc6, 0x8b, 0x13, 0xb5, 0x2e, // ciphertext ends
        0xc0, 0x87, 0x59, 0x24, 0xc1, 0xc7, 0x98, 0x79, 0x47, 0xde, 0xaf, 0xd8, 0x78, 0x0a, 0xcf,
        0x49, // tag
    ];

    #[test]
    fn known_answer_xchacha20poly1305() {
        let ct = aead_encrypt(&KEY, &NONCE, &AAD, PLAINTEXT).unwrap();
        assert_eq!(ct, CIPHERTEXT_AND_TAG);
        let pt = aead_decrypt(&KEY, &NONCE, &AAD, &CIPHERTEXT_AND_TAG).unwrap();
        assert_eq!(pt, PLAINTEXT);
    }

    #[test]
    fn seal_open_round_trip() {
        let k = SecretKey::generate().unwrap();
        let sealed = seal(&k, b"ctx", b"hello").unwrap();
        assert_eq!(open(&k, b"ctx", &sealed).unwrap(), b"hello");
        assert_eq!(sealed.len(), 1 + 24 + 5 + 16);
    }

    #[test]
    fn empty_plaintext_works() {
        let k = SecretKey::generate().unwrap();
        let sealed = seal(&k, b"c", b"").unwrap();
        assert_eq!(open(&k, b"c", &sealed).unwrap(), b"");
    }

    #[test]
    fn nonces_are_fresh_each_time() {
        let k = SecretKey::generate().unwrap();
        let a = seal(&k, b"c", b"same").unwrap();
        let b = seal(&k, b"c", b"same").unwrap();
        assert_ne!(a, b);
        assert_ne!(a[1..25], b[1..25]);
    }

    #[test]
    fn wrong_key_wrong_context_and_tampering_are_rejected() {
        let k = SecretKey::generate().unwrap();
        let other = SecretKey::generate().unwrap();
        let sealed = seal(&k, b"ctx-a", b"secret").unwrap();
        assert_eq!(open(&other, b"ctx-a", &sealed), Err(CryptoError::Open));
        assert_eq!(open(&k, b"ctx-b", &sealed), Err(CryptoError::Open));
        for i in 0..sealed.len() {
            let mut t = sealed.clone();
            t[i] ^= 0x01;
            assert_eq!(open(&k, b"ctx-a", &t), Err(CryptoError::Open), "byte {i}");
        }
    }

    #[test]
    fn short_and_unknown_version_blobs_are_rejected() {
        let k = SecretKey::generate().unwrap();
        assert_eq!(open(&k, b"c", &[]), Err(CryptoError::Open));
        assert_eq!(open(&k, b"c", &[1u8; 20]), Err(CryptoError::Open));
        let mut sealed = seal(&k, b"c", b"x").unwrap();
        sealed[0] = 2;
        assert_eq!(open(&k, b"c", &sealed), Err(CryptoError::Open));
    }

    #[test]
    fn debug_output_never_shows_key_bytes() {
        let k = SecretKey::from_bytes([0xAB; 32]);
        let s = format!("{k:?}");
        assert!(!s.to_lowercase().contains("ab"));
        assert!(s.contains("redacted"));
    }
}

#[cfg(test)]
mod padding_tests {
    use super::*;

    #[test]
    fn sizes_round_up_a_little_and_short_things_all_look_alike() {
        for n in [0, 1, 10, 100, 250] {
            assert_eq!(padded_len(n), 256, "{n}");
        }
        for n in [257usize, 1000, 4097, 70_000, 1_000_000, 40_000_000] {
            let p = padded_len(n);
            assert!(p >= n && p as f64 <= n as f64 * 1.125 + 1.0, "{n} -> {p}");
        }
        assert_eq!(unpad(&pad(b"hello")).unwrap(), b"hello");
        assert_eq!(pad(b"hi").len(), pad(&[1u8; 200]).len());
        assert!(unpad(&[9, 9]).is_err());
    }
}
