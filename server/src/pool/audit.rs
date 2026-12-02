//! Checking that a storage node still has a copy (ADR 0035). A copy is hashed as a tree of 64 KiB
//! chunks with the ledger's RFC 9162 Merkle functions; the core keeps only the root and the
//! length. A check asks for random chunks, and the node answers with each chunk and the hashes
//! that lead from it to the root. Only a node that still has those bytes can answer, there are no
//! secrets to keep and no limit on the number of checks, and nothing has to be downloaded back.

use waypoint_core::ledger::{leaf_hash, verify_inclusion, Hash, Log};

/// Bytes in each chunk (the last may be shorter).
pub const CHUNK: usize = 64 * 1024;

/// How many chunks a copy of `len` bytes has.
pub fn chunks(len: u64) -> u64 {
    len.div_ceil(CHUNK as u64).max(1)
}

fn tree(copy: &[u8]) -> Log {
    let leaves = if copy.is_empty() {
        vec![leaf_hash(&[])]
    } else {
        copy.chunks(CHUNK).map(leaf_hash).collect()
    };
    Log::from_leaves(leaves)
}

/// The root of a copy, which the core keeps.
pub fn root(copy: &[u8]) -> Hash {
    tree(copy).root()
}

/// A node's answer for one chunk.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Proof {
    pub chunk: Vec<u8>,
    pub path: Vec<Hash>,
}

/// The answer for chunk `index` of `copy`. None past the end.
pub fn prove(copy: &[u8], index: u64) -> Option<Proof> {
    let tree = tree(copy);
    let path = tree.inclusion_proof(index, tree.size())?;
    let start = usize::try_from(index).ok()?.checked_mul(CHUNK)?;
    let chunk = copy.get(start..copy.len().min(start + CHUNK))?.to_vec();
    Some(Proof { chunk, path })
}

/// Whether `proof` shows chunk `index` of the copy with this `root` and length.
pub fn check(root: &Hash, len: u64, index: u64, proof: &Proof) -> bool {
    let n = chunks(len);
    if index >= n {
        return false;
    }
    let want = if index + 1 < n {
        CHUNK as u64
    } else {
        len - index * CHUNK as u64
    };
    proof.chunk.len() as u64 == want
        && verify_inclusion(&leaf_hash(&proof.chunk), index, n, &proof.path, root).is_ok()
}

/// Which chunks to ask for: `how_many` different ones at random, or all when there are no more.
pub fn pick(len: u64, how_many: usize) -> Result<Vec<u64>, getrandom::Error> {
    let n = chunks(len);
    if n <= how_many as u64 {
        return Ok((0..n).collect());
    }
    let mut out = Vec::with_capacity(how_many);
    while out.len() < how_many {
        // A copy has at most a few hundred chunks, so the slight bias of a remainder is nothing.
        let i = getrandom::u64()? % n;
        if !out.contains(&i) {
            out.push(i);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn copy(len: usize) -> Vec<u8> {
        (0..len).map(|i| (i * 7 % 253) as u8).collect()
    }

    #[test]
    fn every_chunk_of_every_size_can_be_shown() {
        for len in [
            1,
            100,
            CHUNK - 1,
            CHUNK,
            CHUNK + 1,
            3 * CHUNK,
            5 * CHUNK + 17,
        ] {
            let c = copy(len);
            let r = root(&c);
            for i in 0..chunks(len as u64) {
                let p = prove(&c, i).unwrap();
                assert!(check(&r, len as u64, i, &p), "len {len} chunk {i}");
            }
            assert!(prove(&c, chunks(len as u64)).is_none(), "past the end");
        }
    }

    #[test]
    fn a_changed_missing_or_misplaced_chunk_fails() {
        let c = copy(4 * CHUNK + 9);
        let (r, len) = (root(&c), c.len() as u64);
        let good = prove(&c, 2).unwrap();
        let mut wrong_byte = good.clone();
        wrong_byte.chunk[5] ^= 1;
        assert!(!check(&r, len, 2, &wrong_byte));
        let mut short = good.clone();
        short.chunk.pop();
        assert!(!check(&r, len, 2, &short));
        assert!(!check(&r, len, 1, &good), "chunk 2 offered as chunk 1");
        assert!(!check(&r, len, 99, &good));
        // A node that kept only hashes has nothing the check will take.
        let mut hashes_only = good.clone();
        hashes_only.chunk = leaf_hash(&good.chunk).to_vec();
        assert!(!check(&r, len, 2, &hashes_only));
        let mut other = c.clone();
        other[0] ^= 1;
        assert_ne!(root(&other), r);
    }

    #[test]
    fn checks_ask_for_different_chunks_inside_the_copy() {
        let len = (200 * CHUNK) as u64;
        let a = pick(len, 4).unwrap();
        assert_eq!(a.len(), 4);
        assert!(a.iter().all(|&i| i < 200));
        let mut b = a.clone();
        b.sort_unstable();
        b.dedup();
        assert_eq!(b.len(), 4);
        assert_eq!(pick(10, 4).unwrap(), [0], "one chunk: ask for it");
    }
}
