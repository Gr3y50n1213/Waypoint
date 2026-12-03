//! An account's **identity keys**: what lets other people be sure a profile is the person they
//! met, and later lets them share with followers end to end (docs/social-plan.md, "Follower
//! keys").
//!
//! - One random 32-byte **seed** makes all four keys, each through HKDF-SHA256 with its own label:
//!   X25519 and ML-KEM-768 to receive, Ed25519 and ML-DSA-65 to sign (the hybrid suites of ADR
//!   0002). The seed is sealed under the account's master key, so every device of the account can
//!   open it and the server cannot.
//! - The **public identity** is the four public keys in a fixed layout behind a suite byte.
//! - The **fingerprint** is SHA-256 over a label and the public identity. It goes in the profile
//!   code, and a phone that scanned it remembers it, so a server that swapped the keys would be
//!   noticed (PLAN.md threat 8).
//! - A **hybrid signature** is an Ed25519 and an ML-DSA-65 signature over the same labelled
//!   message; it is valid only if both are. Breaking one algorithm is not enough to forge.
//! - The **claim** is the identity's signature over its own public keys, the account id and the
//!   username, so the keys cannot be presented as someone else's.
//!
//! Libraries: `x25519-dalek`, `ml-kem`, `ed25519-dalek`, `ml-dsa` (never independently audited,
//! which is why it is always paired with Ed25519), `hkdf`, `sha2`, XChaCha20-Poly1305 through
//! `crypto`. No custom primitives.

use crate::crypto::{self, CryptoError, SecretKey};
use ed25519_dalek::Signer as _;
use hkdf::Hkdf;
use ml_dsa::{EncodedSignature, EncodedVerifyingKey, MlDsa65};
use ml_kem::{DecapsulationKey, KeyExport, MlKem768, Seed as KemSeed};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

/// The only suite so far: X25519 + ML-KEM-768 to receive, Ed25519 + ML-DSA-65 to sign.
pub const SUITE_V1: u8 = 1;
pub const SEED_LEN: usize = 32;
const X_LEN: usize = 32;
const KEM_PUB_LEN: usize = 1184;
const ED_LEN: usize = 32;
const DSA_PUB_LEN: usize = 1952;
const ED_SIG_LEN: usize = 64;
const DSA_SIG_LEN: usize = 3309;
/// Suite byte, then the four public keys.
pub const PUBLIC_LEN: usize = 1 + X_LEN + KEM_PUB_LEN + ED_LEN + DSA_PUB_LEN;
/// Suite byte, then the Ed25519 and the ML-DSA-65 signature.
pub const SIGNATURE_LEN: usize = 1 + ED_SIG_LEN + DSA_SIG_LEN;
pub const FINGERPRINT_LEN: usize = 32;

const SEAL_CONTEXT_PREFIX: &str = "waypoint identity seed v1/";
const FINGERPRINT_LABEL: &[u8] = b"waypoint identity fingerprint v1";
const CLAIM_LABEL: &[u8] = b"waypoint identity claim v1";

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum IdentityError {
    #[error("random number generator failed")]
    Random,
    #[error("these are not identity keys Waypoint can read")]
    Malformed,
    #[error("the signature does not match")]
    BadSignature,
    #[error("the identity could not be opened")]
    Open,
    #[error("signing failed")]
    Sign,
}

impl From<CryptoError> for IdentityError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => IdentityError::Random,
            _ => IdentityError::Open,
        }
    }
}

fn derive<const N: usize>(seed: &[u8; SEED_LEN], label: &[u8]) -> Zeroizing<[u8; N]> {
    let hk = Hkdf::<Sha256>::new(None, seed);
    let mut out = Zeroizing::new([0u8; N]);
    hk.expand(label, &mut out[..])
        .expect("32 and 64 bytes are valid HKDF-SHA256 output lengths");
    out
}

/// The secret side, held in memory only while signed in.
pub struct Identity {
    seed: Zeroizing<[u8; SEED_LEN]>,
    x: StaticSecret,
    kem: DecapsulationKey<MlKem768>,
    ed: ed25519_dalek::SigningKey,
    dsa: ml_dsa::SigningKey<MlDsa65>,
}

impl Identity {
    pub fn generate() -> Result<Self, IdentityError> {
        let mut seed = Zeroizing::new([0u8; SEED_LEN]);
        getrandom::fill(&mut seed[..]).map_err(|_| IdentityError::Random)?;
        Ok(Self::from_seed(&seed))
    }

    /// An identity derived from another secret for one purpose (`label`), so that one key a person
    /// has written down can also sign: the storage pool's recovery identity comes from the backup
    /// key this way (ADR 0035).
    pub fn derived(secret: &[u8; SEED_LEN], label: &[u8]) -> Self {
        Self::from_seed(&derive::<SEED_LEN>(secret, label))
    }

    pub fn from_seed(seed: &[u8; SEED_LEN]) -> Self {
        let x = StaticSecret::from(*derive::<32>(seed, b"waypoint identity x25519 v1"));
        let kem_seed = derive::<64>(seed, b"waypoint identity ml-kem-768 v1");
        let kem = DecapsulationKey::<MlKem768>::from_seed(
            KemSeed::try_from(&kem_seed[..]).expect("64 bytes is an ML-KEM seed"),
        );
        let ed = ed25519_dalek::SigningKey::from_bytes(&derive::<32>(
            seed,
            b"waypoint identity ed25519 v1",
        ));
        let dsa_seed = derive::<32>(seed, b"waypoint identity ml-dsa-65 v1");
        let dsa = ml_dsa::SigningKey::<MlDsa65>::from_seed(
            &ml_dsa::Seed::try_from(&dsa_seed[..]).expect("32 bytes is an ML-DSA seed"),
        );
        Identity {
            seed: Zeroizing::new(*seed),
            x,
            kem,
            ed,
            dsa,
        }
    }

    pub fn public(&self) -> PublicIdentity {
        let mut b = Vec::with_capacity(PUBLIC_LEN);
        b.push(SUITE_V1);
        b.extend_from_slice(PublicKey::from(&self.x).as_bytes());
        b.extend_from_slice(self.kem.encapsulation_key().to_bytes().as_slice());
        b.extend_from_slice(self.ed.verifying_key().as_bytes());
        b.extend_from_slice(self.dsa.expanded_key().verifying_key().encode().as_slice());
        debug_assert_eq!(b.len(), PUBLIC_LEN);
        PublicIdentity(b)
    }

    /// A hybrid signature over `message`, bound to `label` (each use has its own label).
    pub fn sign(&self, label: &[u8], message: &[u8]) -> Result<Vec<u8>, IdentityError> {
        let m = labelled(label, message);
        let ed = self.ed.sign(&m);
        let dsa = self
            .dsa
            .expanded_key()
            .sign_deterministic(&m, label)
            .map_err(|_| IdentityError::Sign)?;
        let mut out = Vec::with_capacity(SIGNATURE_LEN);
        out.push(SUITE_V1);
        out.extend_from_slice(&ed.to_bytes());
        out.extend_from_slice(dsa.encode().as_slice());
        Ok(out)
    }

    /// The identity's statement that these keys belong to this account and name.
    pub fn claim(&self, account_id: &str, username: &str) -> Result<Vec<u8>, IdentityError> {
        self.sign(
            CLAIM_LABEL,
            &claim_message(&self.public(), account_id, username),
        )
    }

    /// The seed sealed under the master key, for the server to keep.
    pub fn seal(&self, master: &SecretKey, account_id: &str) -> Result<Vec<u8>, IdentityError> {
        Ok(crypto::seal(
            master,
            &seal_context(account_id),
            &self.seed[..],
        )?)
    }

    pub fn open(
        master: &SecretKey,
        account_id: &str,
        sealed: &[u8],
    ) -> Result<Self, IdentityError> {
        let seed = Zeroizing::new(crypto::open(master, &seal_context(account_id), sealed)?);
        let seed: [u8; SEED_LEN] = seed[..].try_into().map_err(|_| IdentityError::Open)?;
        let seed = Zeroizing::new(seed);
        Ok(Self::from_seed(&seed))
    }

    /// The X25519 and ML-KEM-768 secrets, for opening what others send to this identity.
    pub fn receiving(&self) -> (&StaticSecret, &DecapsulationKey<MlKem768>) {
        (&self.x, &self.kem)
    }
}

fn seal_context(account_id: &str) -> Vec<u8> {
    format!("{SEAL_CONTEXT_PREFIX}{account_id}").into_bytes()
}

/// Label length, label, message: no two labels can produce the same signed bytes.
fn labelled(label: &[u8], message: &[u8]) -> Vec<u8> {
    let mut m = Vec::with_capacity(2 + label.len() + message.len());
    m.extend_from_slice(&(label.len() as u16).to_be_bytes());
    m.extend_from_slice(label);
    m.extend_from_slice(message);
    m
}

fn claim_message(public: &PublicIdentity, account_id: &str, username: &str) -> Vec<u8> {
    let mut m = Vec::new();
    for part in [
        public.as_bytes(),
        account_id.as_bytes(),
        username.as_bytes(),
    ] {
        m.extend_from_slice(&(part.len() as u32).to_be_bytes());
        m.extend_from_slice(part);
    }
    m
}

/// The four public keys, as published.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PublicIdentity(Vec<u8>);

impl PublicIdentity {
    /// Checks the layout and that every key can be read.
    pub fn from_bytes(b: &[u8]) -> Result<Self, IdentityError> {
        if b.len() != PUBLIC_LEN || b[0] != SUITE_V1 {
            return Err(IdentityError::Malformed);
        }
        let p = PublicIdentity(b.to_vec());
        p.ed()?;
        p.dsa()?;
        p.kem_bytes();
        Ok(p)
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.0
    }

    pub fn x25519(&self) -> PublicKey {
        let mut k = [0u8; X_LEN];
        k.copy_from_slice(&self.0[1..1 + X_LEN]);
        PublicKey::from(k)
    }

    /// The ML-KEM-768 encapsulation key bytes.
    pub fn kem_bytes(&self) -> &[u8] {
        &self.0[1 + X_LEN..1 + X_LEN + KEM_PUB_LEN]
    }

    fn ed(&self) -> Result<ed25519_dalek::VerifyingKey, IdentityError> {
        let at = 1 + X_LEN + KEM_PUB_LEN;
        let k: [u8; ED_LEN] = self.0[at..at + ED_LEN]
            .try_into()
            .map_err(|_| IdentityError::Malformed)?;
        ed25519_dalek::VerifyingKey::from_bytes(&k).map_err(|_| IdentityError::Malformed)
    }

    fn dsa(&self) -> Result<ml_dsa::VerifyingKey<MlDsa65>, IdentityError> {
        let at = 1 + X_LEN + KEM_PUB_LEN + ED_LEN;
        let enc = EncodedVerifyingKey::<MlDsa65>::try_from(&self.0[at..at + DSA_PUB_LEN])
            .map_err(|_| IdentityError::Malformed)?;
        Ok(ml_dsa::VerifyingKey::<MlDsa65>::decode(&enc))
    }

    pub fn fingerprint(&self) -> [u8; FINGERPRINT_LEN] {
        let mut h = Sha256::new();
        h.update(FINGERPRINT_LABEL);
        h.update(&self.0);
        h.finalize().into()
    }

    /// Valid only when both the Ed25519 and the ML-DSA-65 signature are.
    pub fn verify(
        &self,
        label: &[u8],
        message: &[u8],
        signature: &[u8],
    ) -> Result<(), IdentityError> {
        if signature.len() != SIGNATURE_LEN || signature[0] != SUITE_V1 {
            return Err(IdentityError::BadSignature);
        }
        let m = labelled(label, message);
        let ed_sig: [u8; ED_SIG_LEN] = signature[1..1 + ED_SIG_LEN]
            .try_into()
            .map_err(|_| IdentityError::BadSignature)?;
        self.ed()?
            .verify_strict(&m, &ed25519_dalek::Signature::from_bytes(&ed_sig))
            .map_err(|_| IdentityError::BadSignature)?;
        let enc = EncodedSignature::<MlDsa65>::try_from(&signature[1 + ED_SIG_LEN..])
            .map_err(|_| IdentityError::BadSignature)?;
        let dsa_sig =
            ml_dsa::Signature::<MlDsa65>::decode(&enc).ok_or(IdentityError::BadSignature)?;
        if !self.dsa()?.verify_with_context(&m, label, &dsa_sig) {
            return Err(IdentityError::BadSignature);
        }
        Ok(())
    }

    pub fn verify_claim(
        &self,
        account_id: &str,
        username: &str,
        claim: &[u8],
    ) -> Result<(), IdentityError> {
        self.verify(
            CLAIM_LABEL,
            &claim_message(self, account_id, username),
            claim,
        )
    }
}

/// A fingerprint as people compare it: the first 20 bytes as 32 characters of Crockford base32,
/// in eight groups of four.
pub fn fingerprint_words(fp: &[u8; FINGERPRINT_LEN]) -> String {
    const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let mut out = String::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    let mut n = 0;
    for &b in &fp[..20] {
        acc = (acc << 8) | b as u32;
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            if n > 0 && n % 4 == 0 {
                out.push(' ');
            }
            out.push(ALPHABET[((acc >> bits) & 31) as usize] as char);
            acc &= (1 << bits) - 1;
            n += 1;
        }
    }
    out
}

pub fn fingerprint_hex(fp: &[u8; FINGERPRINT_LEN]) -> String {
    fp.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_derived_identity_depends_on_the_secret_and_the_purpose_only() {
        let a = Identity::derived(&[3; 32], b"purpose one").public();
        assert_eq!(a, Identity::derived(&[3; 32], b"purpose one").public());
        assert_ne!(a, Identity::derived(&[3; 32], b"purpose two").public());
        assert_ne!(a, Identity::derived(&[4; 32], b"purpose one").public());
        assert_ne!(a, Identity::from_seed(&[3; 32]).public());
    }

    fn master() -> SecretKey {
        SecretKey::from_bytes([5; 32])
    }

    #[test]
    fn the_same_seed_makes_the_same_keys_and_different_seeds_do_not() {
        let a = Identity::from_seed(&[1; 32]);
        let b = Identity::from_seed(&[1; 32]);
        let c = Identity::from_seed(&[2; 32]);
        assert_eq!(a.public(), b.public());
        assert_ne!(a.public(), c.public());
        assert_eq!(a.public().as_bytes().len(), PUBLIC_LEN);
        assert_eq!(a.public().as_bytes()[0], SUITE_V1);
        // Each key comes from its own label: no two 32-byte public parts are the same.
        let p = a.public();
        let x = &p.as_bytes()[1..33];
        let ed = &p.as_bytes()[1 + 32 + 1184..1 + 32 + 1184 + 32];
        assert_ne!(x, ed);
    }

    #[test]
    fn a_signature_verifies_only_with_its_label_message_and_keys() {
        let id = Identity::generate().unwrap();
        let p = id.public();
        let sig = id.sign(b"test label", b"hello").unwrap();
        assert_eq!(sig.len(), SIGNATURE_LEN);
        assert_eq!(p.verify(b"test label", b"hello", &sig), Ok(()));
        assert_eq!(
            p.verify(b"test label", b"hellO", &sig),
            Err(IdentityError::BadSignature)
        );
        assert_eq!(
            p.verify(b"other label", b"hello", &sig),
            Err(IdentityError::BadSignature)
        );
        let other = Identity::generate().unwrap().public();
        assert_eq!(
            other.verify(b"test label", b"hello", &sig),
            Err(IdentityError::BadSignature)
        );
    }

    #[test]
    fn both_halves_of_the_signature_are_needed() {
        let id = Identity::generate().unwrap();
        let p = id.public();
        let good = id.sign(b"l", b"m").unwrap();
        let other = id.sign(b"l", b"different").unwrap();
        // A valid Ed25519 half with the wrong ML-DSA half, and the other way round.
        let mut mixed = good.clone();
        mixed[1 + ED_SIG_LEN..].copy_from_slice(&other[1 + ED_SIG_LEN..]);
        assert_eq!(
            p.verify(b"l", b"m", &mixed),
            Err(IdentityError::BadSignature)
        );
        let mut mixed = good.clone();
        mixed[1..1 + ED_SIG_LEN].copy_from_slice(&other[1..1 + ED_SIG_LEN]);
        assert_eq!(
            p.verify(b"l", b"m", &mixed),
            Err(IdentityError::BadSignature)
        );
        // Any flipped byte anywhere breaks it.
        for i in [0, 1, 40, 64, 65, 200, SIGNATURE_LEN - 1] {
            let mut t = good.clone();
            t[i] ^= 1;
            assert!(p.verify(b"l", b"m", &t).is_err(), "byte {i}");
        }
        assert!(p.verify(b"l", b"m", &good[..SIGNATURE_LEN - 1]).is_err());
        assert!(p.verify(b"l", b"m", &[]).is_err());
    }

    #[test]
    fn labels_cannot_be_shifted_into_the_message() {
        let id = Identity::generate().unwrap();
        let sig = id.sign(b"ab", b"c").unwrap();
        assert!(id.public().verify(b"a", b"bc", &sig).is_err());
    }

    #[test]
    fn the_claim_binds_the_keys_to_the_account_and_name() {
        let id = Identity::generate().unwrap();
        let p = id.public();
        let claim = id.claim("acc1", "maria").unwrap();
        assert_eq!(p.verify_claim("acc1", "maria", &claim), Ok(()));
        assert!(p.verify_claim("acc1", "mario", &claim).is_err());
        assert!(p.verify_claim("acc2", "maria", &claim).is_err());
        // Name and account cannot trade characters.
        let c2 = id.claim("acc", "1maria").unwrap();
        assert!(p.verify_claim("acc1", "maria", &c2).is_err());
        // Someone else's keys cannot carry this claim.
        let other = Identity::generate().unwrap().public();
        assert!(other.verify_claim("acc1", "maria", &claim).is_err());
    }

    #[test]
    fn the_sealed_seed_opens_only_with_the_master_key_and_account() {
        let id = Identity::generate().unwrap();
        let sealed = id.seal(&master(), "acc1").unwrap();
        assert!(
            !sealed.windows(32).any(|w| w == &id.seed[..]),
            "the seed is not in the clear"
        );
        let back = Identity::open(&master(), "acc1", &sealed).unwrap();
        assert_eq!(back.public(), id.public());
        assert_eq!(
            Identity::open(&master(), "acc2", &sealed).err(),
            Some(IdentityError::Open)
        );
        assert_eq!(
            Identity::open(&SecretKey::from_bytes([6; 32]), "acc1", &sealed).err(),
            Some(IdentityError::Open)
        );
        let mut t = sealed.clone();
        *t.last_mut().unwrap() ^= 1;
        assert!(Identity::open(&master(), "acc1", &t).is_err());
    }

    #[test]
    fn public_keys_are_checked_when_read() {
        let p = Identity::generate().unwrap().public();
        assert_eq!(PublicIdentity::from_bytes(p.as_bytes()).unwrap(), p);
        assert_eq!(
            PublicIdentity::from_bytes(&p.as_bytes()[1..]).err(),
            Some(IdentityError::Malformed)
        );
        let mut wrong_suite = p.as_bytes().to_vec();
        wrong_suite[0] = 2;
        assert_eq!(
            PublicIdentity::from_bytes(&wrong_suite).err(),
            Some(IdentityError::Malformed)
        );
        assert!(PublicIdentity::from_bytes(&[]).is_err());
    }

    #[test]
    fn fingerprints_differ_per_identity_and_read_in_groups() {
        let a = Identity::from_seed(&[1; 32]).public().fingerprint();
        let b = Identity::from_seed(&[2; 32]).public().fingerprint();
        assert_ne!(a, b);
        let words = fingerprint_words(&a);
        assert_eq!(words.split(' ').count(), 8, "{words}");
        assert!(words.split(' ').all(|g| g.len() == 4));
        assert!(!words.contains(['I', 'L', 'O', 'U']));
        assert_eq!(fingerprint_hex(&a).len(), 64);
        // A one-byte change to the keys changes the fingerprint.
        let p = Identity::from_seed(&[1; 32]).public();
        let mut bytes = p.as_bytes().to_vec();
        bytes[10] ^= 1;
        let mut h = Sha256::new();
        h.update(FINGERPRINT_LABEL);
        h.update(&bytes);
        let changed: [u8; 32] = h.finalize().into();
        assert_ne!(changed, a);
    }
}
