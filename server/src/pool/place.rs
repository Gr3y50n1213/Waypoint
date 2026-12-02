//! Which storage nodes hold the copies of an item (ADR 0035). Rendezvous (highest random weight)
//! hashing: each copy orders the nodes by `SHA-256(item seed, copy number, node id)` and takes the
//! first that may have it, so adding a node moves little. Never two copies of one item with the
//! same operator, and never more than a node has room for.

use sha2::{Digest, Sha256};

/// Copies kept of each item, when there are that many operators.
pub const COPIES: usize = 3;

/// An approved storage node as placement sees it.
#[derive(Clone, Debug)]
pub struct Candidate {
    pub id: [u8; 32],
    /// Who runs it.
    pub operator: String,
    /// Bytes it can still take.
    pub free: u64,
}

fn weight(seed: &[u8; 32], copy: usize, node: &[u8; 32]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(b"waypoint pool placement v1");
    h.update(seed);
    h.update((copy as u32).to_le_bytes());
    h.update(node);
    h.finalize().into()
}

/// Up to `want` more nodes (indices into `nodes`) for copies of `size` bytes of the item with
/// `seed`, none run by an operator in `taken` (who already holds one) or chosen twice. Fewer when
/// there are not enough operators with room.
pub fn place(
    seed: &[u8; 32],
    size: u64,
    nodes: &[Candidate],
    taken: &[&str],
    want: usize,
) -> Vec<usize> {
    let mut operators: Vec<&str> = taken.to_vec();
    let mut chosen = Vec::new();
    for copy in taken.len()..taken.len() + want {
        let best = (0..nodes.len())
            .filter(|&i| nodes[i].free >= size && !operators.contains(&nodes[i].operator.as_str()))
            .max_by_key(|&i| weight(seed, copy, &nodes[i].id));
        let Some(i) = best else { break };
        operators.push(&nodes[i].operator);
        chosen.push(i);
    }
    chosen
}

#[cfg(test)]
mod tests {
    use super::*;

    fn node(n: u8, operator: &str, free: u64) -> Candidate {
        Candidate {
            id: [n; 32],
            operator: operator.into(),
            free,
        }
    }

    #[test]
    fn copies_go_to_different_operators_and_the_same_input_gives_the_same_answer() {
        let nodes: Vec<_> = (0..20u8)
            .map(|n| node(n, &format!("op{}", n % 5), 100))
            .collect();
        let a = place(&[9; 32], 10, &nodes, &[], COPIES);
        assert_eq!(a, place(&[9; 32], 10, &nodes, &[], COPIES));
        assert_eq!(a.len(), COPIES);
        let mut ops: Vec<_> = a.iter().map(|&i| nodes[i].operator.clone()).collect();
        ops.sort();
        ops.dedup();
        assert_eq!(ops.len(), COPIES);
    }

    #[test]
    fn too_few_operators_give_fewer_copies_and_full_nodes_get_nothing() {
        let nodes = vec![
            node(1, "a", 100),
            node(2, "a", 100),
            node(3, "b", 100),
            node(4, "c", 5),
        ];
        let placed = place(&[1; 32], 10, &nodes, &[], COPIES);
        assert_eq!(placed.len(), 2, "a and b once each; c has no room");
        assert!(!placed.contains(&3));
        assert!(place(&[1; 32], 200, &nodes, &[], COPIES).is_empty());
    }

    #[test]
    fn replacing_a_lost_copy_avoids_the_operators_that_still_hold_one() {
        let nodes = vec![node(1, "a", 100), node(2, "b", 100), node(3, "c", 100)];
        assert_eq!(place(&[2; 32], 10, &nodes, &["a", "b"], 1), [2]);
        assert!(place(&[2; 32], 10, &nodes, &["a", "b", "c"], 1).is_empty());
    }

    #[test]
    fn adding_a_node_moves_few_copies() {
        let nodes: Vec<_> = (0..30u8).map(|n| node(n, &format!("op{n}"), 100)).collect();
        let mut more = nodes.clone();
        more.push(node(200, "new", 100));
        let moved: usize = (0..200u32)
            .map(|s| {
                let seed: [u8; 32] = Sha256::digest(s.to_le_bytes()).into();
                let a = place(&seed, 10, &nodes, &[], COPIES);
                let b = place(&seed, 10, &more, &[], COPIES);
                a.iter().filter(|i| !b.contains(i)).count()
            })
            .sum();
        // Of 600 copies, about one in thirty-one should move to the new node.
        assert!(moved < 80, "{moved} moved");
    }
}
