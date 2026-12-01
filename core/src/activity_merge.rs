//! Two phones edited the same activity between syncs (ADR 0033). An activity's name, notes,
//! sport, effort and workout log travel inside the activity item (plan-e2.md: separate details
//! items are read but not written yet), so the merge splits each version into its details and
//! the rest (the "body": track, samples, laps and so on). The details merge field by field
//! (details_merge.rs); the body comes from the side that changed it. When both changed the body,
//! there is no merge, and today's rule stands.

use crate::details::Details;
use crate::model::Sport;
use crate::store::{decode_activity, encode_activity, ActivityId};
use crate::sync::fingerprint;

/// One version of an activity, split: its details and a fingerprint of everything else.
pub struct Split {
    pub details: Details,
    pub body: [u8; 32],
}

/// Splits an activity's stored bytes. None when they do not read.
pub fn split(id: &ActivityId, plain: &[u8]) -> Option<Split> {
    let (act, meta) = decode_activity(plain)?;
    let details = Details::of(id, &act, &meta, meta.extra.details_ms.unwrap_or(0));
    let (mut a, mut m) = (act, meta);
    a.name.clear();
    a.sport = Sport::Other;
    m.notes.clear();
    m.extra.variant.clear();
    m.extra.own_name.clear();
    m.effort = None;
    m.extra.workout = None;
    m.extra.details_ms = None;
    let body = fingerprint(&encode_activity(&a, &m).ok()?);
    Some(Split { details, body })
}

/// What is kept as the base of a later merge: the body's fingerprint, then the details.
pub fn base_of(id: &ActivityId, plain: &[u8]) -> Option<Vec<u8>> {
    let s = split(id, plain)?;
    let mut out = s.body.to_vec();
    out.extend(s.details.encode());
    Some(out)
}

fn read_base(base: &[u8]) -> Option<Split> {
    let body: [u8; 32] = base.get(..32)?.try_into().ok()?;
    Some(Split {
        details: Details::decode(base.get(32..)?)?,
        body,
    })
}

/// Merges `ours` (this phone's version) and `theirs` (the one that came down), both made from
/// the version kept as `base` ([`base_of`]). Returns the merged activity's bytes, or None when
/// there is nothing to merge by: both changed the body, or something does not read.
pub fn merge(id: &ActivityId, base: &[u8], ours: &[u8], theirs: &[u8]) -> Option<Vec<u8>> {
    let b = read_base(base)?;
    let (o, t) = (split(id, ours)?, split(id, theirs)?);
    let body_from = if o.body == b.body {
        theirs
    } else if t.body == b.body {
        ours
    } else {
        return None;
    };
    let d = crate::details_merge::merge(&b.details, &o.details, &t.details)?;
    let (mut act, mut meta) = decode_activity(body_from)?;
    d.apply(&mut act, &mut meta);
    meta.extra.details_ms = Some(d.edited_ms);
    encode_activity(&act, &meta).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Activity, ActivityMeta, TrackPoint};

    fn version(name: &str, notes: &str, ms: i64, points: usize) -> Vec<u8> {
        // Simulated Paris.
        let act = Activity {
            name: name.into(),
            sport: Sport::Run,
            points: (0..points)
                .map(|i| TrackPoint::new(i as i64 * 1000, 48.6059 + i as f64 * 1e-4, 2.0167))
                .collect(),
        };
        let mut meta = ActivityMeta {
            notes: notes.into(),
            ..Default::default()
        };
        meta.extra.details_ms = Some(ms);
        encode_activity(&act, &meta).unwrap()
    }

    fn details(id: &ActivityId, plain: &[u8]) -> (String, String) {
        let (a, m) = decode_activity(plain).unwrap();
        let _ = id;
        (a.name, m.notes)
    }

    #[test]
    fn a_name_on_one_phone_and_notes_on_the_other_both_stay() {
        let id = ActivityId([3; 16]);
        let base = version("Morning run", "", 1_000, 10);
        let ours = version("Lake loop", "", 2_000, 10);
        let theirs = version("Morning run", "Windy", 3_000, 10);
        let kept = base_of(&id, &base).unwrap();
        let m = merge(&id, &kept, &ours, &theirs).unwrap();
        assert_eq!(details(&id, &m), ("Lake loop".into(), "Windy".into()));
        // Merged the other way round on the other phone: the same bytes.
        assert_eq!(merge(&id, &kept, &theirs, &ours).unwrap(), m);
    }

    #[test]
    fn the_body_comes_from_the_side_that_changed_it() {
        let id = ActivityId([3; 16]);
        let base = version("Morning run", "", 1_000, 10);
        // Trimmed here (fewer points), renamed there.
        let ours = version("Morning run", "", 2_000, 6);
        let theirs = version("Lake loop", "", 3_000, 10);
        let kept = base_of(&id, &base).unwrap();
        let m = merge(&id, &kept, &ours, &theirs).unwrap();
        let (a, _) = decode_activity(&m).unwrap();
        assert_eq!((a.name.as_str(), a.points.len()), ("Lake loop", 6));
    }

    #[test]
    fn both_bodies_changed_is_not_merged() {
        let id = ActivityId([3; 16]);
        let base = version("Morning run", "", 1_000, 10);
        let ours = version("Morning run", "", 2_000, 6);
        let theirs = version("Morning run", "", 3_000, 8);
        assert!(merge(&id, &base_of(&id, &base).unwrap(), &ours, &theirs).is_none());
    }
}
