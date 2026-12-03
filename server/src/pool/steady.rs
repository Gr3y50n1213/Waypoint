//! Whether the core has been up long enough, with a steady clock, to call a node silent. A server
//! that was off for a week, or a clock that jumped ahead, makes every node look long gone; giving
//! up on them then would order good copies deleted.

use std::time::{Duration, Instant};

/// How long the core runs before it gives up on anything: long enough for every live node to have
/// asked for work several times.
const SETTLE: Duration = Duration::from_secs(3600);
/// The clock may differ this much from the time that really passed between two rounds.
const SLIP_MS: u64 = 600_000;

pub struct Steady {
    since: Instant,
    last: Instant,
    last_wall: u64,
}

impl Steady {
    /// `now` is the steady clock and `wall` the time of day, in ms.
    pub fn new(now: Instant, wall: u64) -> Steady {
        Steady {
            since: now,
            last: now,
            last_wall: wall,
        }
    }

    /// Asked once a round. A jump of the clock (also the one a sleeping computer wakes to) starts
    /// the wait again.
    pub fn settled(&mut self, now: Instant, wall: u64) -> bool {
        let passed = now.saturating_duration_since(self.last).as_millis() as u64;
        if wall.abs_diff(self.last_wall.saturating_add(passed)) > SLIP_MS {
            self.since = now;
        }
        self.last = now;
        self.last_wall = wall;
        now.saturating_duration_since(self.since) >= SETTLE
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const WEEK_MS: u64 = 7 * 86_400_000;

    #[test]
    fn only_an_hour_of_steady_running_counts() {
        let start = Instant::now();
        let wall = 1_800_000_000_000;
        let mut steady = Steady::new(start, wall);
        let at = |steady: &mut Steady, seconds: u64, ahead_ms: u64| {
            steady.settled(
                start + Duration::from_secs(seconds),
                wall + seconds * 1000 + ahead_ms,
            )
        };
        assert!(!at(&mut steady, 60, 0), "just started");
        assert!(!at(&mut steady, 3599, 0));
        assert!(at(&mut steady, 3600, 0));
        assert!(at(&mut steady, 7200, 5_000), "a small correction");
        assert!(!at(&mut steady, 7260, WEEK_MS), "the clock jumped ahead");
        assert!(!at(&mut steady, 10_000, WEEK_MS));
        assert!(at(&mut steady, 10_860, WEEK_MS), "an hour after it");
        assert!(!at(&mut steady, 10_920, 0), "and back");
    }
}
