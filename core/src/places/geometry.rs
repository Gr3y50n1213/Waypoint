//! Sizes and positions of places (ADR 0032).

use super::*;
use crate::stats::haversine_m;
use rand_core::RngCore;

/// How far an area's centre is moved from the end that made it.
pub fn offset_m(r: f64) -> f64 {
    (0.25 * r).max(50.0)
}

/// The reuse radius before its secret move.
pub(super) fn reuse_base_m(r: f64) -> f64 {
    offset_m(r) + (0.45 * r).max(80.0)
}

/// The largest the secret move can make the reuse radius.
pub(super) fn reuse_max_m(r: f64) -> f64 {
    reuse_base_m(r) + 0.1 * r
}

/// How many outer rings a place has. An end a little past a place's reuse edge (a late GPS lock
/// down the street) uses the same place with a wider circle on the same centre, rather than a new
/// area of its own: new areas made around such starts, in every direction, would average back to
/// the home (found by the attack simulation, 2026-11-26).
pub const RINGS: u8 = 2;

/// The width of each outer ring.
pub(super) fn ring_m(r: f64) -> f64 {
    (0.45 * r).max(80.0)
}

/// A point `dist` metres from `at` towards `bearing` (radians).
pub(super) fn moved(at: (f64, f64), dist: f64, bearing: f64) -> (f64, f64) {
    let d = dist / crate::stats::EARTH_RADIUS_M;
    let (p1, l1) = (at.0.to_radians(), at.1.to_radians());
    let p2 = (p1.sin() * d.cos() + p1.cos() * d.sin() * bearing.cos()).asin();
    let l2 = l1 + (bearing.sin() * d.sin() * p1.cos()).atan2(d.cos() - p1.sin() * p2.sin());
    let mut lon = l2.to_degrees();
    if lon > 180.0 {
        lon -= 360.0;
    } else if lon < -180.0 {
        lon += 360.0;
    }
    (p2.to_degrees().clamp(-90.0, 90.0), lon)
}

/// A number from 0 to 1 from the random source.
pub(super) fn unit(rng: &mut impl RngCore) -> f64 {
    (rng.next_u64() >> 11) as f64 / (1u64 << 53) as f64
}

/// A point moved evenly over the disc of `radius` around `at`.
pub(super) fn moved_in_disc(at: (f64, f64), radius: f64, rng: &mut impl RngCore) -> (f64, f64) {
    let dist = unit(rng).sqrt() * radius;
    moved(at, dist, unit(rng) * std::f64::consts::TAU)
}

pub(super) fn new_id(rng: &mut impl RngCore) -> String {
    let mut b = [0u8; 16];
    rng.fill_bytes(&mut b);
    b.iter().map(|x| format!("{x:02x}")).collect()
}

impl Place {
    pub(super) fn centre(&self) -> (f64, f64) {
        (self.lat, self.lon)
    }

    /// How wide each outer ring of this place is under the hide distance `r_now`.
    pub(super) fn ring_m(&self, r_now: f64) -> f64 {
        match self.shape {
            Shape::Zone { .. } => ring_m(r_now),
            Shape::Area { made_r, .. } => ring_m(made_r),
        }
    }

    /// Which ring of this place an end at `p` falls in, if any: 0 anywhere inside a zone or
    /// within an area's secret reuse radius, then up to [RINGS] outer rings, each [ring_m] wide.
    /// `pinned`: an area's rings reach their largest, so a pinned end moved a little by an edit
    /// keeps its place (the margin still holds).
    pub(super) fn ring(&self, p: (f64, f64), pinned: bool, r_now: f64) -> Option<u8> {
        let d = haversine_m(self.centre(), p);
        let inner = self.inner_m(pinned);
        let w = self.ring_m(r_now);
        (0..=RINGS).find(|n| d <= inner + f64::from(*n) * w)
    }

    /// The radius of ring 0.
    pub(super) fn inner_m(&self, pinned: bool) -> f64 {
        match self.shape {
            Shape::Zone { r, .. } => r,
            Shape::Area { reuse, made_r } => {
                if pinned {
                    reuse_max_m(made_r)
                } else {
                    reuse
                }
            }
        }
    }

    /// How far from its centre this place takes an end at all.
    pub(super) fn reach_m(&self, r_now: f64) -> f64 {
        self.inner_m(false) + f64::from(RINGS) * self.ring_m(r_now)
    }

    /// Its circle for `usage` under the hide distance `r_now`, for an end in `ring`: the same
    /// centre for every ring, so a wider ring shows nothing new.
    pub fn circle(&self, usage: Use, r_now: f64, ring: u8) -> Circle {
        let grow = f64::from(ring.min(RINGS)) * self.ring_m(r_now);
        let radius_m = match (&self.shape, usage) {
            (Shape::Zone { r, .. }, Use::File) => r + grow + 1.5 * r_now,
            (Shape::Zone { r, .. }, Use::App) => r + grow + r_now,
            (Shape::Zone { r, .. }, Use::Public { min_m }) => (r + grow + r_now).max(min_m),
            (Shape::Area { made_r, .. }, u) => {
                let k = reuse_max_m(*made_r) + grow + 0.7 * made_r.max(r_now);
                match u {
                    Use::App => k,
                    Use::Public { min_m } => k.max(min_m),
                    Use::File => 1.25 * k,
                }
            }
        };
        Circle {
            lat: self.lat,
            lon: self.lon,
            radius_m,
        }
    }

    pub(super) fn valid(&self) -> bool {
        valid_pos(self.centre())
            && self.made_ms >= 0
            && self.changed_ms >= self.made_ms
            && match &self.shape {
                Shape::Zone { r, name } => {
                    r.is_finite() && *r > 0.0 && *r <= MAX_ZONE_M && name.chars().count() <= 80
                }
                Shape::Area { reuse, made_r } => {
                    valid_hide(*made_r)
                        && reuse.is_finite()
                        && *reuse >= reuse_base_m(*made_r) - 0.1 * made_r - 1e-6
                        && *reuse <= reuse_max_m(*made_r) + 1e-6
                }
            }
    }

    /// Order for "the earliest made".
    pub(super) fn age(&self, id: &str) -> (i64, String) {
        (self.made_ms, id.to_string())
    }
}

impl Circle {
    pub fn contains(&self, p: (f64, f64)) -> bool {
        haversine_m((self.lat, self.lon), p) <= self.radius_m
    }

    /// Whether the straight line between two points passes through the circle (on a flat map
    /// around it, exact enough at these sizes).
    pub fn crossed_by(&self, a: (f64, f64), b: (f64, f64)) -> bool {
        let k = self.lat.to_radians().cos();
        let x = |lon: f64| (lon - self.lon).to_radians() * crate::stats::EARTH_RADIUS_M * k;
        let y = |lat: f64| (lat - self.lat).to_radians() * crate::stats::EARTH_RADIUS_M;
        let (ax, ay, bx, by) = (x(a.1), y(a.0), x(b.1), y(b.0));
        let (dx, dy) = (bx - ax, by - ay);
        let len2 = dx * dx + dy * dy;
        let t = if len2 == 0.0 {
            0.0
        } else {
            ((-ax * dx - ay * dy) / len2).clamp(0.0, 1.0)
        };
        let (px, py) = (ax + t * dx, ay + t * dy);
        px * px + py * py <= self.radius_m * self.radius_m
    }
}
