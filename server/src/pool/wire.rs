//! What a storage node and the core say to each other (ADR 0035), used by both sides.
//!
//! Every request from a node is signed with its key over the method, the path, **the core's id**,
//! a counter that only goes up, and the body: it cannot be replayed (the core keeps the last
//! counter), changed, or sent to another core, and the node's clock does not matter. Every order
//! from the core is signed with the core's node key over the node's id and the order, which
//! carries the core's term; the node pins that key from when it joined and refuses an older term.
//! It also pins the recovery keys the core signs for it (one for each backup key the core has
//! had): such a key can only ever ask for parts to be sent back.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const REQUEST_LABEL: &[u8] = b"waypoint pool request v1";
pub const ORDER_LABEL: &[u8] = b"waypoint pool order v1";
/// The core's signature over the recovery key it tells a node to pin.
pub const RECOVERY_KEY_LABEL: &[u8] = b"waypoint pool recovery key v1";
/// What the recovery identity is derived from the backup key for.
pub const RECOVERY_IDENTITY: &[u8] = b"waypoint pool recovery identity v1";

pub const NODE_HEADER: &str = "x-waypoint-pool-node";
pub const COUNTER_HEADER: &str = "x-waypoint-pool-counter";
pub const SIGNATURE_HEADER: &str = "x-waypoint-pool-signature";

/// The most orders in one answer, and the most chunks asked in one check.
pub const MOST_ORDERS: usize = 20;
pub const CHUNKS_ASKED: usize = 3;

pub fn request_message(method: &str, path: &str, core: &str, counter: u64, body: &[u8]) -> Vec<u8> {
    let mut m = format!("{method}\n{path}\n{core}\n{counter}\n").into_bytes();
    m.extend_from_slice(&Sha256::digest(body));
    m
}

/// What is signed to a node: an order, or the recovery key it is to pin.
pub fn order_message(node: &str, order: &str) -> Vec<u8> {
    format!("{node}\n{order}").into_bytes()
}

/// A piece id: 64 hex characters, so it is safe as a file name.
pub fn valid_piece_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// Fetch the piece and keep it.
    Store,
    /// Show these chunks of it.
    Check,
    /// Delete it.
    Drop,
    /// Send it back (only the recovery key asks this).
    Send,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Order {
    pub kind: Kind,
    pub piece: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub chunks: Vec<u64>,
    pub term: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SignedOrder {
    /// The order as JSON, signed as written.
    pub order: String,
    pub signature: String,
}

#[derive(Serialize, Deserialize)]
pub struct Join {
    pub public_key: String,
    pub operator: String,
    pub offered: u64,
}

#[derive(Serialize, Deserialize)]
pub struct Joined {
    /// "pending", "approved" or "blocked".
    pub state: String,
    /// The core's node key, which the node pins.
    pub core_key: String,
    pub recovery: RecoveryKey,
}

/// The recovery public key a node is to pin, and the core's signature over it for that node. It
/// changes when the server's backup key does, so it comes with every answer.
#[derive(Clone, Serialize, Deserialize)]
pub struct RecoveryKey {
    pub key: String,
    pub signature: String,
}

#[derive(Serialize, Deserialize)]
pub struct Poll {
    /// Bytes the node can still take.
    pub free: u64,
}

#[derive(Serialize, Deserialize)]
pub struct Work {
    pub state: String,
    pub orders: Vec<SignedOrder>,
    /// From the core; a recovery server sends none.
    #[serde(default)]
    pub recovery: Option<RecoveryKey>,
    /// Seconds to wait before asking again.
    pub wait_s: u64,
}

#[derive(Serialize, Deserialize)]
pub struct ChunkProof {
    pub index: u64,
    pub chunk: String,
    pub path: Vec<String>,
}

#[derive(Serialize, Deserialize)]
pub struct Answer {
    pub piece: String,
    pub proofs: Vec<ChunkProof>,
}

#[derive(Serialize, Deserialize)]
pub struct Dropped {
    pub pieces: Vec<String>,
}

/// One part a node holds, for recovery: its id and its label (its first bytes).
#[derive(Serialize, Deserialize)]
pub struct Head {
    pub piece: String,
    pub head: String,
}

#[derive(Serialize, Deserialize)]
pub struct Held {
    pub pieces: Vec<Head>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_part_of_a_request_changes_what_is_signed() {
        let base = request_message("POST", "/v1/pool/poll", "core", 5, b"body");
        for other in [
            request_message("GET", "/v1/pool/poll", "core", 5, b"body"),
            request_message("POST", "/v1/pool/join", "core", 5, b"body"),
            request_message("POST", "/v1/pool/poll", "other", 5, b"body"),
            request_message("POST", "/v1/pool/poll", "core", 6, b"body"),
            request_message("POST", "/v1/pool/poll", "core", 5, b"bodz"),
        ] {
            assert_ne!(base, other);
        }
    }

    #[test]
    fn only_a_whole_lower_case_hex_name_is_a_piece_id() {
        assert!(valid_piece_id(&"a0".repeat(32)));
        for bad in [
            "",
            "..",
            &"A0".repeat(32),
            &"g0".repeat(32),
            &"a0".repeat(31),
            "../../etc/passwd",
        ] {
            assert!(!valid_piece_id(bad), "{bad}");
        }
    }
}
