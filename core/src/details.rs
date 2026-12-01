//! An activity's details as their own small backup item (docs/plan-e2.md, part 2): what the edit
//! page changes without touching the samples (name, notes, sport, variant, own sport name,
//! effort, workout sets), so a rename sends a few hundred bytes instead of the whole track.
//!
//! The item has its own id, derived from the activity's, because the server keeps one item per
//! id. It is applied over the stored activity only when it is at least as new as the details the
//! activity itself carries (`details_ms`, stamped on every local write; stamps only go up on the
//! phone that writes them, so a wrong clock elsewhere cannot hide a later edit made here).

use crate::model::{Activity, ActivityMeta, Sport};
use crate::store::ActivityId;
use sha2::{Digest, Sha256};

/// The largest details item accepted (a long workout log is a few kilobytes).
pub const DETAILS_MAX: usize = 64 * 1024;

const VERSION: u8 = 1;

/// FROZEN layout: postcard keeps no field names, so a field added here would make older readers
/// run out of bytes and refuse every new item (the ADR 0026 trap). New data goes into `extras`.
/// Bumping VERSION means older readers refuse the item, so it needs its own rollout.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Details {
    /// The activity these belong to (hex id).
    pub activity: String,
    /// When they were edited (ms, the writing phone's clock, never below what it had seen).
    pub edited_ms: i64,
    pub name: String,
    pub notes: String,
    /// The sport's key, so sports a reader does not know survive (ADR 0026).
    pub sport: String,
    pub variant: String,
    pub own_name: String,
    pub effort: Option<u8>,
    /// The workout log in its own encoding (workout.rs), when there is one.
    pub workout: Option<Vec<u8>>,
    /// Room to grow: tags a reader does not know are ignored.
    pub extras: Vec<(u16, Vec<u8>)>,
}

/// The details item's id for an activity: the first 16 bytes of a SHA-256 of a fixed label and
/// the activity id. Every phone computes the same one.
pub fn details_id(activity: &ActivityId) -> ActivityId {
    let h = Sha256::digest(format!("waypoint/activity-info/v1/{activity}").as_bytes());
    let mut id = [0u8; 16];
    id.copy_from_slice(&h[..16]);
    ActivityId(id)
}

impl Details {
    /// The details of an activity as it reads now.
    pub fn of(id: &ActivityId, act: &Activity, meta: &ActivityMeta, edited_ms: i64) -> Self {
        Details {
            activity: id.to_string(),
            edited_ms,
            name: act.name.clone(),
            notes: meta.notes.clone(),
            sport: act.sport.key().to_string(),
            variant: meta.extra.variant.clone(),
            own_name: meta.extra.own_name.clone(),
            effort: meta.effort,
            workout: meta.extra.workout.as_ref().map(|w| w.encode()),
            extras: Vec::new(),
        }
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut out = vec![VERSION];
        out.extend(postcard::to_stdvec(self).unwrap_or_default());
        out
    }

    /// Reads a details item; None for anything too large, of another version, or malformed.
    pub fn decode(bytes: &[u8]) -> Option<Self> {
        if bytes.len() > DETAILS_MAX {
            return None;
        }
        match bytes.split_first() {
            Some((&VERSION, rest)) => {
                let d: Details = postcard::from_bytes(rest).ok()?;
                ActivityId::from_hex(&d.activity)?;
                (d.effort.is_none_or(|e| (1..=10).contains(&e)) && !d.name.trim().is_empty())
                    .then_some(d)
            }
            _ => None,
        }
    }

    /// The activity these belong to.
    pub fn activity_id(&self) -> Option<ActivityId> {
        ActivityId::from_hex(&self.activity)
    }

    /// Puts these details on the activity as read. A sport this version does not know is kept by
    /// its key, as the activity's own extras keep it.
    pub fn apply(&self, act: &mut Activity, meta: &mut ActivityMeta) {
        act.name = self.name.clone();
        meta.notes = self.notes.clone();
        match crate::sports::by_key(&self.sport) {
            Some(s) => act.sport = s,
            None => {
                act.sport = Sport::Other;
                meta.extra
                    .unknown
                    .retain(|(t, _)| *t != crate::store::TAG_SPORT);
                meta.extra
                    .unknown
                    .push((crate::store::TAG_SPORT, self.sport.as_bytes().to_vec()));
            }
        }
        meta.extra.variant = self.variant.clone();
        meta.extra.own_name = self.own_name.clone();
        meta.effort = self.effort;
        match &self.workout {
            // A log in a version this app cannot read leaves the one it has.
            Some(b) => {
                if let Some(w) = crate::workout::WorkoutLog::decode(b) {
                    meta.extra.workout = Some(w);
                }
            }
            None => meta.extra.workout = None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::TrackPoint;

    fn act() -> Activity {
        Activity {
            name: "Morning run".into(),
            sport: Sport::Run,
            points: vec![
                TrackPoint::new(1_000, 47.0, 8.0),
                TrackPoint::new(2_000, 47.001, 8.0),
            ],
        }
    }

    #[test]
    fn the_id_is_derived_and_the_item_reads_back() {
        let id = ActivityId([7; 16]);
        assert_eq!(details_id(&id), details_id(&id));
        assert_ne!(details_id(&id), id);
        assert_ne!(details_id(&id), details_id(&ActivityId([8; 16])));
        let mut d = Details::of(&id, &act(), &ActivityMeta::default(), 5);
        d.name = "Hill repeats".into();
        let back = Details::decode(&d.encode()).unwrap();
        assert_eq!(back, d);
        assert_eq!(back.activity_id(), Some(id));
    }

    #[test]
    fn bad_items_are_refused() {
        let id = ActivityId([7; 16]);
        let mut d = Details::of(&id, &act(), &ActivityMeta::default(), 5);
        d.effort = Some(11);
        assert!(Details::decode(&d.encode()).is_none());
        d.effort = None;
        d.name = "  ".into();
        assert!(
            Details::decode(&d.encode()).is_none(),
            "an activity needs a name"
        );
        d.name = "x".repeat(DETAILS_MAX);
        assert!(Details::decode(&d.encode()).is_none(), "too large");
        assert!(Details::decode(b"\x02junk").is_none());
    }

    #[test]
    fn applying_sets_the_details_and_keeps_an_unknown_sport_by_its_key() {
        let id = ActivityId([7; 16]);
        let mut d = Details::of(&id, &act(), &ActivityMeta::default(), 5);
        d.name = "Evening ride".into();
        d.sport = "ride".into();
        d.notes = "Windy".into();
        d.effort = Some(6);
        let (mut a, mut m) = (act(), ActivityMeta::default());
        d.apply(&mut a, &mut m);
        assert_eq!(
            (a.name.as_str(), a.sport, m.notes.as_str(), m.effort),
            ("Evening ride", Sport::Ride, "Windy", Some(6))
        );
        d.sport = "underwater_hockey".into();
        d.apply(&mut a, &mut m);
        assert_eq!(a.sport, Sport::Other);
        assert!(m
            .extra
            .unknown
            .iter()
            .any(|(t, b)| *t == crate::store::TAG_SPORT && b == b"underwater_hockey"));
    }
}
