//! **Signing in with a device key** (docs/design-collective.md, section 5).
//!
//! A phone that is already one of the account's devices in the ledger signs in on any node
//! without the password: the node sends a random challenge, the phone signs it with its device
//! key, and the node checks the signature against the account's devices in the ledger.
//!
//! What is signed names the **node** the phone means to sign in to (by its key fingerprint, from
//! the signed node list), the account and the challenge. So a node that passes on another
//! node's challenge gets a signature that the other node refuses, and a signature for one
//! account or one challenge is good for nothing else.

use crate::account_log::{AccountState, Fingerprint, LogError};
use crate::identity::{Identity, PublicIdentity};
use serde::Serialize;

pub const CHALLENGE_LEN: usize = 32;
const LABEL: &[u8] = b"waypoint device sign-in v1";

#[derive(Serialize)]
struct Message<'a> {
    node: &'a Fingerprint,
    account_id: &'a str,
    challenge: &'a [u8; CHALLENGE_LEN],
}

fn message(
    node: &Fingerprint,
    account_id: &str,
    challenge: &[u8; CHALLENGE_LEN],
) -> Result<Vec<u8>, LogError> {
    postcard::to_stdvec(&Message {
        node,
        account_id,
        challenge,
    })
    .map_err(|_| LogError::Encoding)
}

/// The phone's answer to a node's challenge. `node` is the fingerprint of the node the phone
/// chose from its node list, never one the answering server names for itself.
pub fn sign(
    device: &Identity,
    node: &Fingerprint,
    account_id: &str,
    challenge: &[u8; CHALLENGE_LEN],
) -> Result<Vec<u8>, LogError> {
    Ok(device.sign(LABEL, &message(node, account_id, challenge)?)?)
}

/// The node's check: `device` is one of the account's devices in the ledger, and it signed this
/// node's challenge for this account.
pub fn verify(
    state: &AccountState,
    device: &Fingerprint,
    node: &Fingerprint,
    challenge: &[u8; CHALLENGE_LEN],
    signature: &[u8],
) -> Result<(), LogError> {
    if state.deleted {
        return Err(LogError::Deleted);
    }
    let (_, key) = state
        .devices
        .iter()
        .find(|(f, _)| f == device)
        .ok_or(LogError::UnknownDevice)?;
    PublicIdentity::from_bytes(key)
        .map_err(|_| LogError::Signature)?
        .verify(
            LABEL,
            &message(node, &state.account_id, challenge)?,
            signature,
        )
        .map_err(|_| LogError::Signature)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state(devices: &[&Identity]) -> AccountState {
        AccountState {
            account_id: "acc1".into(),
            identity: Vec::new(),
            devices: devices
                .iter()
                .map(|d| (d.public().fingerprint(), d.public().as_bytes().to_vec()))
                .collect(),
            label: [0; 32],
            passkeys: Vec::new(),
            generation: 0,
            deleted: false,
            seq: 0,
            last: [0; 32],
            day: 20_000,
        }
    }

    #[test]
    fn a_device_signs_in_only_to_the_node_account_and_challenge_it_signed_for() {
        let phone = Identity::from_seed(&[2; 32]);
        let stranger = Identity::from_seed(&[3; 32]);
        let st = state(&[&phone]);
        let fp = phone.public().fingerprint();
        let (node, other_node) = ([7u8; 32], [8u8; 32]);
        let challenge = [9u8; 32];
        let sig = sign(&phone, &node, "acc1", &challenge).unwrap();
        verify(&st, &fp, &node, &challenge, &sig).unwrap();

        // Passed on to another node, replayed on a new challenge, or used for another account.
        assert_eq!(
            verify(&st, &fp, &other_node, &challenge, &sig),
            Err(LogError::Signature)
        );
        assert_eq!(
            verify(&st, &fp, &node, &[10u8; 32], &sig),
            Err(LogError::Signature)
        );
        let mut other = state(&[&phone]);
        other.account_id = "acc2".into();
        assert_eq!(
            verify(&other, &fp, &node, &challenge, &sig),
            Err(LogError::Signature)
        );

        // A key that is not one of the account's devices, even with a good signature of its own.
        let s2 = sign(&stranger, &node, "acc1", &challenge).unwrap();
        assert_eq!(
            verify(
                &st,
                &stranger.public().fingerprint(),
                &node,
                &challenge,
                &s2
            ),
            Err(LogError::UnknownDevice)
        );
        // The stranger's signature under the phone's name.
        assert_eq!(
            verify(&st, &fp, &node, &challenge, &s2),
            Err(LogError::Signature)
        );

        // A removed device, and a deleted account.
        assert_eq!(
            verify(&state(&[]), &fp, &node, &challenge, &sig),
            Err(LogError::UnknownDevice)
        );
        let mut gone = state(&[&phone]);
        gone.deleted = true;
        assert_eq!(
            verify(&gone, &fp, &node, &challenge, &sig),
            Err(LogError::Deleted)
        );
    }
}
