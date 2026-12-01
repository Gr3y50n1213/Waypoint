//! The **ledger**: an append-only Merkle log of signed account events (docs/design-collective.md,
//! section 4). This module is the log itself, without knowing what the entries say:
//!
//! - **Hashing** follows RFC 9162 (Certificate Transparency v2): a leaf is
//!   `SHA-256(0x00 || entry)`, an inner node `SHA-256(0x01 || left || right)`, so a leaf can never
//!   be passed off as a node.
//! - **Proofs:** an *inclusion proof* shows an entry is in the log at a given size; a
//!   *consistency proof* shows a larger log only added to a smaller one, never changed it.
//!   Both are checked exactly as RFC 9162 sections 2.1.3.2 and 2.1.4.2 say.
//! - **Heads:** the sequencer signs each head (size, root, time). A head counts only with
//!   countersignatures from a majority of the fixed witness set.
//! - **Witnesses** remember the last head they signed and refuse a head that is smaller, that
//!   has the same size but another root (two histories), that does not extend the old one, or
//!   whose time goes back. So a sequencer cannot show two histories without a witness noticing.
//!
//! Head times are to the millisecond because freshness needs them (a node without a fresh head
//! refuses device sign-ins); they say nothing about any person. Entry times are kept to the day
//! by the entries themselves.
//!
//! Signatures are the hybrid Ed25519 + ML-DSA-65 ones of `identity`. No new primitives.
//!
//! `Log` keeps every leaf hash in memory and recomputes subtrees for each proof. That is fine for
//! the launch cluster (a million entries hash in well under a second); a stored-subtree index
//! can replace it later without changing any format.

use crate::identity::{Identity, IdentityError, PublicIdentity, FINGERPRINT_LEN};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub type Hash = [u8; 32];

pub const HEAD_LABEL: &[u8] = b"waypoint ledger head v1";
pub const COSIGN_LABEL: &[u8] = b"waypoint ledger witness v1";
/// How far ahead of a witness's own clock a head's time may be.
pub const MAX_CLOCK_SKEW_MS: u64 = 60_000;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum LedgerError {
    #[error("the proof does not hold")]
    BadProof,
    #[error("the head is older than one already seen")]
    Rollback,
    #[error("two different heads of the same size: the log shows two histories")]
    Equivocation,
    #[error("the head's time goes back or is too far ahead")]
    BadTime,
    #[error("the head is for another log")]
    WrongLog,
    #[error("not enough valid witness signatures")]
    NoQuorum,
    #[error("signature: {0}")]
    Signature(#[from] IdentityError),
}

fn leaf_prefixed(data: &[u8]) -> Hash {
    let mut h = Sha256::new();
    h.update([0u8]);
    h.update(data);
    h.finalize().into()
}

fn node(left: &Hash, right: &Hash) -> Hash {
    let mut h = Sha256::new();
    h.update([1u8]);
    h.update(left);
    h.update(right);
    h.finalize().into()
}

/// The hash of an entry as a leaf of the log.
pub fn leaf_hash(entry: &[u8]) -> Hash {
    leaf_prefixed(entry)
}

/// The root of an empty log.
pub fn empty_root() -> Hash {
    Sha256::digest([]).into()
}

/// The largest power of two smaller than `n` (n >= 2).
fn split(n: usize) -> usize {
    debug_assert!(n >= 2);
    let mut k = 1;
    while k << 1 < n {
        k <<= 1;
    }
    k
}

fn mth(leaves: &[Hash]) -> Hash {
    match leaves.len() {
        0 => empty_root(),
        1 => leaves[0],
        n => {
            let k = split(n);
            node(&mth(&leaves[..k]), &mth(&leaves[k..]))
        }
    }
}

fn path(m: usize, leaves: &[Hash], out: &mut Vec<Hash>) {
    let n = leaves.len();
    if n <= 1 {
        return;
    }
    let k = split(n);
    if m < k {
        path(m, &leaves[..k], out);
        out.push(mth(&leaves[k..]));
    } else {
        path(m - k, &leaves[k..], out);
        out.push(mth(&leaves[..k]));
    }
}

fn subproof(m: usize, leaves: &[Hash], whole: bool, out: &mut Vec<Hash>) {
    let n = leaves.len();
    if m == n {
        if !whole {
            out.push(mth(leaves));
        }
        return;
    }
    let k = split(n);
    if m <= k {
        subproof(m, &leaves[..k], whole, out);
        out.push(mth(&leaves[k..]));
    } else {
        subproof(m - k, &leaves[k..], false, out);
        out.push(mth(&leaves[..k]));
    }
}

/// The sequencer's copy of the log.
#[derive(Default, Clone)]
pub struct Log {
    leaves: Vec<Hash>,
}

impl Log {
    pub fn new() -> Self {
        Self::default()
    }

    /// A log rebuilt from its stored leaf hashes, in order.
    pub fn from_leaves(leaves: Vec<Hash>) -> Self {
        Self { leaves }
    }

    /// Adds an entry by its leaf hash (as stored) and returns its index.
    pub fn push_leaf(&mut self, leaf: Hash) -> u64 {
        self.leaves.push(leaf);
        (self.leaves.len() - 1) as u64
    }

    /// Adds an entry and returns its index.
    pub fn append(&mut self, entry: &[u8]) -> u64 {
        self.leaves.push(leaf_hash(entry));
        (self.leaves.len() - 1) as u64
    }

    pub fn size(&self) -> u64 {
        self.leaves.len() as u64
    }

    /// The root when the log had `size` entries.
    pub fn root_at(&self, size: u64) -> Option<Hash> {
        let s = usize::try_from(size).ok()?;
        (s <= self.leaves.len()).then(|| mth(&self.leaves[..s]))
    }

    pub fn root(&self) -> Hash {
        mth(&self.leaves)
    }

    /// Proof that entry `index` is in the log at `size`.
    pub fn inclusion_proof(&self, index: u64, size: u64) -> Option<Vec<Hash>> {
        let (i, s) = (usize::try_from(index).ok()?, usize::try_from(size).ok()?);
        if i >= s || s > self.leaves.len() {
            return None;
        }
        let mut out = Vec::new();
        path(i, &self.leaves[..s], &mut out);
        Some(out)
    }

    /// Proof that the log at `new` only added to the log at `old`.
    pub fn consistency_proof(&self, old: u64, new: u64) -> Option<Vec<Hash>> {
        let (m, n) = (usize::try_from(old).ok()?, usize::try_from(new).ok()?);
        if m > n || n > self.leaves.len() {
            return None;
        }
        let mut out = Vec::new();
        if m > 0 && m < n {
            subproof(m, &self.leaves[..n], true, &mut out);
        }
        Some(out)
    }
}

/// RFC 9162 section 2.1.3.2.
pub fn verify_inclusion(
    leaf: &Hash,
    index: u64,
    size: u64,
    proof: &[Hash],
    root: &Hash,
) -> Result<(), LedgerError> {
    if index >= size {
        return Err(LedgerError::BadProof);
    }
    let (mut f, mut s) = (index, size - 1);
    let mut r = *leaf;
    for p in proof {
        if s == 0 {
            return Err(LedgerError::BadProof);
        }
        if f & 1 == 1 || f == s {
            r = node(p, &r);
            if f & 1 == 0 {
                while f & 1 == 0 && f != 0 {
                    f >>= 1;
                    s >>= 1;
                }
            }
        } else {
            r = node(&r, p);
        }
        f >>= 1;
        s >>= 1;
    }
    if s == 0 && r == *root {
        Ok(())
    } else {
        Err(LedgerError::BadProof)
    }
}

/// RFC 9162 section 2.1.4.2, plus the two trivial cases it leaves to the caller: an empty old
/// log is consistent with anything, and equal sizes need equal roots and no proof.
pub fn verify_consistency(
    old_size: u64,
    new_size: u64,
    old_root: &Hash,
    new_root: &Hash,
    proof: &[Hash],
) -> Result<(), LedgerError> {
    if old_size > new_size {
        return Err(LedgerError::BadProof);
    }
    if old_size == 0 {
        return if proof.is_empty() {
            Ok(())
        } else {
            Err(LedgerError::BadProof)
        };
    }
    if old_size == new_size {
        return if proof.is_empty() && old_root == new_root {
            Ok(())
        } else {
            Err(LedgerError::BadProof)
        };
    }
    if proof.is_empty() {
        return Err(LedgerError::BadProof);
    }
    let mut path: Vec<Hash> = Vec::with_capacity(proof.len() + 1);
    if old_size.is_power_of_two() {
        path.push(*old_root);
    }
    path.extend_from_slice(proof);
    let (mut f, mut s) = (old_size - 1, new_size - 1);
    while f & 1 == 1 {
        f >>= 1;
        s >>= 1;
    }
    let (mut fr, mut sr) = (path[0], path[0]);
    for c in &path[1..] {
        if s == 0 {
            return Err(LedgerError::BadProof);
        }
        if f & 1 == 1 || f == s {
            fr = node(c, &fr);
            sr = node(c, &sr);
            if f & 1 == 0 {
                while f & 1 == 0 && f != 0 {
                    f >>= 1;
                    s >>= 1;
                }
            }
        } else {
            sr = node(&sr, c);
        }
        f >>= 1;
        s >>= 1;
    }
    if fr == *old_root && sr == *new_root && s == 0 {
        Ok(())
    } else {
        Err(LedgerError::BadProof)
    }
}

/// A point in the log's history: how many entries, their root, and when the sequencer made it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Head {
    /// Which log: the fingerprint of the key that started it.
    pub log: [u8; FINGERPRINT_LEN],
    pub size: u64,
    pub root: Hash,
    pub time_ms: u64,
}

impl Head {
    /// The exact bytes signed by the sequencer and the witnesses.
    pub fn message(&self) -> Vec<u8> {
        let mut m = Vec::with_capacity(32 + 8 + 32 + 8);
        m.extend_from_slice(&self.log);
        m.extend_from_slice(&self.size.to_be_bytes());
        m.extend_from_slice(&self.root);
        m.extend_from_slice(&self.time_ms.to_be_bytes());
        m
    }

    /// Whether the head is recent enough to trust for sign-ins.
    pub fn is_fresh(&self, now_ms: u64, max_age_ms: u64) -> bool {
        self.time_ms <= now_ms.saturating_add(MAX_CLOCK_SKEW_MS)
            && now_ms.saturating_sub(self.time_ms) <= max_age_ms
    }
}

/// A head with the sequencer's signature and the witnesses' countersignatures.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SignedHead {
    pub head: Head,
    pub sequencer_sig: Vec<u8>,
    /// (witness fingerprint, signature)
    pub cosigs: Vec<([u8; FINGERPRINT_LEN], Vec<u8>)>,
}

pub fn sign_head(sequencer: &Identity, head: Head) -> Result<SignedHead, LedgerError> {
    Ok(SignedHead {
        head,
        sequencer_sig: sequencer.sign(HEAD_LABEL, &head.message())?,
        cosigs: Vec::new(),
    })
}

/// A majority of `n` witnesses.
pub fn majority(n: usize) -> usize {
    n / 2 + 1
}

/// Checks the sequencer's signature and that a majority of `witnesses` countersigned.
/// Signatures from keys outside the set, and repeats, do not count.
pub fn verify_head(
    signed: &SignedHead,
    sequencer: &PublicIdentity,
    witnesses: &[PublicIdentity],
) -> Result<(), LedgerError> {
    let m = signed.head.message();
    sequencer.verify(HEAD_LABEL, &m, &signed.sequencer_sig)?;
    let mut counted: Vec<[u8; FINGERPRINT_LEN]> = Vec::new();
    for (fp, sig) in &signed.cosigs {
        if counted.contains(fp) {
            continue;
        }
        let Some(w) = witnesses.iter().find(|w| w.fingerprint() == *fp) else {
            continue;
        };
        if w.verify(COSIGN_LABEL, &m, sig).is_ok() {
            counted.push(*fp);
        }
    }
    if counted.len() >= majority(witnesses.len()) {
        Ok(())
    } else {
        Err(LedgerError::NoQuorum)
    }
}

/// Whether `new` only extends `old` (what phones and nodes check when they pass heads around).
pub fn check_extends(old: &Head, new: &Head, proof: &[Hash]) -> Result<(), LedgerError> {
    if old.log != new.log {
        return Err(LedgerError::WrongLog);
    }
    if new.size < old.size {
        return Err(LedgerError::Rollback);
    }
    if new.size == old.size && new.root != old.root {
        return Err(LedgerError::Equivocation);
    }
    if new.time_ms < old.time_ms {
        return Err(LedgerError::BadTime);
    }
    verify_consistency(old.size, new.size, &old.root, &new.root, proof)
}

/// A witness: remembers the last head it signed, and signs only heads that extend it.
pub struct Witness {
    key: Identity,
    last: Option<Head>,
}

impl Witness {
    /// `last` is the head this witness signed most recently, from its own storage.
    pub fn new(key: Identity, last: Option<Head>) -> Self {
        Self { key, last }
    }

    pub fn last(&self) -> Option<&Head> {
        self.last.as_ref()
    }

    /// Countersigns `signed` if the sequencer signed it, it extends the last head this witness
    /// signed (by `proof`), and its time is sane. The caller stores the new last head before
    /// handing out the signature.
    pub fn cosign(
        &mut self,
        signed: &SignedHead,
        sequencer: &PublicIdentity,
        proof: &[Hash],
        now_ms: u64,
    ) -> Result<Vec<u8>, LedgerError> {
        let head = &signed.head;
        let m = head.message();
        sequencer.verify(HEAD_LABEL, &m, &signed.sequencer_sig)?;
        if head.time_ms > now_ms.saturating_add(MAX_CLOCK_SKEW_MS) {
            return Err(LedgerError::BadTime);
        }
        if let Some(last) = &self.last {
            check_extends(last, head, proof)?;
        }
        let sig = self.key.sign(COSIGN_LABEL, &m)?;
        self.last = Some(*head);
        Ok(sig)
    }

    pub fn fingerprint(&self) -> [u8; FINGERPRINT_LEN] {
        self.key.public().fingerprint()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(h: &Hash) -> String {
        h.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// The leaves of the Certificate Transparency reference tests.
    fn ct_leaves() -> Vec<Vec<u8>> {
        vec![
            vec![],
            vec![0x00],
            vec![0x10],
            vec![0x20, 0x21],
            vec![0x30, 0x31],
            vec![0x40, 0x41, 0x42, 0x43],
            vec![0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57],
            (0x60..=0x6f).collect(),
        ]
    }

    #[test]
    fn roots_match_the_certificate_transparency_reference_values() {
        let expected = [
            "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d",
            "fac54203e7cc696cf0dfcb42c92a1d9dbaf70ad9e621f4bd8d98662f00e3c125",
            "aeb6bcfe274b70a14fb067a5e5578264db0fa9b51af5e0ba159158f329e06e77",
            "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7",
            "4e3bbb1f7b478dcfe71fb631631519a3bca12c9aefca1612bfce4c13a86264d4",
            "76e67dadbcdf1e10e1b74ddc608abd2f98dfb16fbce75277b5232a127f2087ef",
            "ddb89be403809e325750d3d263cd78929c2942b7942a34b77e122c9594a74c8c",
            "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328",
        ];
        let mut log = Log::new();
        assert_eq!(
            hex(&log.root()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        for (leaf, want) in ct_leaves().iter().zip(expected) {
            log.append(leaf);
            assert_eq!(hex(&log.root()), want, "size {}", log.size());
        }
    }

    #[test]
    fn every_inclusion_and_consistency_proof_checks_and_any_change_breaks_it() {
        let mut log = Log::new();
        for i in 0..33u32 {
            log.append(&i.to_be_bytes());
        }
        for n in 1..=log.size() {
            let root = log.root_at(n).unwrap();
            for i in 0..n {
                let leaf = leaf_hash(&(i as u32).to_be_bytes());
                let p = log.inclusion_proof(i, n).unwrap();
                verify_inclusion(&leaf, i, n, &p, &root).unwrap();
                let wrong = leaf_hash(b"not in the log");
                assert!(verify_inclusion(&wrong, i, n, &p, &root).is_err());
            }
            for m in 0..=n {
                let old = log.root_at(m).unwrap();
                let p = log.consistency_proof(m, n).unwrap();
                verify_consistency(m, n, &old, &root, &p).unwrap();
                if m > 0 && m < n {
                    let mut bad = p.clone();
                    bad[0][0] ^= 1;
                    assert!(verify_consistency(m, n, &old, &root, &bad).is_err());
                    assert!(verify_consistency(m, n, &root, &old, &p).is_err());
                }
            }
        }
    }

    #[test]
    fn a_log_that_changed_an_old_entry_cannot_prove_it_only_grew() {
        let mut honest = Log::new();
        let mut forked = Log::new();
        for i in 0..10u32 {
            honest.append(&i.to_be_bytes());
            forked.append(&(if i == 3 { 99 } else { i }).to_be_bytes());
        }
        let old = honest.root_at(6).unwrap();
        for n in 7..=10 {
            let p = forked.consistency_proof(6, n).unwrap();
            assert!(verify_consistency(6, n, &old, &forked.root_at(n).unwrap(), &p).is_err());
        }
    }

    fn seq_and_witnesses() -> (Identity, Vec<Identity>) {
        let seq = Identity::from_seed(&[1; 32]);
        let ws = (2..5u8).map(|b| Identity::from_seed(&[b; 32])).collect();
        (seq, ws)
    }

    fn head(seq: &Identity, log: &Log, time_ms: u64) -> Head {
        Head {
            log: seq.public().fingerprint(),
            size: log.size(),
            root: log.root(),
            time_ms,
        }
    }

    #[test]
    fn a_head_counts_only_with_a_majority_of_the_witnesses() {
        let (seq, ws) = seq_and_witnesses();
        let pubs: Vec<_> = ws.iter().map(|w| w.public()).collect();
        let mut log = Log::new();
        log.append(b"first");
        let mut signed = sign_head(&seq, head(&seq, &log, 1_000)).unwrap();
        let mut witnesses: Vec<Witness> = ws.into_iter().map(|k| Witness::new(k, None)).collect();

        let sig = witnesses[0]
            .cosign(&signed, &seq.public(), &[], 1_000)
            .unwrap();
        signed
            .cosigs
            .push((witnesses[0].fingerprint(), sig.clone()));
        // The same witness twice is still one.
        signed.cosigs.push((witnesses[0].fingerprint(), sig));
        assert_eq!(
            verify_head(&signed, &seq.public(), &pubs),
            Err(LedgerError::NoQuorum)
        );

        // A signature from a key outside the set does not count.
        let outsider = Identity::from_seed(&[9; 32]);
        let o = outsider.sign(COSIGN_LABEL, &signed.head.message()).unwrap();
        signed.cosigs.push((outsider.public().fingerprint(), o));
        assert_eq!(
            verify_head(&signed, &seq.public(), &pubs),
            Err(LedgerError::NoQuorum)
        );

        let sig = witnesses[1]
            .cosign(&signed, &seq.public(), &[], 1_000)
            .unwrap();
        signed.cosigs.push((witnesses[1].fingerprint(), sig));
        verify_head(&signed, &seq.public(), &pubs).unwrap();

        // A head the sequencer did not sign is refused.
        let mut forged = signed.clone();
        forged.head.size += 1;
        assert!(verify_head(&forged, &seq.public(), &pubs).is_err());
    }

    #[test]
    fn a_witness_never_signs_two_histories_a_rollback_or_a_time_going_back() {
        let (seq, ws) = seq_and_witnesses();
        let mut w = Witness::new(ws.into_iter().next().unwrap(), None);
        let sp = seq.public();
        let mut log = Log::new();
        for i in 0..5u32 {
            log.append(&i.to_be_bytes());
        }
        let h5 = sign_head(&seq, head(&seq, &log, 10_000)).unwrap();
        w.cosign(&h5, &sp, &[], 10_000).unwrap();

        // Two histories: same size, another root.
        let mut other = Log::new();
        for i in 10..15u32 {
            other.append(&i.to_be_bytes());
        }
        let fork = sign_head(&seq, head(&seq, &other, 11_000)).unwrap();
        assert_eq!(
            w.cosign(&fork, &sp, &[], 11_000),
            Err(LedgerError::Equivocation)
        );

        // Growing from the fork does not prove it extends what the witness signed.
        other.append(b"more");
        let p = other.consistency_proof(5, 6).unwrap();
        let grown = sign_head(&seq, head(&seq, &other, 12_000)).unwrap();
        assert_eq!(
            w.cosign(&grown, &sp, &p, 12_000),
            Err(LedgerError::BadProof)
        );

        // Back to a smaller log.
        let mut small = Log::new();
        small.append(&0u32.to_be_bytes());
        let back = sign_head(&seq, head(&seq, &small, 13_000)).unwrap();
        assert_eq!(
            w.cosign(&back, &sp, &[], 13_000),
            Err(LedgerError::Rollback)
        );

        // Time going back, and a time far in the future.
        log.append(b"next");
        let p = log.consistency_proof(5, 6).unwrap();
        let early = sign_head(&seq, head(&seq, &log, 9_000)).unwrap();
        assert_eq!(w.cosign(&early, &sp, &p, 13_000), Err(LedgerError::BadTime));
        let future = sign_head(&seq, head(&seq, &log, 13_000 + MAX_CLOCK_SKEW_MS + 1)).unwrap();
        assert_eq!(
            w.cosign(&future, &sp, &p, 13_000),
            Err(LedgerError::BadTime)
        );

        // The honest next head is signed, and becomes the one remembered.
        let good = sign_head(&seq, head(&seq, &log, 13_000)).unwrap();
        w.cosign(&good, &sp, &p, 13_000).unwrap();
        assert_eq!(w.last().unwrap().size, 6);

        // A head the sequencer did not sign is never countersigned.
        let other_seq = Identity::from_seed(&[7; 32]);
        let not_seq = sign_head(&other_seq, head(&seq, &log, 14_000)).unwrap();
        assert!(w.cosign(&not_seq, &sp, &[], 14_000).is_err());
    }

    #[test]
    fn freshness_refuses_old_heads_and_heads_from_the_future() {
        let h = Head {
            log: [0; 32],
            size: 1,
            root: [0; 32],
            time_ms: 1_000_000,
        };
        assert!(h.is_fresh(1_000_000 + 4 * 60_000, 5 * 60_000));
        assert!(!h.is_fresh(1_000_000 + 6 * 60_000, 5 * 60_000));
        assert!(!h.is_fresh(1_000_000 - MAX_CLOCK_SKEW_MS - 1, 5 * 60_000));
    }
}
