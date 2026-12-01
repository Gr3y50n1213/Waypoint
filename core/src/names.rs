//! **Name labels**: how the ledger says "this username belongs to this account" without holding
//! a readable list of usernames (docs/design-collective.md, section 4; the CONIKS idea).
//!
//! - Each name's ledger entry carries a **label**: the output of a verifiable random function
//!   (VRF) over the name. Only the holder of the **name key** (the sequencer) can make a label,
//!   so someone with the ledger cannot test guesses. Every label comes with a **proof** that
//!   anyone with the public name key can check, so the sequencer cannot hand out a wrong label.
//! - The VRF is ECVRF-EDWARDS25519-SHA512-TAI (RFC 9381), from `akd_core`, Meta's key
//!   transparency library used by WhatsApp and audited by NCC Group (2023). Only its prove and
//!   verify are used. The label is the RFC's output (`ECVRF_proof_to_hash`, which clears the
//!   cofactor so one name has exactly one label), computed here from the checked proof.
//! - Names are normalized with `account::normalize_username` first, so one name has one label.
//!
//! Honest limit (said in `what-the-server-sees.md` when this ships): the VRF is classical. A
//! future quantum computer with the public name key could compute labels and so list names.

use crate::account::normalize_username;
use akd_core::ecvrf::{Proof, VRFPrivateKey, VRFPublicKey};
use curve25519_dalek::edwards::CompressedEdwardsY;
use sha2::{Digest, Sha512};

pub const LABEL_LEN: usize = 32;
pub const PROOF_LEN: usize = 80;
pub const PUBLIC_LEN: usize = 32;
/// Bound into every VRF input, so a label for a name can never be a label for anything else.
const NAME_DOMAIN: &[u8] = b"waypoint name v1/";
/// RFC 9381 suite string for ECVRF-EDWARDS25519-SHA512-TAI.
const SUITE: u8 = 0x03;

pub type Label = [u8; LABEL_LEN];

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum NameError {
    #[error("not an allowed username")]
    BadName,
    #[error("the label's proof does not hold")]
    BadProof,
    #[error("bad key")]
    BadKey,
}

fn alpha(normalized: &str) -> Vec<u8> {
    let mut a = Vec::with_capacity(NAME_DOMAIN.len() + normalized.len());
    a.extend_from_slice(NAME_DOMAIN);
    a.extend_from_slice(normalized.as_bytes());
    a
}

/// RFC 9381 section 5.2: `SHA-512(suite || 0x03 || encode(cofactor * Gamma) || 0x00)`.
fn proof_to_hash(proof: &[u8; PROOF_LEN]) -> Result<[u8; 64], NameError> {
    let gamma = CompressedEdwardsY(proof[..32].try_into().map_err(|_| NameError::BadProof)?)
        .decompress()
        .ok_or(NameError::BadProof)?;
    let mut h = Sha512::new();
    h.update([SUITE, 0x03]);
    h.update(gamma.mul_by_cofactor().compress().as_bytes());
    h.update([0x00]);
    Ok(h.finalize().into())
}

fn label_of(proof: &[u8; PROOF_LEN]) -> Result<Label, NameError> {
    let beta = proof_to_hash(proof)?;
    let mut l = [0u8; LABEL_LEN];
    l.copy_from_slice(&beta[..LABEL_LEN]);
    Ok(l)
}

/// The sequencer's secret name key.
pub struct NameKey(VRFPrivateKey);

impl NameKey {
    pub fn from_secret(secret: &[u8; 32]) -> Result<Self, NameError> {
        VRFPrivateKey::try_from(&secret[..])
            .map(Self)
            .map_err(|_| NameError::BadKey)
    }

    pub fn public(&self) -> [u8; PUBLIC_LEN] {
        VRFPublicKey::from(&self.0).to_bytes()
    }

    /// The label for `username` and its proof.
    pub fn label(&self, username: &str) -> Result<(Label, [u8; PROOF_LEN]), NameError> {
        let n = normalize_username(username).ok_or(NameError::BadName)?;
        let proof = self.0.prove(&alpha(&n)).to_bytes();
        Ok((label_of(&proof)?, proof))
    }
}

/// Checks that `proof` was made with the name key for `username`, and returns its label.
pub fn verify_label(
    public: &[u8; PUBLIC_LEN],
    username: &str,
    proof: &[u8; PROOF_LEN],
) -> Result<Label, NameError> {
    let n = normalize_username(username).ok_or(NameError::BadName)?;
    let pk = VRFPublicKey::try_from(&public[..]).map_err(|_| NameError::BadKey)?;
    let p = Proof::try_from(&proof[..]).map_err(|_| NameError::BadProof)?;
    pk.verify(&p, &alpha(&n)).map_err(|_| NameError::BadProof)?;
    label_of(proof)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unhex(s: &str) -> Vec<u8> {
        (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
            .collect()
    }

    /// RFC 9381 appendix B.3, example 16 (empty input), straight through `akd_core` with no
    /// name domain, to show the library and `proof_to_hash` are the RFC's.
    #[test]
    fn the_vrf_and_its_output_match_rfc_9381() {
        let sk = VRFPrivateKey::try_from(
            &unhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")[..],
        )
        .unwrap();
        assert_eq!(
            VRFPublicKey::from(&sk).to_bytes().to_vec(),
            unhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        );
        let pi = sk.prove(b"").to_bytes();
        assert_eq!(
            pi.to_vec(),
            unhex(
                "8657106690b5526245a92b003bb079ccd1a92130477671f6fc01ad16f26f723f\
                 26f8a57ccaed74ee1b190bed1f479d9727d2d0f9b005a6e456a35d4fb0daab12\
                 68a1b0db10836d9826a528ca76567805"
            )
        );
        assert_eq!(
            proof_to_hash(&pi).unwrap().to_vec(),
            unhex(
                "90cf1df3b703cce59e2a35b925d411164068269d7b2d29f3301c03dd757876ff\
                 66b71dda49d2de59d03450451af026798e8f81cd2e333de5cdf4f3e140fdd8ae"
            )
        );
    }

    #[test]
    fn a_label_checks_against_its_name_and_no_other() {
        let k = NameKey::from_secret(&[5; 32]).unwrap();
        let pk = k.public();
        let (label, proof) = k.label("Trail.Runner").unwrap();
        // Normalized: the same name however it was typed.
        assert_eq!(verify_label(&pk, " trail.runner ", &proof).unwrap(), label);
        assert_eq!(k.label("trail.runner").unwrap().0, label);
        // Another name, another key, or a changed proof fails.
        assert_eq!(
            verify_label(&pk, "trail.runnr", &proof),
            Err(NameError::BadProof)
        );
        let other = NameKey::from_secret(&[6; 32]).unwrap();
        assert_eq!(
            verify_label(&other.public(), "trail.runner", &proof),
            Err(NameError::BadProof)
        );
        let mut bad = proof;
        bad[40] ^= 1;
        assert!(verify_label(&pk, "trail.runner", &bad).is_err());
        // Different names, different labels.
        assert_ne!(k.label("trail.runner2").unwrap().0, label);
        assert_eq!(k.label("no"), Err(NameError::BadName));
    }
}
