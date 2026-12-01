//! Local activity database (SQLite). Every activity is encrypted before it is written, so
//! the database file holds only random IDs and ciphertext. The key comes from the caller
//! (the platform layer fetches it from the OS keystore); core never stores it.
//!
//! What the file still reveals to someone who copies it: how many activities exist and
//! roughly how large each is. See docs/adr/0003-local-storage.md.

use crate::crypto::{self, CryptoError, SecretKey};
use crate::model::{Activity, ActivityMeta};
use rusqlite::{params, Connection, OptionalExtension};
use std::fmt;
use std::path::Path;

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),
    #[error("wrong key or corrupted database")]
    WrongKey,
    #[error("crypto error: {0}")]
    Crypto(#[from] CryptoError),
    #[error("stored activity could not be decoded")]
    Decode,
    #[error("activity not found")]
    NotFound,
}

/// For callers that report errors as text (the bridge).
impl From<StoreError> for String {
    fn from(e: StoreError) -> String {
        e.to_string()
    }
}

/// Random 128-bit activity ID (never an auto-increment number, so it is federation-ready).
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ActivityId(pub [u8; 16]);

impl ActivityId {
    pub fn random() -> Result<Self, CryptoError> {
        let mut b = [0u8; 16];
        getrandom::fill(&mut b).map_err(|_| CryptoError::Random)?;
        Ok(Self(b))
    }
}

impl fmt::Display for ActivityId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for b in self.0 {
            write!(f, "{b:02x}")?;
        }
        Ok(())
    }
}

impl fmt::Debug for ActivityId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "ActivityId({self})")
    }
}

const CANARY_CONTEXT: &[u8] = b"waypoint/store/canary";
const CANARY_PLAINTEXT: &[u8] = b"waypoint-store-v1";

pub struct Store {
    conn: Connection,
    key: SecretKey,
}

fn sealed_note_context(name: &str) -> Vec<u8> {
    format!("waypoint/sealed-note/{name}").into_bytes()
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn activity_context(id: &ActivityId) -> Vec<u8> {
    format!("waypoint/activity/{id}").into_bytes()
}

impl Store {
    pub fn open(path: &Path, key: SecretKey) -> Result<Self, StoreError> {
        Self::init(Connection::open(path)?, key)
    }

    pub fn open_in_memory(key: SecretKey) -> Result<Self, StoreError> {
        Self::init(Connection::open_in_memory()?, key)
    }

    fn init(conn: Connection, key: SecretKey) -> Result<Self, StoreError> {
        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA secure_delete = ON;
             CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v BLOB NOT NULL);
             CREATE TABLE IF NOT EXISTS activities (id BLOB PRIMARY KEY, blob BLOB NOT NULL);
             CREATE TABLE IF NOT EXISTS routes (id BLOB PRIMARY KEY, blob BLOB NOT NULL);
             CREATE TABLE IF NOT EXISTS strength_items (id BLOB PRIMARY KEY, blob BLOB NOT NULL);
             -- An activity's details item (details.rs): its own id, the activity it belongs to.
             CREATE TABLE IF NOT EXISTS activity_info (
                 id BLOB PRIMARY KEY, activity BLOB NOT NULL, blob BLOB NOT NULL
             );
             CREATE INDEX IF NOT EXISTS activity_info_activity ON activity_info(activity);
             CREATE TABLE IF NOT EXISTS sync_state (
                 kind TEXT NOT NULL, id BLOB NOT NULL, seq INTEGER NOT NULL, hash BLOB NOT NULL,
                 PRIMARY KEY (kind, id)
             );
             -- The highest signed counter seen for each synced item, deletions included. Kept
             -- after an item goes, so an older version or a deleted one cannot come back.
             CREATE TABLE IF NOT EXISTS sync_seen (
                 kind TEXT NOT NULL, id BLOB NOT NULL, counter INTEGER NOT NULL,
                 PRIMARY KEY (kind, id)
             );",
        )?;
        let existing: Option<Vec<u8>> = conn
            .query_row("SELECT v FROM meta WHERE k = 'canary'", [], |r| r.get(0))
            .optional()?;
        match existing {
            Some(sealed) => {
                let ok = crypto::open(&key, CANARY_CONTEXT, &sealed)
                    .map(|p| p == CANARY_PLAINTEXT)
                    .unwrap_or(false);
                if !ok {
                    return Err(StoreError::WrongKey);
                }
            }
            None => {
                let sealed = crypto::seal(&key, CANARY_CONTEXT, CANARY_PLAINTEXT)?;
                conn.execute(
                    "INSERT INTO meta (k, v) VALUES ('canary', ?1)",
                    params![sealed],
                )?;
            }
        }
        Ok(Self { conn, key })
    }

    pub fn insert(&self, act: &Activity) -> Result<ActivityId, StoreError> {
        self.insert_with_meta(act, &ActivityMeta::default())
    }

    pub fn insert_with_meta(
        &self,
        act: &Activity,
        meta: &ActivityMeta,
    ) -> Result<ActivityId, StoreError> {
        let id = ActivityId::random()?;
        self.write_with_meta(&id, act, meta)?;
        Ok(id)
    }

    /// Replaces the activity stored under `id` (or creates it), with default metadata.
    pub fn write(&self, id: &ActivityId, act: &Activity) -> Result<(), StoreError> {
        self.write_with_meta(id, act, &ActivityMeta::default())
    }

    /// Stored form: the activity followed by its metadata. Rows written by older versions hold
    /// the activity alone; [`Store::get_with_meta`] still reads those.
    pub fn write_with_meta(
        &self,
        id: &ActivityId,
        act: &Activity,
        meta: &ActivityMeta,
    ) -> Result<(), StoreError> {
        // The details written here are the newest: stamped later than any details item this
        // phone has (whatever the clocks say), so that item is no longer applied over them.
        let mut meta = meta.clone();
        let seen = self
            .details_for_reading(id)
            .map(|d| d.edited_ms.saturating_add(1))
            .unwrap_or(i64::MIN);
        meta.extra.details_ms = Some(now_ms().max(seen));
        let plain = encode_activity(act, &meta)?;
        let sealed = crypto::seal(&self.key, &activity_context(id), &plain)?;
        self.conn.execute(
            "INSERT INTO activities (id, blob) VALUES (?1, ?2)
             ON CONFLICT(id) DO UPDATE SET blob = excluded.blob",
            params![id.0.as_slice(), sealed],
        )?;
        Ok(())
    }

    pub fn get(&self, id: &ActivityId) -> Result<Activity, StoreError> {
        self.get_with_meta(id).map(|x| x.0)
    }

    pub fn get_with_meta(&self, id: &ActivityId) -> Result<(Activity, ActivityMeta), StoreError> {
        let sealed: Vec<u8> = self
            .conn
            .query_row(
                "SELECT blob FROM activities WHERE id = ?1",
                params![id.0.as_slice()],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(StoreError::NotFound)?;
        let plain = crypto::open(&self.key, &activity_context(id), &sealed)?;
        let (mut act, mut meta) = decode_activity(&plain).ok_or(StoreError::Decode)?;
        // A details item at least as new as the details stored here wins (plan-e2.md).
        if let Some(d) = self.details_for_reading(id) {
            if d.edited_ms >= meta.extra.details_ms.unwrap_or(0) {
                d.apply(&mut act, &mut meta);
            }
        }
        Ok((act, meta))
    }

    pub fn delete(&self, id: &ActivityId) -> Result<(), StoreError> {
        let n = self.conn.execute(
            "DELETE FROM activities WHERE id = ?1",
            params![id.0.as_slice()],
        )?;
        if n == 0 {
            return Err(StoreError::NotFound);
        }
        self.remove_details(id)?;
        self.unpin_places(id)
    }

    pub fn ids(&self) -> Result<Vec<ActivityId>, StoreError> {
        let mut stmt = self.conn.prepare("SELECT id FROM activities")?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            let arr: [u8; 16] = bytes.try_into().map_err(|_| StoreError::Decode)?;
            out.push(ActivityId(arr));
        }
        Ok(out)
    }

    /// Decrypts everything; stats and summaries run on the result in memory.
    pub fn load_all(&self) -> Result<Vec<(ActivityId, Activity)>, StoreError> {
        self.ids()?
            .into_iter()
            .map(|id| self.get(&id).map(|a| (id, a)))
            .collect()
    }

    pub fn load_all_with_meta(
        &self,
    ) -> Result<Vec<(ActivityId, Activity, ActivityMeta)>, StoreError> {
        self.ids()?
            .into_iter()
            .map(|id| self.get_with_meta(&id).map(|(a, m)| (id, a, m)))
            .collect()
    }

    /// Opens each activity in turn and hands it to `f`, which keeps only what it needs: one
    /// activity's points are in memory at a time, not the whole log's (full review 2026-11-17;
    /// a long log on a small tablet could otherwise be killed for memory).
    pub fn each_with_meta<E: From<StoreError>>(
        &self,
        mut f: impl FnMut(ActivityId, Activity, ActivityMeta) -> Result<(), E>,
    ) -> Result<(), E> {
        for id in self.ids()? {
            let (a, m) = self.get_with_meta(&id)?;
            f(id, a, m)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Sport, TrackPoint};

    fn act(name: &str) -> Activity {
        let mut p = TrackPoint::new(1_767_254_400_000, 47.123456, 8.654321);
        p.hr_bpm = Some(150);
        Activity {
            name: name.into(),
            sport: Sport::Run,
            points: vec![p, TrackPoint::new(1_767_254_401_000, 47.123457, 8.654322)],
        }
    }

    fn key(b: u8) -> SecretKey {
        SecretKey::from_bytes([b; 32])
    }

    #[test]
    fn details_items_apply_only_when_newer_and_go_with_their_activity() {
        use crate::details::{details_id, Details};
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = s.insert(&act("Morning run")).unwrap();
        let (a, m) = s.get_with_meta(&id).unwrap();
        let stamp = m.extra.details_ms.unwrap();
        // Another phone renamed it later: applied.
        let mut d = Details::of(&id, &a, &m, stamp + 10);
        d.name = "Hill repeats".into();
        s.put_plain(Kind::ActivityInfo, &details_id(&id), &d.encode())
            .unwrap();
        assert_eq!(s.get(&id).unwrap().name, "Hill repeats");
        // The track item is untouched by the rename.
        let raw = decode_activity(&s.plain_of(Kind::Activity, &id).unwrap()).unwrap();
        assert_eq!(raw.0.name, "Morning run");
        // Details from a phone whose clock runs far ahead, then an edit here: the edit wins.
        d.edited_ms = i64::MAX / 4;
        d.name = "From the future".into();
        s.put_plain(Kind::ActivityInfo, &details_id(&id), &d.encode())
            .unwrap();
        let (mut a, m) = s.get_with_meta(&id).unwrap();
        assert_eq!(a.name, "From the future");
        a.name = "Edited here".into();
        s.write_with_meta(&id, &a, &m).unwrap();
        assert_eq!(
            s.get(&id).unwrap().name,
            "Edited here",
            "a later edit here is never hidden"
        );
        // An older details item is not applied over newer details.
        d.edited_ms = 1;
        d.name = "Old".into();
        s.put_plain(Kind::ActivityInfo, &details_id(&id), &d.encode())
            .unwrap();
        assert_eq!(s.get(&id).unwrap().name, "Edited here");
        // Details claiming another activity are refused.
        let other = s.insert(&act("Other")).unwrap();
        assert!(s
            .put_plain(Kind::ActivityInfo, &details_id(&other), &d.encode())
            .is_err());
        // Deleting the activity removes its details; the sync record would stay for the deletion.
        s.delete(&id).unwrap();
        assert!(s.item_ids(Kind::ActivityInfo).unwrap().is_empty());
        assert!(s.details_of(&id).unwrap().is_none());
    }

    #[test]
    fn removing_an_activity_on_sync_removes_its_details_too() {
        use crate::details::{details_id, Details};
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = s.insert(&act("Ride")).unwrap();
        let (a, m) = s.get_with_meta(&id).unwrap();
        let d = Details::of(&id, &a, &m, m.extra.details_ms.unwrap() + 1);
        s.put_plain(Kind::ActivityInfo, &details_id(&id), &d.encode())
            .unwrap();
        assert!(s.remove_item(Kind::Activity, &id).unwrap());
        assert!(s.item_ids(Kind::ActivityInfo).unwrap().is_empty());
    }

    #[test]
    fn insert_get_list_delete() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let a = act("Morning run");
        let id = s.insert(&a).unwrap();
        assert_eq!(s.get(&id).unwrap(), a);
        assert_eq!(s.ids().unwrap(), vec![id]);
        s.delete(&id).unwrap();
        assert!(matches!(s.get(&id), Err(StoreError::NotFound)));
        assert!(matches!(s.delete(&id), Err(StoreError::NotFound)));
    }

    #[test]
    fn write_replaces_existing() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = s.insert(&act("old")).unwrap();
        s.write(&id, &act("new")).unwrap();
        assert_eq!(s.get(&id).unwrap().name, "new");
        assert_eq!(s.ids().unwrap().len(), 1);
    }

    #[test]
    fn file_on_disk_contains_no_plaintext_and_wrong_key_is_rejected() {
        let dir =
            std::env::temp_dir().join(format!("waypoint-test-{}", ActivityId::random().unwrap()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("log.db");
        let marker = "ZEBRA-UNIQUE-ACTIVITY-NAME";
        {
            let s = Store::open(&path, key(7)).unwrap();
            s.insert(&act(marker)).unwrap();
        }
        // Read every file SQLite may have written (main db and WAL).
        let mut all = Vec::new();
        for e in std::fs::read_dir(&dir).unwrap() {
            all.extend(std::fs::read(e.unwrap().path()).unwrap());
        }
        let hay = String::from_utf8_lossy(&all);
        assert!(!hay.contains(marker), "activity name found in plaintext");
        assert!(!hay.contains("47.1234"), "coordinates found in plaintext");

        assert!(matches!(
            Store::open(&path, key(8)),
            Err(StoreError::WrongKey)
        ));
        let s = Store::open(&path, key(7)).unwrap();
        assert_eq!(s.load_all().unwrap()[0].1.name, marker);
        drop(s);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn swapping_ciphertext_between_rows_is_detected() {
        let s = Store::open_in_memory(key(3)).unwrap();
        let a = s.insert(&act("a")).unwrap();
        let b = s.insert(&act("b")).unwrap();
        let blob_a: Vec<u8> = s
            .conn
            .query_row(
                "SELECT blob FROM activities WHERE id=?1",
                params![a.0.as_slice()],
                |r| r.get(0),
            )
            .unwrap();
        s.conn
            .execute(
                "UPDATE activities SET blob=?1 WHERE id=?2",
                params![blob_a, b.0.as_slice()],
            )
            .unwrap();
        assert!(matches!(s.get(&b), Err(StoreError::Crypto(_))));
    }

    #[test]
    fn tampered_row_is_detected() {
        let s = Store::open_in_memory(key(3)).unwrap();
        let id = s.insert(&act("a")).unwrap();
        let mut blob: Vec<u8> = s
            .conn
            .query_row(
                "SELECT blob FROM activities WHERE id=?1",
                params![id.0.as_slice()],
                |r| r.get(0),
            )
            .unwrap();
        let n = blob.len();
        blob[n - 1] ^= 1;
        s.conn
            .execute(
                "UPDATE activities SET blob=?1 WHERE id=?2",
                params![blob, id.0.as_slice()],
            )
            .unwrap();
        assert!(s.get(&id).is_err());
    }

    #[test]
    fn ids_are_random_not_sequential() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let a = s.insert(&act("x")).unwrap();
        let b = s.insert(&act("x")).unwrap();
        assert_ne!(a, b);
        assert_eq!(a.to_string().len(), 32);
    }
}

impl ActivityId {
    /// Parses the 32-character lowercase/uppercase hex form produced by `Display`.
    pub fn from_hex(s: &str) -> Option<Self> {
        if s.len() != 32 || !s.is_ascii() {
            return None;
        }
        let mut out = [0u8; 16];
        for (i, b) in out.iter_mut().enumerate() {
            *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
        }
        Some(Self(out))
    }
}

#[cfg(test)]
mod hex_tests {
    use super::*;

    #[test]
    fn hex_round_trip_and_rejects_bad_input() {
        let id = ActivityId::random().unwrap();
        assert_eq!(ActivityId::from_hex(&id.to_string()), Some(id));
        assert_eq!(
            ActivityId::from_hex(&id.to_string().to_uppercase()),
            Some(id)
        );
        assert_eq!(ActivityId::from_hex("abc"), None);
        assert_eq!(ActivityId::from_hex(&"zz".repeat(16)), None);
        assert_eq!(ActivityId::from_hex(&"é".repeat(16)), None);
    }
}

/// Routes share the activity ID format (random 128 bits) and the same encryption scheme.
pub type RouteId = ActivityId;

fn route_context(id: &RouteId) -> Vec<u8> {
    format!("waypoint/route/{id}").into_bytes()
}

impl Store {
    pub fn insert_route(&self, route: &crate::route::Route) -> Result<RouteId, StoreError> {
        let id = RouteId::random()?;
        let plain = encode_route(route)?;
        let sealed = crypto::seal(&self.key, &route_context(&id), &plain)?;
        self.conn.execute(
            "INSERT INTO routes (id, blob) VALUES (?1, ?2)",
            params![id.0.as_slice(), sealed],
        )?;
        Ok(id)
    }

    pub fn get_route(&self, id: &RouteId) -> Result<crate::route::Route, StoreError> {
        let sealed: Vec<u8> = self
            .conn
            .query_row(
                "SELECT blob FROM routes WHERE id = ?1",
                params![id.0.as_slice()],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(StoreError::NotFound)?;
        let plain = crypto::open(&self.key, &route_context(id), &sealed)?;
        decode_route(&plain).ok_or(StoreError::Decode)
    }

    pub fn delete_route(&self, id: &RouteId) -> Result<(), StoreError> {
        let n = self
            .conn
            .execute("DELETE FROM routes WHERE id = ?1", params![id.0.as_slice()])?;
        if n == 0 {
            return Err(StoreError::NotFound);
        }
        self.unpin_places(id)
    }

    pub fn load_all_routes(&self) -> Result<Vec<(RouteId, crate::route::Route)>, StoreError> {
        let mut stmt = self.conn.prepare("SELECT id FROM routes")?;
        let ids: Vec<Vec<u8>> = stmt
            .query_map([], |r| r.get::<_, Vec<u8>>(0))?
            .collect::<Result<_, _>>()?;
        ids.into_iter()
            .map(|b| {
                let arr: [u8; 16] = b.try_into().map_err(|_| StoreError::Decode)?;
                let id = ActivityId(arr);
                self.get_route(&id).map(|r| (id, r))
            })
            .collect()
    }
}

#[cfg(test)]
mod route_tests {
    use super::*;
    use crate::model::Sport;
    use crate::route::{Route, RoutePoint, RouteSource};

    fn route(name: &str) -> Route {
        Route::new(
            name,
            Sport::Run,
            RouteSource::Drawn,
            42,
            vec![
                RoutePoint {
                    lat: 47.1,
                    lon: 8.1,
                    ele_m: Some(400.0),
                },
                RoutePoint {
                    lat: 47.2,
                    lon: 8.2,
                    ele_m: None,
                },
            ],
        )
    }

    /// A route for a sport past the launch eight keeps its sport; routes saved before extras
    /// existed still open.
    #[test]
    fn route_sports_survive_and_old_routes_open() {
        let s = Store::open_in_memory(SecretKey::from_bytes([3; 32])).unwrap();
        let mut r = route("Lake loop");
        r.sport = Sport::Kayak;
        let id = s.insert_route(&r).unwrap();
        assert_eq!(s.get_route(&id).unwrap().sport, Sport::Kayak);
        let old = postcard::to_stdvec(&route("Old")).unwrap();
        assert_eq!(decode_route(&old).unwrap().name, "Old");
        assert!(is_valid_plain(Kind::Route, &old));
        assert!(is_valid_plain(Kind::Route, &encode_route(&r).unwrap()));
    }

    #[test]
    fn routes_round_trip_and_are_encrypted_on_disk() {
        let dir =
            std::env::temp_dir().join(format!("waypoint-route-{}", ActivityId::random().unwrap()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("log.db");
        let marker = "ZEBRA-UNIQUE-ROUTE-NAME";
        let id = {
            let s = Store::open(&path, SecretKey::from_bytes([5; 32])).unwrap();
            let id = s.insert_route(&route(marker)).unwrap();
            assert_eq!(s.get_route(&id).unwrap(), route(marker));
            id
        };
        let mut all = Vec::new();
        for e in std::fs::read_dir(&dir).unwrap() {
            all.extend(std::fs::read(e.unwrap().path()).unwrap());
        }
        assert!(!String::from_utf8_lossy(&all).contains(marker));
        let s = Store::open(&path, SecretKey::from_bytes([5; 32])).unwrap();
        assert_eq!(s.load_all_routes().unwrap().len(), 1);
        s.delete_route(&id).unwrap();
        assert!(matches!(s.get_route(&id), Err(StoreError::NotFound)));
        assert!(matches!(s.delete_route(&id), Err(StoreError::NotFound)));
        drop(s);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_route_cannot_be_opened_as_an_activity_or_swapped_between_rows() {
        let s = Store::open_in_memory(SecretKey::from_bytes([6; 32])).unwrap();
        let a = s.insert_route(&route("a")).unwrap();
        let b = s.insert_route(&route("b")).unwrap();
        let blob_a: Vec<u8> = s
            .conn
            .query_row(
                "SELECT blob FROM routes WHERE id=?1",
                params![a.0.as_slice()],
                |r| r.get(0),
            )
            .unwrap();
        s.conn
            .execute(
                "UPDATE routes SET blob=?1 WHERE id=?2",
                params![blob_a, b.0.as_slice()],
            )
            .unwrap();
        assert!(matches!(s.get_route(&b), Err(StoreError::Crypto(_))));
        // Same ID in the activities table does not exist.
        assert!(matches!(s.get(&a), Err(StoreError::NotFound)));
    }
}

#[cfg(test)]
mod meta_tests {
    use super::*;
    use crate::model::{Sport, TrackPoint};

    fn act() -> Activity {
        Activity {
            name: "Run".into(),
            sport: Sport::Run,
            points: vec![
                TrackPoint::new(0, 1.0, 2.0),
                TrackPoint::new(1000, 1.0, 2.001),
            ],
        }
    }

    /// Every sport, its variant and Other's own name survive the store (ADR 0026).
    #[test]
    fn every_sport_survives_with_its_extras() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        for &sport in Sport::all() {
            let mut a = act();
            a.sport = sport;
            let mut meta = ActivityMeta {
                notes: format!("notes for {}", sport.key()),
                ..Default::default()
            };
            meta.extra.variant = "indoor".into();
            if sport == Sport::Other {
                meta.extra.own_name = "Fencing".into();
            }
            let id = s.insert_with_meta(&a, &meta).unwrap();
            let (b, mut m) = s.get_with_meta(&id).unwrap();
            assert!(m.extra.details_ms.is_some(), "every write is stamped");
            m.extra.details_ms = None;
            assert_eq!(b.sport, sport, "{}", sport.key());
            assert_eq!(m, meta, "{}", sport.key());
        }
    }

    /// An older app (which reads activity then metadata, nothing after) opens a new activity:
    /// a new sport shows as Other and the metadata is all there.
    #[test]
    fn an_older_reader_opens_the_new_form() {
        #[derive(serde::Deserialize, Debug)]
        struct OldMeta {
            manual: bool,
            notes: String,
            source: String,
            source_id: String,
            also_from: Vec<String>,
            effort: Option<u8>,
        }
        let mut a = act();
        a.sport = Sport::SkiAlpine;
        let mut meta = ActivityMeta {
            manual: true,
            notes: "Powder day".into(),
            source: "Fitbit".into(),
            ..Default::default()
        };
        meta.effort = Some(6);
        meta.extra.variant = "resort".into();
        let plain = encode_activity(&a, &meta).unwrap();
        let (old_act, old_meta) = postcard::from_bytes::<(Activity, OldMeta)>(&plain).unwrap();
        assert_eq!(old_act.sport, Sport::Other);
        assert_eq!(old_act.points, a.points);
        assert!(old_meta.manual);
        assert_eq!(old_meta.notes, "Powder day");
        assert_eq!(old_meta.source, "Fitbit");
        assert_eq!(
            (old_meta.source_id.as_str(), old_meta.also_from.len()),
            ("", 0)
        );
        assert_eq!(old_meta.effort, Some(6));
        // And this version reads it back whole.
        let (b, m) = decode_activity(&plain).unwrap();
        assert_eq!(b.sport, Sport::SkiAlpine);
        assert_eq!(m, meta);
        assert!(is_valid_plain(Kind::Activity, &plain));
    }

    /// Data a newer version adds (a tag this one does not know) is kept as it was.
    #[test]
    fn unknown_extras_survive_a_save() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let mut meta = ActivityMeta::default();
        meta.extra.unknown = vec![(99, vec![1, 2, 3])];
        let id = s.insert_with_meta(&act(), &meta).unwrap();
        let (a, m) = s.get_with_meta(&id).unwrap();
        s.write_with_meta(&id, &a, &m).unwrap();
        assert_eq!(
            s.get_with_meta(&id).unwrap().1.extra.unknown,
            vec![(99, vec![1, 2, 3])]
        );
    }

    /// The two-part rows every phone holds today (activity, metadata) read as they were.
    #[test]
    fn todays_rows_read_unchanged() {
        let mut meta = ActivityMeta {
            manual: true,
            notes: "Hills".into(),
            source: "Fitbit".into(),
            ..Default::default()
        };
        meta.also_from = vec!["strava:3".into()];
        meta.effort = Some(4);
        let plain = postcard::to_stdvec(&(act(), &meta)).unwrap();
        let (a, m) = decode_activity(&plain).unwrap();
        assert_eq!(a, act());
        assert_eq!(m, meta);
    }

    /// A sport key from a newer version survives a save here, until a sport is picked.
    #[test]
    fn an_unknown_sport_key_survives_a_save() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let mut a = act();
        a.sport = Sport::Other;
        let plain = postcard::to_stdvec(&(
            &a,
            ActivityMeta::default(),
            vec![(TAG_SPORT, b"fencing".to_vec())],
        ))
        .unwrap();
        let (b, m) = decode_activity(&plain).unwrap();
        assert_eq!(b.sport, Sport::Other);
        let id = s.insert_with_meta(&b, &m).unwrap();
        let again = s.plain_of(Kind::Activity, &id).unwrap();
        let x: (Activity, ActivityMeta, Vec<(u16, Vec<u8>)>) =
            postcard::from_bytes(&again).unwrap();
        assert_eq!(
            x.2.iter()
                .filter(|(t, _)| *t != TAG_DETAILS_MS)
                .cloned()
                .collect::<Vec<_>>(),
            vec![(TAG_SPORT, b"fencing".to_vec())]
        );
        // Picking a sport replaces it.
        let (mut c, m2) = s.get_with_meta(&id).unwrap();
        c.sport = Sport::Kayak;
        s.write_with_meta(&id, &c, &m2).unwrap();
        assert_eq!(s.get_with_meta(&id).unwrap().0.sport, Sport::Kayak);
        let x: (Activity, ActivityMeta, Vec<(u16, Vec<u8>)>) =
            postcard::from_bytes(&s.plain_of(Kind::Activity, &id).unwrap()).unwrap();
        assert_eq!(
            x.2.iter()
                .filter(|(t, _)| *t != TAG_DETAILS_MS)
                .cloned()
                .collect::<Vec<_>>(),
            vec![(TAG_SPORT, b"kayak".to_vec())]
        );
    }

    /// A key for a sport this version does not know leaves the activity as Other.
    #[test]
    fn an_unknown_sport_key_reads_as_other() {
        let mut a = act();
        a.sport = Sport::Other;
        let plain = postcard::to_stdvec(&(
            a,
            ActivityMeta::default(),
            vec![(TAG_SPORT, b"underwater_hockey".to_vec())],
        ))
        .unwrap();
        assert_eq!(decode_activity(&plain).unwrap().0.sport, Sport::Other);
    }

    #[test]
    fn metadata_round_trips() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let meta = ActivityMeta {
            manual: true,
            notes: "Felt strong".into(),
            source: "Samsung Health".into(),
            source_id: "hc:abc".into(),
            also_from: vec!["strava:1".into()],
            effort: Some(7),
            ..Default::default()
        };
        let id = s.insert_with_meta(&act(), &meta).unwrap();
        let (a, mut m) = s.get_with_meta(&id).unwrap();
        m.extra.details_ms = None;
        assert_eq!(a, act());
        assert_eq!(m, meta);
        assert_eq!(s.get(&id).unwrap(), act());
        assert_eq!(s.load_all_with_meta().unwrap().len(), 1);
    }

    /// Rows saved before a metadata field was added keep everything they had: notes, the
    /// hand-entry mark, the source and the other sources (bug found 2026-11-12: they opened
    /// with empty metadata, and saving them again would have erased it).
    #[test]
    fn metadata_saved_by_every_earlier_layout_is_kept() {
        #[derive(serde::Serialize)]
        struct V1<'a> {
            manual: bool,
            notes: &'a str,
        }
        #[derive(serde::Serialize)]
        struct V2<'a> {
            manual: bool,
            notes: &'a str,
            source: &'a str,
            source_id: &'a str,
        }
        #[derive(serde::Serialize)]
        struct V3<'a> {
            manual: bool,
            notes: &'a str,
            source: &'a str,
            source_id: &'a str,
            also_from: Vec<&'a str>,
        }
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let put = |plain: Vec<u8>| {
            let id = ActivityId::random().unwrap();
            let sealed = crypto::seal(&s.key, &activity_context(&id), &plain).unwrap();
            s.conn
                .execute(
                    "INSERT INTO activities (id, blob) VALUES (?1, ?2)",
                    params![id.0.as_slice(), sealed],
                )
                .unwrap();
            assert!(is_valid_plain(Kind::Activity, &plain));
            id
        };
        let v1 = put(postcard::to_stdvec(&(
            act(),
            V1 {
                manual: true,
                notes: "Hills",
            },
        ))
        .unwrap());
        let v2 = put(postcard::to_stdvec(&(
            act(),
            V2 {
                manual: false,
                notes: "Easy",
                source: "Fitbit",
                source_id: "hc:1",
            },
        ))
        .unwrap());
        let v3 = put(postcard::to_stdvec(&(
            act(),
            V3 {
                manual: false,
                notes: "Club run",
                source: "Samsung Health",
                source_id: "hc:2",
                also_from: vec!["strava:9"],
            },
        ))
        .unwrap());
        let (a, m) = s.get_with_meta(&v1).unwrap();
        assert_eq!(a, act());
        assert_eq!((m.manual, m.notes.as_str()), (true, "Hills"));
        let (_, m) = s.get_with_meta(&v2).unwrap();
        assert_eq!(
            (m.notes.as_str(), m.source.as_str(), m.source_id.as_str()),
            ("Easy", "Fitbit", "hc:1")
        );
        let (_, m) = s.get_with_meta(&v3).unwrap();
        assert_eq!(m.notes, "Club run");
        assert_eq!(m.source, "Samsung Health");
        assert_eq!(m.also_from, vec!["strava:9".to_string()]);
        assert_eq!(m.effort, None);
        assert_eq!(s.load_all_with_meta().unwrap().len(), 3);
        let mut seen = 0;
        s.each_with_meta(|_, _, _| -> Result<(), StoreError> {
            seen += 1;
            Ok(())
        })
        .unwrap();
        assert_eq!(seen, 3, "one at a time, every one");
    }

    /// Rows saved by the first version hold the activity alone. They must still open.
    #[test]
    fn activities_saved_by_the_older_format_still_open() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let id = ActivityId::random().unwrap();
        let old_plain = postcard::to_stdvec(&act()).unwrap();
        let sealed = crypto::seal(&s.key, &activity_context(&id), &old_plain).unwrap();
        s.conn
            .execute(
                "INSERT INTO activities (id, blob) VALUES (?1, ?2)",
                params![id.0.as_slice(), sealed],
            )
            .unwrap();
        let (a, m) = s.get_with_meta(&id).unwrap();
        assert_eq!(a, act());
        assert_eq!(m, ActivityMeta::default());
        // Saving it again upgrades the row to the new form.
        s.write_with_meta(
            &id,
            &a,
            &ActivityMeta {
                manual: false,
                notes: "edited".into(),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(s.get_with_meta(&id).unwrap().1.notes, "edited");
    }

    #[test]
    fn corrupt_plaintext_is_still_an_error() {
        let s = Store::open_in_memory(SecretKey::from_bytes([9; 32])).unwrap();
        let id = ActivityId::random().unwrap();
        let sealed = crypto::seal(&s.key, &activity_context(&id), &[0xFF, 0xFF, 0xFF]).unwrap();
        s.conn
            .execute(
                "INSERT INTO activities (id, blob) VALUES (?1, ?2)",
                params![id.0.as_slice(), sealed],
            )
            .unwrap();
        assert!(matches!(s.get_with_meta(&id), Err(StoreError::Decode)));
    }
}

// ---------------------------------------------------------------------------------------------
// Sync support: raw bytes in and out, and what this phone remembers about synced items.
// ---------------------------------------------------------------------------------------------

use crate::sync::{Kind, SyncRecord};

fn table(kind: Kind) -> &'static str {
    match kind {
        Kind::Activity => "activities",
        Kind::Route => "routes",
        Kind::Strength => "strength_items",
        // Never used: the follow list and the places list live in sealed notes.
        Kind::Social | Kind::Places => "meta",
        Kind::ActivityInfo => "activity_info",
    }
}

/// The one backup item that holds the follow list (the same id on every account: ids are per
/// account on the server).
pub const SOCIAL_ID: ActivityId = ActivityId([0x50; 16]);
const FOLLOW_NOTE: &str = "follow_list";

/// The one backup item that holds the places list (ADR 0032; store_places.rs).
pub const PLACES_ID: ActivityId = ActivityId([0x51; 16]);

#[path = "store_places.rs"]
mod places;
use places::PLACES_NOTE;

#[path = "store_base.rs"]
mod base;

fn item_context(kind: Kind, id: &ActivityId) -> Vec<u8> {
    match kind {
        Kind::Activity => activity_context(id),
        Kind::Route => route_context(id),
        Kind::Strength => format!("waypoint/strength/{id}").into_bytes(),
        Kind::Social => format!("waypoint/social/{id}").into_bytes(),
        Kind::Places => format!("waypoint/places/{id}").into_bytes(),
        Kind::ActivityInfo => format!("waypoint/activity-info/{id}").into_bytes(),
    }
}

/// The largest strength item kept: a routine of many exercises is a few kilobytes.
pub const STRENGTH_ITEM_MAX: usize = 256 * 1024;

/// A strength item is a JSON object whose "type" is "routine", "exercise" or "plan" (a session
/// plan for yoga and the like; the app's own format, versioned inside). Anything else from
/// another device is refused.
pub fn is_strength_item(plain: &[u8]) -> bool {
    if plain.len() > STRENGTH_ITEM_MAX {
        return false;
    }
    match serde_json::from_slice::<serde_json::Value>(plain) {
        Ok(serde_json::Value::Object(m)) => matches!(
            m.get("type").and_then(serde_json::Value::as_str),
            Some("routine" | "exercise" | "plan")
        ),
        _ => false,
    }
}

/// Earlier layouts of [`ActivityMeta`], oldest first. The stored form has no field names, so a
/// row saved before a field was added cannot be read as the current layout: it runs out of
/// bytes. Each layout is tried in turn, newest first, so nothing written earlier is lost (until
/// 2026-11-12 such rows lost their notes, hand-entry mark and source when read).
#[derive(serde::Deserialize)]
struct MetaV1 {
    manual: bool,
    notes: String,
}

#[derive(serde::Deserialize)]
struct MetaV2 {
    manual: bool,
    notes: String,
    source: String,
    source_id: String,
}

#[derive(serde::Deserialize)]
struct MetaV3 {
    manual: bool,
    notes: String,
    source: String,
    source_id: String,
    also_from: Vec<String>,
}

/// Extras tags (ADR 0026). A reader keeps tags it does not know as they are.
pub const TAG_SPORT: u16 = 1;
pub const TAG_VARIANT: u16 = 2;
pub const TAG_OWN_NAME: u16 = 3;
pub const TAG_WORKOUT: u16 = 4;
pub const TAG_POOL: u16 = 5;
/// When the details were last written (plan-e2.md): 8 bytes, little-endian ms.
pub const TAG_DETAILS_MS: u16 = 6;

type Extras = Vec<(u16, Vec<u8>)>;

fn extras_of(act: &Activity, meta: &ActivityMeta) -> Extras {
    let mut out: Extras = Vec::new();
    if act.sport.needs_key() {
        out.push((TAG_SPORT, act.sport.key().as_bytes().to_vec()));
    }
    if !meta.extra.variant.is_empty() {
        out.push((TAG_VARIANT, meta.extra.variant.as_bytes().to_vec()));
    }
    if !meta.extra.own_name.is_empty() {
        out.push((TAG_OWN_NAME, meta.extra.own_name.as_bytes().to_vec()));
    }
    if let Some(w) = meta.extra.workout.as_ref().filter(|w| !w.is_empty()) {
        out.push((TAG_WORKOUT, w.encode()));
    }
    if let Some(p) = &meta.extra.pool {
        out.push((TAG_POOL, p.encode()));
    }
    if let Some(ms) = meta.extra.details_ms {
        out.push((TAG_DETAILS_MS, ms.to_le_bytes().to_vec()));
    }
    for (tag, bytes) in &meta.extra.unknown {
        // A kept sport key from a newer version stays only while the sport is still Other
        // (the person may have picked a sport since).
        if *tag == TAG_SPORT && act.sport != crate::model::Sport::Other {
            continue;
        }
        if !out.iter().any(|(t, _)| t == tag) {
            out.push((*tag, bytes.clone()));
        }
    }
    out
}

fn apply_extras(act: &mut Activity, meta: &mut ActivityMeta, extras: Extras) {
    for (tag, bytes) in extras {
        let text = || String::from_utf8_lossy(&bytes).into_owned();
        match tag {
            TAG_SPORT => {
                // Only an activity stored as Other carries a key. A key this version does not
                // know is kept as it was, so saving here never loses a newer phone's sport.
                match crate::sports::by_key(&text()) {
                    Some(s) if act.sport == crate::model::Sport::Other => act.sport = s,
                    _ => meta.extra.unknown.push((tag, bytes)),
                }
            }
            TAG_VARIANT => meta.extra.variant = text(),
            TAG_OWN_NAME => meta.extra.own_name = text(),
            // A workout in a version this app cannot read is kept as it was.
            TAG_WORKOUT => match crate::workout::WorkoutLog::decode(&bytes) {
                Some(w) => meta.extra.workout = Some(w),
                None => meta.extra.unknown.push((tag, bytes)),
            },
            TAG_POOL => match crate::model::PoolSwim::decode(&bytes) {
                Some(p) => meta.extra.pool = Some(p),
                None => meta.extra.unknown.push((tag, bytes)),
            },
            TAG_DETAILS_MS => match <[u8; 8]>::try_from(bytes.as_slice()) {
                Ok(b) => meta.extra.details_ms = Some(i64::from_le_bytes(b)),
                Err(_) => meta.extra.unknown.push((tag, bytes)),
            },
            _ => meta.extra.unknown.push((tag, bytes)),
        }
    }
}

/// A stored route: the route, then extras (its sport key when the sport is stored as Other).
pub fn encode_route(route: &crate::route::Route) -> Result<Vec<u8>, StoreError> {
    let mut extras: Extras = Vec::new();
    if route.sport.needs_key() {
        extras.push((TAG_SPORT, route.sport.key().as_bytes().to_vec()));
    }
    postcard::to_stdvec(&(route, extras)).map_err(|_| StoreError::Decode)
}

/// Reads a stored route, with or without extras (routes saved before ADR 0026 have none).
pub fn decode_route(plain: &[u8]) -> Option<crate::route::Route> {
    if let Ok((mut r, extras)) = postcard::from_bytes::<(crate::route::Route, Extras)>(plain) {
        for (tag, bytes) in extras {
            if tag == TAG_SPORT && r.sport == crate::model::Sport::Other {
                if let Some(s) = crate::sports::by_key(&String::from_utf8_lossy(&bytes)) {
                    r.sport = s;
                }
            }
        }
        return Some(r);
    }
    postcard::from_bytes::<crate::route::Route>(plain).ok()
}

/// The stored form: activity, metadata, extras (ADR 0026).
pub fn encode_activity(act: &Activity, meta: &ActivityMeta) -> Result<Vec<u8>, StoreError> {
    postcard::to_stdvec(&(act, meta, extras_of(act, meta))).map_err(|_| StoreError::Decode)
}

/// Reads a stored activity in any layout this app has ever written.
pub fn decode_activity(plain: &[u8]) -> Option<(Activity, ActivityMeta)> {
    if let Ok((mut a, mut m, x)) = postcard::from_bytes::<(Activity, ActivityMeta, Extras)>(plain) {
        apply_extras(&mut a, &mut m, x);
        return Some((a, m));
    }
    if let Ok(pair) = postcard::from_bytes::<(Activity, ActivityMeta)>(plain) {
        return Some(pair);
    }
    if let Ok((a, m)) = postcard::from_bytes::<(Activity, MetaV3)>(plain) {
        let meta = ActivityMeta {
            manual: m.manual,
            notes: m.notes,
            source: m.source,
            source_id: m.source_id,
            also_from: m.also_from,
            ..ActivityMeta::default()
        };
        return Some((a, meta));
    }
    if let Ok((a, m)) = postcard::from_bytes::<(Activity, MetaV2)>(plain) {
        let meta = ActivityMeta {
            manual: m.manual,
            notes: m.notes,
            source: m.source,
            source_id: m.source_id,
            ..ActivityMeta::default()
        };
        return Some((a, meta));
    }
    if let Ok((a, m)) = postcard::from_bytes::<(Activity, MetaV1)>(plain) {
        let meta = ActivityMeta {
            manual: m.manual,
            notes: m.notes,
            ..ActivityMeta::default()
        };
        return Some((a, meta));
    }
    // The first version stored the activity alone.
    postcard::from_bytes::<Activity>(plain)
        .ok()
        .map(|a| (a, ActivityMeta::default()))
}

/// Bytes from another device are checked before they are stored: they must read as the kind of
/// item they claim to be.
fn is_valid_plain(kind: Kind, plain: &[u8]) -> bool {
    match kind {
        Kind::Activity => decode_activity(plain).is_some(),
        Kind::Route => decode_route(plain).is_some(),
        Kind::Strength => is_strength_item(plain),
        Kind::Social => crate::follow_list::FollowList::from_json(plain).is_some(),
        Kind::Places => crate::places::Places::from_json(plain).is_some(),
        Kind::ActivityInfo => crate::details::Details::decode(plain).is_some(),
    }
}

impl Store {
    /// The decrypted stored bytes of one item, as they go into a blob.
    pub fn plain_of(&self, kind: Kind, id: &ActivityId) -> Result<Vec<u8>, StoreError> {
        if kind == Kind::Social {
            return match self.sealed_note(FOLLOW_NOTE)? {
                Some(b) if *id == SOCIAL_ID => Ok(b),
                _ => Err(StoreError::NotFound),
            };
        }
        if kind == Kind::Places {
            // What goes into the backup: provisional areas stay on this phone.
            return match self.sealed_note(PLACES_NOTE)? {
                Some(b) if *id == PLACES_ID => Ok(places::read(Some(&b))?.for_backup()),
                _ => Err(StoreError::NotFound),
            };
        }
        let sealed: Vec<u8> = self
            .conn
            .query_row(
                &format!("SELECT blob FROM {} WHERE id = ?1", table(kind)),
                params![id.0.as_slice()],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(StoreError::NotFound)?;
        Ok(crypto::open(&self.key, &item_context(kind, id), &sealed)?)
    }

    /// Stores bytes that came from another device, replacing any item with this id.
    pub fn put_plain(&self, kind: Kind, id: &ActivityId, plain: &[u8]) -> Result<(), StoreError> {
        if !is_valid_plain(kind, plain) {
            return Err(StoreError::Decode);
        }
        if kind == Kind::Social {
            // Another phone's copy: merged entry by entry, never replacing what is here.
            if *id != SOCIAL_ID {
                return Err(StoreError::Decode);
            }
            let theirs =
                crate::follow_list::FollowList::from_json(plain).ok_or(StoreError::Decode)?;
            let mut mine = match self.sealed_note(FOLLOW_NOTE)? {
                Some(b) => {
                    crate::follow_list::FollowList::from_json(&b).ok_or(StoreError::Decode)?
                }
                None => Default::default(),
            };
            mine.merge(&theirs);
            return self.set_sealed_note(FOLLOW_NOTE, &mine.to_json());
        }
        if kind == Kind::Places {
            // Merged entry by entry too, in one transaction with any other writer.
            if *id != PLACES_ID {
                return Err(StoreError::Decode);
            }
            let theirs = crate::places::Places::from_json(plain).ok_or(StoreError::Decode)?;
            let now = places::now_ms();
            return self
                .update_places(|mine| mine.merge(&theirs, now))?
                .map_err(|_| StoreError::Decode);
        }
        if kind == Kind::ActivityInfo {
            let d = crate::details::Details::decode(plain).ok_or(StoreError::Decode)?;
            let activity = d.activity_id().ok_or(StoreError::Decode)?;
            // Never attach details to another activity than the id says.
            if crate::details::details_id(&activity) != *id {
                return Err(StoreError::Decode);
            }
            let sealed = crypto::seal(&self.key, &item_context(kind, id), plain)?;
            self.conn.execute(
                "INSERT INTO activity_info (id, activity, blob) VALUES (?1, ?2, ?3)
                 ON CONFLICT(id) DO UPDATE SET activity = excluded.activity, blob = excluded.blob",
                params![id.0.as_slice(), activity.0.as_slice(), sealed],
            )?;
            return Ok(());
        }
        let sealed = crypto::seal(&self.key, &item_context(kind, id), plain)?;
        self.conn.execute(
            &format!(
                "INSERT INTO {} (id, blob) VALUES (?1, ?2)
                 ON CONFLICT(id) DO UPDATE SET blob = excluded.blob",
                table(kind)
            ),
            params![id.0.as_slice(), sealed],
        )?;
        Ok(())
    }

    /// Deletes an item if it is here. Returns whether there was one.
    pub fn remove_item(&self, kind: Kind, id: &ActivityId) -> Result<bool, StoreError> {
        // The follow list and the places list are never removed by a sync: removals live inside
        // them.
        if matches!(kind, Kind::Social | Kind::Places) {
            return Ok(false);
        }
        let n = self.conn.execute(
            &format!("DELETE FROM {} WHERE id = ?1", table(kind)),
            params![id.0.as_slice()],
        )?;
        if kind == Kind::Activity {
            self.remove_details(id)?;
        }
        if n > 0 {
            self.unpin_places(id)?;
        }
        Ok(n > 0)
    }

    /// Removes an activity's details item. Its sync record stays, so the next sync sends a signed
    /// deletion for it too (plan-e2.md).
    fn remove_details(&self, activity: &ActivityId) -> Result<(), StoreError> {
        self.conn.execute(
            "DELETE FROM activity_info WHERE id = ?1",
            params![crate::details::details_id(activity).0.as_slice()],
        )?;
        Ok(())
    }

    /// An activity's details item for reading the activity: one that cannot be read (a damaged
    /// row) counts as none, so it can never hide the activity, or the whole log, from view.
    fn details_for_reading(&self, activity: &ActivityId) -> Option<crate::details::Details> {
        self.details_of(activity).ok().flatten()
    }

    /// An activity's details item, if one is here and reads.
    pub fn details_of(
        &self,
        activity: &ActivityId,
    ) -> Result<Option<crate::details::Details>, StoreError> {
        match self.plain_of(Kind::ActivityInfo, &crate::details::details_id(activity)) {
            Ok(plain) => Ok(crate::details::Details::decode(&plain)),
            Err(StoreError::NotFound) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Every strength item (routines and your own exercises) with its JSON.
    pub fn strength_items(&self) -> Result<Vec<(ActivityId, Vec<u8>)>, StoreError> {
        let mut out = Vec::new();
        for id in self.item_ids(Kind::Strength)? {
            out.push((id, self.plain_of(Kind::Strength, &id)?));
        }
        Ok(out)
    }

    pub fn item_ids(&self, kind: Kind) -> Result<Vec<ActivityId>, StoreError> {
        if kind == Kind::Social {
            return Ok(if self.sealed_note(FOLLOW_NOTE)?.is_some() {
                vec![SOCIAL_ID]
            } else {
                Vec::new()
            });
        }
        if kind == Kind::Places {
            return Ok(if self.sealed_note(PLACES_NOTE)?.is_some() {
                vec![PLACES_ID]
            } else {
                Vec::new()
            });
        }
        let mut stmt = self
            .conn
            .prepare(&format!("SELECT id FROM {}", table(kind)))?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let arr: [u8; 16] = row?.try_into().map_err(|_| StoreError::Decode)?;
            out.push(ActivityId(arr));
        }
        Ok(out)
    }

    pub fn sync_record(
        &self,
        kind: Kind,
        id: &ActivityId,
    ) -> Result<Option<SyncRecord>, StoreError> {
        let row: Option<(i64, Vec<u8>)> = self
            .conn
            .query_row(
                "SELECT seq, hash FROM sync_state WHERE kind = ?1 AND id = ?2",
                params![kind.as_str(), id.0.as_slice()],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        row.map(|(seq, hash)| {
            let hash: [u8; 32] = hash.try_into().map_err(|_| StoreError::Decode)?;
            Ok(SyncRecord { seq, hash })
        })
        .transpose()
    }

    pub fn set_sync_record(
        &self,
        kind: Kind,
        id: &ActivityId,
        rec: SyncRecord,
    ) -> Result<(), StoreError> {
        self.conn.execute(
            "INSERT INTO sync_state (kind, id, seq, hash) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(kind, id) DO UPDATE SET seq = excluded.seq, hash = excluded.hash",
            params![kind.as_str(), id.0.as_slice(), rec.seq, rec.hash.as_slice()],
        )?;
        Ok(())
    }

    pub fn forget_sync_record(&self, kind: Kind, id: &ActivityId) -> Result<(), StoreError> {
        self.conn.execute(
            "DELETE FROM sync_state WHERE kind = ?1 AND id = ?2",
            params![kind.as_str(), id.0.as_slice()],
        )?;
        if kind == Kind::Activity {
            self.forget_sync_base(kind, id)?;
        }
        Ok(())
    }

    pub fn sync_records(&self, kind: Kind) -> Result<Vec<(ActivityId, SyncRecord)>, StoreError> {
        let mut stmt = self
            .conn
            .prepare("SELECT id, seq, hash FROM sync_state WHERE kind = ?1")?;
        let rows = stmt.query_map([kind.as_str()], |r| {
            Ok((
                r.get::<_, Vec<u8>>(0)?,
                r.get::<_, i64>(1)?,
                r.get::<_, Vec<u8>>(2)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id, seq, hash) = row?;
            let id: [u8; 16] = id.try_into().map_err(|_| StoreError::Decode)?;
            let hash: [u8; 32] = hash.try_into().map_err(|_| StoreError::Decode)?;
            out.push((ActivityId(id), SyncRecord { seq, hash }));
        }
        Ok(out)
    }

    /// The highest signed counter this phone has seen for an item (0: none, or only versions
    /// made before signatures).
    pub fn seen_counter(&self, kind: Kind, id: &ActivityId) -> Result<u64, StoreError> {
        let n: Option<i64> = self
            .conn
            .query_row(
                "SELECT counter FROM sync_seen WHERE kind = ?1 AND id = ?2",
                params![kind.as_str(), id.0.as_slice()],
                |r| r.get(0),
            )
            .optional()?;
        Ok(n.unwrap_or(0).max(0) as u64)
    }

    /// Remembers a signed counter seen for an item; never goes down.
    pub fn note_counter(
        &self,
        kind: Kind,
        id: &ActivityId,
        counter: u64,
    ) -> Result<(), StoreError> {
        let n = i64::try_from(counter).map_err(|_| StoreError::Decode)?;
        self.conn.execute(
            "INSERT INTO sync_seen (kind, id, counter) VALUES (?1, ?2, ?3)
             ON CONFLICT(kind, id) DO UPDATE SET counter = MAX(counter, excluded.counter)",
            params![kind.as_str(), id.0.as_slice(), n],
        )?;
        Ok(())
    }

    /// A different account syncs from this phone (a shared tablet; independent review
    /// 2026-11-25, C3). What every account keeps under the same id (the sync records and highest
    /// counters of the follow list and the places list, and the list cursor) is put aside for the
    /// account leaving, and the arriving account's comes back. Every other item's records stay:
    /// their ids are random, so each belongs to one account, and keeping them lets that account's
    /// unsent edits go up when it is back, and keeps refusing older versions it has seen. The
    /// sealed notes named in `lists` (the follow list, the places list) are moved the same way.
    /// One transaction, so a phone stopped halfway never files one account's list under the other
    /// (independent review 2026-11-25, L2).
    pub fn sync_switch_account(
        &self,
        old: Option<&str>,
        new: &str,
        lists: &[&str],
    ) -> Result<(), StoreError> {
        let tx = self.conn.unchecked_transaction()?;
        let at = |k: &str, a: &str| format!("{k}@{a}");
        if let Some(old) = old.filter(|o| !o.is_empty()) {
            for &note in lists {
                if let Some(list) = self.sealed_note(note)?.map(zeroize::Zeroizing::new) {
                    self.set_sealed_note(&at(note, old), &list)?;
                }
                let theirs = at(note, new);
                match self.sealed_note(&theirs)?.map(zeroize::Zeroizing::new) {
                    Some(list) => {
                        self.set_sealed_note(note, &list)?;
                        self.remove_sealed_note(&theirs)?;
                    }
                    None => self.remove_sealed_note(note)?,
                }
            }
        }
        // The items every account keeps under one id: the follow list and the places list.
        let shared = [
            (Kind::Social, SOCIAL_ID, "sync_social"),
            (Kind::Places, PLACES_ID, "sync_places"),
        ];
        if let Some(old) = old.filter(|o| !o.is_empty()) {
            if let Some(c) = self.note("sync_cursor")? {
                self.set_note(&at("sync_cursor", old), &c)?;
            }
            for (kind, id, name) in shared {
                if let Some(r) = self.sync_record(kind, &id)? {
                    let hash: String = r.hash.iter().map(|b| format!("{b:02x}")).collect();
                    self.set_note(&at(name, old), &format!("{}:{hash}", r.seq))?;
                }
                let seen = self.seen_counter(kind, &id)?;
                if seen > 0 {
                    self.set_note(&at(&format!("{name}_seen"), old), &seen.to_string())?;
                }
            }
        }
        for (kind, id, _) in shared {
            self.forget_sync_record(kind, &id)?;
            self.conn.execute(
                "DELETE FROM sync_seen WHERE kind = ?1 AND id = ?2",
                params![kind.as_str(), id.0.as_slice()],
            )?;
        }
        self.remove_note("sync_cursor")?;
        if let Some(c) = self.note(&at("sync_cursor", new))? {
            self.set_note("sync_cursor", &c)?;
            self.remove_note(&at("sync_cursor", new))?;
        }
        for (kind, id, name) in shared {
            if let Some(v) = self.note(&at(name, new))? {
                let rec = v.split_once(':').and_then(|(seq, h)| {
                    let seq = seq.parse::<i64>().ok()?;
                    let bytes: Vec<u8> = (0..h.len())
                        .step_by(2)
                        .map(|i| u8::from_str_radix(h.get(i..i + 2)?, 16).ok())
                        .collect::<Option<_>>()?;
                    Some(SyncRecord {
                        seq,
                        hash: bytes.try_into().ok()?,
                    })
                });
                if let Some(rec) = rec {
                    self.set_sync_record(kind, &id, rec)?;
                }
                self.remove_note(&at(name, new))?;
            }
            let seen_name = at(&format!("{name}_seen"), new);
            if let Some(v) = self.note(&seen_name)? {
                if let Ok(n) = v.parse::<u64>() {
                    self.note_counter(kind, &id, n)?;
                }
                self.remove_note(&seen_name)?;
            }
        }
        self.set_note("sync_account", new)?;
        tx.commit()?;
        Ok(())
    }

    /// A small value kept sealed under this database's key (the follow list: who you follow and
    /// who follows you must not sit readable in the file).
    pub fn sealed_note(&self, name: &str) -> Result<Option<Vec<u8>>, StoreError> {
        let v: Option<Vec<u8>> = self
            .conn
            .query_row(
                "SELECT v FROM meta WHERE k = ?1",
                [format!("sealed:{name}")],
                |r| r.get(0),
            )
            .optional()?;
        match v {
            Some(sealed) => Ok(Some(crypto::open(
                &self.key,
                &sealed_note_context(name),
                &sealed,
            )?)),
            None => Ok(None),
        }
    }

    pub fn set_sealed_note(&self, name: &str, value: &[u8]) -> Result<(), StoreError> {
        let sealed = crypto::seal(&self.key, &sealed_note_context(name), value)?;
        self.conn.execute(
            "INSERT INTO meta (k, v) VALUES (?1, ?2) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            params![format!("sealed:{name}"), sealed],
        )?;
        Ok(())
    }

    /// Reads and replaces a sealed note in one exclusive transaction, so two threads with their
    /// own connections cannot both make a first value (second review of ADR 0031, #6). `f` gets
    /// the value kept now and returns the value to keep instead (None: leave it) and a result.
    pub fn update_sealed_note<T>(
        &self,
        name: &str,
        f: impl FnOnce(Option<&[u8]>) -> Result<(Option<Vec<u8>>, T), StoreError>,
    ) -> Result<T, StoreError> {
        self.conn.execute_batch("BEGIN IMMEDIATE")?;
        let result = (|| {
            let now = self.sealed_note(name)?.map(zeroize::Zeroizing::new);
            let (next, out) = f(now.as_deref().map(Vec::as_slice))?;
            if let Some(v) = next {
                self.set_sealed_note(name, &zeroize::Zeroizing::new(v))?;
            }
            Ok(out)
        })();
        match result {
            Ok(v) => {
                self.conn.execute_batch("COMMIT")?;
                Ok(v)
            }
            Err(e) => {
                let _ = self.conn.execute_batch("ROLLBACK");
                Err(e)
            }
        }
    }

    pub fn remove_sealed_note(&self, name: &str) -> Result<(), StoreError> {
        self.conn
            .execute("DELETE FROM meta WHERE k = ?1", [format!("sealed:{name}")])?;
        Ok(())
    }

    pub fn remove_note(&self, key: &str) -> Result<(), StoreError> {
        self.conn.execute("DELETE FROM meta WHERE k = ?1", [key])?;
        Ok(())
    }

    /// A small text value kept with the database (the sync cursor and account).
    pub fn note(&self, key: &str) -> Result<Option<String>, StoreError> {
        let v: Option<Vec<u8>> = self
            .conn
            .query_row("SELECT v FROM meta WHERE k = ?1", [key], |r| r.get(0))
            .optional()?;
        Ok(v.map(|b| String::from_utf8_lossy(&b).into_owned()))
    }

    pub fn set_note(&self, key: &str, value: &str) -> Result<(), StoreError> {
        self.conn.execute(
            "INSERT INTO meta (k, v) VALUES (?1, ?2)
             ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            params![key, value.as_bytes()],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod sync_store_tests {
    use super::*;
    use crate::model::Sport;
    use crate::sync::fingerprint;

    fn key(b: u8) -> SecretKey {
        SecretKey::from_bytes([b; 32])
    }

    fn act(name: &str) -> Activity {
        crate::edit::manual_activity(name, Sport::Run, 1_700_000_000_000, 600, Some(1000.0), "")
            .unwrap()
            .0
    }

    #[test]
    fn plain_bytes_move_between_two_stores_with_different_keys() {
        let a = Store::open_in_memory(key(1)).unwrap();
        let b = Store::open_in_memory(key(2)).unwrap();
        let id = a.insert(&act("Morning")).unwrap();
        let plain = a.plain_of(Kind::Activity, &id).unwrap();
        b.put_plain(Kind::Activity, &id, &plain).unwrap();
        assert_eq!(b.get(&id).unwrap().name, "Morning");
        assert_eq!(b.plain_of(Kind::Activity, &id).unwrap(), plain);
    }

    #[test]
    fn bytes_that_are_not_an_item_are_refused() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = ActivityId::random().unwrap();
        assert!(s
            .put_plain(Kind::Activity, &id, b"not an activity")
            .is_err());
        assert!(s.put_plain(Kind::Route, &id, &[0xff; 40]).is_err());
        assert!(s.ids().unwrap().is_empty());
    }

    #[test]
    fn an_older_row_without_metadata_also_goes_through() {
        let a = Store::open_in_memory(key(1)).unwrap();
        let id = ActivityId::random().unwrap();
        let old = postcard::to_stdvec(&act("Old")).unwrap();
        a.put_plain(Kind::Activity, &id, &old).unwrap();
        assert_eq!(a.get(&id).unwrap().name, "Old");
    }

    #[test]
    fn a_pool_swim_keeps_its_pool_laps_and_stroke() {
        let s = Store::open_in_memory(SecretKey::generate().unwrap()).unwrap();
        let (act, mut meta) = crate::edit::manual_activity(
            "Pool",
            crate::model::Sport::Swim,
            1_767_254_400_000,
            1800,
            Some(1000.0),
            "",
        )
        .unwrap();
        let pool = crate::model::PoolSwim {
            length_m: 25.0,
            laps: 40,
            stroke: "freestyle".into(),
        };
        meta.extra.variant = "pool".into();
        meta.extra.pool = Some(pool.clone());
        let id = s.insert_with_meta(&act, &meta).unwrap();
        let (_, back) = s.get_with_meta(&id).unwrap();
        assert_eq!(back.extra.pool, Some(pool));
        assert_eq!(back.extra.variant, "pool");
        // A later version's pool record stays as it was rather than being dropped.
        let mut future = meta.clone();
        future.extra.pool = None;
        future.extra.unknown.push((TAG_POOL, vec![9, 1, 2]));
        let id2 = s.insert_with_meta(&act, &future).unwrap();
        let (_, kept) = s.get_with_meta(&id2).unwrap();
        assert!(kept.extra.unknown.contains(&(TAG_POOL, vec![9, 1, 2])));
    }

    #[test]
    fn strength_items_round_trip_and_refuse_anything_else() {
        let s = Store::open_in_memory(SecretKey::generate().unwrap()).unwrap();
        let id = ActivityId::random().unwrap();
        let item = br#"{"type":"routine","v":1,"name":"Push day","exercises":[]}"#;
        s.put_plain(Kind::Strength, &id, item).unwrap();
        assert_eq!(s.strength_items().unwrap(), vec![(id, item.to_vec())]);
        // Not a strength item: refused, whatever the other device claims.
        for bad in [&b"[]"[..], b"{\"type\":\"activity\"}", b"not json", b"{}"] {
            assert!(matches!(
                s.put_plain(Kind::Strength, &ActivityId::random().unwrap(), bad),
                Err(StoreError::Decode)
            ));
        }
        let huge = format!(
            r#"{{"type":"exercise","pad":"{}"}}"#,
            "x".repeat(STRENGTH_ITEM_MAX)
        );
        assert!(!is_strength_item(huge.as_bytes()));
        // Sealed with its own context: the bytes cannot be passed off as an activity.
        assert!(s.plain_of(Kind::Activity, &id).is_err());
        assert!(s.remove_item(Kind::Strength, &id).unwrap());
        assert!(s.strength_items().unwrap().is_empty());
    }

    #[test]
    fn remove_item_reports_whether_anything_was_there() {
        let a = Store::open_in_memory(key(1)).unwrap();
        let id = a.insert(&act("x")).unwrap();
        assert!(a.remove_item(Kind::Activity, &id).unwrap());
        assert!(!a.remove_item(Kind::Activity, &id).unwrap());
        assert!(a.item_ids(Kind::Activity).unwrap().is_empty());
    }

    #[test]
    fn the_follow_list_backs_up_as_one_item_that_merges_and_is_never_removed() {
        use crate::follow_list::{Direction, Entry, FollowList, State};
        let s = Store::open_in_memory(key(5)).unwrap();
        assert!(s.item_ids(Kind::Social).unwrap().is_empty());
        let entry = |id: &str, st: State, at: i64| Entry {
            account_id: id.into(),
            username: id.into(),
            mailbox: String::new(),
            state: st,
            changed_ms: at,
        };
        let mut here = FollowList::default();
        here.set(Direction::Following, entry("a", State::Accepted, 10));
        s.set_sealed_note("follow_list", &here.to_json()).unwrap();
        assert_eq!(s.item_ids(Kind::Social).unwrap(), vec![SOCIAL_ID]);
        // Another phone's copy comes down: merged, not replacing.
        let mut there = FollowList::default();
        there.set(Direction::Follower, entry("b", State::Accepted, 20));
        s.put_plain(Kind::Social, &SOCIAL_ID, &there.to_json())
            .unwrap();
        let now = FollowList::from_json(&s.plain_of(Kind::Social, &SOCIAL_ID).unwrap()).unwrap();
        assert!(
            now.get(Direction::Following, "a").is_some()
                && now.get(Direction::Follower, "b").is_some()
        );
        // A deletion from elsewhere does not remove it; junk does not go in.
        assert!(!s.remove_item(Kind::Social, &SOCIAL_ID).unwrap());
        assert!(s.put_plain(Kind::Social, &SOCIAL_ID, b"junk").is_err());
        assert!(s
            .put_plain(
                Kind::Social,
                &ActivityId::random().unwrap(),
                &there.to_json()
            )
            .is_err());
    }

    #[test]
    fn a_sealed_note_is_not_readable_in_the_file_and_opens_with_the_key() {
        let dir = std::env::temp_dir().join(format!("waypoint-sealed-note-{}", std::process::id()));
        let _ = std::fs::remove_file(&dir);
        {
            let s = Store::open(&dir, key(3)).unwrap();
            assert_eq!(s.sealed_note("follow_list").unwrap(), None);
            s.set_sealed_note("follow_list", b"fern follows olive")
                .unwrap();
            assert_eq!(
                s.sealed_note("follow_list").unwrap().unwrap(),
                b"fern follows olive"
            );
        }
        let raw = std::fs::read(&dir).unwrap();
        assert!(
            !raw.windows(5).any(|w| w == b"olive"),
            "not in the file as text"
        );
        assert!(
            Store::open(&dir, key(4)).is_err(),
            "another key does not open the database"
        );
        let _ = std::fs::remove_file(&dir);
    }

    #[test]
    fn seen_counters_only_go_up() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = ActivityId::random().unwrap();
        assert_eq!(s.seen_counter(Kind::Activity, &id).unwrap(), 0);
        s.note_counter(Kind::Activity, &id, 5).unwrap();
        s.note_counter(Kind::Activity, &id, 3).unwrap();
        assert_eq!(s.seen_counter(Kind::Activity, &id).unwrap(), 5);
        assert_eq!(s.seen_counter(Kind::Route, &id).unwrap(), 0);
        s.note_counter(Kind::Activity, &id, 7).unwrap();
        assert_eq!(s.seen_counter(Kind::Activity, &id).unwrap(), 7);
    }

    #[test]
    fn a_switch_keeps_each_accounts_records_and_sets_the_shared_ones_aside() {
        // Independent review 2026-11-25 (C3): a switch wiped every record, so an unsent edit was
        // overwritten on the way back and older versions were accepted again.
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = ActivityId::random().unwrap();
        let rec = SyncRecord {
            seq: 4,
            hash: fingerprint(b"x"),
        };
        let social = SyncRecord {
            seq: 2,
            hash: fingerprint(b"the first account's people"),
        };
        s.sync_switch_account(None, "acc-a", &[]).unwrap();
        s.set_sync_record(Kind::Activity, &id, rec).unwrap();
        s.note_counter(Kind::Activity, &id, 6).unwrap();
        s.set_sync_record(Kind::Social, &SOCIAL_ID, social).unwrap();
        s.note_counter(Kind::Social, &SOCIAL_ID, 9).unwrap();
        s.set_note("sync_cursor", "12").unwrap();
        s.sync_switch_account(Some("acc-a"), "acc-b", &[]).unwrap();
        // The first account's own items keep their records and counters...
        assert_eq!(s.sync_record(Kind::Activity, &id).unwrap(), Some(rec));
        assert_eq!(s.seen_counter(Kind::Activity, &id).unwrap(), 6);
        // ...what every account has under one id starts fresh for the second...
        assert_eq!(s.sync_record(Kind::Social, &SOCIAL_ID).unwrap(), None);
        assert_eq!(s.seen_counter(Kind::Social, &SOCIAL_ID).unwrap(), 0);
        assert_eq!(s.note("sync_cursor").unwrap(), None);
        assert_eq!(s.note("sync_account").unwrap().as_deref(), Some("acc-b"));
        s.set_note("sync_cursor", "3").unwrap();
        // ...and comes back for the first.
        s.sync_switch_account(Some("acc-b"), "acc-a", &[]).unwrap();
        assert_eq!(
            s.sync_record(Kind::Social, &SOCIAL_ID).unwrap(),
            Some(social)
        );
        assert_eq!(s.seen_counter(Kind::Social, &SOCIAL_ID).unwrap(), 9);
        assert_eq!(s.note("sync_cursor").unwrap().as_deref(), Some("12"));
        s.sync_switch_account(Some("acc-a"), "acc-b", &[]).unwrap();
        assert_eq!(
            s.note("sync_cursor").unwrap().as_deref(),
            Some("3"),
            "the second's own cursor"
        );
    }

    /// The lists named go aside for the account leaving and come back for the one arriving, in
    /// the switch's own transaction (independent review 2026-11-25, L2).
    #[test]
    fn a_switch_moves_each_accounts_lists_with_it() {
        let s = Store::open_in_memory(key(1)).unwrap();
        s.sync_switch_account(None, "acc-a", &["follow_list"])
            .unwrap();
        s.set_sealed_note("follow_list", b"a's people").unwrap();
        s.sync_switch_account(Some("acc-a"), "acc-b", &["follow_list"])
            .unwrap();
        assert_eq!(s.sealed_note("follow_list").unwrap(), None);
        s.set_sealed_note("follow_list", b"b's people").unwrap();
        s.sync_switch_account(Some("acc-b"), "acc-a", &["follow_list"])
            .unwrap();
        assert_eq!(
            s.sealed_note("follow_list").unwrap().as_deref(),
            Some(&b"a's people"[..])
        );
        assert_eq!(s.sealed_note("follow_list@acc-a").unwrap(), None);
        s.sync_switch_account(Some("acc-a"), "acc-b", &["follow_list"])
            .unwrap();
        assert_eq!(
            s.sealed_note("follow_list").unwrap().as_deref(),
            Some(&b"b's people"[..])
        );
        // A switch that fails leaves both lists where they were.
        s.conn
            .execute_batch(
                "CREATE TRIGGER no_switch BEFORE UPDATE ON meta WHEN NEW.k = 'sync_account'
                 BEGIN SELECT RAISE(ABORT, 'stopped'); END;",
            )
            .unwrap();
        assert!(s
            .sync_switch_account(Some("acc-b"), "acc-a", &["follow_list"])
            .is_err());
        assert_eq!(
            s.sealed_note("follow_list").unwrap().as_deref(),
            Some(&b"b's people"[..])
        );
        assert_eq!(
            s.sealed_note("follow_list@acc-a").unwrap().as_deref(),
            Some(&b"a's people"[..])
        );
    }

    #[test]
    fn sync_records_round_trip() {
        let s = Store::open_in_memory(key(1)).unwrap();
        let id = ActivityId::random().unwrap();
        assert_eq!(s.sync_record(Kind::Activity, &id).unwrap(), None);
        let rec = SyncRecord {
            seq: 4,
            hash: fingerprint(b"x"),
        };
        s.set_sync_record(Kind::Activity, &id, rec).unwrap();
        s.set_sync_record(
            Kind::Route,
            &id,
            SyncRecord {
                seq: 9,
                hash: fingerprint(b"y"),
            },
        )
        .unwrap();
        assert_eq!(s.sync_record(Kind::Activity, &id).unwrap(), Some(rec));
        assert_eq!(
            s.sync_records(Kind::Activity).unwrap().len(),
            1,
            "kinds are separate"
        );
    }

    #[test]
    fn a_switch_leaves_the_key_check_alone() {
        let s = Store::open_in_memory(key(1)).unwrap();
        s.sync_switch_account(Some("a"), "b", &[]).unwrap();
        assert!(s.note("canary").unwrap().is_some());
    }
}
