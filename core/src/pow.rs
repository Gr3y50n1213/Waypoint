//! A small proof of work for making an account (plan-to-launch.md, Phase G). The phone finds a
//! number whose hash with the server's challenge starts with `bits` zero bits. At the server's
//! usual 20 bits that is about a million tries, under a second or two on a slow phone: one
//! person never notices, while someone making thousands of accounts pays for each one.

use sha2::{Digest, Sha256};

const DOMAIN: &[u8] = b"waypoint-signup-pow-v1";

/// More than this is refused: a server asking for it would keep a phone busy for minutes.
pub const MAX_BITS: u32 = 26;

fn start(challenge: &[u8]) -> Sha256 {
    let mut h = Sha256::new();
    h.update(DOMAIN);
    h.update((challenge.len() as u32).to_be_bytes());
    h.update(challenge);
    h
}

fn zero_bits(h: &[u8]) -> u32 {
    let mut n = 0;
    for b in h {
        if *b == 0 {
            n += 8;
        } else {
            return n + b.leading_zeros();
        }
    }
    n
}

/// Whether `nonce` answers `challenge` with at least `bits` zero bits.
pub fn check(challenge: &[u8], bits: u32, nonce: u64) -> bool {
    let mut h = start(challenge);
    h.update(nonce.to_be_bytes());
    zero_bits(&h.finalize()) >= bits
}

/// The first answer to `challenge`, or none when `bits` is more than [`MAX_BITS`].
pub fn solve(challenge: &[u8], bits: u32) -> Option<u64> {
    if bits > MAX_BITS {
        return None;
    }
    let base = start(challenge);
    (0..u64::MAX).find(|n| {
        let mut h = base.clone();
        h.update(n.to_be_bytes());
        zero_bits(&h.finalize()) >= bits
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_answer_checks_and_a_wrong_one_does_not() {
        let c = b"challenge";
        let n = solve(c, 12).unwrap();
        assert!(check(c, 12, n));
        // The number found is the first one: every smaller number fails.
        assert!((0..n).all(|m| !check(c, 12, m)));
        assert!(check(c, 0, 0), "no work asked, any answer");
    }

    #[test]
    fn too_much_work_is_refused() {
        assert_eq!(solve(b"c", MAX_BITS + 1), None);
    }

    #[test]
    fn zero_bits_are_counted_across_bytes() {
        assert_eq!(zero_bits(&[0, 0, 0x10, 0xff]), 19);
        assert_eq!(zero_bits(&[0x80]), 0);
        assert_eq!(zero_bits(&[0, 0]), 16);
    }
}
