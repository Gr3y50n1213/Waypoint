//! The **signed node list**: which nodes make up the collective (docs/design-collective.md,
//! section 8). Phones and nodes trust a node only if this list names it.
//!
//! Three layers of keys, so the key that matters most is never online:
//! 1. The **root key** is kept offline. Its public half is built into the app. It only signs
//!    approval keys and revocations, by hand.
//! 2. An **approval key** is short-lived (at most 90 days). It signs node lists. A stolen one
//!    stops working when it expires, or sooner when the root revokes it.
//! 3. Each **node** signs its own record (its key, address, operator, region, network, what it
//!    offers and which roles it may take), so the list cannot put words in a node's mouth.
//!
//! A list has a version and expires after a few days. Phones refuse an expired list, a list
//! older than one they have seen, and a list signed by a revoked or expired approval key. They
//! keep every revocation they have ever seen, so a stolen approval key cannot hide its own
//! revocation by leaving it out of a list it signs.
//!
//! The signed bytes are the postcard encoding of each part, which is fixed for given values.
//! Signatures are the hybrid ones of `identity`.

use crate::identity::{Identity, IdentityError, PublicIdentity, FINGERPRINT_LEN};
use serde::{Deserialize, Serialize};

pub const APPROVAL_LABEL: &[u8] = b"waypoint node approval key v1";
pub const REVOCATION_LABEL: &[u8] = b"waypoint node revocations v1";
pub const RECORD_LABEL: &[u8] = b"waypoint node record v1";
pub const LIST_LABEL: &[u8] = b"waypoint node list v1";

const DAY_MS: u64 = 24 * 60 * 60 * 1000;
/// The longest an approval key may be valid.
pub const MAX_APPROVAL_MS: u64 = 90 * DAY_MS;
/// The longest a node list may be valid.
pub const MAX_LIST_MS: u64 = 4 * DAY_MS;
/// How far ahead of the checker's clock a list's issue time may be.
pub const MAX_CLOCK_SKEW_MS: u64 = 5 * 60_000;
/// The protocol versions this build speaks.
pub const PROTOCOLS: std::ops::RangeInclusive<u32> = 1..=1;

/// What a node may do. A node takes only the roles both its own record and the approval give.
pub mod role {
    /// Run by the project: may hold private data (sealed) in the launch cluster.
    pub const PROJECT: u8 = 1;
    /// May hold email addresses and revealed reports.
    pub const MODERATION: u8 = 2;
    /// May act as cluster primary and ledger sequencer (holds the name-label key).
    pub const SEQUENCER: u8 = 4;
    /// Countersigns ledger heads.
    pub const WITNESS: u8 = 8;
    /// Holds and serves public data.
    pub const PUBLIC: u8 = 16;
    pub const ALL: u8 = PROJECT | MODERATION | SEQUENCER | WITNESS | PUBLIC;
}

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum NodesError {
    #[error("signature: {0}")]
    Signature(#[from] IdentityError),
    #[error("could not encode or decode")]
    Encoding,
    #[error("the approval key is expired, not yet valid, or valid for too long")]
    ApprovalTime,
    #[error("the approval key was revoked")]
    Revoked,
    #[error("the list is expired, from the future, or valid for too long")]
    ListTime,
    #[error("the list is older than one already seen")]
    Rollback,
    #[error("a node record is not signed by its node")]
    BadRecord,
    #[error("a node appears twice")]
    Duplicate,
    #[error("a node speaks no protocol this app knows")]
    Protocol,
    #[error("only the project's own nodes may take that role")]
    Role,
}

fn encode<T: Serialize>(v: &T) -> Result<Vec<u8>, NodesError> {
    postcard::to_stdvec(v).map_err(|_| NodesError::Encoding)
}

/// An approval key, as the root signs it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Approval {
    pub serial: u64,
    pub public: Vec<u8>,
    pub not_before_ms: u64,
    pub expires_ms: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SignedApproval {
    pub approval: Approval,
    pub root_sig: Vec<u8>,
}

/// Every approval key the root has revoked, as one growing set.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Revocations {
    pub issued_ms: u64,
    pub serials: Vec<u64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SignedRevocations {
    pub revocations: Revocations,
    pub root_sig: Vec<u8>,
}

/// What a node says about itself.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct NodeRecord {
    /// The node's public identity (`PublicIdentity` bytes).
    pub public: Vec<u8>,
    /// Its HTTPS address, such as `https://node1.example.org`.
    pub address: String,
    /// Who runs it, as vetted by hand.
    pub operator: String,
    /// A broad region, such as `eu-central`.
    pub region: String,
    /// The network it is on (its AS number), so copies avoid sharing one network.
    pub network: String,
    pub disk_gb: u32,
    pub bandwidth_mbps: u32,
    pub protocol: u32,
    /// The roles the node asks for (`role::*`).
    pub roles: u8,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SignedRecord {
    pub record: NodeRecord,
    pub node_sig: Vec<u8>,
}

/// One entry in the list: the node's own record, and the roles the approval grants it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ListedNode {
    pub signed: SignedRecord,
    pub granted: u8,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ListBody {
    pub version: u64,
    pub issued_ms: u64,
    pub expires_ms: u64,
    pub nodes: Vec<ListedNode>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct NodeList {
    pub body: ListBody,
    pub approval: SignedApproval,
    pub revocations: SignedRevocations,
    pub approval_sig: Vec<u8>,
}

/// A node the checks passed for, with the roles it may take (what it asked for and was granted).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TrustedNode {
    pub public: PublicIdentity,
    pub fingerprint: [u8; FINGERPRINT_LEN],
    pub record: NodeRecord,
    pub roles: u8,
}

impl TrustedNode {
    pub fn can(&self, r: u8) -> bool {
        self.roles & r == r
    }
}

/// The node list while there is one node and no signed list yet (before the offline root key
/// exists): that node, with every role. The server uses it for itself; the phone uses it for the
/// node key it pinned on first use.
pub fn standalone(public: PublicIdentity, address: &str) -> TrustedNode {
    let roles = role::ALL;
    TrustedNode {
        fingerprint: public.fingerprint(),
        record: NodeRecord {
            public: public.as_bytes().to_vec(),
            address: address.to_string(),
            operator: "project".into(),
            region: String::new(),
            network: String::new(),
            disk_gb: 0,
            bandwidth_mbps: 0,
            protocol: 1,
            roles,
        },
        public,
        roles,
    }
}

pub fn sign_approval(root: &Identity, approval: Approval) -> Result<SignedApproval, NodesError> {
    let root_sig = root.sign(APPROVAL_LABEL, &encode(&approval)?)?;
    Ok(SignedApproval { approval, root_sig })
}

pub fn sign_revocations(
    root: &Identity,
    revocations: Revocations,
) -> Result<SignedRevocations, NodesError> {
    let root_sig = root.sign(REVOCATION_LABEL, &encode(&revocations)?)?;
    Ok(SignedRevocations {
        revocations,
        root_sig,
    })
}

pub fn sign_record(node: &Identity, record: NodeRecord) -> Result<SignedRecord, NodesError> {
    let node_sig = node.sign(RECORD_LABEL, &encode(&record)?)?;
    Ok(SignedRecord { record, node_sig })
}

pub fn sign_list(
    approval_key: &Identity,
    approval: SignedApproval,
    revocations: SignedRevocations,
    body: ListBody,
) -> Result<NodeList, NodesError> {
    let approval_sig =
        approval_key.sign(LIST_LABEL, &list_message(&body, &approval, &revocations)?)?;
    Ok(NodeList {
        body,
        approval,
        revocations,
        approval_sig,
    })
}

fn list_message(
    body: &ListBody,
    approval: &SignedApproval,
    revocations: &SignedRevocations,
) -> Result<Vec<u8>, NodesError> {
    // The list signature covers the approval and revocations it travels with, so they cannot
    // be swapped for others.
    let mut m = encode(body)?;
    m.extend_from_slice(&encode(&approval.approval)?);
    m.extend_from_slice(&encode(&revocations.revocations)?);
    Ok(m)
}

/// What a phone or node remembers between lists.
#[derive(Clone, Debug, Default)]
pub struct Seen {
    /// The highest list version accepted.
    pub version: u64,
    /// Every revoked approval serial seen, in any list.
    pub revoked: Vec<u64>,
}

/// Checks a list against the root key the app pins, the time, and what was seen before. On
/// success returns the trusted nodes and updates `seen`.
pub fn verify_list(
    list: &NodeList,
    root: &PublicIdentity,
    now_ms: u64,
    seen: &mut Seen,
) -> Result<Vec<TrustedNode>, NodesError> {
    // Revocations first, so even a list that fails teaches us about them.
    let rev = &list.revocations;
    root.verify(REVOCATION_LABEL, &encode(&rev.revocations)?, &rev.root_sig)?;
    let mut revoked = seen.revoked.clone();
    for s in &rev.revocations.serials {
        if !revoked.contains(s) {
            revoked.push(*s);
        }
    }
    seen.revoked = revoked;

    let a = &list.approval;
    root.verify(APPROVAL_LABEL, &encode(&a.approval)?, &a.root_sig)?;
    if seen.revoked.contains(&a.approval.serial) {
        return Err(NodesError::Revoked);
    }
    let ap = &a.approval;
    if ap.expires_ms <= ap.not_before_ms
        || ap.expires_ms - ap.not_before_ms > MAX_APPROVAL_MS
        || now_ms < ap.not_before_ms
        || now_ms >= ap.expires_ms
    {
        return Err(NodesError::ApprovalTime);
    }
    let approval_key = PublicIdentity::from_bytes(&ap.public)?;
    approval_key.verify(
        LIST_LABEL,
        &list_message(&list.body, &list.approval, &list.revocations)?,
        &list.approval_sig,
    )?;

    let b = &list.body;
    if b.expires_ms <= b.issued_ms
        || b.expires_ms - b.issued_ms > MAX_LIST_MS
        || b.issued_ms < ap.not_before_ms
        || b.issued_ms >= ap.expires_ms
        || b.issued_ms > now_ms.saturating_add(MAX_CLOCK_SKEW_MS)
        || now_ms >= b.expires_ms
    {
        return Err(NodesError::ListTime);
    }
    if b.version < seen.version {
        return Err(NodesError::Rollback);
    }

    let mut out: Vec<TrustedNode> = Vec::with_capacity(b.nodes.len());
    for n in &b.nodes {
        let r = &n.signed.record;
        let public = PublicIdentity::from_bytes(&r.public).map_err(|_| NodesError::BadRecord)?;
        public
            .verify(RECORD_LABEL, &encode(r)?, &n.signed.node_sig)
            .map_err(|_| NodesError::BadRecord)?;
        if !PROTOCOLS.contains(&r.protocol) {
            return Err(NodesError::Protocol);
        }
        let fingerprint = public.fingerprint();
        if out
            .iter()
            .any(|t| t.fingerprint == fingerprint || t.record.address == r.address)
        {
            return Err(NodesError::Duplicate);
        }
        let roles = r.roles & n.granted & role::ALL;
        // Private data, moderation data and the name-label key stay with the project's nodes.
        let project_only = role::MODERATION | role::SEQUENCER;
        if roles & project_only != 0 && roles & role::PROJECT == 0 {
            return Err(NodesError::Role);
        }
        out.push(TrustedNode {
            public,
            fingerprint,
            record: r.clone(),
            roles,
        });
    }
    seen.version = b.version;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000_000;

    struct World {
        root: Identity,
        approver: Identity,
        nodes: Vec<Identity>,
    }

    fn world() -> World {
        World {
            root: Identity::from_seed(&[1; 32]),
            approver: Identity::from_seed(&[2; 32]),
            nodes: (10..13u8).map(|b| Identity::from_seed(&[b; 32])).collect(),
        }
    }

    fn record(n: &Identity, i: usize, roles: u8) -> NodeRecord {
        NodeRecord {
            public: n.public().as_bytes().to_vec(),
            address: format!("https://node{i}.example.org"),
            operator: format!("operator {i}"),
            region: "eu-central".into(),
            network: format!("AS{}", 64500 + i),
            disk_gb: 80,
            bandwidth_mbps: 100,
            protocol: 1,
            roles,
        }
    }

    fn approval(w: &World, serial: u64) -> SignedApproval {
        sign_approval(
            &w.root,
            Approval {
                serial,
                public: w.approver.public().as_bytes().to_vec(),
                not_before_ms: NOW - DAY_MS,
                expires_ms: NOW + 30 * DAY_MS,
            },
        )
        .unwrap()
    }

    fn revs(w: &World, serials: Vec<u64>) -> SignedRevocations {
        sign_revocations(
            &w.root,
            Revocations {
                issued_ms: NOW - DAY_MS,
                serials,
            },
        )
        .unwrap()
    }

    fn list(w: &World, version: u64, nodes: Vec<ListedNode>) -> NodeList {
        sign_list(
            &w.approver,
            approval(w, 7),
            revs(w, vec![]),
            ListBody {
                version,
                issued_ms: NOW,
                expires_ms: NOW + 3 * DAY_MS,
                nodes,
            },
        )
        .unwrap()
    }

    fn listed(w: &World, i: usize, asks: u8, granted: u8) -> ListedNode {
        ListedNode {
            signed: sign_record(&w.nodes[i], record(&w.nodes[i], i, asks)).unwrap(),
            granted,
        }
    }

    #[test]
    fn a_good_list_gives_each_node_only_the_roles_it_asked_for_and_was_granted() {
        let w = world();
        let l = list(
            &w,
            3,
            vec![
                listed(&w, 0, role::ALL, role::ALL),
                listed(&w, 1, role::WITNESS | role::PUBLIC, role::WITNESS),
            ],
        );
        let mut seen = Seen::default();
        let t = verify_list(&l, &w.root.public(), NOW, &mut seen).unwrap();
        assert!(t[0].can(role::PROJECT | role::SEQUENCER));
        assert!(t[1].can(role::WITNESS));
        assert!(!t[1].can(role::PUBLIC));
        assert_eq!(seen.version, 3);
    }

    #[test]
    fn an_old_expired_or_future_list_is_refused() {
        let w = world();
        let l = list(&w, 3, vec![listed(&w, 0, role::PUBLIC, role::PUBLIC)]);
        let mut seen = Seen {
            version: 4,
            revoked: vec![],
        };
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Rollback)
        );
        let mut seen = Seen::default();
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW + 3 * DAY_MS, &mut seen),
            Err(NodesError::ListTime)
        );
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW - MAX_CLOCK_SKEW_MS - 1, &mut seen),
            Err(NodesError::ListTime)
        );
        let long = sign_list(
            &w.approver,
            approval(&w, 7),
            revs(&w, vec![]),
            ListBody {
                version: 5,
                issued_ms: NOW,
                expires_ms: NOW + MAX_LIST_MS + 1,
                nodes: vec![],
            },
        )
        .unwrap();
        assert_eq!(
            verify_list(&long, &w.root.public(), NOW, &mut seen),
            Err(NodesError::ListTime)
        );
    }

    #[test]
    fn a_revoked_expired_or_unrooted_approval_key_cannot_sign_a_list() {
        let w = world();
        let mut seen = Seen::default();
        // Revoked in this list.
        let l = sign_list(
            &w.approver,
            approval(&w, 7),
            revs(&w, vec![7]),
            ListBody {
                version: 1,
                issued_ms: NOW,
                expires_ms: NOW + DAY_MS,
                nodes: vec![],
            },
        )
        .unwrap();
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Revoked)
        );
        // Remembered: a later list that leaves the revocation out is still refused.
        let l = list(&w, 2, vec![]);
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Revoked)
        );

        // Expired.
        let mut seen = Seen::default();
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW + 30 * DAY_MS, &mut seen),
            Err(NodesError::ApprovalTime)
        );
        // Valid for too long.
        let long = sign_approval(
            &w.root,
            Approval {
                serial: 8,
                public: w.approver.public().as_bytes().to_vec(),
                not_before_ms: NOW - DAY_MS,
                expires_ms: NOW - DAY_MS + MAX_APPROVAL_MS + 1,
            },
        )
        .unwrap();
        let l = sign_list(
            &w.approver,
            long,
            revs(&w, vec![]),
            ListBody {
                version: 1,
                issued_ms: NOW,
                expires_ms: NOW + DAY_MS,
                nodes: vec![],
            },
        )
        .unwrap();
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::ApprovalTime)
        );

        // An approval signed by some other key than the pinned root.
        let fake_root = Identity::from_seed(&[66; 32]);
        let l = sign_list(
            &w.approver,
            sign_approval(
                &fake_root,
                Approval {
                    serial: 9,
                    public: w.approver.public().as_bytes().to_vec(),
                    not_before_ms: NOW - DAY_MS,
                    expires_ms: NOW + DAY_MS,
                },
            )
            .unwrap(),
            revs(&w, vec![]),
            ListBody {
                version: 1,
                issued_ms: NOW,
                expires_ms: NOW + DAY_MS,
                nodes: vec![],
            },
        )
        .unwrap();
        assert!(matches!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Signature(_))
        ));
    }

    #[test]
    fn a_changed_list_or_record_is_refused() {
        let w = world();
        let mut seen = Seen::default();
        // The list body changed after signing.
        let mut l = list(&w, 1, vec![listed(&w, 0, role::PUBLIC, role::PUBLIC)]);
        l.body.nodes[0].granted = role::ALL;
        assert!(verify_list(&l, &w.root.public(), NOW, &mut seen).is_err());
        // A record changed after the node signed it (the list re-signed around it).
        let mut n = listed(&w, 0, role::PUBLIC, role::PUBLIC);
        n.signed.record.address = "https://evil.example.org".into();
        let l = list(&w, 1, vec![n]);
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::BadRecord)
        );
        // The same node twice.
        let l = list(
            &w,
            1,
            vec![
                listed(&w, 0, role::PUBLIC, role::PUBLIC),
                listed(&w, 0, role::PUBLIC, role::PUBLIC),
            ],
        );
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Duplicate)
        );
    }

    #[test]
    fn an_outside_node_can_never_hold_moderation_data_or_the_name_key() {
        let w = world();
        let mut seen = Seen::default();
        let l = list(
            &w,
            1,
            vec![listed(
                &w,
                0,
                role::SEQUENCER | role::WITNESS,
                role::SEQUENCER | role::WITNESS,
            )],
        );
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Role)
        );
        let l = list(
            &w,
            1,
            vec![listed(&w, 1, role::MODERATION, role::MODERATION)],
        );
        assert_eq!(
            verify_list(&l, &w.root.public(), NOW, &mut seen),
            Err(NodesError::Role)
        );
    }
}
