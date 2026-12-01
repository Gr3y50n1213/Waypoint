//! **Places: the privacy zones and the automatic private start areas, in one list** (ADR 0032).
//!
//! Hiding each activity's start and end with its own circle lets someone who collects many
//! activities from one home fit the home. Instead every end is hidden by a *place*: a privacy
//! zone the person drew, or an area made for them the first time a route started or ended there.
//! Every later route from the same place is hidden by the same circle, on every phone of the
//! account (the list travels in the sealed backup as one item and merges entry by entry).
//!
//! Sizes, for the hide distance `R` (metres) the area was made under:
//! - its centre is moved evenly over a disc of radius `a = max(0.25 R, 50 m)` from the end that
//!   made it (the system random source);
//! - an end within the reuse radius `rho = a + max(0.45 R, 80 m)`, moved by a secret amount within
//!   `0.1 R` kept with the area, uses it, so the reuse edge cannot be read from the rule;
//! - its circle has radius `k = rho_max + 0.7 * max(R made, R now)`, so the route reappears at
//!   least `0.7 R` from any end that uses it;
//! - an end a little past the reuse radius (a late GPS lock down the street) falls in one of
//!   [RINGS] outer rings, each `max(0.45 R, 80 m)` wide, and uses the same place with its circle
//!   grown by as much, on the same centre: a new area there would be centred near that start,
//!   and such areas in every direction average back to the home.
//!
//! A zone hides an end anywhere inside it by its own circle grown by `R` (files and Health
//! Connect by 1.5 `R`), the same for every route.
//!
//! Nothing here is ever logged: `Debug` prints counts only.

mod choose;
mod edit;
mod geometry;
mod merge;

pub use choose::{Chosen, Pick};
pub use geometry::offset_m;
pub use geometry::RINGS;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// One day in ms: a time further ahead than this of the receiving phone's clock is clamped.
pub const DAY_MS: i64 = 86_400_000;
/// More than any real list; a copy with more is refused rather than kept. Places counts the
/// live ones; what is left of removed ones counts on its own, the oldest dropped past
/// `MAX_GONE` (review L4), so a long-used list never fills up with removals.
pub const MAX_PLACES: usize = 20_000;
pub const MAX_GONE: usize = 100_000;
pub const MAX_PINS: usize = 400_000;
/// The largest hide distance and zone radius accepted.
pub const MAX_HIDE_M: f64 = 2_000.0;
pub const MAX_ZONE_M: f64 = 5_000.0;
/// The hide distance when the person has not chosen one.
pub const DEFAULT_HIDE_M: f64 = 200.0;
/// How far a zone's saved centre is moved from the person's pin, as a share of its radius.
const ZONE_OFFSET_SHARE: f64 = 0.25;

/// What a place is.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Shape {
    /// A privacy zone the person drew: its radius and name.
    Zone { r: f64, name: String },
    /// An area made for the person: its secret reuse radius and the hide distance it was made
    /// under.
    Area { reuse: f64, made_r: f64 },
}

/// A place that is in use.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Place {
    /// The saved centre, already moved; the real point is never kept.
    pub lat: f64,
    pub lon: f64,
    pub shape: Shape,
    pub made_ms: i64,
    pub changed_ms: i64,
    /// Made before the list was pulled since the app started: never pinned, settled after the
    /// pull, never sent in the backup.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub provisional: bool,
}

/// Why a place was removed. Ordered so that, on equal times, the merge picks the same one.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Removed {
    /// No pin used it any more. Another phone's pin brings it back.
    Unused,
    /// The person removed it.
    Forgotten,
}

/// One entry of the list: a place, or what is left of a removed one (no position).
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Entry {
    Live(Place),
    Gone { why: Removed, at_ms: i64 },
}

/// Which place one end of an item uses, the same on every phone. `place: None` is a removed pin.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pin {
    pub place: Option<String>,
    pub at_ms: i64,
}

/// Which end of an item.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum End {
    Start,
    Finish,
}

/// What a circle is for: the app's own routes, public items (with their minimum radius), or a
/// file or Health Connect record (larger, so comparing it with the app's shows nothing more).
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Use {
    App,
    Public { min_m: f64 },
    File,
}

/// A circle to keep a track out of.
#[derive(Clone, Copy, PartialEq)]
pub struct Circle {
    pub lat: f64,
    pub lon: f64,
    pub radius_m: f64,
}

impl std::fmt::Debug for Circle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Circle(..)")
    }
}

#[derive(Debug, PartialEq, thiserror::Error)]
pub enum PlaceError {
    #[error("a position or distance is out of range")]
    OutOfRange,
    #[error("an end is not inside its circle with the margin")]
    NotCovered,
    #[error("the list is full")]
    Full,
    #[error("no such place")]
    NotFound,
}

/// The whole list, kept as JSON in the phone's encrypted database.
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Places {
    places: BTreeMap<String, Entry>,
    /// Keyed by `<item>|s` and `<item>|e`.
    pins: BTreeMap<String, Pin>,
}

impl std::fmt::Debug for Places {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Places({} entries, {} pins)",
            self.places.len(),
            self.pins.len()
        )
    }
}

pub(super) fn pin_key(item: &str, end: End) -> String {
    match end {
        End::Start => format!("{item}|s"),
        End::Finish => format!("{item}|e"),
    }
}

pub(super) fn valid_pos(p: (f64, f64)) -> bool {
    p.0.is_finite()
        && p.1.is_finite()
        && (-90.0..=90.0).contains(&p.0)
        && (-180.0..=180.0).contains(&p.1)
}

pub(super) fn valid_hide(r: f64) -> bool {
    r.is_finite() && (0.0..=MAX_HIDE_M).contains(&r)
}

pub(super) fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

impl Places {
    pub fn to_json(&self) -> Vec<u8> {
        serde_json::to_vec(self).expect("the list always serialises")
    }

    /// The copy that goes into the backup: provisional areas stay on this phone.
    pub fn for_backup(&self) -> Vec<u8> {
        let mut c = self.clone();
        c.places
            .retain(|_, e| !matches!(e, Entry::Live(p) if p.provisional));
        c.to_json()
    }

    /// Reads a list, refusing it whole if any entry is malformed or out of range (fail closed).
    pub fn from_json(b: &[u8]) -> Option<Self> {
        let p: Places = serde_json::from_slice(b).ok()?;
        let ok = p.within_caps()
            && p.places.iter().all(|(id, e)| {
                valid_id(id)
                    && match e {
                        Entry::Live(pl) => pl.valid(),
                        Entry::Gone { at_ms, .. } => *at_ms >= 0,
                    }
            })
            && p.pins.iter().all(|(k, pin)| {
                k.len() <= 160
                    && (k.ends_with("|s") || k.ends_with("|e"))
                    && pin.at_ms >= 0
                    && pin.place.as_deref().is_none_or(valid_id)
            });
        ok.then_some(p)
    }

    /// Within every cap, as a stored or received list must be.
    pub(super) fn within_caps(&self) -> bool {
        let live = self.live().count();
        live <= MAX_PLACES && self.places.len() - live <= MAX_GONE && self.pins.len() <= MAX_PINS
    }

    /// Whether another live place still fits.
    pub(super) fn full(&self) -> bool {
        self.live().count() >= MAX_PLACES
    }

    pub(super) fn live(&self) -> impl Iterator<Item = (&String, &Place)> {
        self.places.iter().filter_map(|(id, e)| match e {
            Entry::Live(p) => Some((id, p)),
            Entry::Gone { .. } => None,
        })
    }

    pub fn get(&self, id: &str) -> Option<&Place> {
        match self.places.get(id) {
            Some(Entry::Live(p)) => Some(p),
            _ => None,
        }
    }

    /// The zones, with their ids (for the zones page and for routes passing through).
    pub fn zones(&self) -> Vec<(&String, &Place)> {
        self.live()
            .filter(|(_, p)| matches!(p.shape, Shape::Zone { .. }))
            .collect()
    }

    /// The automatic areas, with their ids (the zones page lists them as "made for you").
    pub fn areas(&self) -> Vec<(&String, &Place)> {
        self.live()
            .filter(|(_, p)| matches!(p.shape, Shape::Area { .. }))
            .collect()
    }

    /// Every place's widest circle for `usage`: live share hides every point inside any of them.
    pub fn all_circles(&self, usage: Use, r_now: f64) -> Vec<Circle> {
        let ring = if r_now > 0.0 { RINGS } else { 0 };
        self.live()
            .map(|(_, p)| p.circle(usage, r_now, ring))
            .collect()
    }

    /// The circle of a chosen end.
    pub fn circle_of(&self, pick: &Pick, usage: Use, r_now: f64) -> Option<Circle> {
        Some(self.get(&pick.id)?.circle(usage, r_now, pick.ring))
    }

    pub(super) fn pinned(&self, item: &str, end: End) -> Option<&str> {
        self.pins.get(&pin_key(item, end))?.place.as_deref()
    }
}
