//! Choosing, or making, the place that hides each end of an item (ADR 0032).

use super::geometry::*;
use super::*;
use crate::stats::haversine_m;
use rand_core::RngCore;

/// The place one end uses, by id, and which of its rings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub id: String,
    pub ring: u8,
}

/// The places chosen for the two ends of one item (None: that end is not hidden by a place,
/// which happens only with the hide distance Off and no zone around it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Chosen {
    pub start: Option<Pick>,
    pub finish: Option<Pick>,
}

impl Places {
    /// Which ring of `pl` an end at `p` falls in, if it may use it: with the hide distance Off
    /// only the inside of a zone counts.
    pub(super) fn ring_for(pl: &Place, p: (f64, f64), pinned: bool, r_now: f64) -> Option<u8> {
        let ring = pl.ring(p, pinned, r_now)?;
        let area = matches!(pl.shape, Shape::Area { .. });
        (r_now > 0.0 || (!area && ring == 0)).then_some(ring)
    }

    /// The place an end at `p` uses, if one exists: its pin while it still takes the end, else
    /// the place whose innermost ring holds it (a zone before an area, then the earliest made).
    pub(super) fn existing(&self, item: &str, end: End, p: (f64, f64), r_now: f64) -> Option<Pick> {
        if let Some(id) = self.pinned(item, end) {
            if let Some(ring) = self
                .get(id)
                .and_then(|pl| Self::ring_for(pl, p, true, r_now))
            {
                return Some(Pick {
                    id: id.to_string(),
                    ring,
                });
            }
        }
        self.live()
            .filter_map(|(id, pl)| {
                let ring = Self::ring_for(pl, p, false, r_now)?;
                let area = matches!(pl.shape, Shape::Area { .. });
                Some(((ring, area, pl.age(id)), id))
            })
            .min_by(|a, b| a.0.cmp(&b.0))
            .map(|((ring, _, _), id)| Pick {
                id: id.clone(),
                ring,
            })
    }

    pub(super) fn make_area(
        &mut self,
        p: (f64, f64),
        r_now: f64,
        provisional: bool,
        now_ms: i64,
        rng: &mut impl RngCore,
    ) -> Result<String, PlaceError> {
        if self.full() {
            return Err(PlaceError::Full);
        }
        let (lat, lon) = moved_in_disc(p, offset_m(r_now), rng);
        let reuse = reuse_base_m(r_now) + (2.0 * unit(rng) - 1.0) * 0.1 * r_now;
        let id = new_id(rng);
        self.places.insert(
            id.clone(),
            Entry::Live(Place {
                lat,
                lon,
                shape: Shape::Area {
                    reuse,
                    made_r: r_now,
                },
                made_ms: now_ms,
                changed_ms: now_ms,
                provisional,
            }),
        );
        Ok(id)
    }

    /// The places hiding the start and finish of `item` (its real first and last positions),
    /// making an area where none fits, the finish first (the fix is surest there). With `pulled`
    /// (the list has been pulled since the app started) both ends are pinned; otherwise a new
    /// area is provisional and nothing is pinned. Fails closed on any input out of range or an
    /// end its circle would not cover with the margin.
    #[allow(clippy::too_many_arguments)]
    pub fn choose(
        &mut self,
        item: &str,
        start: (f64, f64),
        finish: (f64, f64),
        r_now: f64,
        pulled: bool,
        now_ms: i64,
        rng: &mut impl RngCore,
    ) -> Result<Chosen, PlaceError> {
        if !valid_pos(start) || !valid_pos(finish) || !valid_hide(r_now) || item.is_empty() {
            return Err(PlaceError::OutOfRange);
        }
        // Checked on a copy, so a refusal leaves the list as it was.
        let mut s = self.clone();
        let mut pick = |end: End, p: (f64, f64), s: &mut Self| -> Result<_, PlaceError> {
            match s.existing(item, end, p, r_now) {
                Some(pick) => Ok(Some(pick)),
                None if r_now > 0.0 => s
                    .make_area(p, r_now, !pulled, now_ms, rng)
                    .map(|id| Some(Pick { id, ring: 0 })),
                None => Ok(None),
            }
        };
        let finish_id = pick(End::Finish, finish, &mut s)?;
        let start_id = pick(End::Start, start, &mut s)?;
        for (pick, p) in [(&start_id, start), (&finish_id, finish)] {
            if let Some(pick) = pick {
                let c = s
                    .circle_of(pick, Use::App, r_now)
                    .ok_or(PlaceError::NotFound)?;
                if c.radius_m - haversine_m((c.lat, c.lon), p) < 0.7 * r_now {
                    return Err(PlaceError::NotCovered);
                }
            }
        }
        *self = s;
        let provisional = |s: &Self, pick: &Option<Pick>| {
            pick.as_ref()
                .and_then(|i| s.get(&i.id))
                .is_some_and(|p| p.provisional)
        };
        if pulled {
            for (end, pick) in [(End::Start, &start_id), (End::Finish, &finish_id)] {
                if pick.is_some() && !provisional(self, pick) {
                    self.set_pin(item, end, pick.as_ref().map(|p| p.id.clone()), now_ms);
                }
            }
            // An end moved by an edit may have left an area no other pin uses.
            self.remove_unused(now_ms);
        }
        Ok(Chosen {
            start: start_id,
            finish: finish_id,
        })
    }

    pub(super) fn set_pin(&mut self, item: &str, end: End, place: Option<String>, now_ms: i64) {
        let k = pin_key(item, end);
        if self.pins.get(&k).is_some_and(|p| p.place == place) {
            return;
        }
        let at_ms = self
            .pins
            .get(&k)
            .map_or(now_ms, |p| p.at_ms.max(now_ms - 1) + 1);
        self.pins.insert(k, Pin { place, at_ms });
    }

    /// `to` was made from `from` (a split, a merge, a recording joined with an imported copy):
    /// its `end` uses the place `from`'s did, so sharing it shows the same circle. An end
    /// `to` already has stays.
    pub fn carry(&mut self, from: &str, end: End, to: &str, now_ms: i64) {
        if self.pinned(to, end).is_some() {
            return;
        }
        if let Some(place) = self.pinned(from, end).map(str::to_string) {
            self.set_pin(to, end, Some(place), now_ms);
        }
    }

    /// An item was deleted: its pins go, and so does any area no pin uses any more.
    pub fn unpin(&mut self, item: &str, now_ms: i64) {
        for end in [End::Start, End::Finish] {
            if self.pinned(item, end).is_some() {
                self.set_pin(item, end, None, now_ms);
            }
        }
        self.remove_unused(now_ms);
    }
}
