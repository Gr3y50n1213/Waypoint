//! **Who you follow and who follows you, kept on your phones** (plan-d4-follows.md, D4.4).
//!
//! The server keeps no follow table. Each of your phones keeps this list in its encrypted
//! database, and it travels between them in the sealed backup as one item. Two phones can change
//! it at the same time (you approve someone on the tablet while following someone on the phone),
//! so it merges entry by entry rather than one copy replacing the other: for each person and each
//! direction, the newest change wins, and a removal is kept (with its time) so an older copy
//! cannot bring the entry back.
//!
//! Times are the phone's clock in milliseconds; on a tie the larger state wins, so every phone
//! that merges the same copies ends with the same list.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Which way a follow goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Direction {
    /// You follow them.
    Following,
    /// They follow you.
    Follower,
}

/// Where a follow stands. Ordered so that, on equal times, the merge picks the same one
/// everywhere.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum State {
    /// Removed (unfollowed, refused, or the follower taken out). Kept so it stays removed.
    Removed,
    /// Asked, not yet approved.
    Requested,
    /// Approved.
    Accepted,
}

/// One person, one direction.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub account_id: String,
    pub username: String,
    /// The mailbox ID their follower key is left under (64 hex characters), once agreed.
    pub mailbox: String,
    pub state: State,
    /// When this state was set, in ms.
    pub changed_ms: i64,
}

impl Entry {
    /// Whether this copy should win over `other` for the same person and direction.
    fn newer_than(&self, other: &Entry) -> bool {
        (self.changed_ms, self.state, &self.mailbox)
            > (other.changed_ms, other.state, &other.mailbox)
    }
}

/// The whole list. Serialised with serde (the phone keeps it as JSON in its encrypted database).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FollowList {
    /// Keyed by (direction, account ID).
    entries: BTreeMap<String, Entry>,
}

fn key(direction: Direction, account_id: &str) -> String {
    let d = match direction {
        Direction::Following => "out",
        Direction::Follower => "in",
    };
    format!("{d}:{account_id}")
}

/// More entries than any real list; a copy with more is refused rather than kept.
pub const MAX_ENTRIES: usize = 50_000;

impl FollowList {
    pub fn get(&self, direction: Direction, account_id: &str) -> Option<&Entry> {
        self.entries.get(&key(direction, account_id))
    }

    /// Sets a person's state in one direction, as of `now_ms`. An older time than the one
    /// already held changes nothing (a late copy of an old change).
    pub fn set(&mut self, direction: Direction, entry: Entry) -> bool {
        let k = key(direction, &entry.account_id);
        match self.entries.get(&k) {
            Some(have) if !entry.newer_than(have) => false,
            _ => {
                self.entries.insert(k, entry);
                true
            }
        }
    }

    /// Everyone in one direction in a state (removed ones only when asked for).
    pub fn list(&self, direction: Direction, state: State) -> Vec<&Entry> {
        let prefix = match direction {
            Direction::Following => "out:",
            Direction::Follower => "in:",
        };
        self.entries
            .iter()
            .filter(|(k, e)| k.starts_with(prefix) && e.state == state)
            .map(|(_, e)| e)
            .collect()
    }

    /// Takes in another copy (from another of your phones): per person and direction, the newer
    /// change wins. Returns how many entries changed here.
    pub fn merge(&mut self, other: &FollowList) -> usize {
        let mut changed = 0;
        for (k, theirs) in &other.entries {
            let take = match self.entries.get(k) {
                Some(mine) => theirs.newer_than(mine),
                None => true,
            };
            if take {
                self.entries.insert(k.clone(), theirs.clone());
                changed += 1;
            }
        }
        changed
    }

    pub fn to_json(&self) -> Vec<u8> {
        serde_json::to_vec(self).unwrap_or_default()
    }

    /// Reads a copy, refusing one too large to be real.
    pub fn from_json(b: &[u8]) -> Option<Self> {
        let list: FollowList = serde_json::from_slice(b).ok()?;
        (list.entries.len() <= MAX_ENTRIES).then_some(list)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e(id: &str, state: State, at: i64) -> Entry {
        Entry {
            account_id: id.into(),
            username: format!("user-{id}"),
            mailbox: format!("{id:0>64}"),
            state,
            changed_ms: at,
        }
    }

    #[test]
    fn the_newest_change_wins_and_a_late_old_one_changes_nothing() {
        let mut l = FollowList::default();
        assert!(l.set(Direction::Following, e("a", State::Requested, 10)));
        assert!(l.set(Direction::Following, e("a", State::Accepted, 20)));
        assert!(!l.set(Direction::Following, e("a", State::Removed, 15)));
        assert_eq!(
            l.get(Direction::Following, "a").unwrap().state,
            State::Accepted
        );
        // The two directions are kept apart.
        assert!(l.get(Direction::Follower, "a").is_none());
    }

    #[test]
    fn two_phones_changing_at_once_merge_to_the_same_list_and_a_removal_stays_removed() {
        let mut phone = FollowList::default();
        let mut tablet = FollowList::default();
        phone.set(Direction::Following, e("a", State::Accepted, 10));
        tablet.set(Direction::Following, e("a", State::Accepted, 10));
        // The phone unfollows a; the tablet, at the same time, approves follower b.
        phone.set(Direction::Following, e("a", State::Removed, 30));
        tablet.set(Direction::Follower, e("b", State::Accepted, 31));
        let mut p2 = phone.clone();
        let mut t2 = tablet.clone();
        p2.merge(&tablet);
        t2.merge(&phone);
        assert_eq!(p2, t2, "merging in either order ends the same");
        assert_eq!(
            p2.get(Direction::Following, "a").unwrap().state,
            State::Removed
        );
        assert_eq!(p2.list(Direction::Follower, State::Accepted).len(), 1);
        // An old backup copy merged later cannot bring the follow back.
        let mut old = FollowList::default();
        old.set(Direction::Following, e("a", State::Accepted, 10));
        assert_eq!(p2.merge(&old), 0);
        assert_eq!(
            p2.get(Direction::Following, "a").unwrap().state,
            State::Removed
        );
    }

    #[test]
    fn equal_times_pick_the_same_winner_everywhere() {
        let mut x = FollowList::default();
        let mut y = FollowList::default();
        x.set(Direction::Follower, e("c", State::Requested, 50));
        y.set(Direction::Follower, e("c", State::Accepted, 50));
        let (mut a, mut b) = (x.clone(), y.clone());
        a.merge(&y);
        b.merge(&x);
        assert_eq!(a, b);
        assert_eq!(
            a.get(Direction::Follower, "c").unwrap().state,
            State::Accepted
        );
    }

    #[test]
    fn it_round_trips_and_refuses_garbage() {
        let mut l = FollowList::default();
        l.set(Direction::Following, e("a", State::Accepted, 1));
        assert_eq!(FollowList::from_json(&l.to_json()).unwrap(), l);
        assert!(FollowList::from_json(b"not json").is_none());
    }
}
