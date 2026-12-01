//! Slows down password guessing. Failed logins for a name are counted whether or not the name
//! exists, so lock-outs cannot be used to find out who has an account. The time is passed in so
//! the rules can be tested without waiting.

use std::collections::HashMap;

/// Failures allowed before the first lock-out.
const FREE_FAILURES: u32 = 5;
/// First lock-out, doubling each further failure up to the maximum.
const BASE_LOCK_MS: u64 = 30_000;
const MAX_LOCK_MS: u64 = 15 * 60_000;
/// Names tracked at once; the oldest idle entries go first so the table cannot grow without limit.
const MAX_TRACKED: usize = 100_000;

#[derive(Default)]
pub struct Limiter {
    entries: HashMap<String, Entry>,
}

struct Entry {
    failures: u32,
    locked_until_ms: u64,
    last_ms: u64,
}

impl Limiter {
    /// `Err(seconds)` while the name is locked out.
    pub fn check(&self, name: &str, now_ms: u64) -> Result<(), u64> {
        match self.entries.get(name) {
            Some(e) if e.locked_until_ms > now_ms => {
                Err((e.locked_until_ms - now_ms).div_ceil(1000))
            }
            _ => Ok(()),
        }
    }

    pub fn failed(&mut self, name: &str, now_ms: u64) {
        if self.entries.len() >= MAX_TRACKED && !self.entries.contains_key(name) {
            self.evict_oldest();
        }
        let e = self.entries.entry(name.to_string()).or_insert(Entry {
            failures: 0,
            locked_until_ms: 0,
            last_ms: now_ms,
        });
        e.failures += 1;
        e.last_ms = now_ms;
        if e.failures >= FREE_FAILURES {
            let doublings = (e.failures - FREE_FAILURES).min(10);
            let lock = (BASE_LOCK_MS << doublings).min(MAX_LOCK_MS);
            e.locked_until_ms = now_ms + lock;
        }
    }

    pub fn succeeded(&mut self, name: &str) {
        self.entries.remove(name);
    }

    fn evict_oldest(&mut self) {
        if let Some(oldest) = self
            .entries
            .iter()
            .min_by_key(|(_, e)| e.last_ms)
            .map(|(k, _)| k.clone())
        {
            self.entries.remove(&oldest);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn locks_after_five_failures_and_doubles() {
        let mut l = Limiter::default();
        for _ in 0..4 {
            l.failed("a", 0);
        }
        assert!(l.check("a", 0).is_ok(), "four failures are still free");
        l.failed("a", 0);
        assert_eq!(l.check("a", 0), Err(30));
        assert!(l.check("a", 30_000).is_ok(), "the lock ends");
        l.failed("a", 30_000);
        assert_eq!(l.check("a", 30_000), Err(60));
        for i in 0..20 {
            l.failed("a", 100_000 + i);
        }
        assert_eq!(
            l.check("a", 100_020),
            Err(15 * 60),
            "capped at fifteen minutes"
        );
    }

    #[test]
    fn a_success_clears_the_count_and_names_are_independent() {
        let mut l = Limiter::default();
        for _ in 0..5 {
            l.failed("a", 0);
        }
        assert!(l.check("b", 0).is_ok());
        l.succeeded("a");
        assert!(l.check("a", 0).is_ok());
    }

    #[test]
    fn the_table_cannot_grow_without_limit() {
        let mut l = Limiter::default();
        for i in 0..(MAX_TRACKED + 10) {
            l.failed(&format!("n{i}"), i as u64);
        }
        assert!(l.entries.len() <= MAX_TRACKED);
    }
}
