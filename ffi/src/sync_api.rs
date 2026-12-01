//! Sync steps for the app (docs/api/account-protocol.md, "Blob sync"). The app carries messages to
//! and from the server; everything that touches keys or decides what to do happens here. The
//! master key comes from the account state (`account_api`), so these calls fail with
//! `no_master_key` until a login or recovery has opened it.
//!
//! **Signed headers** (plan-d2.md, D2.1): every version this phone uploads, and every deletion,
//! carries a header signed with the identity keys and a per-item counter one past the highest
//! this phone has seen. What comes down is checked against the same keys: a header that does not
//! check, a counter below one seen before, or an unsigned version or deletion of an item seen
//! signed, is refused (`refused`, `blob_refused`) and never applied. Signing needs the identity
//! keys open (`no_identity` until they are).

use crate::account_api::{with_identity, with_keys, with_master};
use crate::api::open_store;
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use serde_json::{json, Value};
use waypoint_core::store::{ActivityId, Store};
use waypoint_core::sync::{self, Action, Kind, LocalView, SyncRecord};

type R = Result<Value, String>;

fn text<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing text argument '{k}'"))
}

fn number(a: &Value, k: &str) -> Result<i64, String> {
    a.get(k)
        .and_then(Value::as_i64)
        .ok_or_else(|| format!("missing integer argument '{k}'"))
}

fn kind(a: &Value) -> Result<Kind, String> {
    Kind::parse(text(a, "kind")?).ok_or_else(|| "unknown kind".to_string())
}

fn item_id(a: &Value) -> Result<ActivityId, String> {
    ActivityId::from_hex(text(a, "id")?).ok_or_else(|| "bad id".to_string())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex32(s: &str) -> Result<[u8; 32], String> {
    if s.len() != 64 || !s.is_ascii() {
        return Err("bad fingerprint".into());
    }
    let mut out = [0u8; 32];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).map_err(|_| "bad fingerprint")?;
    }
    Ok(out)
}

fn e<T: std::fmt::Display>(err: T) -> String {
    err.to_string()
}

/// Remembers the signed counter in `counter`, if one was given.
fn note_counter(store: &Store, k: Kind, id: &ActivityId, a: &Value) -> Result<(), String> {
    match a.get("counter").and_then(Value::as_u64) {
        Some(n) if n > 0 => store.note_counter(k, id, n).map_err(e),
        _ => Ok(()),
    }
}

/// The fingerprint of what is stored here now, or None when the item is not on this phone.
fn local_hash(store: &Store, kind: Kind, id: &ActivityId) -> Result<Option<[u8; 32]>, String> {
    match store.plain_of(kind, id) {
        Ok(plain) => Ok(Some(sync::fingerprint(&plain))),
        Err(waypoint_core::store::StoreError::NotFound) => Ok(None),
        Err(err) => Err(e(err)),
    }
}

/// The sealed note holding the follow list (follows_api.rs).
const FOLLOW_LIST: &str = "follow_list";

/// The sealed note holding the places list (core store_places.rs).
const PLACES_LIST: &str = "places";

/// The note naming which account an item on this phone belongs to, when it was here before
/// another account signed in (`sync_begin`).
pub(crate) fn owner_note(k: Kind, id: &str) -> String {
    format!("owner:{}:{id}", k.as_str())
}

/// Whether an item's record is another account's (kept since C3, noted when someone else signed
/// in): its deletions and its health-backup choice are that account's own.
fn is_theirs(store: &Store, k: Kind, id: &str, current: Option<&str>) -> Result<bool, String> {
    Ok(store
        .note(&owner_note(k, id))
        .map_err(e)?
        .is_some_and(|o| current != Some(o.as_str())))
}

/// Notes a counter the server says it holds (`counter`), so this phone's next version goes past
/// it. The server's word, used only to go past it and capped as the listing's is, so a bad
/// answer cannot stop the backup; what comes down is still checked against its signed header.
fn go_past(store: &Store, k: Kind, id: &ActivityId, a: &Value) -> Result<(), String> {
    let seen = store.seen_counter(k, id).map_err(e)?;
    if let Some(n) = a
        .get("counter")
        .and_then(Value::as_u64)
        .filter(|&n| n > seen && n <= seen.saturating_add(1 << 20) && n < i64::MAX as u64 / 2)
    {
        store.note_counter(k, id, n).map_err(e)?;
    }
    Ok(())
}

/// Whether this phone holds a places list and has synced one with the backup before, so its
/// list may replace a copy in the backup that it cannot open.
fn can_take_over(store: &Store) -> Result<bool, String> {
    let id = waypoint_core::store::PLACES_ID;
    Ok(store.sealed_note(PLACES_LIST).map_err(e)?.is_some()
        && store.sync_record(Kind::Places, &id).map_err(e)?.is_some())
}

/// The sync record of activity `id` when this phone edited it since it last synced it.
fn edited_here(store: &Store, id: &ActivityId) -> Result<Option<SyncRecord>, String> {
    let k = Kind::Activity;
    Ok(
        match (
            store.sync_record(k, id).map_err(e)?,
            local_hash(store, k, id)?,
        ) {
            (Some(rec), Some(here)) if rec.hash != here => Some(rec),
            _ => None,
        },
    )
}

/// This phone's version of activity `id` merged with `theirs` against the base kept for it
/// (ADR 0033); None when there is no base that reads, or nothing to merge by (both changed the
/// track, or a version does not read).
fn merged_activity(
    store: &Store,
    id: &ActivityId,
    theirs: &[u8],
) -> Result<Option<Vec<u8>>, String> {
    let k = Kind::Activity;
    let Some(base) = store.sync_base(k, id).ok().flatten() else {
        return Ok(None);
    };
    let ours = store.plain_of(k, id).map_err(e)?;
    Ok(waypoint_core::activity_merge::merge(
        id, &base, &ours, theirs,
    ))
}

/// What is kept as the base of a later merge when `plain` of `id` is synced: for an activity, its
/// details and the fingerprint of the rest (ADR 0033); nothing for other kinds.
fn base_for(k: Kind, id: &ActivityId, plain: &[u8]) -> Option<Vec<u8>> {
    match k {
        Kind::Activity => waypoint_core::activity_merge::base_of(id, plain),
        _ => None,
    }
}

/// Refuses a step meant for another account than the one this phone syncs for now: the app's
/// own order (`sync_begin` first) makes them match (review of 306d78d, 1).
fn same_account(store: &Store, a: &Value) -> Result<(), String> {
    let account = text(a, "account_id")?;
    match store.note("sync_account").map_err(e)? {
        Some(now) if now == account => Ok(()),
        _ => Err("wrong_account".into()),
    }
}

/// Forgets what was sent of this account's health items (seq 0, the bytes' fingerprint kept),
/// so they go up again as new. Another account's are left as they are.
fn forget_health(store: &Store) -> Result<usize, String> {
    let current = store.note("sync_account").map_err(e)?;
    let mut n = 0;
    for k in [
        Kind::Activity,
        Kind::ActivityInfo,
        Kind::Route,
        Kind::Strength,
        Kind::Places,
    ] {
        for (id, r) in store.sync_records(k).map_err(e)? {
            if is_theirs(store, k, &id.to_string(), current.as_deref())? {
                continue;
            }
            store
                .set_sync_record(
                    k,
                    &id,
                    SyncRecord {
                        seq: 0,
                        hash: r.hash,
                    },
                )
                .map_err(e)?;
            n += 1;
        }
    }
    Ok(n)
}

/// An activity made from others on this phone (a split, a merge) belongs to the account the
/// first of them with an owner note belonged to, so it never goes into the backup of whoever
/// is signed in now (independent review 2026-11-25, C2). Nothing is noted when none had one.
pub(crate) fn carry_owner(
    store: &waypoint_core::store::Store,
    from: &[&waypoint_core::store::ActivityId],
    to: &waypoint_core::store::ActivityId,
) -> Result<(), String> {
    for f in from {
        if let Some(owner) = store
            .note(&owner_note(Kind::Activity, &f.to_string()))
            .map_err(e)?
        {
            store
                .set_note(&owner_note(Kind::Activity, &to.to_string()), &owner)
                .map_err(e)?;
            return Ok(());
        }
    }
    Ok(())
}

/// How many unsigned backup items are sent again, signed, in one run.
const RESIGN_PER_RUN: usize = 25;

pub fn handle(method: &str, a: &Value) -> R {
    match method {
        // Starts a sync for this account. A different account than last time clears the memory of
        // earlier syncs (the activities stay). Returns where to continue listing from.
        "sync_begin" => {
            let store = open_store(a)?;
            let account = text(a, "account_id")?;
            let before = store.note("sync_account").map_err(e)?;
            if before.as_deref() != Some(account) {
                // Another account synced here before (a shared tablet, a second account): what
                // is on this phone now is that account's, and never goes into this one's backup
                // (full review 2026-11-17). Its follow list is put aside for it, and this
                // account's comes back if it was here before.
                if let Some(old) = before.as_deref().filter(|o| !o.is_empty()) {
                    for k in [
                        Kind::Activity,
                        Kind::Route,
                        Kind::Strength,
                        Kind::ActivityInfo,
                    ] {
                        // Records whose item is gone too: a deletion held while health backup
                        // was off stays the leaving account's, and never goes out in another's
                        // (independent review of e78a3d9, 1).
                        let mut ids = store.item_ids(k).map_err(e)?;
                        ids.extend(
                            store
                                .sync_records(k)
                                .map_err(e)?
                                .into_iter()
                                .map(|(id, _)| id),
                        );
                        for id in ids {
                            let key = owner_note(k, &id.to_string());
                            if store.note(&key).map_err(e)?.is_none() {
                                store.set_note(&key, old).map_err(e)?;
                            }
                        }
                    }
                    crate::places_api::not_pulled();
                }
                // The follow list and the places list (ADR 0032): one account's never go into
                // another's backup. Moved in the switch's own transaction (review L2).
                store
                    .sync_switch_account(before.as_deref(), account, &[FOLLOW_LIST, PLACES_LIST])
                    .map_err(e)?;
            }
            // Once, on the first run of the app that signs backups: read the whole list again,
            // so items an older app skipped (it could not open signed ones) or refused are
            // fetched now. Items already here are skipped by their number, so it is cheap.
            if store.note("sync_reread_v2").map_err(e)?.as_deref() != Some("1") {
                store.set_note("sync_cursor", "0").map_err(e)?;
                store.set_note("sync_reread_v2", "1").map_err(e)?;
            }
            // Again on the first run of the app that reads compressed items and details items
            // (plan-e2.md): an older build skipped them.
            if store.note("sync_reread_v3").map_err(e)?.as_deref() != Some("1") {
                store.set_note("sync_cursor", "0").map_err(e)?;
                store.set_note("sync_reread_v3", "1").map_err(e)?;
            }
            let cursor = store
                .note("sync_cursor")
                .map_err(e)?
                .and_then(|c| c.parse::<i64>().ok())
                .unwrap_or(0);
            Ok(json!({"cursor": cursor}))
        }
        "sync_set_cursor" => {
            let store = open_store(a)?;
            store
                .set_note("sync_cursor", &number(a, "cursor")?.to_string())
                .map_err(e)?;
            Ok(json!({}))
        }

        // What this phone has that the server does not: new or changed items, and deletions.
        "sync_pending" => {
            let store = open_store(a)?;
            // Health data (activities and their details) goes up only when the member said yes
            // (docs/health-data.md); otherwise it stays on this phone.
            let health = a.get("health").and_then(|v| v.as_bool()).unwrap_or(true);
            let mut uploads = Vec::new();
            let mut deletes = Vec::new();
            // Items backed up before signatures are sent again, signed, a few each run, so the
            // server can no longer replay or remove them unnoticed (plan-d2.md, known limit).
            // Only once this phone can sign; then each one is signed and not sent again.
            let mut resign = if with_identity(|_| Ok(())).is_ok() {
                RESIGN_PER_RUN
            } else {
                0
            };
            for k in [
                Kind::Activity,
                Kind::Route,
                Kind::Strength,
                Kind::Social,
                Kind::ActivityInfo,
                Kind::Places,
            ] {
                // Routes and routines too: the consent page names them (full review 2026-11-17).
                // And the places list: it is location data (ADR 0032).
                if !health
                    && matches!(
                        k,
                        Kind::Activity
                            | Kind::ActivityInfo
                            | Kind::Route
                            | Kind::Strength
                            | Kind::Places
                    )
                {
                    continue;
                }
                let ids = store.item_ids(k).map_err(e)?;
                for id in &ids {
                    // Another account's, from before it signed out here: never sent in this one.
                    if store
                        .note(&owner_note(k, &id.to_string()))
                        .map_err(e)?
                        .is_some_and(|o| {
                            store.note("sync_account").ok().flatten().as_deref() != Some(o.as_str())
                        })
                    {
                        continue;
                    }
                    let hash = local_hash(&store, k, id)?;
                    let record = store.sync_record(k, id).map_err(e)?;
                    let mut changed = match (record, hash) {
                        (None, _) => true,
                        // Sending forgotten (health backup off, then on): goes up again as new.
                        (Some(r), Some(_)) if r.seq <= 0 => true,
                        (Some(r), Some(h)) => r.hash != h,
                        (Some(_), None) => false,
                    };
                    if !changed
                        && resign > 0
                        && hash.is_some()
                        && store.seen_counter(k, id).map_err(e)? == 0
                    {
                        changed = true;
                        resign -= 1;
                    }
                    // The places list goes up with every run that sends an activity, changed or
                    // not, so its changes do not stand out (ADR 0032, point 1).
                    if k == Kind::Places
                        && uploads
                            .iter()
                            .any(|u: &Value| u["kind"] == Kind::Activity.as_str())
                    {
                        changed = true;
                    }
                    if changed {
                        uploads.push(json!({
                            "kind": k.as_str(),
                            "id": id.to_string(),
                            "base_seq": record.map(|r| r.seq).unwrap_or(0),
                        }));
                    }
                }
                let current = store.note("sync_account").map_err(e)?;
                for (id, _) in store.sync_records(k).map_err(e)? {
                    // Another account's record (kept since C3): its deletions are its own.
                    let theirs = is_theirs(&store, k, &id.to_string(), current.as_deref())?;
                    // A forgotten one (seq 0) whose item is gone was deleted while health
                    // backup was off: its deletion goes now too, so the other phones' copies
                    // do not bring it back (independent review 2026-11-25, core L1).
                    if !ids.contains(&id) && !theirs {
                        deletes.push(json!({"kind": k.as_str(), "id": id.to_string()}));
                    }
                }
            }
            Ok(json!({"uploads": uploads, "deletes": deletes}))
        }
        "sync_pack" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            let account = text(a, "account_id")?;
            let plain = store.plain_of(k, &id).map_err(e)?;
            let counter = store.seen_counter(k, &id).map_err(e)? + 1;
            let packed = with_keys(|m, me| {
                sync::pack_signed(m, me, account, k, &id.to_string(), counter, &plain).map_err(e)
            })?;
            Ok(json!({
                "wrapped_key": B64.encode(&packed.wrapped_key),
                "data": B64.encode(&packed.data),
                "hash": hex(&sync::fingerprint(&plain)),
                "counter": counter,
            }))
        }
        // A signed deletion of an item, for `DELETE /v1/blobs/{id}`.
        "sync_tombstone" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            let account = text(a, "account_id")?;
            let counter = store.seen_counter(k, &id).map_err(e)? + 1;
            let t = with_identity(|me| {
                sync::tombstone(me, account, k, &id.to_string(), counter).map_err(e)
            })?;
            Ok(json!({"tombstone": B64.encode(t), "counter": counter}))
        }
        // The server stored what was packed. Remember its version and what the bytes were then.
        "sync_uploaded" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            let rec = SyncRecord {
                seq: number(a, "seq")?,
                hash: unhex32(text(a, "hash")?)?,
            };
            // An activity keeps what was sent as the base of a later merge (ADR 0033), if it is
            // still what is here; an edit made since leaves no base, so no merge, never a wrong one.
            if k == Kind::Activity {
                let sent = store
                    .plain_of(k, &id)
                    .ok()
                    .filter(|p| sync::fingerprint(p) == rec.hash)
                    .and_then(|p| base_for(k, &id, &p));
                store
                    .set_synced_with_base(k, &id, rec, sent.as_deref())
                    .map_err(e)?;
            } else {
                store.set_sync_record(k, &id, rec).map_err(e)?;
            }
            note_counter(&store, k, &id, a)?;
            Ok(json!({}))
        }
        // The member stopped backing up health data, or started again: forget what was sent of
        // it, without deleting anything here. After a yes everything goes up again as new, signed
        // with a higher counter, so the server never mistakes it for a replay. What each item's
        // bytes were when last synced is kept (seq 0), so an edit made here meanwhile is not
        // overwritten by another phone's older copy (full review 2026-11-17). Only for the
        // account this phone syncs for now (review of 306d78d, 1).
        "sync_forget_health" => {
            let store = open_store(a)?;
            same_account(&store, a)?;
            Ok(json!({"forgotten": forget_health(&store)?}))
        }
        // How many times the member has said no, as the listing says. Above the highest this
        // phone has noted: another phone said no (and maybe yes again) while this one was away,
        // so what was sent is forgotten and goes up again as new (review of 306d78d, 3). Seen
        // for the first time above 0, the same, once: a phone away before servers said it is
        // repaired too. A count that goes back down is ignored, so a server flipping it cannot
        // make the phone send everything on every run (review of fa8cca6, 2 and 3).
        "sync_health_cycle" => {
            let store = open_store(a)?;
            same_account(&store, a)?;
            let cycle = number(a, "cycle")?;
            let account = text(a, "account_id")?;
            let key = format!("health_cycle@{account}");
            let seen = store
                .note(&key)
                .map_err(e)?
                .and_then(|v| v.parse::<i64>().ok());
            let higher = match seen {
                None => cycle > 0,
                Some(s) => cycle > s,
            };
            let mut n = 0;
            if higher {
                n = forget_health(&store)?;
            }
            if higher || seen.is_none() {
                store.set_note(&key, &cycle.to_string()).map_err(e)?;
            }
            Ok(json!({"forgotten": n}))
        }
        // An upload or deletion lost to a counter the server holds (409 with `counter`): the next
        // one goes past it. The server's word, used only to go past it and capped as the
        // listing's is, so a bad answer cannot stop the backup; what comes down is still checked
        // against its signed header (review of fa8cca6, 1).
        "sync_clash" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            go_past(&store, k, &id, a)?;
            Ok(json!({}))
        }
        // Whether this phone may replace that copy: only one that holds a places list and has
        // synced one with the backup before (review of 210441f, 1 and 2). A phone that never had
        // the account's list would share without the zones the other phones hold.
        "sync_places_can_take_over" => {
            let store = open_store(a)?;
            same_account(&store, a)?;
            Ok(json!({"ok": can_take_over(&store)?}))
        }
        // The person chose to replace the places copy in the backup that this phone cannot open
        // (damaged, refused or past the caps) with this phone's list (ADR 0032 follow-up). The
        // server's version (`seq`, `counter`) becomes the one this phone's next upload replaces:
        // it is sent over it, signed, with a higher counter. Nothing of the copy is read.
        "sync_places_take_over" => {
            let store = open_store(a)?;
            same_account(&store, a)?;
            if !can_take_over(&store)? {
                return Err("places_never_synced".into());
            }
            let id = waypoint_core::store::PLACES_ID;
            match number(a, "seq")? {
                seq if seq > 0 => store
                    .set_sync_record(Kind::Places, &id, SyncRecord { seq, hash: [0; 32] })
                    .map_err(e)?,
                _ => store.forget_sync_record(Kind::Places, &id).map_err(e)?,
            }
            go_past(&store, Kind::Places, &id, a)?;
            Ok(json!({}))
        }
        // The server has the deletion (or never had the item).
        "sync_deleted" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            store.forget_sync_record(k, &id).map_err(e)?;
            note_counter(&store, k, &id, a)?;
            Ok(json!({}))
        }

        // The server reports a change. Decides what to do and does the parts that need no
        // download: deleting here, or noting a clash.
        "sync_decide" => {
            let store = open_store(a)?;
            // A kind a newer app added: left alone here, never a reason to stop syncing.
            if Kind::parse(text(a, "kind")?).is_none() {
                return Ok(json!({"action": "skip"}));
            }
            let (k, id) = (kind(a)?, item_id(a)?);
            let seq = number(a, "seq")?;
            let deleted = a.get("deleted").and_then(Value::as_bool).unwrap_or(false);
            // Already known (this phone's own upload, or a change applied before): nothing to
            // check or do.
            if store
                .sync_record(k, &id)
                .map_err(e)?
                .is_some_and(|r| r.seq == seq)
            {
                return Ok(json!({"action": "skip"}));
            }
            let seen = store.seen_counter(k, &id).map_err(e)?;
            // The listed counter is the server's word, checked only when the item is downloaded
            // (sync_apply checks the signed header). It is used only to go past it, and a
            // number no phone would make is ignored, so a bad listing cannot stop the backup.
            let listed = a
                .get("counter")
                .and_then(Value::as_u64)
                .filter(|&n| n <= seen.saturating_add(1 << 20) && n < i64::MAX as u64 / 2)
                .unwrap_or(0);
            let tomb = a
                .get("tombstone")
                .and_then(Value::as_str)
                .filter(|t| !t.is_empty());
            if deleted {
                match tomb {
                    Some(t) => {
                        let Ok(t) = B64.decode(t) else {
                            return Ok(json!({"action": "refused"}));
                        };
                        let account = text(a, "account_id")?;
                        let n =
                            with_identity(|me| {
                                Ok(sync::check_tombstone(
                                    &me.public(),
                                    account,
                                    k,
                                    &id.to_string(),
                                    &t,
                                )
                                .ok())
                            })?;
                        match n {
                            None => return Ok(json!({"action": "refused"})),
                            // An older deletion than a version this phone has seen.
                            Some(n) if n < seen => return Ok(json!({"action": "skip"})),
                            Some(n) => store.note_counter(k, &id, n).map_err(e)?,
                        }
                    }
                    // An unsigned deletion of an item seen signed: not from this account's phones.
                    None if seen > 0 => return Ok(json!({"action": "refused"})),
                    None => {}
                }
            }
            // A listed change older than one seen here is caught when it is downloaded: the
            // signed header is checked then (sync_apply), not the listing.
            let record = store.sync_record(k, &id).map_err(e)?;
            let hash = local_hash(&store, k, &id)?;
            let mut action = sync::decide(seq, deleted, record, LocalView { hash });
            // An activity deleted elsewhere whose details were edited here stays, as an edit to
            // the activity itself would keep it (plan-e2.md).
            if action == Action::DeleteLocal && k == Kind::Activity {
                let info = waypoint_core::details::details_id(&id);
                let edited_here = match (
                    store.sync_record(Kind::ActivityInfo, &info).map_err(e)?,
                    local_hash(&store, Kind::ActivityInfo, &info)?,
                ) {
                    (None, Some(_)) => true,
                    (Some(r), Some(h)) => r.hash != h,
                    _ => false,
                };
                if edited_here {
                    action = Action::KeepLocal;
                }
            }
            // An activity edited on both phones, with the base of the version both last synced
            // kept here: the other version comes down to be merged (ADR 0033). This phone's version
            // is first set to go past it, as for keeping it, so if the copy never comes down, or
            // cannot be merged, this phone's edit still goes up whole (review of 8641912, 1 and 2).
            // A base that does not read counts as none (review of 8641912, 5).
            if let (Action::KeepLocal, Kind::Activity, false, Some(r)) =
                (action, k, deleted, record)
            {
                if store.sync_base(k, &id).ok().flatten().is_some() {
                    store.note_counter(k, &id, listed).map_err(e)?;
                    store
                        .set_sync_record(k, &id, SyncRecord { seq, hash: r.hash })
                        .map_err(e)?;
                    action = Action::Download;
                }
            }
            // This phone's own change wins over the one listed (edited on both, or deleted here
            // and not yet sent): its next version or deletion must go past the listed one.
            if !deleted && action != Action::Download {
                store.note_counter(k, &id, listed).map_err(e)?;
            }
            match action {
                Action::DeleteLocal => {
                    store.remove_item(k, &id).map_err(e)?;
                    store.forget_sync_record(k, &id).map_err(e)?;
                }
                Action::KeepLocal => match record {
                    // Deleted elsewhere but edited here: upload it again as a new item.
                    _ if deleted => store.forget_sync_record(k, &id).map_err(e)?,
                    // Edited on both: this phone's version goes up over the other.
                    Some(r) => store
                        .set_sync_record(k, &id, SyncRecord { seq, hash: r.hash })
                        .map_err(e)?,
                    None => {}
                },
                Action::Skip if deleted && hash.is_none() => {
                    store.forget_sync_record(k, &id).map_err(e)?;
                }
                Action::Skip | Action::Download => {}
            }
            let word = match action {
                Action::Skip => "skip",
                Action::Download => "download",
                Action::DeleteLocal => "delete_local",
                Action::KeepLocal => "keep_local",
            };
            Ok(json!({"action": word}))
        }
        // Opens a downloaded blob and stores it.
        "sync_apply" => {
            let store = open_store(a)?;
            let (k, id) = (kind(a)?, item_id(a)?);
            let wrapped = B64
                .decode(text(a, "wrapped_key")?)
                .map_err(|_| "bad_message".to_string())?;
            let data = B64
                .decode(text(a, "data")?)
                .map_err(|_| "bad_message".to_string())?;
            let plain = with_master(|m| {
                sync::unpack(m, k, &id.to_string(), &wrapped, &data)
                    .map_err(|_| "blob_unreadable".to_string())
            })?;
            // Then the header: signed by this account, about this item, matching the bytes,
            // and not older than what this phone has seen.
            let checked = if data.first() == Some(&2) {
                let account = text(a, "account_id")?;
                with_identity(|me| {
                    sync::check(&me.public(), account, k, &id.to_string(), &wrapped, &data)
                        .map_err(|_| "blob_refused".to_string())
                })?
            } else {
                sync::Checked::Unsigned
            };
            let seen = store.seen_counter(k, &id).map_err(e)?;
            match checked {
                sync::Checked::Unsigned if seen > 0 => return Err("blob_refused".into()),
                sync::Checked::Signed(n) if n < seen => return Err("blob_refused".into()),
                _ => {}
            }
            let seq = number(a, "seq")?;
            let rec = SyncRecord {
                seq,
                hash: sync::fingerprint(&plain),
            };
            // An activity edited here too: merged with the version both last synced, its details
            // field by field (ADR 0033), and only a signed version (review of 8641912, 4). The
            // record takes theirs, so the merged one goes up over it. No merge (both changed the
            // track, or something does not read): this phone's version is kept whole and goes up
            // over theirs, as before (review of 8641912, 1).
            let mine = match k {
                Kind::Activity => edited_here(&store, &id)?,
                _ => None,
            };
            match (k, mine) {
                (Kind::Activity, Some(mine)) => {
                    let signed = matches!(checked, sync::Checked::Signed(_));
                    match signed
                        .then(|| merged_activity(&store, &id, &plain))
                        .transpose()?
                        .flatten()
                    {
                        Some(m) => {
                            store
                                .put_plain(k, &id, &m)
                                .map_err(|_| "blob_unreadable".to_string())?;
                            store
                                .set_synced_with_base(
                                    k,
                                    &id,
                                    rec,
                                    base_for(k, &id, &plain).as_deref(),
                                )
                                .map_err(e)?;
                        }
                        None => store
                            .set_sync_record(
                                k,
                                &id,
                                SyncRecord {
                                    seq,
                                    hash: mine.hash,
                                },
                            )
                            .map_err(e)?,
                    }
                }
                _ => {
                    store
                        .put_plain(k, &id, &plain)
                        .map_err(|_| "blob_unreadable".to_string())?;
                    match k {
                        Kind::Activity => store.set_synced_with_base(
                            k,
                            &id,
                            rec,
                            base_for(k, &id, &plain).as_deref(),
                        ),
                        _ => store.set_sync_record(k, &id, rec),
                    }
                    .map_err(e)?;
                }
            }
            if let sync::Checked::Signed(n) = checked {
                store.note_counter(k, &id, n).map_err(e)?;
            }
            Ok(json!({}))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}
