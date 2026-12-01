//! The proof of work asked before an account is made (`waypoint_core::pow`). A challenge is
//! made from nothing the server keeps: when it runs out, some random bytes and a tag only this
//! process can make. A used one is remembered until it runs out, so one answer makes one
//! account. Nothing about who asked is kept. A restart forgets the key, so a challenge from
//! before it is refused and the phone simply asks for another.

use crate::lock;
use ring::hmac;
use std::collections::HashMap;
use std::sync::Mutex;

/// How long a challenge may be answered.
pub const LIFETIME_MS: u64 = 10 * 60_000;
const RANDOM: usize = 16;
const TAG: usize = 32;
pub const LEN: usize = 8 + RANDOM + TAG;
/// Used challenges remembered at once; past this, new answers wait until old ones run out.
const MAX_USED: usize = 100_000;

pub struct Pow {
    key: hmac::Key,
    used: Mutex<HashMap<[u8; RANDOM], u64>>,
}

/// Why an answer was not taken.
#[derive(Debug, PartialEq, Eq)]
pub enum Refused {
    Malformed,
    Expired,
    Used,
    Wrong,
    Busy,
}

impl Pow {
    pub fn new() -> Self {
        let mut k = [0u8; 32];
        getrandom::fill(&mut k).expect("random bytes for the sign-up key");
        Pow {
            key: hmac::Key::new(hmac::HMAC_SHA256, &k),
            used: Mutex::new(HashMap::new()),
        }
    }

    fn tag(&self, body: &[u8]) -> hmac::Tag {
        hmac::sign(&self.key, body)
    }

    /// A new challenge, good for [`LIFETIME_MS`] from `now`.
    pub fn issue(&self, now: u64) -> Vec<u8> {
        let mut c = Vec::with_capacity(LEN);
        c.extend_from_slice(&(now + LIFETIME_MS).to_be_bytes());
        let mut r = [0u8; RANDOM];
        getrandom::fill(&mut r).expect("random bytes for a challenge");
        c.extend_from_slice(&r);
        let tag = self.tag(&c);
        c.extend_from_slice(tag.as_ref());
        c
    }

    /// Takes an answer: the challenge is this process's, not run out, not used, and `nonce`
    /// does the work. Returns the challenge's id, to [`Pow::release`] it if no account is made.
    pub fn redeem(
        &self,
        challenge: &[u8],
        nonce: u64,
        bits: u32,
        now: u64,
    ) -> Result<[u8; RANDOM], Refused> {
        if challenge.len() != LEN {
            return Err(Refused::Malformed);
        }
        let (body, tag) = challenge.split_at(8 + RANDOM);
        if hmac::verify(&self.key, body, tag).is_err() {
            return Err(Refused::Malformed);
        }
        let expires = u64::from_be_bytes(body[..8].try_into().expect("8 bytes"));
        if now >= expires {
            return Err(Refused::Expired);
        }
        if !waypoint_core::pow::check(challenge, bits, nonce) {
            return Err(Refused::Wrong);
        }
        let id: [u8; RANDOM] = body[8..].try_into().expect("16 bytes");
        let mut used = lock(&self.used);
        if used.len() >= MAX_USED {
            used.retain(|_, e| *e > now);
            if used.len() >= MAX_USED {
                return Err(Refused::Busy);
            }
        }
        if used.insert(id, expires).is_some() {
            return Err(Refused::Used);
        }
        Ok(id)
    }

    /// Lets a challenge be used again: the account it was for was not made (a name just taken).
    pub fn release(&self, id: &[u8; RANDOM]) {
        lock(&self.used).remove(id);
    }
}

impl Default for Pow {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_answer_makes_one_account() {
        let p = Pow::new();
        let c = p.issue(1_000);
        let n = waypoint_core::pow::solve(&c, 8).unwrap();
        let id = p.redeem(&c, n, 8, 2_000).unwrap();
        assert_eq!(p.redeem(&c, n, 8, 2_000), Err(Refused::Used));
        p.release(&id);
        assert!(
            p.redeem(&c, n, 8, 2_000).is_ok(),
            "released when no account was made"
        );
    }

    #[test]
    fn a_challenge_runs_out_and_cannot_be_made_up() {
        let p = Pow::new();
        let c = p.issue(1_000);
        let n = waypoint_core::pow::solve(&c, 8).unwrap();
        assert_eq!(
            p.redeem(&c, n, 8, 1_000 + LIFETIME_MS),
            Err(Refused::Expired)
        );
        // A later time written in by hand breaks the tag.
        let mut later = c.clone();
        later[0] ^= 1;
        assert_eq!(p.redeem(&later, n, 8, 2_000), Err(Refused::Malformed));
        // Another server process's challenge is not this one's.
        assert_eq!(Pow::new().redeem(&c, n, 8, 2_000), Err(Refused::Malformed));
        assert_eq!(p.redeem(&c[..10], n, 8, 2_000), Err(Refused::Malformed));
    }

    #[test]
    fn too_little_work_is_refused() {
        let p = Pow::new();
        let c = p.issue(1_000);
        let n = (0..)
            .find(|n| !waypoint_core::pow::check(&c, 16, *n))
            .unwrap();
        assert_eq!(p.redeem(&c, n, 16, 2_000), Err(Refused::Wrong));
    }
}
