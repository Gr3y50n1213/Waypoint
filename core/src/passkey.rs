//! Passkeys as a way to unlock the master key (docs/adr/0012-passkeys.md). A passkey made with
//! the WebAuthn PRF extension gives the phone a secret that only that passkey can produce, on a
//! fingerprint or face check, for Waypoint's fixed input. From it the phone derives a wrapping
//! key with HKDF and seals a copy of the master key: the passkey bundle. The server stores the
//! bundle with the passkey's public key and can open neither; signing in with the passkey gives
//! the phone the same secret again, which opens the bundle.
//!
//! The bundle is bound to the account and to the passkey's credential id, so one passkey's
//! bundle cannot be passed off as another's.

use crate::crypto::{open, seal, CryptoError, SecretKey, KEY_LEN};
use hkdf::Hkdf;
use sha2::Sha256;
use zeroize::Zeroizing;

const BUNDLE_V1: u8 = 1;
const WRAP_LABEL: &[u8] = b"waypoint/v1/bundle-wrap-from-passkey";
const CONTEXT_PREFIX: &[u8] = b"waypoint/passkey-bundle/v1/";

/// The fixed PRF input Waypoint asks every passkey to evaluate (the passkey makes its own secret
/// from it; the same input on another passkey gives a different secret).
pub const PRF_INPUT: &[u8] = b"waypoint/v1/passkey-prf-input";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum PasskeyError {
    /// The passkey gave no secret, or one of the wrong length: it cannot unlock data.
    #[error("this passkey cannot unlock your data")]
    NoSecret,
    /// The secret does not open this bundle (another passkey, account or tampering).
    #[error("this passkey does not unlock this account")]
    WrongKey,
    #[error("random number generator failed")]
    Random,
}

impl From<CryptoError> for PasskeyError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => PasskeyError::Random,
            _ => PasskeyError::WrongKey,
        }
    }
}

/// The secret a passkey produced for Waypoint (its PRF output). Wiped when dropped.
pub struct PasskeySecret(Zeroizing<[u8; KEY_LEN]>);

impl PasskeySecret {
    /// From the PRF output (32 bytes, as WebAuthn gives it).
    pub fn from_prf(output: &[u8]) -> Result<Self, PasskeyError> {
        let bytes: [u8; KEY_LEN] = output.try_into().map_err(|_| PasskeyError::NoSecret)?;
        if bytes.iter().all(|b| *b == 0) {
            return Err(PasskeyError::NoSecret);
        }
        Ok(PasskeySecret(Zeroizing::new(bytes)))
    }

    fn wrapping_key(&self) -> SecretKey {
        let hk = Hkdf::<Sha256>::new(None, &self.0[..]);
        let mut out = Zeroizing::new([0u8; KEY_LEN]);
        hk.expand(WRAP_LABEL, &mut out[..])
            .expect("32 bytes is a valid HKDF-SHA256 output length");
        SecretKey::from_bytes(*out)
    }

    /// Seals [master] for this passkey: what the server keeps.
    pub fn wrap(
        &self,
        master: &SecretKey,
        account_id: &str,
        credential_id: &[u8],
    ) -> Result<Vec<u8>, PasskeyError> {
        let sealed = seal(
            &self.wrapping_key(),
            &context(account_id, credential_id),
            master.as_bytes(),
        )?;
        let mut out = Vec::with_capacity(1 + sealed.len());
        out.push(BUNDLE_V1);
        out.extend_from_slice(&sealed);
        Ok(out)
    }

    /// Opens the bundle the server returned after a passkey sign-in.
    pub fn unlock(
        &self,
        account_id: &str,
        credential_id: &[u8],
        bundle: &[u8],
    ) -> Result<SecretKey, PasskeyError> {
        if bundle.first() != Some(&BUNDLE_V1) {
            return Err(PasskeyError::WrongKey);
        }
        let plain = Zeroizing::new(open(
            &self.wrapping_key(),
            &context(account_id, credential_id),
            &bundle[1..],
        )?);
        let bytes: [u8; KEY_LEN] = plain
            .as_slice()
            .try_into()
            .map_err(|_| PasskeyError::WrongKey)?;
        Ok(SecretKey::from_bytes(bytes))
    }
}

fn context(account_id: &str, credential_id: &[u8]) -> Vec<u8> {
    let mut c =
        Vec::with_capacity(CONTEXT_PREFIX.len() + account_id.len() + 1 + credential_id.len());
    c.extend_from_slice(CONTEXT_PREFIX);
    c.extend_from_slice(account_id.as_bytes());
    c.push(b'/');
    c.extend_from_slice(credential_id);
    c
}

#[cfg(test)]
mod tests {
    use super::*;

    fn master() -> SecretKey {
        SecretKey::from_bytes([7u8; KEY_LEN])
    }

    #[test]
    fn the_bundle_opens_with_the_same_passkey_secret_only() {
        let s = PasskeySecret::from_prf(&[3u8; 32]).unwrap();
        let bundle = s.wrap(&master(), "acc1", b"cred-1").unwrap();
        assert!(
            !bundle.windows(KEY_LEN).any(|w| w == [7u8; KEY_LEN]),
            "the master key is not in the clear"
        );
        assert_eq!(
            s.unlock("acc1", b"cred-1", &bundle).unwrap().as_bytes(),
            master().as_bytes()
        );

        let other = PasskeySecret::from_prf(&[4u8; 32]).unwrap();
        assert_eq!(
            other.unlock("acc1", b"cred-1", &bundle).err(),
            Some(PasskeyError::WrongKey)
        );
        // Bound to the account and to the passkey: moved anywhere else it does not open.
        assert_eq!(
            s.unlock("acc2", b"cred-1", &bundle).err(),
            Some(PasskeyError::WrongKey)
        );
        assert_eq!(
            s.unlock("acc1", b"cred-2", &bundle).err(),
            Some(PasskeyError::WrongKey)
        );
        let mut bad = bundle.clone();
        *bad.last_mut().unwrap() ^= 1;
        assert_eq!(
            s.unlock("acc1", b"cred-1", &bad).err(),
            Some(PasskeyError::WrongKey)
        );
        assert_eq!(
            s.unlock("acc1", b"cred-1", &[2u8, 0, 0]).err(),
            Some(PasskeyError::WrongKey)
        );
    }

    #[test]
    fn a_passkey_without_a_usable_secret_is_refused() {
        assert_eq!(
            PasskeySecret::from_prf(&[]).err(),
            Some(PasskeyError::NoSecret)
        );
        assert_eq!(
            PasskeySecret::from_prf(&[1u8; 16]).err(),
            Some(PasskeyError::NoSecret)
        );
        assert_eq!(
            PasskeySecret::from_prf(&[0u8; 32]).err(),
            Some(PasskeyError::NoSecret)
        );
    }

    #[test]
    fn each_wrap_is_different_but_opens_the_same() {
        let s = PasskeySecret::from_prf(&[9u8; 32]).unwrap();
        let a = s.wrap(&master(), "acc1", b"c").unwrap();
        let b = s.wrap(&master(), "acc1", b"c").unwrap();
        assert_ne!(a, b, "fresh nonce each time");
        assert_eq!(
            s.unlock("acc1", b"c", &b).unwrap().as_bytes(),
            master().as_bytes()
        );
    }
}
