//! **Account entries** in the ledger, and the rules for who may write them
//! (docs/design-collective.md, sections 4 and 5).
//!
//! Each account has a chain of entries: each names the one before it (`prev`, the ledger leaf
//! hash of that entry) and counts up (`seq`), so none can be dropped, reordered or replayed.
//! Replaying the chain gives the account's current state: its identity keys, its devices, its
//! name label, its passkeys and its credential generation.
//!
//! Who signs what:
//! | Entry | Signed by |
//! |---|---|
//! | Create | the new identity and the first device |
//! | Add a device | the identity, the new device, and either an existing device (pairing) or a credential node (password sign-in on the new phone) |
//! | Remove a device, rename, passkeys, delete | the identity and an existing device |
//! | Rotate the identity | the old identity, the new identity, and an existing device |
//! | Set the credential (password changed) | the identity, an existing device, and a credential node |
//! | **Reset by credential** | the new identity, the new device, and a credential node |
//! | Delete on request (no phone) | a moderation node |
//!
//! A **credential node** is a project node in the signed node list. It co-signs only after a
//! successful password or recovery-key sign-in. That is what lets an owner beat a thief who has
//! their unlocked phone: the thief holds the identity and a device, so can remove the owner's
//! other devices and even rotate the identity, but cannot sign as a credential node. The owner's
//! reset needs no old key at all, rotates the identity and removes every older device, so the
//! thief's keys stop working. Honest limit: a thief who also knows the password wins.
//!
//! Adding a device with a credential node instead of an existing device gives the password
//! nothing it did not already have: the password opens the key bundle and can reset the
//! account. It still needs the identity key, so a stolen session alone cannot add a device.
//!
//! The **credential generation** goes up with each password change or reset. Nodes refuse a
//! password record older than the ledger's generation, so an old password cannot keep working
//! on a node that missed the change.
//!
//! Entry days are whole days (days since 1970), never times.
//!
//! Every key is a hybrid `identity` key, so every signature is Ed25519 + ML-DSA-65. Entries are
//! large (a few kilobytes each) but rare: a few per account over years.

use crate::identity::{Identity, IdentityError, PublicIdentity, FINGERPRINT_LEN};
use crate::ledger::{leaf_hash, Hash};
use crate::names::Label;
use crate::nodes::{role, TrustedNode};
use serde::{Deserialize, Serialize};

pub type Fingerprint = [u8; FINGERPRINT_LEN];

/// The most devices one account may have at once.
pub const MAX_DEVICES: usize = 10;
/// The most passkeys one account may have at once.
pub const MAX_PASSKEYS: usize = 10;

const LABEL_IDENTITY: &[u8] = b"waypoint account entry v1/identity";
const LABEL_NEW_IDENTITY: &[u8] = b"waypoint account entry v1/new identity";
const LABEL_DEVICE: &[u8] = b"waypoint account entry v1/device";
const LABEL_NEW_DEVICE: &[u8] = b"waypoint account entry v1/new device";
const LABEL_NODE: &[u8] = b"waypoint account entry v1/node";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Action {
    Create {
        identity: Vec<u8>,
        device: Vec<u8>,
        label: Label,
    },
    AddDevice {
        device: Vec<u8>,
    },
    RemoveDevice {
        device: Fingerprint,
    },
    Rename {
        label: Label,
    },
    RotateIdentity {
        identity: Vec<u8>,
    },
    /// A passkey, by the SHA-256 of its credential ID.
    AddPasskey {
        credential: [u8; 32],
    },
    RemovePasskey {
        credential: [u8; 32],
    },
    SetCredential {
        generation: u64,
    },
    Reset {
        identity: Vec<u8>,
        device: Vec<u8>,
        generation: u64,
    },
    Delete,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub account_id: String,
    pub seq: u64,
    pub prev: Hash,
    pub day: u32,
    pub action: Action,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Signatures {
    pub identity: Option<Vec<u8>>,
    pub new_identity: Option<Vec<u8>>,
    /// The existing device that signed, and its signature.
    pub device: Option<(Fingerprint, Vec<u8>)>,
    pub new_device: Option<Vec<u8>>,
    /// The node that signed, and its signature.
    pub node: Option<(Fingerprint, Vec<u8>)>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SignedEntry {
    pub entry: Entry,
    pub sigs: Signatures,
}

impl SignedEntry {
    pub fn encode(&self) -> Result<Vec<u8>, LogError> {
        postcard::to_stdvec(self).map_err(|_| LogError::Encoding)
    }

    pub fn decode(b: &[u8]) -> Result<Self, LogError> {
        postcard::from_bytes(b).map_err(|_| LogError::Encoding)
    }

    /// Its leaf hash in the ledger, which the next entry names as `prev`.
    pub fn hash(&self) -> Result<Hash, LogError> {
        Ok(leaf_hash(&self.encode()?))
    }
}

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum LogError {
    #[error("could not encode or decode")]
    Encoding,
    #[error("not the next entry for this account")]
    OutOfOrder,
    #[error("a required signature is missing or wrong")]
    Signature,
    #[error("the signing device is not one of the account's devices")]
    UnknownDevice,
    #[error("the signing node may not sign this")]
    NodeNotAllowed,
    #[error("the account is deleted")]
    Deleted,
    #[error("too many devices or passkeys")]
    TooMany,
    #[error("the credential generation must go up by one")]
    Generation,
    #[error("that change makes no sense here")]
    Invalid,
    #[error("key: {0}")]
    Key(#[from] IdentityError),
}

/// An account as its entries leave it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountState {
    pub account_id: String,
    pub identity: Vec<u8>,
    /// (fingerprint, public key)
    pub devices: Vec<(Fingerprint, Vec<u8>)>,
    pub label: Label,
    pub passkeys: Vec<[u8; 32]>,
    pub generation: u64,
    pub deleted: bool,
    pub seq: u64,
    pub last: Hash,
    pub day: u32,
}

impl AccountState {
    pub fn has_device(&self, fp: &Fingerprint) -> bool {
        self.devices.iter().any(|(f, _)| f == fp)
    }
}

fn message(entry: &Entry) -> Result<Vec<u8>, LogError> {
    postcard::to_stdvec(entry).map_err(|_| LogError::Encoding)
}

fn check(key: &[u8], label: &[u8], m: &[u8], sig: &Option<Vec<u8>>) -> Result<(), LogError> {
    let sig = sig.as_ref().ok_or(LogError::Signature)?;
    PublicIdentity::from_bytes(key)
        .map_err(|_| LogError::Signature)?
        .verify(label, m, sig)
        .map_err(|_| LogError::Signature)
}

fn check_device(state: &AccountState, m: &[u8], sigs: &Signatures) -> Result<(), LogError> {
    let (fp, sig) = sigs.device.as_ref().ok_or(LogError::Signature)?;
    let (_, key) = state
        .devices
        .iter()
        .find(|(f, _)| f == fp)
        .ok_or(LogError::UnknownDevice)?;
    check(key, LABEL_DEVICE, m, &Some(sig.clone()))
}

fn check_node(
    nodes: &[TrustedNode],
    needs: u8,
    m: &[u8],
    sigs: &Signatures,
) -> Result<(), LogError> {
    let (fp, sig) = sigs.node.as_ref().ok_or(LogError::Signature)?;
    let n = nodes
        .iter()
        .find(|n| n.fingerprint == *fp)
        .ok_or(LogError::NodeNotAllowed)?;
    if !n.can(needs) {
        return Err(LogError::NodeNotAllowed);
    }
    n.public
        .verify(LABEL_NODE, m, sig)
        .map_err(|_| LogError::Signature)
}

fn fingerprint(key: &[u8]) -> Result<Fingerprint, LogError> {
    Ok(PublicIdentity::from_bytes(key)
        .map_err(|_| LogError::Invalid)?
        .fingerprint())
}

/// Applies one entry to an account (`None` before its first entry). `nodes` is the current
/// trusted node list. Whether a new label is free is the sequencer's check, across accounts.
pub fn apply(
    state: Option<&AccountState>,
    e: &SignedEntry,
    nodes: &[TrustedNode],
) -> Result<AccountState, LogError> {
    let en = &e.entry;
    let m = message(en)?;
    let s = &e.sigs;
    let Some(state) = state else {
        let Action::Create {
            identity,
            device,
            label,
        } = &en.action
        else {
            return Err(LogError::OutOfOrder);
        };
        if en.seq != 0 || en.prev != [0; 32] {
            return Err(LogError::OutOfOrder);
        }
        check(identity, LABEL_NEW_IDENTITY, &m, &s.new_identity)?;
        check(device, LABEL_NEW_DEVICE, &m, &s.new_device)?;
        return Ok(AccountState {
            account_id: en.account_id.clone(),
            identity: identity.clone(),
            devices: vec![(fingerprint(device)?, device.clone())],
            label: *label,
            passkeys: Vec::new(),
            generation: 0,
            deleted: false,
            seq: 0,
            last: e.hash()?,
            day: en.day,
        });
    };
    if state.deleted {
        return Err(LogError::Deleted);
    }
    if en.account_id != state.account_id
        || en.seq != state.seq + 1
        || en.prev != state.last
        || en.day < state.day
    {
        return Err(LogError::OutOfOrder);
    }
    let mut next = state.clone();
    let owner = |st: &AccountState| -> Result<(), LogError> {
        check(&st.identity, LABEL_IDENTITY, &m, &s.identity)?;
        check_device(st, &m, s)
    };
    match &en.action {
        Action::Create { .. } => return Err(LogError::OutOfOrder),
        Action::AddDevice { device } => {
            check(&state.identity, LABEL_IDENTITY, &m, &s.identity)?;
            if s.device.is_some() {
                check_device(state, &m, s)?;
            } else {
                check_node(nodes, role::PROJECT, &m, s)?;
            }
            check(device, LABEL_NEW_DEVICE, &m, &s.new_device)?;
            let fp = fingerprint(device)?;
            if state.has_device(&fp) {
                return Err(LogError::Invalid);
            }
            if state.devices.len() >= MAX_DEVICES {
                return Err(LogError::TooMany);
            }
            next.devices.push((fp, device.clone()));
        }
        Action::RemoveDevice { device } => {
            owner(state)?;
            if !state.has_device(device) || state.devices.len() == 1 {
                // The last device goes only with a reset or a delete.
                return Err(LogError::Invalid);
            }
            next.devices.retain(|(f, _)| f != device);
        }
        Action::Rename { label } => {
            owner(state)?;
            if *label == state.label {
                return Err(LogError::Invalid);
            }
            next.label = *label;
        }
        Action::RotateIdentity { identity } => {
            owner(state)?;
            check(identity, LABEL_NEW_IDENTITY, &m, &s.new_identity)?;
            if *identity == state.identity {
                return Err(LogError::Invalid);
            }
            next.identity = identity.clone();
        }
        Action::AddPasskey { credential } => {
            owner(state)?;
            if state.passkeys.contains(credential) {
                return Err(LogError::Invalid);
            }
            if state.passkeys.len() >= MAX_PASSKEYS {
                return Err(LogError::TooMany);
            }
            next.passkeys.push(*credential);
        }
        Action::RemovePasskey { credential } => {
            owner(state)?;
            if !state.passkeys.contains(credential) {
                return Err(LogError::Invalid);
            }
            next.passkeys.retain(|c| c != credential);
        }
        Action::SetCredential { generation } => {
            owner(state)?;
            check_node(nodes, role::PROJECT, &m, s)?;
            if *generation != state.generation + 1 {
                return Err(LogError::Generation);
            }
            next.generation = *generation;
        }
        Action::Reset {
            identity,
            device,
            generation,
        } => {
            // No old key is needed or accepted as enough: the credential node vouches.
            check_node(nodes, role::PROJECT, &m, s)?;
            check(identity, LABEL_NEW_IDENTITY, &m, &s.new_identity)?;
            check(device, LABEL_NEW_DEVICE, &m, &s.new_device)?;
            if *generation != state.generation + 1 {
                return Err(LogError::Generation);
            }
            next.identity = identity.clone();
            next.devices = vec![(fingerprint(device)?, device.clone())];
            next.generation = *generation;
        }
        Action::Delete => {
            if s.node.is_some() && s.identity.is_none() {
                check_node(nodes, role::PROJECT | role::MODERATION, &m, s)?;
            } else {
                owner(state)?;
            }
            next.deleted = true;
            next.devices.clear();
            next.passkeys.clear();
        }
    }
    next.seq = en.seq;
    next.last = e.hash()?;
    next.day = en.day;
    Ok(next)
}

/// Builds the next entry for an account (the phone's side).
pub fn next_entry(state: &AccountState, day: u32, action: Action) -> Entry {
    Entry {
        account_id: state.account_id.clone(),
        seq: state.seq + 1,
        prev: state.last,
        day,
        action,
    }
}

/// The signing helpers each party uses. Each signs the same entry bytes under its own label.
pub mod sign {
    use super::*;

    fn s(k: &Identity, label: &[u8], e: &Entry) -> Result<Vec<u8>, LogError> {
        Ok(k.sign(label, &message(e)?)?)
    }
    pub fn identity(k: &Identity, e: &Entry) -> Result<Vec<u8>, LogError> {
        s(k, LABEL_IDENTITY, e)
    }
    pub fn new_identity(k: &Identity, e: &Entry) -> Result<Vec<u8>, LogError> {
        s(k, LABEL_NEW_IDENTITY, e)
    }
    pub fn device(k: &Identity, e: &Entry) -> Result<(Fingerprint, Vec<u8>), LogError> {
        Ok((k.public().fingerprint(), s(k, LABEL_DEVICE, e)?))
    }
    pub fn new_device(k: &Identity, e: &Entry) -> Result<Vec<u8>, LogError> {
        s(k, LABEL_NEW_DEVICE, e)
    }
    pub fn node(k: &Identity, e: &Entry) -> Result<(Fingerprint, Vec<u8>), LogError> {
        Ok((k.public().fingerprint(), s(k, LABEL_NODE, e)?))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::nodes::NodeRecord;

    fn key(b: u8) -> Identity {
        Identity::from_seed(&[b; 32])
    }

    fn pubk(k: &Identity) -> Vec<u8> {
        k.public().as_bytes().to_vec()
    }

    fn node(k: &Identity, roles: u8) -> TrustedNode {
        TrustedNode {
            public: k.public(),
            fingerprint: k.public().fingerprint(),
            record: NodeRecord {
                public: pubk(k),
                address: "https://n.example.org".into(),
                operator: "project".into(),
                region: "eu".into(),
                network: "AS64500".into(),
                disk_gb: 80,
                bandwidth_mbps: 100,
                protocol: 1,
                roles,
            },
            roles,
        }
    }

    fn create(id: &Identity, dev: &Identity) -> (SignedEntry, AccountState) {
        let entry = Entry {
            account_id: "acc1".into(),
            seq: 0,
            prev: [0; 32],
            day: 20_000,
            action: Action::Create {
                identity: pubk(id),
                device: pubk(dev),
                label: [1; 32],
            },
        };
        let sigs = Signatures {
            new_identity: Some(sign::new_identity(id, &entry).unwrap()),
            new_device: Some(sign::new_device(dev, &entry).unwrap()),
            ..Default::default()
        };
        let e = SignedEntry { entry, sigs };
        let st = apply(None, &e, &[]).unwrap();
        (e, st)
    }

    fn owner_signed(
        st: &AccountState,
        id: &Identity,
        dev: &Identity,
        action: Action,
    ) -> SignedEntry {
        let entry = next_entry(st, st.day, action);
        let sigs = Signatures {
            identity: Some(sign::identity(id, &entry).unwrap()),
            device: Some(sign::device(dev, &entry).unwrap()),
            ..Default::default()
        };
        SignedEntry { entry, sigs }
    }

    #[test]
    fn an_account_adds_and_removes_devices_and_renames_with_its_own_keys() {
        let (id, phone, tablet) = (key(1), key(2), key(3));
        let (_, st) = create(&id, &phone);
        let mut add = owner_signed(
            &st,
            &id,
            &phone,
            Action::AddDevice {
                device: pubk(&tablet),
            },
        );
        // The new device must sign too, so nobody adds a key they do not hold.
        assert_eq!(apply(Some(&st), &add, &[]), Err(LogError::Signature));
        add.sigs.new_device = Some(sign::new_device(&tablet, &add.entry).unwrap());
        let st = apply(Some(&st), &add, &[]).unwrap();
        assert_eq!(st.devices.len(), 2);

        // The tablet now signs a rename.
        let rn = owner_signed(&st, &id, &tablet, Action::Rename { label: [2; 32] });
        let st = apply(Some(&st), &rn, &[]).unwrap();
        assert_eq!(st.label, [2; 32]);

        let rm = owner_signed(
            &st,
            &id,
            &phone,
            Action::RemoveDevice {
                device: tablet.public().fingerprint(),
            },
        );
        let st = apply(Some(&st), &rm, &[]).unwrap();
        // The removed tablet can no longer sign anything.
        let late = owner_signed(&st, &id, &tablet, Action::Rename { label: [3; 32] });
        assert_eq!(apply(Some(&st), &late, &[]), Err(LogError::UnknownDevice));
        // The last device cannot be removed on its own.
        let last = owner_signed(
            &st,
            &id,
            &phone,
            Action::RemoveDevice {
                device: phone.public().fingerprint(),
            },
        );
        assert_eq!(apply(Some(&st), &last, &[]), Err(LogError::Invalid));
    }

    #[test]
    fn a_new_phone_joins_with_the_password_when_no_other_device_is_at_hand() {
        let (id, phone, new_phone) = (key(1), key(2), key(3));
        let cred_node = key(40);
        let outside = key(41);
        let nodes = vec![
            node(&cred_node, role::PROJECT),
            node(&outside, role::WITNESS),
        ];
        let (_, st) = create(&id, &phone);
        let entry = next_entry(
            &st,
            st.day,
            Action::AddDevice {
                device: pubk(&new_phone),
            },
        );
        let mut add = SignedEntry {
            sigs: Signatures {
                identity: Some(sign::identity(&id, &entry).unwrap()),
                new_device: Some(sign::new_device(&new_phone, &entry).unwrap()),
                ..Default::default()
            },
            entry,
        };
        // Neither an existing device nor a node: refused.
        assert_eq!(apply(Some(&st), &add, &nodes), Err(LogError::Signature));
        // A node that is not a credential node cannot vouch.
        add.sigs.node = Some(sign::node(&outside, &add.entry).unwrap());
        assert_eq!(
            apply(Some(&st), &add, &nodes),
            Err(LogError::NodeNotAllowed)
        );
        add.sigs.node = Some(sign::node(&cred_node, &add.entry).unwrap());
        // The node alone is not enough: the identity key must sign too.
        let mut no_identity = add.clone();
        no_identity.sigs.identity = None;
        assert_eq!(
            apply(Some(&st), &no_identity, &nodes),
            Err(LogError::Signature)
        );
        let st = apply(Some(&st), &add, &nodes).unwrap();
        assert!(st.has_device(&new_phone.public().fingerprint()));
        assert_eq!(st.devices.len(), 2);
    }

    #[test]
    fn entries_cannot_be_replayed_reordered_or_backdated() {
        let (id, phone) = (key(1), key(2));
        let (_, st) = create(&id, &phone);
        let a = owner_signed(
            &st,
            &id,
            &phone,
            Action::AddPasskey {
                credential: [7; 32],
            },
        );
        let st2 = apply(Some(&st), &a, &[]).unwrap();
        // The same entry again.
        assert_eq!(apply(Some(&st2), &a, &[]), Err(LogError::OutOfOrder));
        // An entry naming the wrong previous one.
        let mut b = owner_signed(
            &st2,
            &id,
            &phone,
            Action::RemovePasskey {
                credential: [7; 32],
            },
        );
        b.entry.prev = [9; 32];
        assert_eq!(apply(Some(&st2), &b, &[]), Err(LogError::OutOfOrder));
        // A day before the last one.
        let mut entry = next_entry(
            &st2,
            st2.day - 1,
            Action::RemovePasskey {
                credential: [7; 32],
            },
        );
        entry.day = st2.day - 1;
        let c = SignedEntry {
            sigs: Signatures {
                identity: Some(sign::identity(&id, &entry).unwrap()),
                device: Some(sign::device(&phone, &entry).unwrap()),
                ..Default::default()
            },
            entry,
        };
        assert_eq!(apply(Some(&st2), &c, &[]), Err(LogError::OutOfOrder));
        // A signature over other bytes.
        let mut d = owner_signed(
            &st2,
            &id,
            &phone,
            Action::RemovePasskey {
                credential: [7; 32],
            },
        );
        d.entry.action = Action::AddPasskey {
            credential: [8; 32],
        };
        assert_eq!(apply(Some(&st2), &d, &[]), Err(LogError::Signature));
    }

    #[test]
    fn a_thief_with_the_unlocked_phone_loses_to_the_owners_reset() {
        let (id, phone, laptop_tab) = (key(1), key(2), key(3));
        let cred_node = key(40);
        let nodes = vec![node(&cred_node, role::PROJECT | role::WITNESS)];
        let (_, st) = create(&id, &phone);
        let mut add = owner_signed(
            &st,
            &id,
            &phone,
            Action::AddDevice {
                device: pubk(&laptop_tab),
            },
        );
        add.sigs.new_device = Some(sign::new_device(&laptop_tab, &add.entry).unwrap());
        let st = apply(Some(&st), &add, &nodes).unwrap();

        // The thief has the phone: identity and phone keys. They remove the owner's tablet
        // and rotate the identity to one only they hold.
        let rm = owner_signed(
            &st,
            &id,
            &phone,
            Action::RemoveDevice {
                device: laptop_tab.public().fingerprint(),
            },
        );
        let st = apply(Some(&st), &rm, &nodes).unwrap();
        let thief_id = key(66);
        let mut rot = owner_signed(
            &st,
            &id,
            &phone,
            Action::RotateIdentity {
                identity: pubk(&thief_id),
            },
        );
        rot.sigs.new_identity = Some(sign::new_identity(&thief_id, &rot.entry).unwrap());
        let st = apply(Some(&st), &rot, &nodes).unwrap();

        // The thief cannot change the password without a credential node.
        let mut sc = owner_signed(
            &st,
            &thief_id,
            &phone,
            Action::SetCredential { generation: 1 },
        );
        assert_eq!(apply(Some(&st), &sc, &nodes), Err(LogError::Signature));
        // Nor with a node that is not a project node.
        let outside = key(41);
        let mixed = vec![
            nodes[0].clone(),
            node(&outside, role::WITNESS | role::PUBLIC),
        ];
        sc.sigs.node = Some(sign::node(&outside, &sc.entry).unwrap());
        assert_eq!(apply(Some(&st), &sc, &mixed), Err(LogError::NodeNotAllowed));

        // The owner signs in with their password on a new phone; the credential node co-signs
        // the reset. No old key is involved.
        let (new_id, new_phone) = (key(10), key(11));
        let entry = next_entry(
            &st,
            st.day,
            Action::Reset {
                identity: pubk(&new_id),
                device: pubk(&new_phone),
                generation: 1,
            },
        );
        let reset = SignedEntry {
            sigs: Signatures {
                new_identity: Some(sign::new_identity(&new_id, &entry).unwrap()),
                new_device: Some(sign::new_device(&new_phone, &entry).unwrap()),
                node: Some(sign::node(&cred_node, &entry).unwrap()),
                ..Default::default()
            },
            entry,
        };
        let st = apply(Some(&st), &reset, &nodes).unwrap();
        assert_eq!(
            st.devices,
            vec![(new_phone.public().fingerprint(), pubk(&new_phone))]
        );
        assert_eq!(st.generation, 1);

        // The thief's keys are dead.
        let try_again = owner_signed(&st, &thief_id, &phone, Action::Rename { label: [5; 32] });
        assert!(apply(Some(&st), &try_again, &nodes).is_err());
        // A second reset must move the generation on again; an old one cannot be replayed.
        let replay_entry = next_entry(
            &st,
            st.day,
            Action::Reset {
                identity: pubk(&new_id),
                device: pubk(&new_phone),
                generation: 1,
            },
        );
        let replay = SignedEntry {
            sigs: Signatures {
                new_identity: Some(sign::new_identity(&new_id, &replay_entry).unwrap()),
                new_device: Some(sign::new_device(&new_phone, &replay_entry).unwrap()),
                node: Some(sign::node(&cred_node, &replay_entry).unwrap()),
                ..Default::default()
            },
            entry: replay_entry,
        };
        assert_eq!(apply(Some(&st), &replay, &nodes), Err(LogError::Generation));
    }

    #[test]
    fn a_deleted_account_takes_no_more_entries_and_only_moderation_nodes_delete_on_request() {
        let (id, phone) = (key(1), key(2));
        let project_only = key(42);
        let moderation = key(43);
        let nodes = vec![
            node(&project_only, role::PROJECT),
            node(&moderation, role::PROJECT | role::MODERATION),
        ];
        let (_, st) = create(&id, &phone);
        let entry = next_entry(&st, st.day, Action::Delete);
        let mut del = SignedEntry {
            sigs: Signatures {
                node: Some(sign::node(&project_only, &entry).unwrap()),
                ..Default::default()
            },
            entry,
        };
        assert_eq!(
            apply(Some(&st), &del, &nodes),
            Err(LogError::NodeNotAllowed)
        );
        del.sigs.node = Some(sign::node(&moderation, &del.entry).unwrap());
        let st = apply(Some(&st), &del, &nodes).unwrap();
        assert!(st.deleted && st.devices.is_empty());
        let after = owner_signed(&st, &id, &phone, Action::Rename { label: [9; 32] });
        assert_eq!(apply(Some(&st), &after, &nodes), Err(LogError::Deleted));
    }

    #[test]
    fn entries_round_trip_and_chain_by_leaf_hash() {
        let (id, phone) = (key(1), key(2));
        let (e, st) = create(&id, &phone);
        let back = SignedEntry::decode(&e.encode().unwrap()).unwrap();
        assert_eq!(back, e);
        assert_eq!(st.last, leaf_hash(&e.encode().unwrap()));
    }
}
