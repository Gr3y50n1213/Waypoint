//! Two phones edited the same activity's details between syncs (ADR 0033): a three-way merge,
//! field group by field group, against the version both last synced. The same on every phone, so
//! the phones agree whichever merges.

use crate::details::Details;

/// Which side wins where both changed one field group to different values: the later edit, and
/// on a tie the larger value, so every phone picks the same.
#[derive(Clone, Copy)]
struct Later {
    ours: bool,
}

impl Later {
    fn of(ours: &Details, theirs: &Details) -> Option<Self> {
        match ours.edited_ms.cmp(&theirs.edited_ms) {
            std::cmp::Ordering::Greater => Some(Later { ours: true }),
            std::cmp::Ordering::Less => Some(Later { ours: false }),
            std::cmp::Ordering::Equal => None,
        }
    }
}

/// One field group: unchanged here takes theirs, unchanged there keeps ours, the same change is
/// that change, and different changes go to the later edit (the larger value on a tie).
fn pick<T: PartialEq + Ord + Clone>(base: &T, ours: &T, theirs: &T, later: Option<Later>) -> T {
    if ours == base || ours == theirs {
        return theirs.clone();
    }
    if theirs == base {
        return ours.clone();
    }
    match later {
        Some(Later { ours: true }) => ours.clone(),
        Some(Later { ours: false }) => theirs.clone(),
        None => ours.max(theirs).clone(),
    }
}

/// The value one side holds for an extra tag.
fn tag(d: &Details, t: u16) -> Option<Vec<u8>> {
    d.extras
        .iter()
        .find(|(k, _)| *k == t)
        .map(|(_, v)| v.clone())
}

/// Merges `ours` (this phone's edit) and `theirs` (the version that came down), both made from
/// `base`. Fields one side did not touch take the other side's value; a field both changed
/// differently takes the later edit's. Returns None when they are not about the same activity.
pub fn merge(base: &Details, ours: &Details, theirs: &Details) -> Option<Details> {
    if ours.activity != theirs.activity || base.activity != theirs.activity {
        return None;
    }
    let later = Later::of(ours, theirs);
    let sport = |d: &Details| (d.sport.clone(), d.variant.clone(), d.own_name.clone());
    let (sport_key, variant, own_name) = pick(&sport(base), &sport(ours), &sport(theirs), later);
    let mut tags: Vec<u16> = ours
        .extras
        .iter()
        .chain(&theirs.extras)
        .chain(&base.extras)
        .map(|(t, _)| *t)
        .collect();
    tags.sort_unstable();
    tags.dedup();
    let extras = tags
        .into_iter()
        .filter_map(|t| pick(&tag(base, t), &tag(ours, t), &tag(theirs, t), later).map(|v| (t, v)))
        .collect();
    Some(Details {
        activity: theirs.activity.clone(),
        edited_ms: ours.edited_ms.max(theirs.edited_ms),
        name: pick(&base.name, &ours.name, &theirs.name, later),
        notes: pick(&base.notes, &ours.notes, &theirs.notes, later),
        sport: sport_key,
        variant,
        own_name,
        effort: pick(&base.effort, &ours.effort, &theirs.effort, later),
        workout: pick(&base.workout, &ours.workout, &theirs.workout, later),
        extras,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base() -> Details {
        Details {
            activity: "00112233445566778899aabbccddeeff".into(),
            edited_ms: 1_000,
            name: "Morning run".into(),
            notes: String::new(),
            sport: "run".into(),
            variant: String::new(),
            own_name: String::new(),
            effort: None,
            workout: None,
            extras: vec![],
        }
    }

    #[test]
    fn edits_to_different_fields_both_survive_on_every_phone() {
        let b = base();
        let ours = Details {
            name: "Lake loop".into(),
            edited_ms: 2_000,
            ..b.clone()
        };
        let theirs = Details {
            notes: "Windy on the bridge".into(),
            effort: Some(7),
            edited_ms: 3_000,
            ..b.clone()
        };
        let m = merge(&b, &ours, &theirs).unwrap();
        assert_eq!(m.name, "Lake loop");
        assert_eq!(m.notes, "Windy on the bridge");
        assert_eq!(m.effort, Some(7));
        assert_eq!(m.edited_ms, 3_000);
        // The other phone, merging the other way round, gets the same.
        assert_eq!(merge(&b, &theirs, &ours).unwrap(), m);
    }

    #[test]
    fn the_same_field_changed_on_both_goes_to_the_later_edit() {
        let b = base();
        let ours = Details {
            name: "Lake loop".into(),
            edited_ms: 2_000,
            ..b.clone()
        };
        let theirs = Details {
            name: "River loop".into(),
            edited_ms: 3_000,
            ..b.clone()
        };
        assert_eq!(merge(&b, &ours, &theirs).unwrap().name, "River loop");
        assert_eq!(merge(&b, &theirs, &ours).unwrap().name, "River loop");
        // At the same moment, the larger value, the same on both phones.
        let tie = Details {
            edited_ms: 2_000,
            ..theirs.clone()
        };
        assert_eq!(merge(&b, &ours, &tie).unwrap().name, "River loop");
        assert_eq!(merge(&b, &tie, &ours).unwrap().name, "River loop");
    }

    #[test]
    fn a_sport_moves_with_its_variant_and_own_name() {
        let b = base();
        let ours = Details {
            sport: "other".into(),
            own_name: "Parkour".into(),
            edited_ms: 2_000,
            ..b.clone()
        };
        let theirs = Details {
            variant: "trail".into(),
            edited_ms: 3_000,
            ..b.clone()
        };
        let m = merge(&b, &ours, &theirs).unwrap();
        // Both changed the group: the later one whole, never a mix such as "other" + "trail".
        assert_eq!(
            (m.sport.as_str(), m.variant.as_str(), m.own_name.as_str()),
            ("run", "trail", "")
        );
    }

    #[test]
    fn extra_tags_merge_one_by_one_and_a_removed_one_stays_removed() {
        let b = Details {
            extras: vec![(1, vec![1]), (2, vec![2])],
            ..base()
        };
        let ours = Details {
            extras: vec![(1, vec![1]), (2, vec![2]), (3, vec![3])],
            edited_ms: 2_000,
            ..b.clone()
        };
        let theirs = Details {
            extras: vec![(2, vec![2])],
            edited_ms: 3_000,
            ..b.clone()
        };
        let m = merge(&b, &ours, &theirs).unwrap();
        assert_eq!(m.extras, vec![(2, vec![2]), (3, vec![3])]);
    }

    #[test]
    fn details_of_another_activity_are_not_merged() {
        let b = base();
        let theirs = Details {
            activity: "ffeeddccbbaa99887766554433221100".into(),
            ..b.clone()
        };
        assert!(merge(&b, &b, &theirs).is_none());
    }
}
