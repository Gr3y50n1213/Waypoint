//! The places list (ADR 0032) in the phone's encrypted database: one sealed note, read and
//! written whole inside one exclusive transaction, so two writers (the app, a Health Connect
//! write, a sync merge) never make two areas for one place.

use super::{ActivityId, Store, StoreError};
use crate::places::{PlaceError, Places};

/// The sealed note holding the list.
pub(crate) const PLACES_NOTE: &str = "places";

/// The time on this phone, in ms.
pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

/// The list kept in `b`: a stored list that does not read is an error, never an empty list, so
/// nothing is shared without the places it should be hidden by (fail closed).
pub(crate) fn read(b: Option<&[u8]>) -> Result<Places, StoreError> {
    match b {
        None => Ok(Places::default()),
        Some(b) => Places::from_json(b).ok_or(StoreError::Decode),
    }
}

impl Store {
    /// An item is gone (deleted, split, merged, joined on import, or deleted on another phone):
    /// its pins go, and any area nothing else uses (review L1). A list that does not read never
    /// stops the deletion; what it holds of the item is unreadable anyway.
    pub(crate) fn unpin_places(&self, item: &ActivityId) -> Result<(), StoreError> {
        let r = self.update_places(|l| {
            l.unpin(&item.to_string(), now_ms());
            Ok(())
        });
        match r {
            Ok(_) | Err(StoreError::Decode) => Ok(()),
            Err(e) => Err(e),
        }
    }

    /// `to` was made from other items (second review, M4): its start uses the place
    /// `start_from`'s start did, its finish the place `finish_from`'s finish did. Called before
    /// the originals are deleted, so their areas stay for it. A list that does not read is an
    /// error (fail closed: the originals are then kept).
    pub fn carry_pins(
        &self,
        start_from: Option<&ActivityId>,
        finish_from: Option<&ActivityId>,
        to: &ActivityId,
    ) -> Result<(), StoreError> {
        let now = now_ms();
        self.update_places(|l| {
            if let Some(f) = start_from {
                l.carry(
                    &f.to_string(),
                    crate::places::End::Start,
                    &to.to_string(),
                    now,
                );
            }
            if let Some(f) = finish_from {
                l.carry(
                    &f.to_string(),
                    crate::places::End::Finish,
                    &to.to_string(),
                    now,
                );
            }
            Ok(())
        })?
        .map_err(|_| StoreError::Decode)
    }

    /// The list as it is now.
    pub fn places(&self) -> Result<Places, StoreError> {
        let b = self.sealed_note(PLACES_NOTE)?.map(zeroize::Zeroizing::new);
        read(b.as_deref().map(Vec::as_slice))
    }

    /// Reads the list, lets `f` change it, and saves it when `f` succeeded and changed it, all in
    /// one exclusive transaction. A failure of `f` leaves the list as it was.
    pub fn update_places<T>(
        &self,
        f: impl FnOnce(&mut Places) -> Result<T, PlaceError>,
    ) -> Result<Result<T, PlaceError>, StoreError> {
        self.update_sealed_note(PLACES_NOTE, |now| {
            let before = read(now)?;
            let mut list = before.clone();
            Ok(match f(&mut list) {
                Ok(v) if list != before => (Some(list.to_json()), Ok(v)),
                Ok(v) => (None, Ok(v)),
                Err(e) => (None, Err(e)),
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::{ActivityId, PLACES_ID};
    use crate::sync::Kind;

    const HOME: (f64, f64) = (48.6059, 2.0167);

    fn store() -> (tempfile_dir::Dir, Store) {
        let d = tempfile_dir::Dir::new();
        let s = Store::open(
            &d.path().join("log.db"),
            crate::crypto::SecretKey::from_bytes([3; 32]),
        )
        .unwrap();
        (d, s)
    }

    /// A folder removed at the end of the test.
    mod tempfile_dir {
        pub struct Dir(std::path::PathBuf);
        impl Dir {
            pub fn new() -> Self {
                let mut b = [0u8; 8];
                getrandom::fill(&mut b).unwrap();
                let p = std::env::temp_dir().join(format!(
                    "wp-places-{}",
                    b.iter().map(|x| format!("{x:02x}")).collect::<String>()
                ));
                std::fs::create_dir_all(&p).unwrap();
                Dir(p)
            }
            pub fn path(&self) -> &std::path::Path {
                &self.0
            }
        }
        impl Drop for Dir {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
    }

    #[test]
    fn the_list_is_sealed_in_the_file_and_travels_as_one_backup_item() {
        let (d, s) = store();
        assert!(s.item_ids(Kind::Places).unwrap().is_empty());
        let c = s
            .update_places(|p| {
                p.choose(
                    "a1",
                    HOME,
                    HOME,
                    200.0,
                    true,
                    now_ms(),
                    &mut rand_core::OsRng,
                )
            })
            .unwrap()
            .unwrap();
        assert!(c.finish.is_some());
        assert_eq!(s.item_ids(Kind::Places).unwrap(), vec![PLACES_ID]);
        // Not readable in the file.
        drop(s);
        for f in std::fs::read_dir(d.path()).unwrap() {
            let raw = std::fs::read(f.unwrap().path()).unwrap();
            assert!(!raw.windows(5).any(|w| w == b"reuse" || w == b"pins\""));
        }
        let s = Store::open(
            &d.path().join("log.db"),
            crate::crypto::SecretKey::from_bytes([3; 32]),
        )
        .unwrap();
        let plain = s.plain_of(Kind::Places, &PLACES_ID).unwrap();
        assert!(Places::from_json(&plain).unwrap().areas().len() == 1);
        assert!(s.plain_of(Kind::Places, &ActivityId([1; 16])).is_err());
    }

    #[test]
    fn another_phones_copy_is_merged_not_put_in_place_and_bad_copies_are_refused() {
        let (_d, s) = store();
        let far = (HOME.0 + 0.05, HOME.1);
        s.update_places(|p| {
            p.choose(
                "a1",
                HOME,
                HOME,
                200.0,
                true,
                now_ms(),
                &mut rand_core::OsRng,
            )
        })
        .unwrap()
        .unwrap();
        let mut theirs = Places::default();
        theirs
            .choose("b1", far, far, 200.0, true, now_ms(), &mut rand_core::OsRng)
            .unwrap();
        s.put_plain(Kind::Places, &PLACES_ID, &theirs.for_backup())
            .unwrap();
        assert_eq!(s.places().unwrap().areas().len(), 2, "both kept");
        assert!(s.put_plain(Kind::Places, &PLACES_ID, b"junk").is_err());
        assert!(s
            .put_plain(Kind::Places, &ActivityId([9; 16]), &theirs.for_backup())
            .is_err());
        assert!(
            !s.remove_item(Kind::Places, &PLACES_ID).unwrap(),
            "never removed by a sync"
        );
        assert_eq!(s.places().unwrap().areas().len(), 2);
    }

    #[test]
    fn an_unreadable_stored_list_fails_closed() {
        let (_d, s) = store();
        s.set_sealed_note(PLACES_NOTE, b"{not a list").unwrap();
        assert!(s.places().is_err());
        let r = s.update_places(|p| {
            p.choose(
                "a1",
                HOME,
                HOME,
                200.0,
                true,
                now_ms(),
                &mut rand_core::OsRng,
            )
        });
        assert!(r.is_err(), "nothing chosen, nothing shared");
        assert_eq!(s.sealed_note(PLACES_NOTE).unwrap().unwrap(), b"{not a list");
    }

    #[test]
    fn two_writers_with_their_own_connections_make_one_area() {
        let d = tempfile_dir::Dir::new();
        let path = d.path().join("log.db");
        drop(Store::open(&path, crate::crypto::SecretKey::from_bytes([3; 32])).unwrap());
        let threads: Vec<_> = (0..4)
            .map(|i| {
                let path = path.clone();
                std::thread::spawn(move || {
                    let s =
                        Store::open(&path, crate::crypto::SecretKey::from_bytes([3; 32])).unwrap();
                    s.update_places(|p| {
                        p.choose(
                            &format!("a{i}"),
                            HOME,
                            HOME,
                            200.0,
                            true,
                            now_ms(),
                            &mut rand_core::OsRng,
                        )
                    })
                    .unwrap()
                    .unwrap()
                })
            })
            .collect();
        let ids: Vec<_> = threads
            .into_iter()
            .map(|t| t.join().unwrap().finish.unwrap().id)
            .collect();
        assert!(ids.iter().all(|i| *i == ids[0]), "one area for one place");
        let s = Store::open(&path, crate::crypto::SecretKey::from_bytes([3; 32])).unwrap();
        assert_eq!(s.places().unwrap().areas().len(), 1);
    }

    #[test]
    fn a_switch_of_account_sets_the_places_records_aside_like_the_follow_lists() {
        use crate::sync::{fingerprint, SyncRecord};
        let s = Store::open_in_memory(crate::crypto::SecretKey::from_bytes([3; 32])).unwrap();
        let rec = SyncRecord {
            seq: 5,
            hash: fingerprint(b"the first account's places"),
        };
        s.sync_switch_account(None, "acc-a", &[]).unwrap();
        s.set_sync_record(Kind::Places, &PLACES_ID, rec).unwrap();
        s.note_counter(Kind::Places, &PLACES_ID, 7).unwrap();
        s.sync_switch_account(Some("acc-a"), "acc-b", &[]).unwrap();
        assert_eq!(s.sync_record(Kind::Places, &PLACES_ID).unwrap(), None);
        assert_eq!(s.seen_counter(Kind::Places, &PLACES_ID).unwrap(), 0);
        s.sync_switch_account(Some("acc-b"), "acc-a", &[]).unwrap();
        assert_eq!(s.sync_record(Kind::Places, &PLACES_ID).unwrap(), Some(rec));
        assert_eq!(s.seen_counter(Kind::Places, &PLACES_ID).unwrap(), 7);
    }

    #[test]
    fn an_item_removed_any_way_takes_its_pins_and_unused_area_with_it() {
        // Review L1: split, merge, an import joining two, a route deleted and a deletion from
        // another phone all remove through these; each drops the item's pins.
        let (_d, s) = store();
        let pin = |id: &ActivityId| {
            s.update_places(|p| {
                p.choose(
                    &id.to_string(),
                    HOME,
                    HOME,
                    200.0,
                    true,
                    now_ms(),
                    &mut rand_core::OsRng,
                )
            })
            .unwrap()
            .unwrap();
        };
        let add = || {
            let (a, m) = crate::edit::manual_activity(
                "Run",
                crate::model::Sport::Run,
                1_700_000_000_000,
                1800,
                Some(5000.0),
                "",
            )
            .unwrap();
            s.insert_with_meta(&a, &m).unwrap()
        };
        let (x, y) = (add(), add());
        pin(&x);
        pin(&y);
        assert_eq!(s.places().unwrap().areas().len(), 1);
        s.delete(&x).unwrap();
        assert_eq!(
            s.places().unwrap().areas().len(),
            1,
            "still used by the other"
        );
        assert!(s.remove_item(Kind::Activity, &y).unwrap());
        assert!(
            s.places().unwrap().areas().is_empty(),
            "nothing uses it now"
        );
        // A list that does not read never stops a deletion.
        let z = add();
        s.set_sealed_note(PLACES_NOTE, b"{damaged").unwrap();
        s.delete(&z).unwrap();
    }

    #[test]
    fn a_split_merge_or_join_keeps_the_ends_on_the_place_they_were_shared_with() {
        // Second review, M4: deleting the original used to drop its area, so sharing a part
        // made a second circle for the same place.
        let (_d, s) = store();
        let add = || {
            let (a, m) = crate::edit::manual_activity(
                "Run",
                crate::model::Sport::Run,
                1_700_000_000_000,
                1800,
                Some(5000.0),
                "",
            )
            .unwrap();
            s.insert_with_meta(&a, &m).unwrap()
        };
        let (orig, part1, part2) = (add(), add(), add());
        s.update_places(|p| {
            p.choose(
                &orig.to_string(),
                HOME,
                HOME,
                200.0,
                true,
                now_ms(),
                &mut rand_core::OsRng,
            )
        })
        .unwrap()
        .unwrap();
        let area = s.places().unwrap().areas()[0].0.clone();
        // The first part keeps the start, the last part the finish; then the original goes.
        s.carry_pins(Some(&orig), None, &part1).unwrap();
        s.carry_pins(None, Some(&orig), &part2).unwrap();
        s.delete(&orig).unwrap();
        let after = s.places().unwrap();
        assert_eq!(after.areas().len(), 1, "the area stays");
        assert_eq!(after.areas()[0].0, &area);
        // Sharing a part uses the same place.
        let c = s
            .update_places(|p| {
                p.choose(
                    &part1.to_string(),
                    HOME,
                    HOME,
                    200.0,
                    true,
                    now_ms(),
                    &mut rand_core::OsRng,
                )
            })
            .unwrap()
            .unwrap();
        assert_eq!(c.start.unwrap().id, area);
        assert_eq!(s.places().unwrap().areas().len(), 1, "no second area");
    }
}
