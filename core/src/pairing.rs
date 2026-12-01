//! Adding a device without the password: a signed-in device (the **approver**) hands the account's
//! master key to a new device (the **joiner**), end to end. The server only relays bytes.
//!
//! How it works (docs/api/account-protocol.md, "Device authorisation"):
//! 1. The joiner makes a fresh hybrid key pair (X25519 and ML-KEM-768) and a random **secret**.
//!    It shows a QR code holding a **commitment** (SHA-256) to its two public keys and the secret,
//!    and sends the keys alone through the server. The commitment travels by camera, so the server
//!    cannot swap the keys without the approver noticing (PLAN.md threat 8).
//! 2. The approver checks the keys against the commitment, makes an ephemeral X25519 key, runs both
//!    key exchanges, and joins the two secrets and the code's secret with HKDF-SHA256 over the whole
//!    transcript. The result seals the master key. If either exchange is broken, the other still
//!    protects it.
//! 3. The joiner runs the same exchanges and opens the master key. An approval made without the
//!    code's secret does not open, so the server, which has the joiner's public keys, cannot
//!    answer in the approver's place with a master key of its own (review 2026-12-01).
//!
//! A code of version 1 (an app from before the secret) is still approved the old way; a joiner of
//! this version accepts only an approval made with its secret.
//!
//! Libraries (ADR 0002): `x25519-dalek`, `ml-kem` (never independently audited, which is why it is
//! always paired with X25519), `hkdf`, XChaCha20-Poly1305 through `crypto`. No custom primitives.

use crate::crypto::{self, CryptoError, SecretKey, KEY_LEN};
use hkdf::Hkdf;
use ml_kem::{
    kem::{Decapsulate, Encapsulate},
    Ciphertext, DecapsulationKey, EncapsulationKey, Key, KeyExport, MlKem768, Seed,
};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

const X_LEN: usize = 32;
/// ML-KEM-768 encapsulation key.
const PQ_PUBLIC_LEN: usize = 1184;
/// ML-KEM-768 ciphertext.
const PQ_CIPHERTEXT_LEN: usize = 1088;
const PQ_SEED_LEN: usize = 64;
/// What the joiner publishes: X25519 public key, then ML-KEM-768 encapsulation key.
pub const PUBLIC_LEN: usize = X_LEN + PQ_PUBLIC_LEN;

/// The random secret in a new device's code.
pub const SECRET_LEN: usize = 16;

const COMMIT_LABEL: &[u8] = b"waypoint/v1/pairing-commitment";
/// The key of an approval for a version 1 code: the two exchanges alone.
const KDF_SALT_V1: &[u8] = b"waypoint/v1/pairing-key";
/// The key of an approval bound to the code's secret too.
const KDF_SALT: &[u8] = b"waypoint/v2/pairing-key";
const SEAL_CONTEXT_PREFIX: &str = "waypoint/pairing/master/v1/";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum PairError {
    /// The keys do not match the commitment from the QR code: stop, do not approve.
    #[error("the new device's keys do not match its QR code")]
    CommitmentMismatch,
    /// A key or message has the wrong size or is not a valid key.
    #[error("malformed pairing data")]
    Malformed,
    /// Opening failed: the wrong device, a different pairing, or tampering. Not told apart.
    #[error("could not open the pairing")]
    Open,
    #[error("random number generator failed")]
    Random,
}

impl From<CryptoError> for PairError {
    fn from(e: CryptoError) -> Self {
        match e {
            CryptoError::Random => PairError::Random,
            _ => PairError::Open,
        }
    }
}

fn random<const N: usize>() -> Result<Zeroizing<[u8; N]>, PairError> {
    let mut b = Zeroizing::new([0u8; N]);
    getrandom::fill(&mut *b).map_err(|_| PairError::Random)?;
    Ok(b)
}

/// The new device's secrets. Kept in memory until the approval arrives, never saved. The code's
/// secret, the X25519 secret and (with the `zeroize` feature) the ML-KEM key wipe themselves
/// when dropped.
pub struct Joiner {
    x: StaticSecret,
    pq: DecapsulationKey<MlKem768>,
    secret: Zeroizing<[u8; SECRET_LEN]>,
}

/// What the approver sends back: its ephemeral X25519 key, the ML-KEM ciphertext, and the master
/// key sealed under the combined secret.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Approval {
    pub eph_pub: [u8; X_LEN],
    pub pq_ct: Vec<u8>,
    pub sealed: Vec<u8>,
}

impl Joiner {
    pub fn generate() -> Result<Self, PairError> {
        let x = StaticSecret::from(*random::<X_LEN>()?);
        let seed = random::<PQ_SEED_LEN>()?;
        let seed = Seed::try_from(&seed[..]).map_err(|_| PairError::Random)?;
        Ok(Joiner {
            x,
            pq: DecapsulationKey::<MlKem768>::from_seed(seed),
            secret: random::<SECRET_LEN>()?,
        })
    }

    /// The text in the new device's QR code: a version, the pairing id, the commitment to the
    /// public keys and the secret (hex). The secret goes by camera only, never to the server;
    /// the code never holds the poll token.
    pub fn qr_text(&self, pairing_id: &str) -> String {
        format!(
            "{QR_PREFIX}{pairing_id}:{}:{}",
            hex(&self.commitment()),
            hex(&self.secret[..])
        )
    }

    /// The public keys to send through the server: X25519, then ML-KEM-768.
    pub fn public(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(PUBLIC_LEN);
        out.extend_from_slice(PublicKey::from(&self.x).as_bytes());
        out.extend_from_slice(self.pq.encapsulation_key().to_bytes().as_slice());
        out
    }

    /// The commitment to show in the QR code.
    pub fn commitment(&self) -> [u8; 32] {
        commitment_of(&self.public())
    }

    /// Opens the approval and returns the master key.
    pub fn accept(
        &self,
        account_id: &str,
        pairing_id: &str,
        approval: &Approval,
    ) -> Result<SecretKey, PairError> {
        let ct = Ciphertext::<MlKem768>::try_from(&approval.pq_ct[..])
            .map_err(|_| PairError::Malformed)?;
        let dh = self.x.diffie_hellman(&PublicKey::from(approval.eph_pub));
        if !dh.was_contributory() {
            return Err(PairError::Open);
        }
        let pq = self.pq.decapsulate(&ct);
        let secret: &[u8; SECRET_LEN] = &self.secret;
        let key = combine(
            dh.as_bytes(),
            pq.as_slice(),
            Some(secret),
            &transcript(
                account_id,
                pairing_id,
                &self.public(),
                &approval.eph_pub,
                &approval.pq_ct,
            ),
        )?;
        let master = crypto::open(
            &key,
            &seal_context(account_id, pairing_id),
            &approval.sealed,
        )?;
        let bytes: [u8; KEY_LEN] = master.try_into().map_err(|_| PairError::Open)?;
        Ok(SecretKey::from_bytes(bytes))
    }
}

const QR_PREFIX: &str = "waypoint-pair:2:";
/// Codes of apps from before the secret: the pairing id and the commitment alone.
const QR_PREFIX_V1: &str = "waypoint-pair:1:";

/// What a scanned pairing code says.
#[derive(Clone, PartialEq, Eq)]
pub struct Scanned {
    pub pairing_id: String,
    pub commitment: [u8; 32],
    /// The new device's secret, which only the camera carries; none in a version 1 code.
    pub secret: Option<[u8; SECRET_LEN]>,
}

// Never print the secret.
impl std::fmt::Debug for Scanned {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Scanned")
            .field("pairing_id", &self.pairing_id)
            .field("secret", &self.secret.map(|_| "<redacted>"))
            .finish_non_exhaustive()
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn lower_hex(s: &str) -> bool {
    s.bytes()
        .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Exactly `N` bytes of lower-case hex.
fn unhex<const N: usize>(part: Option<&str>) -> Result<[u8; N], PairError> {
    let s = part
        .filter(|s| s.len() == 2 * N && lower_hex(s))
        .ok_or(PairError::Malformed)?;
    let mut out = [0u8; N];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).map_err(|_| PairError::Malformed)?;
    }
    Ok(out)
}

/// Reads a scanned QR code. Anything that is not exactly one of the two known shapes is
/// refused.
pub fn parse_qr(text: &str) -> Result<Scanned, PairError> {
    let text = text.trim();
    let (rest, with_secret) = match text.strip_prefix(QR_PREFIX) {
        Some(rest) => (rest, true),
        None => (
            text.strip_prefix(QR_PREFIX_V1)
                .ok_or(PairError::Malformed)?,
            false,
        ),
    };
    let mut parts = rest.split(':');
    let id = parts.next().unwrap_or_default();
    let commitment = unhex(parts.next())?;
    let secret = if with_secret {
        Some(unhex(parts.next())?)
    } else {
        None
    };
    if parts.next().is_some() || id.len() != 32 || !lower_hex(id) {
        return Err(PairError::Malformed);
    }
    Ok(Scanned {
        pairing_id: id.to_string(),
        commitment,
        secret,
    })
}

/// SHA-256 of the joiner's public keys, with a label so it cannot be mistaken for another hash.
pub fn commitment_of(public: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(COMMIT_LABEL);
    h.update(public);
    h.finalize().into()
}

fn seal_context(account_id: &str, pairing_id: &str) -> Vec<u8> {
    format!("{SEAL_CONTEXT_PREFIX}{account_id}/{pairing_id}").into_bytes()
}

/// Everything both sides saw, so a change to any part changes the key.
fn transcript(
    account_id: &str,
    pairing_id: &str,
    joiner_public: &[u8],
    eph_pub: &[u8; X_LEN],
    pq_ct: &[u8],
) -> Vec<u8> {
    let mut t = Vec::new();
    for part in [
        account_id.as_bytes(),
        pairing_id.as_bytes(),
        joiner_public,
        eph_pub,
        pq_ct,
    ] {
        t.extend_from_slice(&(part.len() as u32).to_le_bytes());
        t.extend_from_slice(part);
    }
    t
}

/// HKDF-SHA256 over both shared secrets and the code's secret, with the transcript as context.
/// The classical and the post-quantum secret are both inputs, so the key is safe if either
/// exchange holds; the code's secret is one the server never had. Without it (a version 1
/// code) the key is derived under that version's own label.
fn combine(
    classical: &[u8],
    post_quantum: &[u8],
    code_secret: Option<&[u8; SECRET_LEN]>,
    transcript: &[u8],
) -> Result<SecretKey, PairError> {
    let mut ikm = Zeroizing::new(Vec::with_capacity(
        classical.len() + post_quantum.len() + SECRET_LEN,
    ));
    ikm.extend_from_slice(classical);
    ikm.extend_from_slice(post_quantum);
    let salt = match code_secret {
        Some(s) => {
            ikm.extend_from_slice(s);
            KDF_SALT
        }
        None => KDF_SALT_V1,
    };
    let hk = Hkdf::<Sha256>::new(Some(salt), &ikm);
    let mut out = Zeroizing::new([0u8; KEY_LEN]);
    hk.expand(transcript, &mut *out)
        .map_err(|_| PairError::Malformed)?;
    Ok(SecretKey::from_bytes(*out))
}

/// The approver's side for a version 1 code (a new device with an older app): checks the keys
/// against the QR commitment, and seals the master key. A new device of this version does not
/// accept such an approval.
pub fn approve(
    master: &SecretKey,
    account_id: &str,
    pairing_id: &str,
    joiner_public: &[u8],
    commitment: &[u8; 32],
) -> Result<Approval, PairError> {
    seal_approval(
        master,
        account_id,
        pairing_id,
        joiner_public,
        commitment,
        None,
    )
}

/// The approver's side: as [approve], with the key also bound to the secret in the new device's
/// code, so only someone who saw that code can make an approval the new device accepts.
pub fn approve_with_secret(
    master: &SecretKey,
    account_id: &str,
    pairing_id: &str,
    joiner_public: &[u8],
    commitment: &[u8; 32],
    secret: &[u8; SECRET_LEN],
) -> Result<Approval, PairError> {
    seal_approval(
        master,
        account_id,
        pairing_id,
        joiner_public,
        commitment,
        Some(secret),
    )
}

fn seal_approval(
    master: &SecretKey,
    account_id: &str,
    pairing_id: &str,
    joiner_public: &[u8],
    commitment: &[u8; 32],
    code_secret: Option<&[u8; SECRET_LEN]>,
) -> Result<Approval, PairError> {
    if joiner_public.len() != PUBLIC_LEN {
        return Err(PairError::Malformed);
    }
    // Constant-time comparison of the two commitments.
    let actual = commitment_of(joiner_public);
    let same = actual
        .iter()
        .zip(commitment)
        .fold(0u8, |d, (a, b)| d | (a ^ b))
        == 0;
    if !same {
        return Err(PairError::CommitmentMismatch);
    }
    let (x_bytes, pq_bytes) = joiner_public.split_at(X_LEN);
    let x_pub: [u8; X_LEN] = x_bytes.try_into().map_err(|_| PairError::Malformed)?;
    let pq_key =
        Key::<EncapsulationKey<MlKem768>>::try_from(pq_bytes).map_err(|_| PairError::Malformed)?;
    let pq_pub = EncapsulationKey::<MlKem768>::new(&pq_key).map_err(|_| PairError::Malformed)?;

    let eph = StaticSecret::from(*random::<X_LEN>()?);
    let eph_pub = *PublicKey::from(&eph).as_bytes();
    let dh = eph.diffie_hellman(&PublicKey::from(x_pub));
    if !dh.was_contributory() {
        return Err(PairError::Malformed);
    }
    let (ct, pq_secret) = pq_pub.encapsulate();
    let pq_ct = ct.as_slice().to_vec();
    debug_assert_eq!(pq_ct.len(), PQ_CIPHERTEXT_LEN);
    let key = combine(
        dh.as_bytes(),
        pq_secret.as_slice(),
        code_secret,
        &transcript(account_id, pairing_id, joiner_public, &eph_pub, &pq_ct),
    )?;
    let sealed = crypto::seal(
        &key,
        &seal_context(account_id, pairing_id),
        master.as_bytes(),
    )?;
    Ok(Approval {
        eph_pub,
        pq_ct,
        sealed,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn master() -> SecretKey {
        SecretKey::from_bytes([7; 32])
    }

    const ACCOUNT: &str = "00112233445566778899aabbccddeeff";
    const PAIRING: &str = "ffeeddccbbaa99887766554433221100";

    fn pair() -> (Joiner, Approval) {
        let j = Joiner::generate().unwrap();
        // As the approver does it: from what the camera read.
        let code = parse_qr(&j.qr_text(PAIRING)).unwrap();
        let a = approve_with_secret(
            &master(),
            ACCOUNT,
            PAIRING,
            &j.public(),
            &code.commitment,
            &code.secret.unwrap(),
        )
        .unwrap();
        (j, a)
    }

    #[test]
    fn an_approval_made_without_the_codes_secret_is_refused() {
        // The server has the new device's public keys, and so all it needs but the secret.
        let j = Joiner::generate().unwrap();
        let forged = SecretKey::from_bytes([9; 32]);
        let plain = approve(&forged, ACCOUNT, PAIRING, &j.public(), &j.commitment()).unwrap();
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &plain).unwrap_err(),
            PairError::Open
        );
        let guessed = approve_with_secret(
            &forged,
            ACCOUNT,
            PAIRING,
            &j.public(),
            &j.commitment(),
            &[0; SECRET_LEN],
        )
        .unwrap();
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &guessed).unwrap_err(),
            PairError::Open
        );
    }

    #[test]
    fn a_code_from_an_older_app_is_still_approved_the_way_it_expects() {
        let j = Joiner::generate().unwrap();
        let a = approve(&master(), ACCOUNT, PAIRING, &j.public(), &j.commitment()).unwrap();
        // What a version 1 new device computes.
        let ct = Ciphertext::<MlKem768>::try_from(&a.pq_ct[..]).unwrap();
        let dh = j.x.diffie_hellman(&PublicKey::from(a.eph_pub));
        let pq = j.pq.decapsulate(&ct);
        let t = transcript(ACCOUNT, PAIRING, &j.public(), &a.eph_pub, &a.pq_ct);
        let key = combine(dh.as_bytes(), pq.as_slice(), None, &t).unwrap();
        let got = crypto::open(&key, &seal_context(ACCOUNT, PAIRING), &a.sealed).unwrap();
        assert_eq!(got.as_slice(), master().as_bytes());
    }

    #[test]
    fn the_new_device_ends_up_with_the_master_key() {
        let (j, a) = pair();
        let got = j.accept(ACCOUNT, PAIRING, &a).unwrap();
        assert_eq!(got.as_bytes(), master().as_bytes());
    }

    #[test]
    fn the_public_part_has_the_documented_size() {
        let j = Joiner::generate().unwrap();
        assert_eq!(j.public().len(), PUBLIC_LEN);
        assert_eq!(PUBLIC_LEN, 32 + 1184);
        let a = approve(&master(), ACCOUNT, PAIRING, &j.public(), &j.commitment()).unwrap();
        assert_eq!(a.pq_ct.len(), 1088);
    }

    #[test]
    fn every_pairing_uses_fresh_keys() {
        let (j1, a1) = pair();
        let (j2, a2) = pair();
        assert_ne!(j1.public(), j2.public());
        assert_ne!(a1.eph_pub, a2.eph_pub);
        assert_ne!(a1.sealed, a2.sealed);
    }

    #[test]
    fn the_master_key_is_not_in_what_travels() {
        let (_, a) = pair();
        let m = master();
        let has = |hay: &[u8]| hay.windows(32).any(|w| w == m.as_bytes());
        assert!(!has(&a.sealed) && !has(&a.pq_ct) && !has(&a.eph_pub));
    }

    #[test]
    fn keys_that_do_not_match_the_qr_commitment_are_refused() {
        let honest = Joiner::generate().unwrap();
        let attacker = Joiner::generate().unwrap();
        // The server hands the approver the attacker's keys, but the QR carries the honest hash.
        assert_eq!(
            approve(
                &master(),
                ACCOUNT,
                PAIRING,
                &attacker.public(),
                &honest.commitment()
            )
            .unwrap_err(),
            PairError::CommitmentMismatch
        );
        // A flipped bit in either half is caught too.
        for at in [0, 40, PUBLIC_LEN - 1] {
            let mut p = honest.public();
            p[at] ^= 1;
            assert_eq!(
                approve(&master(), ACCOUNT, PAIRING, &p, &honest.commitment()).unwrap_err(),
                PairError::CommitmentMismatch,
                "byte {at}"
            );
        }
    }

    #[test]
    fn another_device_cannot_open_the_approval() {
        let (_, a) = pair();
        let other = Joiner::generate().unwrap();
        assert_eq!(
            other.accept(ACCOUNT, PAIRING, &a).unwrap_err(),
            PairError::Open
        );
    }

    #[test]
    fn an_approval_only_opens_for_its_own_account_and_pairing() {
        let (j, a) = pair();
        assert_eq!(
            j.accept("ffffffffffffffffffffffffffffffff", PAIRING, &a)
                .unwrap_err(),
            PairError::Open
        );
        assert_eq!(
            j.accept(ACCOUNT, "00000000000000000000000000000000", &a)
                .unwrap_err(),
            PairError::Open
        );
    }

    #[test]
    fn tampering_with_any_part_is_refused() {
        let (j, a) = pair();
        let mut bad = a.clone();
        bad.eph_pub[0] ^= 1;
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &bad).unwrap_err(),
            PairError::Open
        );
        let mut bad = a.clone();
        bad.pq_ct[10] ^= 1;
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &bad).unwrap_err(),
            PairError::Open
        );
        let mut bad = a.clone();
        let last = bad.sealed.len() - 1;
        bad.sealed[last] ^= 1;
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &bad).unwrap_err(),
            PairError::Open
        );
    }

    #[test]
    fn both_halves_are_needed() {
        // Replacing either half with another pairing's value breaks the key, so a break in one
        // algorithm alone does not reveal the master key.
        let (j, a) = pair();
        let (_, other) = pair();
        let mut mixed = a.clone();
        mixed.eph_pub = other.eph_pub;
        assert!(j.accept(ACCOUNT, PAIRING, &mixed).is_err());
        let mut mixed = a.clone();
        mixed.pq_ct = other.pq_ct;
        assert!(j.accept(ACCOUNT, PAIRING, &mixed).is_err());
    }

    #[test]
    fn a_low_order_ephemeral_key_is_refused() {
        let (j, a) = pair();
        let mut bad = a.clone();
        bad.eph_pub = [0; 32]; // makes the X25519 secret all zeros whatever the private key
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &bad).unwrap_err(),
            PairError::Open
        );
    }

    #[test]
    fn malformed_input_is_an_error_not_a_crash() {
        let j = Joiner::generate().unwrap();
        for bad in [
            &[][..],
            &[1u8; 10][..],
            &vec![0u8; PUBLIC_LEN][..],
            &vec![0u8; PUBLIC_LEN + 1][..],
        ] {
            assert!(approve(&master(), ACCOUNT, PAIRING, bad, &commitment_of(bad)).is_err());
        }
        let (_, a) = pair();
        let mut short = a.clone();
        short.pq_ct.truncate(10);
        assert_eq!(
            j.accept(ACCOUNT, PAIRING, &short).unwrap_err(),
            PairError::Malformed
        );
    }

    #[test]
    fn the_qr_text_round_trips_with_the_id_the_commitment_and_a_fresh_secret() {
        let j = Joiner::generate().unwrap();
        let text = j.qr_text(PAIRING);
        assert!(text.starts_with("waypoint-pair:2:"));
        assert!(
            text.len() < 160,
            "short enough for a small, easy-to-scan code"
        );
        let code = parse_qr(&text).unwrap();
        assert_eq!(
            (code.pairing_id.as_str(), code.commitment),
            (PAIRING, j.commitment())
        );
        assert_eq!(code.secret.as_ref(), Some(&*j.secret));
        let other = parse_qr(&Joiner::generate().unwrap().qr_text(PAIRING)).unwrap();
        assert_ne!(other.secret, code.secret);
        assert!(!format!("{code:?}").contains(&text[text.len() - 32..]));
        assert_eq!(
            parse_qr(&format!("  {text}\n")).unwrap(),
            code,
            "stray spaces are ignored"
        );
    }

    #[test]
    fn anything_else_is_not_a_pairing_code() {
        let ok = Joiner::generate().unwrap().qr_text(PAIRING);
        let old = format!("waypoint-pair:1:{PAIRING}:{}", "01".repeat(32));
        assert_eq!(parse_qr(&old).unwrap().secret, None);
        for bad in [
            "",
            "hello",
            &ok[..ok.len() - 1],
            &format!("{ok}00"),
            &format!("{ok}:00"),
            &ok.to_uppercase(),
            &ok.replace(PAIRING, "zzeeddccbbaa99887766554433221100"),
            // A secret cut off, one where none belongs, and a version nobody wrote.
            &ok.replace("pair:2:", "pair:1:"),
            &old.replace("pair:1:", "pair:2:"),
            &ok.replace("pair:2:", "pair:3:"),
            "waypoint-pair:1:ffeeddccbbaa99887766554433221100",
            "https://example.org/waypoint-pair:1:x",
        ] {
            assert_eq!(parse_qr(bad), Err(PairError::Malformed), "{bad:?}");
        }
    }

    #[test]
    fn the_commitment_follows_the_keys() {
        let a = Joiner::generate().unwrap();
        let b = Joiner::generate().unwrap();
        assert_eq!(a.commitment(), commitment_of(&a.public()));
        assert_ne!(a.commitment(), b.commitment());
    }

    #[test]
    fn combining_depends_on_both_secrets_and_the_transcript() {
        let key = |a: u8, b: u8, code: Option<u8>, t: &[u8]| {
            let code = code.map(|c| [c; SECRET_LEN]);
            *combine(&[a; 32], &[b; 32], code.as_ref(), t)
                .unwrap()
                .as_bytes()
        };
        let base = key(1, 2, Some(3), b"t");
        assert_eq!(base, key(1, 2, Some(3), b"t"));
        assert_ne!(base, key(9, 2, Some(3), b"t"));
        assert_ne!(base, key(1, 9, Some(3), b"t"));
        assert_ne!(base, key(1, 2, Some(9), b"t"));
        assert_ne!(base, key(1, 2, None, b"t"));
        assert_ne!(base, key(1, 2, Some(3), b"u"));
    }
}
