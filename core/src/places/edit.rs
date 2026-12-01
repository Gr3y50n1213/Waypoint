//! The person's own changes: zones added, changed or removed, areas forgotten (ADR 0032).

use super::geometry::*;
use super::*;
use rand_core::RngCore;

impl Places {
    /// Brings in a zone the app kept before the places list, with its saved (already moved)
    /// centre and its id, once. A zone already here under that id is left as it is.
    pub fn import_zone(
        &mut self,
        id: &str,
        centre: (f64, f64),
        r: f64,
        name: &str,
        now_ms: i64,
    ) -> Result<(), PlaceError> {
        if !valid_id(id) || !valid_pos(centre) || !r.is_finite() || r <= 0.0 || r > MAX_ZONE_M {
            return Err(PlaceError::OutOfRange);
        }
        if self.places.contains_key(id) {
            return Ok(());
        }
        if self.full() {
            return Err(PlaceError::Full);
        }
        self.places.insert(
            id.to_string(),
            Entry::Live(Place {
                lat: centre.0,
                lon: centre.1,
                shape: Shape::Zone {
                    r,
                    name: name.chars().take(80).collect(),
                },
                made_ms: now_ms,
                changed_ms: now_ms,
                provisional: false,
            }),
        );
        Ok(())
    }

    /// Adds a zone around the person's pin, its centre moved a little at random; a pin inside an
    /// area's reuse radius turns that area into the zone (same id and centre, the zone widened if
    /// need be so the pin is well inside), so old and new shares of the place agree. Returns the
    /// zone's id; its radius may be larger than asked.
    pub fn add_zone(
        &mut self,
        pin: (f64, f64),
        r: f64,
        name: &str,
        now_ms: i64,
        rng: &mut impl RngCore,
    ) -> Result<String, PlaceError> {
        if !valid_pos(pin) || !r.is_finite() || r <= 0.0 || r > MAX_ZONE_M {
            return Err(PlaceError::OutOfRange);
        }
        let name: String = name.chars().take(80).collect();
        // A pin an area already hides: the zone takes that area over (same id and centre), so
        // the place keeps one circle (second review, M5). An area made at a wide hide distance
        // can be centred far from the place, so the zone is widened until the pin is as far
        // inside it as a new zone's (review H1); past the largest zone it is made on its own.
        let area = self
            .areas()
            .into_iter()
            .filter(|(_, a)| a.ring(pin, false, 0.0) == Some(0))
            .map(|(id, a)| (id, a, crate::stats::haversine_m(a.centre(), pin)))
            .filter(|(_, _, d)| *d / ZONE_OFFSET_SHARE <= MAX_ZONE_M)
            .min_by_key(|(id, a, _)| a.age(id))
            .map(|(id, a, d)| (id.clone(), a.centre(), d));
        let mut r = r;
        let (id, (lat, lon), made_ms) = match area {
            Some((id, c, d)) => {
                r = r.max(d / ZONE_OFFSET_SHARE);
                let made = self.get(&id).map_or(now_ms, |p| p.made_ms);
                (id, c, made)
            }
            None => {
                if self.full() {
                    return Err(PlaceError::Full);
                }
                (
                    new_id(rng),
                    moved_in_disc(pin, ZONE_OFFSET_SHARE * r, rng),
                    now_ms,
                )
            }
        };
        self.places.insert(
            id.clone(),
            Entry::Live(Place {
                lat,
                lon,
                shape: Shape::Zone { r, name },
                made_ms,
                changed_ms: now_ms.max(made_ms),
                provisional: false,
            }),
        );
        Ok(id)
    }

    /// Changes a zone's radius or name; its centre stays.
    pub fn update_zone(
        &mut self,
        id: &str,
        r: f64,
        name: &str,
        now_ms: i64,
    ) -> Result<(), PlaceError> {
        if !r.is_finite() || r <= 0.0 || r > MAX_ZONE_M {
            return Err(PlaceError::OutOfRange);
        }
        match self.places.get_mut(id) {
            Some(Entry::Live(p)) if matches!(p.shape, Shape::Zone { .. }) => {
                p.shape = Shape::Zone {
                    r,
                    name: name.chars().take(80).collect(),
                };
                p.changed_ms = now_ms.max(p.changed_ms + 1);
                Ok(())
            }
            _ => Err(PlaceError::NotFound),
        }
    }

    /// Removes a zone. Its centre stays as an area (same id), so the items pinned to it keep
    /// their circle and a later start there does not make a fresh one; with nothing pinned to it
    /// the area goes too.
    pub fn remove_zone(
        &mut self,
        id: &str,
        r_now: f64,
        now_ms: i64,
        rng: &mut impl RngCore,
    ) -> Result<(), PlaceError> {
        if !valid_hide(r_now) {
            return Err(PlaceError::OutOfRange);
        }
        let made_r = if r_now > 0.0 { r_now } else { DEFAULT_HIDE_M };
        let reuse = reuse_base_m(made_r) + (2.0 * unit(rng) - 1.0) * 0.1 * made_r;
        match self.places.get_mut(id) {
            Some(Entry::Live(p)) if matches!(p.shape, Shape::Zone { .. }) => {
                p.shape = Shape::Area { reuse, made_r };
                p.changed_ms = now_ms.max(p.changed_ms + 1);
            }
            _ => return Err(PlaceError::NotFound),
        }
        self.remove_unused(now_ms);
        Ok(())
    }

    /// The person forgets an area: it is removed on every phone, with the pins that used it.
    pub fn forget(&mut self, id: &str, now_ms: i64) -> Result<(), PlaceError> {
        let at = match self.places.get(id) {
            Some(Entry::Live(p)) if matches!(p.shape, Shape::Area { .. }) => {
                now_ms.max(p.changed_ms + 1)
            }
            _ => return Err(PlaceError::NotFound),
        };
        self.places.insert(
            id.to_string(),
            Entry::Gone {
                why: Removed::Forgotten,
                at_ms: at,
            },
        );
        let using: Vec<String> = self
            .pins
            .iter()
            .filter(|(_, p)| p.place.as_deref() == Some(id))
            .map(|(k, _)| k.clone())
            .collect();
        for k in using {
            let at_ms = self.pins[&k].at_ms.max(now_ms - 1) + 1;
            self.pins.insert(k, Pin { place: None, at_ms });
        }
        Ok(())
    }
}
