//! Handing a group key to one person, end to end: the follower key of an audience, a
//! conversation's key, a private club's key (docs/social-plan.md, "Follower keys"; PLAN.md 4.3,
//! 6.3). The server stores and relays these envelopes and cannot open or forge them.
//!
//! An **envelope** carries a 32-byte group key from a sender to one recipient:
//! 1. The sender makes an ephemeral X25519 key and encapsulates to the recipient's ML-KEM-768
//!    identity key. HKDF-SHA256 joins both shared secrets with the whole transcript (scope, epoch,
//!    both accounts, the recipient's key fingerprint, the ephemeral key and the ciphertext). The
//!    group key is sealed under the result, so it stays safe if either exchange holds.
//! 2. The sender signs the transcript and the sealed key with its identity (Ed25519 and ML-DSA-65),
//!    so a server cannot hand someone a key of its own making.
//!
//! **Content** under a group key is sealed with XChaCha20-Poly1305, bound to the scope, the epoch
//! and the item's id, so a ciphertext cannot be moved to another item or another audience.
//!
//! Libraries as in `identity` and `pairing` (ADR 0002). No custom primitives.

use crate::crypto::{self, SecretKey, KEY_LEN};
use crate::identity::{Identity, IdentityError, PublicIdentity, SIGNATURE_LEN};
use hkdf::Hkdf;
use ml_kem::{
    kem::{Decapsulate, Encapsulate},
    Ciphertext, EncapsulationKey, Key, MlKem768,
};
use sha2::Sha256;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

const VERSION: u8 = 1;
const X_LEN: usize = 32;
const KEM_CT_LEN: usize = 1088;
const KDF_SALT: &[u8] = b"waypoint/v1/envelope-key";
const SIGN_LABEL: &[u8] = b"waypoint envelope v1";
const CONTENT_PREFIX: &str = "waypoint/content/v1/";
/// Largest envelope: version, keys, a sealed 32-byte key with its framing, and the signature.
pub const MAX_ENVELOPE_LEN: usize = 1 + X_LEN + KEM_CT_LEN + 2 + 128 + SIGNATURE_LEN;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum EnvelopeError {
    #[error("random number generator failed")]
    Random,
    #[error("this is not an envelope Waypoint can read")]
    Malformed,
    #[error("the envelope is not signed by its sender")]
    BadSignature,
    #[error("the envelope could not be opened")]
    Open,
}

/// A fresh random group key, for a new epoch.
pub fn new_group_key() -> Result<SecretKey, EnvelopeError> {
    SecretKey::generate().map_err(|_| EnvelopeError::Random)
}

/// Who and what an envelope is for. Both sides must agree on all of it.
pub struct Scope<'a> {
    /// What the key is for, for example `followers/<owner account>` or `conversation/<id>`.
    pub name: &'a str,
    pub epoch: u64,
    pub sender_account: &'a str,
    pub recipient_account: &'a str,
}

fn transcript(scope: &Scope<'_>, recipient: &PublicIdentity, eph: &[u8], ct: &[u8]) -> Vec<u8> {
    let epoch = scope.epoch.to_be_bytes();
    let fp = recipient.fingerprint();
    let mut t = Vec::new();
    for part in [
        scope.name.as_bytes(),
        &epoch[..],
        scope.sender_account.as_bytes(),
        scope.recipient_account.as_bytes(),
        &fp[..],
        eph,
        ct,
    ] {
        t.extend_from_slice(&(part.len() as u32).to_be_bytes());
        t.extend_from_slice(part);
    }
    t
}

fn combine(
    classical: &[u8],
    post_quantum: &[u8],
    transcript: &[u8],
) -> Result<SecretKey, EnvelopeError> {
    let mut ikm = Zeroizing::new(Vec::with_capacity(classical.len() + post_quantum.len()));
    ikm.extend_from_slice(classical);
    ikm.extend_from_slice(post_quantum);
    let hk = Hkdf::<Sha256>::new(Some(KDF_SALT), &ikm);
    let mut out = Zeroizing::new([0u8; KEY_LEN]);
    hk.expand(transcript, &mut *out)
        .map_err(|_| EnvelopeError::Malformed)?;
    Ok(SecretKey::from_bytes(*out))
}

fn seal_context(scope: &Scope<'_>) -> Vec<u8> {
    format!("waypoint/envelope/v1/{}/{}", scope.name, scope.epoch).into_bytes()
}

/// Seals `key` for `recipient`, signed by `sender`.
pub fn seal_to(
    sender: &Identity,
    recipient: &PublicIdentity,
    scope: &Scope<'_>,
    key: &SecretKey,
) -> Result<Vec<u8>, EnvelopeError> {
    let mut eph_bytes = Zeroizing::new([0u8; X_LEN]);
    getrandom::fill(&mut eph_bytes[..]).map_err(|_| EnvelopeError::Random)?;
    let eph = StaticSecret::from(*eph_bytes);
    let eph_pub = *PublicKey::from(&eph).as_bytes();
    let dh = eph.diffie_hellman(&recipient.x25519());
    if !dh.was_contributory() {
        return Err(EnvelopeError::Malformed);
    }
    let kem_key = Key::<EncapsulationKey<MlKem768>>::try_from(recipient.kem_bytes())
        .map_err(|_| EnvelopeError::Malformed)?;
    let kem = EncapsulationKey::<MlKem768>::new(&kem_key).map_err(|_| EnvelopeError::Malformed)?;
    let (ct, pq) = kem.encapsulate();
    let ct = ct.as_slice().to_vec();
    let t = transcript(scope, recipient, &eph_pub, &ct);
    let wrap = combine(dh.as_bytes(), pq.as_slice(), &t)?;
    let sealed = crypto::seal(&wrap, &seal_context(scope), key.as_bytes())
        .map_err(|_| EnvelopeError::Random)?;
    let mut signed = t;
    signed.extend_from_slice(&sealed);
    let signature = sender
        .sign(SIGN_LABEL, &signed)
        .map_err(|_| EnvelopeError::Random)?;

    let mut out = Vec::with_capacity(MAX_ENVELOPE_LEN);
    out.push(VERSION);
    out.extend_from_slice(&eph_pub);
    out.extend_from_slice(&ct);
    out.extend_from_slice(&(sealed.len() as u16).to_be_bytes());
    out.extend_from_slice(&sealed);
    out.extend_from_slice(&signature);
    Ok(out)
}

struct Parts<'a> {
    eph: [u8; X_LEN],
    ct: &'a [u8],
    sealed: &'a [u8],
    signature: &'a [u8],
}

/// Checks the layout only; for the server, which cannot open envelopes.
pub fn well_formed(envelope: &[u8]) -> bool {
    parts(envelope).is_ok()
}

fn parts(e: &[u8]) -> Result<Parts<'_>, EnvelopeError> {
    let bad = EnvelopeError::Malformed;
    if e.len() > MAX_ENVELOPE_LEN || e.first() != Some(&VERSION) {
        return Err(bad);
    }
    let mut at = 1;
    let eph: [u8; X_LEN] = e
        .get(at..at + X_LEN)
        .ok_or(bad.clone())?
        .try_into()
        .map_err(|_| bad.clone())?;
    at += X_LEN;
    let ct = e.get(at..at + KEM_CT_LEN).ok_or(bad.clone())?;
    at += KEM_CT_LEN;
    let len = e.get(at..at + 2).ok_or(bad.clone())?;
    let len = u16::from_be_bytes([len[0], len[1]]) as usize;
    at += 2;
    let sealed = e.get(at..at + len).ok_or(bad.clone())?;
    at += len;
    let signature = e.get(at..).ok_or(bad.clone())?;
    if signature.len() != SIGNATURE_LEN {
        return Err(bad);
    }
    Ok(Parts {
        eph,
        ct,
        sealed,
        signature,
    })
}

/// Opens an envelope addressed to `recipient`, after checking `sender` signed it.
pub fn open_from(
    recipient: &Identity,
    sender: &PublicIdentity,
    scope: &Scope<'_>,
    envelope: &[u8],
) -> Result<SecretKey, EnvelopeError> {
    let p = parts(envelope)?;
    let me = recipient.public();
    let t = transcript(scope, &me, &p.eph, p.ct);
    let mut signed = t.clone();
    signed.extend_from_slice(p.sealed);
    sender
        .verify(SIGN_LABEL, &signed, p.signature)
        .map_err(|e| match e {
            IdentityError::BadSignature | IdentityError::Malformed => EnvelopeError::BadSignature,
            _ => EnvelopeError::Open,
        })?;
    let (x, kem) = recipient.receiving();
    let dh = x.diffie_hellman(&PublicKey::from(p.eph));
    if !dh.was_contributory() {
        return Err(EnvelopeError::Open);
    }
    let ct = Ciphertext::<MlKem768>::try_from(p.ct).map_err(|_| EnvelopeError::Malformed)?;
    let pq = kem.decapsulate(&ct);
    let wrap = combine(dh.as_bytes(), pq.as_slice(), &t)?;
    let key = Zeroizing::new(
        crypto::open(&wrap, &seal_context(scope), p.sealed).map_err(|_| EnvelopeError::Open)?,
    );
    let bytes: [u8; KEY_LEN] = key[..].try_into().map_err(|_| EnvelopeError::Open)?;
    Ok(SecretKey::from_bytes(bytes))
}

fn content_context(scope_name: &str, epoch: u64, item_id: &str) -> Vec<u8> {
    format!("{CONTENT_PREFIX}{scope_name}/{epoch}/{item_id}").into_bytes()
}

/// The same item padded to a size step first (`crypto::pad`), under its own label so the two
/// forms can never be mistaken for each other.
fn padded_context(scope_name: &str, epoch: u64, item_id: &str) -> Vec<u8> {
    format!("{CONTENT_PREFIX}padded/{scope_name}/{epoch}/{item_id}").into_bytes()
}

/// Checks the layout of sealed content only; for the server, which cannot open it.
pub fn well_formed_content(sealed: &[u8]) -> bool {
    crypto::looks_sealed(sealed)
}

/// Seals an item (a post, comment or message) under a group key.
pub fn seal_content(
    key: &SecretKey,
    scope_name: &str,
    epoch: u64,
    item_id: &str,
    plain: &[u8],
) -> Result<Vec<u8>, EnvelopeError> {
    crypto::seal(
        key,
        &padded_context(scope_name, epoch, item_id),
        &crypto::pad(plain),
    )
    .map_err(|_| EnvelopeError::Random)
}

pub fn open_content(
    key: &SecretKey,
    scope_name: &str,
    epoch: u64,
    item_id: &str,
    sealed: &[u8],
) -> Result<Vec<u8>, EnvelopeError> {
    // Padded (sealed by this version), else as sealed before padding existed.
    if let Ok(padded) = crypto::open(key, &padded_context(scope_name, epoch, item_id), sealed) {
        return crypto::unpad(&padded).map_err(|_| EnvelopeError::Open);
    }
    crypto::open(key, &content_context(scope_name, epoch, item_id), sealed)
        .map_err(|_| EnvelopeError::Open)
}

#[cfg(test)]
mod padded_tests {
    use super::*;

    #[test]
    fn content_is_padded_and_content_sealed_before_padding_still_opens() {
        let key = new_group_key().unwrap();
        let short = seal_content(&key, "followers/a", 1, "p1", b"hi").unwrap();
        let longer = seal_content(&key, "followers/a", 1, "p1", &[7u8; 150]).unwrap();
        assert_eq!(
            short.len(),
            longer.len(),
            "a short message and a longer one look the same"
        );
        assert_eq!(
            open_content(&key, "followers/a", 1, "p1", &short).unwrap(),
            b"hi"
        );
        let old = crypto::seal(
            &key,
            &content_context("followers/a", 1, "p1"),
            b"from before",
        )
        .unwrap();
        assert_eq!(
            open_content(&key, "followers/a", 1, "p1", &old).unwrap(),
            b"from before"
        );
        assert!(
            open_content(&key, "followers/a", 1, "p2", &short).is_err(),
            "still bound to its item"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scope<'a>(name: &'a str, epoch: u64) -> Scope<'a> {
        Scope {
            name,
            epoch,
            sender_account: "owner-acc",
            recipient_account: "fan-acc",
        }
    }

    #[test]
    fn the_recipient_opens_the_key_the_sender_sealed() {
        let owner = Identity::generate().unwrap();
        let fan = Identity::generate().unwrap();
        let key = new_group_key().unwrap();
        let e = seal_to(
            &owner,
            &fan.public(),
            &scope("followers/owner-acc", 3),
            &key,
        )
        .unwrap();
        assert!(e.len() <= MAX_ENVELOPE_LEN);
        assert!(well_formed(&e));
        let got = open_from(&fan, &owner.public(), &scope("followers/owner-acc", 3), &e).unwrap();
        assert_eq!(got.as_bytes(), key.as_bytes());
        assert!(
            !e.windows(32).any(|w| w == key.as_bytes()),
            "the key is not in the clear"
        );
    }

    #[test]
    fn anyone_else_or_any_other_scope_or_epoch_fails() {
        let owner = Identity::generate().unwrap();
        let fan = Identity::generate().unwrap();
        let other = Identity::generate().unwrap();
        let key = new_group_key().unwrap();
        let e = seal_to(
            &owner,
            &fan.public(),
            &scope("followers/owner-acc", 3),
            &key,
        )
        .unwrap();
        assert!(open_from(
            &other,
            &owner.public(),
            &scope("followers/owner-acc", 3),
            &e
        )
        .is_err());
        assert!(open_from(&fan, &owner.public(), &scope("followers/owner-acc", 4), &e).is_err());
        assert!(open_from(&fan, &owner.public(), &scope("conversation/x", 3), &e).is_err());
        let wrong_accounts = Scope {
            name: "followers/owner-acc",
            epoch: 3,
            sender_account: "owner-acc",
            recipient_account: "someone",
        };
        assert!(open_from(&fan, &owner.public(), &wrong_accounts, &e).is_err());
    }

    #[test]
    fn a_server_cannot_substitute_its_own_envelope() {
        let owner = Identity::generate().unwrap();
        let fan = Identity::generate().unwrap();
        let server = Identity::generate().unwrap();
        // The server makes an envelope to the fan, signed with its own keys.
        let forged = seal_to(
            &server,
            &fan.public(),
            &scope("followers/owner-acc", 1),
            &new_group_key().unwrap(),
        )
        .unwrap();
        assert_eq!(
            open_from(
                &fan,
                &owner.public(),
                &scope("followers/owner-acc", 1),
                &forged
            )
            .err(),
            Some(EnvelopeError::BadSignature)
        );
    }

    #[test]
    fn every_byte_is_checked() {
        let owner = Identity::generate().unwrap();
        let fan = Identity::generate().unwrap();
        let e = seal_to(
            &owner,
            &fan.public(),
            &scope("s", 1),
            &new_group_key().unwrap(),
        )
        .unwrap();
        for i in [0, 1, 20, 40, 1000, 1121, 1124, e.len() - 1] {
            let mut t = e.clone();
            t[i] ^= 1;
            assert!(
                open_from(&fan, &owner.public(), &scope("s", 1), &t).is_err(),
                "byte {i}"
            );
        }
        assert!(!well_formed(&e[..e.len() - 1]));
        assert!(!well_formed(&[]));
        let mut long = e.clone();
        long.extend_from_slice(&[0; 10]);
        assert!(!well_formed(&long));
    }

    #[test]
    fn content_is_bound_to_its_item_scope_and_epoch() {
        let key = new_group_key().unwrap();
        let sealed = seal_content(&key, "followers/a", 2, "post1", b"morning run").unwrap();
        assert_eq!(
            open_content(&key, "followers/a", 2, "post1", &sealed).unwrap(),
            b"morning run"
        );
        assert!(open_content(&key, "followers/a", 2, "post2", &sealed).is_err());
        assert!(open_content(&key, "followers/a", 3, "post1", &sealed).is_err());
        assert!(open_content(&key, "followers/b", 2, "post1", &sealed).is_err());
        assert!(open_content(
            &new_group_key().unwrap(),
            "followers/a",
            2,
            "post1",
            &sealed
        )
        .is_err());
    }
}
