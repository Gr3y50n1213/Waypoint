//! Merging another phone's copy, and removing what no pin uses (ADR 0032).

use super::geometry::*;
use super::*;
use crate::stats::haversine_m;

impl Places {
    /// Areas no pin uses are removed (no lasting record of a place someone once started from).
    /// Provisional areas wait for the pull.
    pub(super) fn remove_unused(&mut self, now_ms: i64) {
        let used: std::collections::BTreeSet<&str> = self
            .pins
            .values()
            .filter_map(|p| p.place.as_deref())
            .collect();
        let unused: Vec<(String, i64)> = self
            .live()
            .filter(|(id, p)| {
                matches!(p.shape, Shape::Area { .. })
                    && !p.provisional
                    && !used.contains(id.as_str())
            })
            .map(|(id, p)| (id.clone(), now_ms.max(p.changed_ms)))
            .collect();
        for (id, at_ms) in unused {
            self.places.insert(
                id,
                Entry::Gone {
                    why: Removed::Unused,
                    at_ms,
                },
            );
        }
        self.trim_gone();
    }

    /// Past `MAX_GONE` removals, the oldest go: first those removed for being unused (a stale
    /// copy that comes back is removed again when no pin uses it), then those the person forgot.
    fn trim_gone(&mut self) {
        let mut gone: Vec<(Removed, i64, String)> = self
            .places
            .iter()
            .filter_map(|(id, e)| match e {
                Entry::Gone { why, at_ms } => Some((*why, *at_ms, id.clone())),
                Entry::Live(_) => None,
            })
            .collect();
        if gone.len() <= MAX_GONE {
            return;
        }
        gone.sort();
        let extra = gone.len() - MAX_GONE;
        for (_, _, id) in gone.into_iter().take(extra) {
            self.places.remove(&id);
        }
    }

    /// After the pull: a provisional area whose made point another place covers is dropped
    /// (its centre is within `a` of that point), the rest become ordinary areas, unpinned until
    /// their next use.
    pub fn settle(&mut self, now_ms: i64) {
        let provisional: Vec<(String, Place)> = self
            .live()
            .filter(|(_, p)| p.provisional)
            .map(|(id, p)| (id.clone(), p.clone()))
            .collect();
        for (id, p) in provisional {
            let Shape::Area { made_r, .. } = p.shape else {
                continue;
            };
            let a = offset_m(made_r);
            // Covered: the point it was made for (within `a` of its centre) falls in a ring of
            // another place.
            let covered = self.live().any(|(oid, o)| {
                !o.provisional
                    && *oid != id
                    && haversine_m(o.centre(), p.centre()) <= o.reach_m(made_r) + a
            });
            if covered {
                self.places.remove(&id);
            } else if let Some(Entry::Live(q)) = self.places.get_mut(&id) {
                q.provisional = false;
                q.changed_ms = q.changed_ms.max(now_ms);
            }
        }
    }

    /// Merges another phone's copy into this one, entry by entry, the same on every phone: the
    /// newest change wins, a removal by the person stays removed, a removal for being unused
    /// gives way to a place still in use. Times more than a day ahead of `now_ms` are clamped.
    /// A merge that would go past the caps is refused and leaves this copy as it was (review L4):
    /// a list too big to read again would stop every share.
    pub fn merge(&mut self, other: &Places, now_ms: i64) -> Result<(), PlaceError> {
        let mut merged = self.clone();
        merged.merge_into(other, now_ms);
        if !merged.within_caps() {
            return Err(PlaceError::Full);
        }
        *self = merged;
        Ok(())
    }

    fn merge_into(&mut self, other: &Places, now_ms: i64) {
        let cap = now_ms.saturating_add(DAY_MS);
        for (id, theirs) in &other.places {
            let mut theirs = theirs.clone();
            match &mut theirs {
                Entry::Live(p) => {
                    if p.provisional {
                        continue;
                    }
                    p.made_ms = p.made_ms.min(cap);
                    p.changed_ms = p.changed_ms.min(cap);
                }
                Entry::Gone { at_ms, .. } => *at_ms = (*at_ms).min(cap),
            }
            let keep = match self.places.get(id) {
                None => true,
                Some(mine) => wins(&theirs, mine),
            };
            if keep {
                self.places.insert(id.clone(), theirs);
            }
        }
        for (k, theirs) in &other.pins {
            let theirs = Pin {
                place: theirs.place.clone(),
                at_ms: theirs.at_ms.min(cap),
            };
            let keep = match self.pins.get(k) {
                None => true,
                Some(mine) => (theirs.at_ms, &theirs.place) > (mine.at_ms, &mine.place),
            };
            if keep {
                self.pins.insert(k.clone(), theirs);
            }
        }
        // A copy still in use has come back over a removal for being unused (`wins`); whatever
        // no pin uses after the merge goes.
        self.remove_unused(now_ms);
    }
}

/// Whether `a` should replace `b` for the same id.
fn wins(a: &Entry, b: &Entry) -> bool {
    match (a, b) {
        (Entry::Live(x), Entry::Live(y)) => {
            (x.changed_ms, serde_json::to_vec(x).ok()) > (y.changed_ms, serde_json::to_vec(y).ok())
        }
        // A removal by the person always stays; one for being unused waits for the pins.
        (
            Entry::Gone {
                why: Removed::Forgotten,
                ..
            },
            Entry::Live(_),
        ) => true,
        (
            Entry::Live(_),
            Entry::Gone {
                why: Removed::Unused,
                ..
            },
        ) => true,
        (Entry::Gone { .. }, Entry::Live(_)) | (Entry::Live(_), Entry::Gone { .. }) => false,
        (Entry::Gone { why: w1, at_ms: t1 }, Entry::Gone { why: w2, at_ms: t2 }) => {
            (w1, t1) > (w2, t2)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn area(i: usize) -> Place {
        Place {
            lat: 48.6 + i as f64 * 1e-6,
            lon: 2.02,
            shape: Shape::Area {
                reuse: 130.0,
                made_r: 200.0,
            },
            made_ms: 1,
            changed_ms: 1,
            provisional: false,
        }
    }

    #[test]
    fn past_the_cap_the_oldest_removals_go_first_and_the_list_still_reads() {
        let mut pl = Places::default();
        for i in 0..MAX_GONE + 5 {
            let why = if i < 10 {
                Removed::Forgotten
            } else {
                Removed::Unused
            };
            pl.places.insert(
                format!("g{i}"),
                Entry::Gone {
                    why,
                    at_ms: i as i64,
                },
            );
        }
        pl.remove_unused(10_000_000);
        assert_eq!(pl.places.len(), MAX_GONE);
        // The five oldest removals for being unused went; every forgotten one stayed.
        for i in 0..10 {
            assert!(pl.places.contains_key(&format!("g{i}")), "forgotten g{i}");
        }
        for i in 10..15 {
            assert!(
                !pl.places.contains_key(&format!("g{i}")),
                "oldest unused g{i}"
            );
        }
        assert!(
            Places::from_json(&pl.to_json()).is_some(),
            "still reads back"
        );
        // Removals do not count against the places: a new one still fits.
        assert!(!pl.full());
    }

    #[test]
    fn a_merge_past_the_cap_is_refused_and_changes_nothing() {
        let mut mine = Places::default();
        let mut theirs = Places::default();
        for i in 0..MAX_PLACES {
            let (k, p) = (format!("m{i}"), area(i));
            mine.pins.insert(
                format!("act{i}|s"),
                Pin {
                    place: Some(k.clone()),
                    at_ms: 1,
                },
            );
            mine.places.insert(k, Entry::Live(p));
        }
        theirs.places.insert("t1".into(), Entry::Live(area(0)));
        theirs.pins.insert(
            "other|s".into(),
            Pin {
                place: Some("t1".into()),
                at_ms: 1,
            },
        );
        let before = mine.clone();
        assert!(matches!(mine.merge(&theirs, 10), Err(PlaceError::Full)));
        assert!(mine == before, "unchanged");
        assert!(Places::from_json(&mine.to_json()).is_some());
    }
}
