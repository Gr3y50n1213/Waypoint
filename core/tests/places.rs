//! ADR 0032: the places list (zones and automatic areas). Positions are in the simulated Paris
//! test area.

use rand_core::{impls, RngCore};
use waypoint_core::places::{offset_m, Pick, Places, Shape, Use, DAY_MS};
use waypoint_core::stats::haversine_m;

/// A repeatable random source for tests (splitmix64).
struct Seq(u64);
impl RngCore for Seq {
    fn next_u32(&mut self) -> u32 {
        self.next_u64() as u32
    }
    fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn fill_bytes(&mut self, d: &mut [u8]) {
        impls::fill_bytes_via_next(self, d)
    }
    fn try_fill_bytes(&mut self, d: &mut [u8]) -> Result<(), rand_core::Error> {
        self.fill_bytes(d);
        Ok(())
    }
}

const HOME: (f64, f64) = (48.6059, 2.0167);
const T0: i64 = 1_767_254_400_000;

/// A point `m` metres north and `e` metres east of `p`.
fn off(p: (f64, f64), n: f64, e: f64) -> (f64, f64) {
    (
        p.0 + n / 111_195.0,
        p.1 + e / (111_195.0 * p.0.to_radians().cos()),
    )
}

fn circle_of(pl: &Places, pick: &Option<Pick>, r: f64) -> waypoint_core::places::Circle {
    pl.circle_of(pick.as_ref().unwrap(), Use::App, r).unwrap()
}

fn id_of(pick: &Option<Pick>) -> String {
    pick.as_ref().unwrap().id.clone()
}

#[test]
fn a_loop_from_home_uses_one_area_with_the_sizes_of_the_adr() {
    let mut pl = Places::default();
    let mut rng = Seq(1);
    let c = pl
        .choose("a1", off(HOME, 3.0, 0.0), HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    assert_eq!(c.start, c.finish, "both ends in one area");
    let area = pl.get(&id_of(&c.finish)).unwrap();
    assert!(
        haversine_m((area.lat, area.lon), HOME) <= 50.0 + 1e-6,
        "moved at most a"
    );
    assert!(
        (area.circle(Use::App, 200.0, 0).radius_m - 300.0).abs() < 1e-6,
        "k = 300 at 200 m"
    );
    assert!((area.circle(Use::File, 200.0, 0).radius_m - 375.0).abs() < 1e-6);
    assert!((area.circle(Use::Public { min_m: 500.0 }, 200.0, 0).radius_m - 500.0).abs() < 1e-6);
    assert_eq!(pl.areas().len(), 1);
}

#[test]
fn later_routes_from_the_same_place_reuse_its_area_and_far_ones_get_their_own() {
    let mut pl = Places::default();
    let mut rng = Seq(2);
    let first = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    // 60 m away is inside every reuse radius (at least 120 m at 200 m less the move of 50 m).
    let near = off(HOME, 60.0 - 50.0, 0.0);
    let second = pl
        .choose("a2", near, near, 200.0, true, T0 + 1, &mut rng)
        .unwrap();
    assert_eq!(first.finish, second.finish);
    // 2 km away: its own area.
    let far = off(HOME, 2_000.0, 0.0);
    let third = pl
        .choose("a3", far, far, 200.0, true, T0 + 2, &mut rng)
        .unwrap();
    assert_ne!(first.finish, third.finish);
    assert_eq!(pl.areas().len(), 2);
}

#[test]
fn every_end_lies_inside_its_circle_with_the_margin_even_at_the_poles_and_the_date_line() {
    for (i, at) in [
        HOME,
        (89.99, 10.0),
        (-89.99, -170.0),
        (0.0, 180.0),
        (12.0, -180.0),
    ]
    .into_iter()
    .enumerate()
    {
        for r in [100.0, 200.0, 400.0, 800.0] {
            let mut pl = Places::default();
            let mut rng = Seq(10 + i as u64);
            let s = off(at, -40.0, 30.0);
            let s = (s.0.clamp(-90.0, 90.0), s.1.clamp(-180.0, 180.0));
            let c = pl.choose("x", s, at, r, true, T0, &mut rng).unwrap();
            for (id, p) in [(&c.start, s), (&c.finish, at)] {
                let k = circle_of(&pl, id, r);
                assert!(
                    k.radius_m - haversine_m((k.lat, k.lon), p) >= 0.7 * r - 1e-6,
                    "margin at {i} r={r}"
                );
            }
        }
    }
}

#[test]
fn input_out_of_range_shares_nothing() {
    let mut pl = Places::default();
    let mut rng = Seq(3);
    for bad in [
        (f64::NAN, 0.0),
        (91.0, 0.0),
        (0.0, 180.5),
        (f64::INFINITY, 1.0),
    ] {
        assert!(pl
            .choose("x", bad, HOME, 200.0, true, T0, &mut rng)
            .is_err());
        assert!(pl
            .choose("x", HOME, bad, 200.0, true, T0, &mut rng)
            .is_err());
    }
    for r in [-1.0, f64::NAN, 1e9] {
        assert!(pl.choose("x", HOME, HOME, r, true, T0, &mut rng).is_err());
    }
    assert_eq!(pl, Places::default(), "nothing made on a refusal");
}

#[test]
fn a_pinned_end_keeps_its_place_even_when_an_earlier_one_arrives() {
    // Two phones before their first sync each make an area for one place; one shares an
    // activity from it. After the merge that activity still uses its own area, not the earlier.
    let mut rng = Seq(4);
    let mut a = Places::default();
    let mut b = Places::default();
    let ca = a
        .choose("old", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let cb = b
        .choose("new", HOME, HOME, 200.0, true, T0 + 5, &mut rng)
        .unwrap();
    assert_ne!(ca.finish, cb.finish);
    b.merge(&a, T0 + 10).unwrap();
    let again = b
        .choose("new", HOME, HOME, 200.0, true, T0 + 11, &mut rng)
        .unwrap();
    assert_eq!(again.finish, cb.finish, "the pin holds");
    // A new activity there takes the earliest made.
    let fresh = b
        .choose("fresh", HOME, HOME, 200.0, true, T0 + 12, &mut rng)
        .unwrap();
    assert_eq!(fresh.finish, ca.finish);
}

#[test]
fn merging_is_the_same_whichever_way_round_and_keeps_removals() {
    let mut rng = Seq(5);
    let mut a = Places::default();
    a.choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let far = off(HOME, 3_000.0, 0.0);
    a.choose("a2", far, far, 200.0, true, T0 + 1, &mut rng)
        .unwrap();
    let mut b = a.clone();
    // On b the person forgets the far area; on a a zone is added.
    let far_id = b
        .choose("a2", far, far, 200.0, true, T0 + 2, &mut rng)
        .unwrap()
        .finish
        .unwrap()
        .id;
    b.forget(&far_id, T0 + 3).unwrap();
    a.add_zone(off(HOME, 5_000.0, 0.0), 300.0, "Work", T0 + 4, &mut rng)
        .unwrap();
    let mut ab = a.clone();
    ab.merge(&b, T0 + 10).unwrap();
    let mut ba = b.clone();
    ba.merge(&a, T0 + 10).unwrap();
    assert_eq!(ab, ba);
    assert!(ab.get(&far_id).is_none(), "forgotten stays forgotten");
    assert_eq!(ab.zones().len(), 1);
    // Merging again changes nothing.
    let mut again = ab.clone();
    again.merge(&ba, T0 + 11).unwrap();
    assert_eq!(again, ab);
}

#[test]
fn a_time_far_in_the_future_is_clamped_not_dropped() {
    let mut rng = Seq(6);
    let mut ahead = Places::default();
    ahead
        .add_zone(HOME, 400.0, "Home", T0 + 30 * DAY_MS, &mut rng)
        .unwrap();
    let mut here = Places::default();
    here.merge(&ahead, T0).unwrap();
    let (_, z) = here.zones()[0];
    assert_eq!(z.changed_ms, T0 + DAY_MS);
    assert!(z.made_ms <= T0 + DAY_MS);
}

#[test]
fn an_area_no_pin_uses_is_removed_without_its_position() {
    let mut rng = Seq(7);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    pl.choose("a2", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    pl.unpin("a1", T0 + 1);
    assert!(pl.get(&id_of(&c.finish)).is_some(), "a2 still uses it");
    pl.unpin("a2", T0 + 2);
    assert!(pl.get(&id_of(&c.finish)).is_none());
    let json = String::from_utf8(pl.to_json()).unwrap();
    assert!(!json.contains("\"lat\""), "no position kept: {json}");
}

#[test]
fn a_removal_for_being_unused_gives_way_to_another_phones_pin() {
    let mut rng = Seq(8);
    let mut a = Places::default();
    let c = a
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let mut b = a.clone();
    // b shares a second activity from the place; a deletes the first.
    b.choose("a2", HOME, HOME, 200.0, true, T0 + 1, &mut rng)
        .unwrap();
    a.unpin("a1", T0 + 2);
    assert!(a.get(&id_of(&c.finish)).is_none());
    let mut ab = a.clone();
    ab.merge(&b, T0 + 3).unwrap();
    let mut ba = b.clone();
    ba.merge(&a, T0 + 3).unwrap();
    assert_eq!(ab, ba);
    assert!(ab.get(&id_of(&c.finish)).is_some(), "a2 keeps its circle");
}

#[test]
fn a_raised_hide_distance_widens_the_circle_on_the_same_centre_and_off_makes_no_areas() {
    let mut rng = Seq(9);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let small = circle_of(&pl, &c.finish, 200.0);
    let large = circle_of(&pl, &c.finish, 400.0);
    assert_eq!((small.lat, small.lon), (large.lat, large.lon));
    assert!((large.radius_m - (small.radius_m + 0.7 * 200.0)).abs() < 1e-6);
    // Lowering it again never shrinks below what the area was made with.
    assert!((circle_of(&pl, &c.finish, 100.0).radius_m - small.radius_m).abs() < 1e-6);
    // Off: no area made, no area used, only zones.
    let far = off(HOME, 4_000.0, 0.0);
    let off_ = pl.choose("a2", far, far, 0.0, true, T0, &mut rng).unwrap();
    assert_eq!((off_.start, off_.finish), (None, None));
    let home_off = pl
        .choose("a3", HOME, HOME, 0.0, true, T0, &mut rng)
        .unwrap();
    assert_eq!(
        home_off.finish, None,
        "areas count only while the hide distance is on"
    );
    let z = pl.add_zone(far, 300.0, "", T0, &mut rng).unwrap();
    let in_zone = pl.choose("a4", far, far, 0.0, true, T0, &mut rng).unwrap();
    assert_eq!(
        in_zone.finish.as_ref().map(|p| p.id.as_str()),
        Some(z.as_str())
    );
}

#[test]
fn an_end_anywhere_in_a_zone_uses_the_zone_right_up_to_its_edge() {
    let mut rng = Seq(10);
    let mut pl = Places::default();
    let z = pl.add_zone(HOME, 400.0, "Home", T0, &mut rng).unwrap();
    let (lat, lon) = {
        let p = pl.get(&z).unwrap();
        (p.lat, p.lon)
    };
    let edge = off((lat, lon), 399.0, 0.0);
    let c = pl
        .choose("a1", edge, edge, 200.0, true, T0, &mut rng)
        .unwrap();
    assert_eq!(c.finish.as_ref().map(|p| p.id.as_str()), Some(z.as_str()));
    let k = circle_of(&pl, &c.finish, 200.0);
    assert!(k.radius_m - haversine_m((k.lat, k.lon), edge) >= 200.0 - 1e-6);
    assert!(pl.areas().is_empty());
}

#[test]
fn a_zone_drawn_over_an_area_takes_its_centre_and_a_removed_zone_stays_as_an_area() {
    let mut rng = Seq(11);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let area = pl.get(&id_of(&c.finish)).unwrap().clone();
    let z = pl
        .add_zone(off(HOME, 20.0, 0.0), 300.0, "Home", T0 + 1, &mut rng)
        .unwrap();
    assert_eq!(
        Some(z.clone()),
        c.finish.as_ref().map(|p| p.id.clone()),
        "same id"
    );
    let zone = pl.get(&z).unwrap();
    assert_eq!((zone.lat, zone.lon), (area.lat, area.lon), "same centre");
    pl.remove_zone(&z, 200.0, T0 + 2, &mut rng).unwrap();
    let back = pl
        .get(&z)
        .expect("a1 is pinned to it, so it stays as an area");
    assert_eq!((back.lat, back.lon), (area.lat, area.lon));
    assert_eq!(pl.areas().len(), 1);
    // A zone nothing is pinned to goes entirely.
    let w = pl
        .add_zone(off(HOME, 9_000.0, 0.0), 300.0, "", T0 + 3, &mut rng)
        .unwrap();
    pl.remove_zone(&w, 200.0, T0 + 4, &mut rng).unwrap();
    assert!(pl.get(&w).is_none());
}

#[test]
fn a_zone_drawn_where_an_area_hides_the_place_takes_it_over_widened_to_keep_it_inside() {
    // Review H1: an area made at a wide hide distance has its centre far from the place; a
    // small zone on that centre would leave the place outside it. Second review M5: a separate
    // zone instead would give the place two circles. So the zone takes the area over, widened.
    for (made_r, zone_r) in [(800.0, 200.0), (200.0, 100.0)] {
        let mut rng = Seq(12);
        let mut pl = Places::default();
        let c = pl
            .choose("a1", HOME, HOME, made_r, true, T0, &mut rng)
            .unwrap();
        let area = id_of(&c.finish);
        let z = pl.add_zone(HOME, zone_r, "Home", T0 + 1, &mut rng).unwrap();
        assert_eq!(z, area, "{made_r}/{zone_r}: one circle for the place");
        let zone = pl.get(&z).unwrap();
        let Shape::Zone { r, .. } = zone.shape else {
            panic!("a zone now");
        };
        assert!(r >= zone_r);
        let d = haversine_m((zone.lat, zone.lon), HOME);
        assert!(
            d <= 0.25 * r + 1e-6,
            "{made_r}/{zone_r}: pin {d} m from centre, zone {r}"
        );
        // Later routes from the place use the zone, with the hide distance on or Off.
        for r_now in [made_r, 0.0] {
            let later = pl
                .choose("a2", HOME, HOME, r_now, true, T0 + 2, &mut rng)
                .unwrap();
            assert_eq!(id_of(&later.start), z, "{made_r}/{zone_r} at {r_now}");
            pl.unpin("a2", T0 + 3);
        }
    }
}

#[test]
fn forgetting_an_area_drops_its_pins() {
    let mut rng = Seq(12);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let id = id_of(&c.finish);
    pl.forget(&id, T0 + 1).unwrap();
    assert!(pl.get(&id).is_none());
    let again = pl
        .choose("a1", HOME, HOME, 200.0, true, T0 + 2, &mut rng)
        .unwrap();
    assert_ne!(
        again.finish.as_ref().map(|p| p.id.as_str()),
        Some(id.as_str()),
        "a new area, not the forgotten"
    );
    assert!(pl.forget("nope", T0).is_err());
}

#[test]
fn before_the_pull_a_new_area_is_provisional_unpinned_and_stays_on_the_phone() {
    let mut rng = Seq(13);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, false, T0, &mut rng)
        .unwrap();
    let id = id_of(&c.finish);
    assert!(pl.get(&id).unwrap().provisional);
    let backup = Places::from_json(&pl.for_backup()).unwrap();
    assert!(backup.get(&id).is_none(), "never sent");
    // Another phone already has an area here: after the pull the provisional one goes.
    let mut other = Places::default();
    let theirs = other
        .choose("b1", HOME, HOME, 200.0, true, T0 - 10, &mut rng)
        .unwrap();
    pl.merge(&other, T0 + 1).unwrap();
    pl.settle(T0 + 1);
    assert!(pl.get(&id).is_none());
    let now = pl
        .choose("a1", HOME, HOME, 200.0, true, T0 + 2, &mut rng)
        .unwrap();
    assert_eq!(now.finish, theirs.finish);
    // Nothing covers a provisional area elsewhere: it becomes an ordinary one, then is removed
    // when it is still unused at its next use.
    let far = off(HOME, 7_000.0, 0.0);
    let p = pl
        .choose("a9", far, far, 200.0, false, T0, &mut rng)
        .unwrap();
    pl.settle(T0 + 3);
    assert!(!pl.get(&id_of(&p.finish)).unwrap().provisional);
}

#[test]
fn malformed_lists_are_refused_whole() {
    let mut rng = Seq(14);
    let mut pl = Places::default();
    pl.choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let good = String::from_utf8(pl.to_json()).unwrap();
    assert!(Places::from_json(good.as_bytes()).is_some());
    for bad in [
        good.replacen("\"lat\":", "\"lat\":91.0,\"x\":", 1),
        good.replacen("\"lat\":", "\"lat\":\"n\",\"x\":", 1),
        good.replacen("\"reuse\":", "\"reuse\":1e9,\"x\":", 1),
        "{\"places\":{\"bad id!\":{\"gone\":{\"why\":\"unused\",\"at_ms\":1}}},\"pins\":{}}".into(),
        "{\"places\":{},\"pins\":{\"x|q\":{\"place\":null,\"at_ms\":1}}}".into(),
        "not json".into(),
    ] {
        assert!(Places::from_json(bad.as_bytes()).is_none(), "{bad}");
    }
}

#[test]
fn debug_output_shows_no_positions() {
    let mut rng = Seq(15);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let text = format!("{pl:?} {:?}", circle_of(&pl, &c.finish, 200.0));
    assert!(!text.contains("48.") && !text.contains("2.0"), "{text}");
}

#[test]
fn a_finish_pinned_after_an_edit_moves_it_a_little_keeps_its_area() {
    let mut rng = Seq(16);
    let mut pl = Places::default();
    let c = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let a = pl.get(&id_of(&c.finish)).unwrap().clone();
    // Cropped: the end now lies just inside the largest reuse radius, past the secret one.
    let moved = off((a.lat, a.lon), 159.0, 0.0);
    let again = pl
        .choose("a1", moved, moved, 200.0, true, T0 + 1, &mut rng)
        .unwrap();
    assert_eq!(again.finish, c.finish);
}

/// The attack simulation of ADR 0032: realistic starts (a late lock 0 to 150 m out, fixes up to
/// 50 m off, ends within 5 m), many homes, hide distances 100 to 800 m, 40 and 400 activities.
/// The observer sees every circle and which end used it, and guesses the home as the centre of
/// the circle used most, or the mean of all centres weighted by use. Pass if
/// P(error < x) <= (x / a)^2 + 0.02 for x = 0.05 R and 0.1 R.
#[test]
fn many_activities_from_one_home_narrow_it_no_more_than_one_area_does() {
    let mut rng = Seq(99);
    let unit = |r: &mut Seq| (r.next_u64() >> 11) as f64 / (1u64 << 53) as f64;
    for r in [100.0, 200.0, 400.0, 800.0] {
        for n in [40usize, 400] {
            let homes = if n == 40 { 300 } else { 60 };
            let a = offset_m(r);
            let mut hits = [[0usize; 2]; 3];
            for h in 0..homes {
                let home = off(HOME, (h % 17) as f64 * 900.0, (h / 17) as f64 * 900.0);
                let mut pl = Places::default();
                let mut uses: std::collections::BTreeMap<String, usize> = Default::default();
                // Review M4: every start, its pick and the way the route heads off from it.
                let mut starts: Vec<(Pick, (f64, f64), f64)> = Vec::new();
                for i in 0..n {
                    let (ang, d) = (
                        unit(&mut rng) * std::f64::consts::TAU,
                        unit(&mut rng) * 150.0,
                    );
                    let s = off(home, d * ang.cos(), d * ang.sin());
                    let (ang2, e) = (
                        unit(&mut rng) * std::f64::consts::TAU,
                        unit(&mut rng).sqrt() * 50.0,
                    );
                    let s = off(s, e * ang2.cos(), e * ang2.sin());
                    let (ang3, f) = (unit(&mut rng) * std::f64::consts::TAU, unit(&mut rng) * 5.0);
                    let fin = off(home, f * ang3.cos(), f * ang3.sin());
                    let c = pl
                        .choose(&format!("i{i}"), s, fin, r, true, T0 + i as i64, &mut rng)
                        .unwrap();
                    if let Some(p) = &c.start {
                        starts.push((p.clone(), s, unit(&mut rng) * std::f64::consts::TAU));
                    }
                    for id in [c.start, c.finish].into_iter().flatten().map(|p| p.id) {
                        *uses.entry(id).or_default() += 1;
                    }
                }
                let centre = |id: &str| {
                    let p = pl.get(id).unwrap();
                    (p.lat, p.lon)
                };
                let most = uses.iter().max_by_key(|(_, n)| **n).unwrap().0;
                let total: usize = uses.values().sum();
                let mean = uses.iter().fold((0.0, 0.0), |acc, (id, k)| {
                    let c = centre(id);
                    let w = *k as f64 / total as f64;
                    (acc.0 + c.0 * w, acc.1 + c.1 * w)
                });
                // What a viewer sees of a start: where the route leaves its circle (here a straight
                // line from the start). Seen with each share's ring (its circle's size), starts far
                // from the centre (outer rings) lie on the far side of the place (review M4): guess
                // the place that way from the centre, at the offset's mean length.
                let by_ring = {
                    let c = centre(most);
                    let k = c.0.to_radians().cos();
                    let (mut n, mut e) = (0.0, 0.0);
                    for (p, s, th) in starts.iter().filter(|(p, _, _)| &p.id == most) {
                        if p.ring == 0 {
                            continue;
                        }
                        let radius = pl.circle_of(p, Use::App, r).unwrap().radius_m;
                        // The start relative to the centre, and the ray along its heading.
                        let (sn, se) = ((s.0 - c.0) * 111_195.0, (s.1 - c.1) * 111_195.0 * k);
                        let (dn, de) = (th.cos(), th.sin());
                        let b = sn * dn + se * de;
                        let t = -b + (b * b - (sn * sn + se * se - radius * radius)).sqrt();
                        let (xn, xe) = (sn + t * dn, se + t * de);
                        let len = (xn * xn + xe * xe).sqrt().max(1e-9);
                        n += xn / len;
                        e += xe / len;
                    }
                    let len = (n * n + e * e).sqrt();
                    if len < 1e-9 {
                        c
                    } else {
                        off(c, n / len * 2.0 * a / 3.0, e / len * 2.0 * a / 3.0)
                    }
                };
                for (g, guess) in [centre(most), mean, by_ring].into_iter().enumerate() {
                    let err = haversine_m(guess, home);
                    for (j, x) in [0.05 * r, 0.1 * r].into_iter().enumerate() {
                        if err < x {
                            hits[g][j] += 1;
                        }
                    }
                }
            }
            for (g, row) in hits.iter().enumerate() {
                for (j, x) in [0.05 * r, 0.1 * r].into_iter().enumerate() {
                    let p = row[j] as f64 / homes as f64;
                    let bound = (x / a).powi(2) + 0.02;
                    // The sample of homes adds its own noise: allow three standard errors.
                    let slack = 3.0 * (bound * (1.0 - bound) / homes as f64).sqrt();
                    if g == 2 {
                        // Where routes leave a circle not centred on the place points back
                        // toward it, whatever the circle's size (ADR 0032, point 6b): over tens
                        // of shares it gains little; over hundreds it narrows the place (measured
                        // 2026-11-26: R 200, 400 shares, within 20 m in about half the homes;
                        // showing every share at its widest circle did no better). Checked here
                        // for tens; the hundreds are the documented limit.
                        if n == 40 {
                            assert!(
                                p <= 1.5 * bound + slack,
                                "R {r}, {n} activities, ring and exit, x {x}: P {p:.3}"
                            );
                        }
                        continue;
                    }
                    assert!(
                        p <= bound + slack,
                        "R {r}, {n} activities, guess {g}, x {x}: P {p:.3} > {bound:.3}"
                    );
                }
            }
        }
    }
}

#[test]
fn a_late_start_down_the_street_uses_the_home_area_with_a_wider_circle_on_its_centre() {
    let mut rng = Seq(17);
    let mut pl = Places::default();
    let first = pl
        .choose("a1", HOME, HOME, 200.0, true, T0, &mut rng)
        .unwrap();
    let home = id_of(&first.finish);
    // A late lock 230 m down the street: past every reuse radius at 200 m (at most 160 m from
    // a centre at most 50 m away), inside the rings.
    let late = off(HOME, 0.0, 230.0);
    let c = pl
        .choose("a2", late, HOME, 200.0, true, T0 + 1, &mut rng)
        .unwrap();
    let start = c.start.clone().unwrap();
    assert_eq!(start.id, home, "no new area for it");
    assert!(start.ring >= 1);
    let wide = circle_of(&pl, &c.start, 200.0);
    let base = circle_of(&pl, &first.finish, 200.0);
    assert_eq!(
        (wide.lat, wide.lon),
        (base.lat, base.lon),
        "the same centre"
    );
    assert!(wide.radius_m - haversine_m((wide.lat, wide.lon), late) >= 0.7 * 200.0 - 1e-6);
    assert_eq!(pl.areas().len(), 1);
}
