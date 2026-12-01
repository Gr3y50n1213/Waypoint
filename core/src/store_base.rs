//! The base of a later merge for each activity this phone has synced (ADR 0033): its details and
//! a fingerprint of the rest, as last synced (activity_merge.rs). Sealed like every note, kept in
//! the same transaction as the item's sync record, and removed with it.

use super::{ActivityId, Store, StoreError};
use crate::sync::{Kind, SyncRecord};

/// The sealed note holding the base of one item.
fn base_note(kind: Kind, id: &ActivityId) -> String {
    format!("sync-base:{}:{id}", kind.as_str())
}

impl Store {
    /// The base kept for `id` of `kind`, if any.
    pub fn sync_base(&self, kind: Kind, id: &ActivityId) -> Result<Option<Vec<u8>>, StoreError> {
        self.sealed_note(&base_note(kind, id))
    }

    /// Records that `id` was synced (applied or sent), with its base, in one transaction. No base
    /// (what was sent is no longer known): the old one goes, so a later merge never runs against
    /// a wrong base.
    pub fn set_synced_with_base(
        &self,
        kind: Kind,
        id: &ActivityId,
        rec: SyncRecord,
        base: Option<&[u8]>,
    ) -> Result<(), StoreError> {
        let tx = self.conn.unchecked_transaction()?;
        self.set_sync_record(kind, id, rec)?;
        match base {
            Some(b) => self.set_sealed_note(&base_note(kind, id), b)?,
            None => self.remove_sealed_note(&base_note(kind, id))?,
        }
        tx.commit()?;
        Ok(())
    }

    /// Drops the base of `id` (its record went too).
    pub(crate) fn forget_sync_base(&self, kind: Kind, id: &ActivityId) -> Result<(), StoreError> {
        self.remove_sealed_note(&base_note(kind, id))
    }
}

#[cfg(test)]
mod tests {
    use crate::crypto::SecretKey;
    use crate::store::{ActivityId, Store};
    use crate::sync::{Kind, SyncRecord};

    #[test]
    fn the_base_is_kept_with_its_record_and_goes_with_it() {
        let s = Store::open_in_memory(SecretKey::from_bytes([1; 32])).unwrap();
        let id = ActivityId([7; 16]);
        let rec = SyncRecord {
            seq: 4,
            hash: [2; 32],
        };
        s.set_synced_with_base(Kind::Activity, &id, rec, Some(b"base"))
            .unwrap();
        assert_eq!(
            s.sync_base(Kind::Activity, &id).unwrap().as_deref(),
            Some(&b"base"[..])
        );
        assert_eq!(s.sync_record(Kind::Activity, &id).unwrap(), Some(rec));
        // Sent while an edit came in: no base, the old one goes.
        s.set_synced_with_base(Kind::Activity, &id, rec, None)
            .unwrap();
        assert_eq!(s.sync_base(Kind::Activity, &id).unwrap(), None);
        s.set_synced_with_base(Kind::Activity, &id, rec, Some(b"base"))
            .unwrap();
        s.forget_sync_record(Kind::Activity, &id).unwrap();
        assert_eq!(s.sync_base(Kind::Activity, &id).unwrap(), None);
    }
}
