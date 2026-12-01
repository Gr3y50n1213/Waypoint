//! The ledger on the phone (docs/design-collective.md sections 4, 5 and 11; plan-to-launch D5).
//!
//! - This phone's **device key**: made here, and handed out only sealed under the master key,
//!   for the app to keep on this phone. It is never sent anywhere.
//! - **Checking** what the server says about this account: the head is signed by the node key
//!   this phone pinned, each entry is in that head, the head only grows, no entry the phone saw
//!   before has gone, and the entries follow the rules and name this account's own identity keys.
//!   Heads are signed in batches, so the newest entries may not be in one yet: they are checked
//!   for every signature and the chain, and counted as pending.
//! - **Entries** the phone signs: the account's first entry, adding this phone (with the node's
//!   co-signature, right after a password sign-in), and taking this phone out when signing out.
//! - **Device sign-in**: the answer to a node's challenge.
//!
//! Until signed node lists exist (they need the offline root key), the node key is pinned on
//! first use: a server that later shows another key is refused.
//!
//! Honest limit: inclusion proofs show each entry is in the log, not that none was left out.
//! The phone notices entries it saw before going missing; witnesses (D3) close the rest.

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use serde_json::{json, Value};
use std::sync::{Mutex, MutexGuard};
use waypoint_core::account_log::{
    self, sign, AccountState, Action, Entry, Signatures, SignedEntry, MAX_DEVICES,
};
use waypoint_core::device_login::{self, CHALLENGE_LEN};
use waypoint_core::identity::{Identity, PublicIdentity};
use waypoint_core::ledger::{
    check_extends, leaf_hash, verify_inclusion, Hash, SignedHead, HEAD_LABEL,
};
use waypoint_core::names::verify_label;
use waypoint_core::nodes::{self, TrustedNode};

use crate::account_api::{with_identity, with_master};

type R = Result<Value, String>;

const DAY_MS: u64 = 24 * 60 * 60 * 1000;
/// More entries than one account could have (the server allows 10 a day); a longer list is
/// refused rather than read.
const MAX_ENTRIES: usize = 20_000;
/// More proof steps than a log of 2^64 entries needs.
const MAX_PROOF: usize = 64;

struct Ledger {
    device: Option<Identity>,
    node: Option<PublicIdentity>,
    /// The account, and its state as the checked entries leave it (none: no entries yet).
    checked: Option<(String, Option<AccountState>)>,
    /// An entry waiting for the node's co-signature.
    pending: Option<Entry>,
}

static LEDGER: Mutex<Ledger> = Mutex::new(Ledger {
    device: None,
    node: None,
    checked: None,
    pending: None,
});

/// Lock order: this, then the account state (`with_identity`, `with_master`), never the other way.
fn ledger() -> MutexGuard<'static, Ledger> {
    LEDGER.lock().unwrap_or_else(|e| e.into_inner())
}

/// Signing out: the device key and everything checked leave memory.
pub(crate) fn forget() {
    let mut l = ledger();
    l.device = None;
    l.node = None;
    l.checked = None;
    l.pending = None;
}

fn text<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing text argument '{k}'"))
}

fn b64(s: &str) -> Result<Vec<u8>, String> {
    B64.decode(s).map_err(|_| "bad_message".to_string())
}

fn bytes(a: &Value, k: &str) -> Result<Vec<u8>, String> {
    b64(text(a, k)?)
}

fn fixed<const N: usize>(v: Vec<u8>) -> Result<[u8; N], String> {
    v.try_into().map_err(|_| "bad_message".to_string())
}

/// A list of base64 hashes (a proof); missing means empty.
fn hashes(v: Option<&Value>) -> Result<Vec<Hash>, String> {
    let Some(v) = v.filter(|v| !v.is_null()) else {
        return Ok(Vec::new());
    };
    let list = v.as_array().ok_or("bad_message")?;
    if list.len() > MAX_PROOF {
        return Err("bad_message".into());
    }
    list.iter()
        .map(|h| fixed(b64(h.as_str().ok_or("bad_message")?)?))
        .collect()
}

fn today() -> u32 {
    let ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    (ms / DAY_MS) as u32
}

/// What the device key is sealed to: this account, as a device key (never an identity's seed).
fn binding(account_id: &str) -> String {
    format!("device/{account_id}")
}

fn trusted(node: &PublicIdentity) -> Vec<TrustedNode> {
    vec![nodes::standalone(node.clone(), "")]
}

fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// The checked state of this account, with entries.
fn checked_state(l: &Ledger, account_id: &str) -> Result<AccountState, String> {
    match &l.checked {
        Some((id, Some(st))) if id == account_id => Ok(st.clone()),
        _ => Err("ledger_not_checked".into()),
    }
}

fn my_identity() -> Result<Vec<u8>, String> {
    with_identity(|id| Ok(id.public().as_bytes().to_vec()))
}

/// The signed head in `head`, checked against the pinned node key.
fn signed_head(a: &Value, node: &PublicIdentity) -> Result<SignedHead, String> {
    let head: SignedHead = postcard::from_bytes(&bytes(a, "head")?).map_err(|_| "bad_message")?;
    node.verify(HEAD_LABEL, &head.head.message(), &head.sequencer_sig)
        .map_err(|_| "ledger_bad_head")?;
    Ok(head)
}

/// One account's entries, as [{index, entry, proof}], checked against `head` and replayed by
/// the rules: the state they leave (none: no entries), and how many are pending.
///
/// Heads are signed in batches, so the newest entries may not be in this head yet. They still
/// need every signature and must follow the chain; they are counted as pending, and must come
/// after all the proven ones.
fn replay(
    account_id: &str,
    head: &SignedHead,
    list: &[Value],
    node: &PublicIdentity,
) -> Result<(Option<AccountState>, u64), String> {
    replay_with_days(account_id, head, list, node).map(|(st, pending, _)| (st, pending))
}

/// The day each device joined, by its fingerprint, for the devices the entries add.
type Joined = Vec<(account_log::Fingerprint, u32)>;

/// [replay], and the day each device in the final state joined.
fn replay_with_days(
    account_id: &str,
    head: &SignedHead,
    list: &[Value],
    node: &PublicIdentity,
) -> Result<(Option<AccountState>, u64, Joined), String> {
    if list.len() > MAX_ENTRIES {
        return Err("bad_message".into());
    }
    let nodes = trusted(node);
    let mut state: Option<AccountState> = None;
    let mut joined: Joined = Vec::new();
    let mut pending = 0u64;
    let mut last_index: Option<u64> = None;
    for e in list {
        let index = e
            .get("index")
            .and_then(Value::as_u64)
            .ok_or("bad_message")?;
        if last_index.is_some_and(|l| index <= l) {
            return Err("ledger_bad_entry".into());
        }
        last_index = Some(index);
        let raw = b64(e
            .get("entry")
            .and_then(Value::as_str)
            .ok_or("bad_message")?)?;
        if index < head.head.size {
            if pending > 0 {
                return Err("ledger_bad_proof".into());
            }
            verify_inclusion(
                &leaf_hash(&raw),
                index,
                head.head.size,
                &hashes(e.get("proof"))?,
                &head.head.root,
            )
            .map_err(|_| "ledger_bad_proof")?;
        } else {
            pending += 1;
        }
        let se = SignedEntry::decode(&raw).map_err(|_| "ledger_bad_entry")?;
        if se.entry.account_id != account_id {
            return Err("ledger_bad_entry".into());
        }
        let next =
            account_log::apply(state.as_ref(), &se, &nodes).map_err(|_| "ledger_bad_entry")?;
        // A device present now and not before joined on this entry's day.
        for (fp, _) in &next.devices {
            if !state.as_ref().is_some_and(|st| st.has_device(fp)) {
                joined.retain(|(f, _)| f != fp);
                joined.push((*fp, se.entry.day));
            }
        }
        joined.retain(|(f, _)| next.has_device(f));
        state = Some(next);
    }
    Ok((state, pending, joined))
}

/// The day of the latest reset by credential among checked entries, if any: a reset is signed
/// by a credential node and the new keys alone, so with one node it proves nothing about who
/// made it.
fn last_reset_day(list: &[Value]) -> Result<Option<u32>, String> {
    let mut day = None;
    for e in list {
        let raw = b64(e
            .get("entry")
            .and_then(Value::as_str)
            .ok_or("bad_message")?)?;
        let se = SignedEntry::decode(&raw).map_err(|_| "ledger_bad_entry")?;
        if matches!(se.entry.action, account_log::Action::Reset { .. }) {
            day = Some(se.entry.day);
        }
    }
    Ok(day)
}

/// The last four characters of a key's fingerprint in base 32, as people compare it ("7Q2K").
fn short_code(fp: &[u8]) -> String {
    const A: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let n = fp
        .iter()
        .rev()
        .take(3)
        .rev()
        .fold(0u32, |n, b| (n << 8) | *b as u32);
    (0..4)
        .rev()
        .map(|i| A[((n >> (i * 5)) & 31) as usize] as char)
        .collect()
}

pub(crate) fn handle(method: &str, a: &Value) -> R {
    match method {
        // ---- this phone's device key ----

        // A new device key for this account, sealed under the master key for the app to keep on
        // this phone. Kept open in memory.
        "account_device_new" => {
            let account_id = text(a, "account_id")?;
            let id = Identity::generate().map_err(err)?;
            let sealed = with_master(|m| id.seal(m, &binding(account_id)).map_err(err))?;
            let fp = id.public().fingerprint();
            ledger().device = Some(id);
            Ok(json!({"sealed": B64.encode(sealed), "device": B64.encode(fp)}))
        }
        // Opens the device key the app kept.
        "account_device_open" => {
            let account_id = text(a, "account_id")?;
            let sealed = bytes(a, "sealed")?;
            let id = with_master(|m| {
                Identity::open(m, &binding(account_id), &sealed)
                    .map_err(|_| "device_key_unreadable".to_string())
            })?;
            let fp = id.public().fingerprint();
            ledger().device = Some(id);
            Ok(json!({"device": B64.encode(fp)}))
        }
        // The answer to a node's sign-in challenge (`/v1/auth/device/start`), for the node this
        // phone pinned, never one the server names.
        "account_device_sign" => {
            let account_id = text(a, "account_id")?;
            let challenge: [u8; CHALLENGE_LEN] = fixed(bytes(a, "challenge")?)?;
            let l = ledger();
            let node = l.node.as_ref().ok_or("ledger_no_node")?.fingerprint();
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            let sig = device_login::sign(dev, &node, account_id, &challenge).map_err(err)?;
            Ok(json!({
                "signature": B64.encode(sig),
                "device": B64.encode(dev.public().fingerprint()),
            }))
        }

        // ---- checking ----

        // The node key from `/v1/ledger/head`. `pinned` is the fingerprint the app kept from the
        // first time (none the first time): another key is refused.
        "account_ledger_node" => {
            let public =
                PublicIdentity::from_bytes(&bytes(a, "node")?).map_err(|_| "bad_message")?;
            let fp = public.fingerprint();
            if let Some(p) = a
                .get("pinned")
                .and_then(Value::as_str)
                .filter(|p| !p.is_empty())
            {
                if b64(p)? != fp {
                    return Err("ledger_node_changed".into());
                }
            }
            ledger().node = Some(public);
            Ok(json!({"fingerprint": B64.encode(fp)}))
        }
        // This account's entries from `/v1/ledger/accounts/{id}`: `head`, and `entries` as
        // [{index, entry, proof}]. With what the phone kept from last time: `last_head` (and the
        // `consistency` proof from it to this head) and `known` (how many entries it saw).
        "account_ledger_check" => {
            let account_id = text(a, "account_id")?.to_string();
            let mine = my_identity()?;
            let mut l = ledger();
            let node = l.node.clone().ok_or("ledger_no_node")?;
            let head = signed_head(a, &node)?;
            if let Some(last) = a
                .get("last_head")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                // Only heads this phone checked are kept, so the old one is trusted here.
                let last: SignedHead =
                    postcard::from_bytes(&b64(last)?).map_err(|_| "bad_message")?;
                if last.head.size > 0 {
                    check_extends(&last.head, &head.head, &hashes(a.get("consistency"))?)
                        .map_err(|_| "ledger_rollback")?;
                }
            }
            let list = a
                .get("entries")
                .and_then(Value::as_array)
                .ok_or("missing entries")?;
            if list.len() > MAX_ENTRIES {
                return Err("bad_message".into());
            }
            let known = a.get("known").and_then(Value::as_u64).unwrap_or(0);
            if (list.len() as u64) < known {
                return Err("ledger_rollback".into());
            }
            let (state, pending, joined) = replay_with_days(&account_id, &head, list, &node)?;
            // Key transparency: the keys the ledger names for this account must be the ones this
            // phone holds. Anything else means someone else's keys were put in.
            if let Some(st) = state.as_ref().filter(|st| !st.deleted) {
                if st.identity != mine {
                    return Err("ledger_identity_mismatch".into());
                }
            }
            let this = l.device.as_ref().map(|d| d.public().fingerprint());
            let has = matches!((&state, this), (Some(st), Some(fp)) if st.has_device(&fp));
            // The devices in the record, for Linked devices: fingerprint, a short code to tell
            // them apart, the day each joined (days since 1970), and which is this phone.
            let device_list: Vec<Value> = state
                .as_ref()
                .filter(|st| !st.deleted)
                .map(|st| {
                    st.devices
                        .iter()
                        .map(|(fp, _)| {
                            let day = joined.iter().find(|(f, _)| f == fp).map(|(_, d)| *d);
                            json!({
                                "device": B64.encode(fp),
                                "code": short_code(fp),
                                "since_day": day,
                                "this": this.as_ref() == Some(fp),
                            })
                        })
                        .collect()
                })
                .unwrap_or_default();
            let out = json!({
                "device_list": device_list,
                "entries": list.len(),
                "pending": pending,
                "deleted": state.as_ref().is_some_and(|s| s.deleted),
                "this_device": has,
                "devices": state.as_ref().map_or(0, |s| s.devices.len()),
                "full": state.as_ref().is_some_and(|s| s.devices.len() >= MAX_DEVICES),
                "head": text(a, "head")?,
                "size": head.head.size,
            });
            l.checked = Some((account_id, state));
            l.pending = None;
            Ok(out)
        }

        // Someone else's published keys (`public`, from `/v1/people/{username}/identity`)
        // against the ledger: their entries (`head`, `entries` from `/v1/ledger/accounts/{id}`)
        // and their name's label (`name_key`, `proof`). `status`: "matches", "reset" (they match,
        // but came from a reset by credential, which a single node can sign alone: `reset_day`
        // says when, and the app warns as for changed keys), "absent" (no entries yet: an account
        // from before the ledger), "deleted", or "mismatch" (the keys or the name are not the
        // ones the ledger has for this account). With `last_head` (the newest head this phone
        // checked) and its `consistency` proof, a head that does not extend it is refused, so an
        // older head with someone's rotated-away keys cannot be shown (full review 2026-11-17).
        "account_ledger_check_other" => {
            let account_id = text(a, "account_id")?.to_string();
            let username = text(a, "username")?;
            let public = bytes(a, "public")?;
            let name_key: [u8; 32] = fixed(bytes(a, "name_key")?)?;
            let proof: [u8; 80] = fixed(bytes(a, "proof")?)?;
            let node = ledger().node.clone().ok_or("ledger_no_node")?;
            let head = signed_head(a, &node)?;
            if let Some(last) = a
                .get("last_head")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                let last: SignedHead =
                    postcard::from_bytes(&b64(last)?).map_err(|_| "bad_message")?;
                if last.head.size > 0 {
                    check_extends(&last.head, &head.head, &hashes(a.get("consistency"))?)
                        .map_err(|_| "ledger_rollback")?;
                }
            }
            let list = a
                .get("entries")
                .and_then(Value::as_array)
                .ok_or("missing entries")?;
            let (state, pending) = replay(&account_id, &head, list, &node)?;
            let status = match &state {
                None => "absent",
                Some(st) if st.deleted => "deleted",
                Some(st) => {
                    let label = verify_label(&name_key, username, &proof).ok();
                    if st.identity == public && label == Some(st.label) {
                        "matches"
                    } else {
                        "mismatch"
                    }
                }
            };
            let reset_day = last_reset_day(list)?;
            let status = if status == "matches" && reset_day.is_some() {
                "reset"
            } else {
                status
            };
            Ok(json!({"status": status, "pending": pending, "reset_day": reset_day}))
        }

        // ---- entries ----

        // The account's first entry: its identity keys, this phone, and the label of its name
        // (`name_key` from the head; `proof` from `/v1/names/{username}`).
        "account_ledger_create" => {
            let account_id = text(a, "account_id")?.to_string();
            let username = text(a, "username")?;
            let name_key: [u8; 32] = fixed(bytes(a, "name_key")?)?;
            let proof: [u8; 80] = fixed(bytes(a, "proof")?)?;
            let label =
                verify_label(&name_key, username, &proof).map_err(|_| "ledger_bad_label")?;
            let identity = my_identity()?;
            let l = ledger();
            match &l.checked {
                Some((id, None)) if *id == account_id => {}
                _ => return Err("ledger_not_checked".into()),
            }
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            let entry = Entry {
                account_id,
                seq: 0,
                prev: [0; 32],
                day: today(),
                action: Action::Create {
                    identity,
                    device: dev.public().as_bytes().to_vec(),
                    label,
                },
            };
            let sigs = Signatures {
                new_identity: Some(with_identity(|id| {
                    sign::new_identity(id, &entry).map_err(err)
                })?),
                new_device: Some(sign::new_device(dev, &entry).map_err(err)?),
                ..Default::default()
            };
            let se = SignedEntry { entry, sigs };
            // The rules the server applies, so a bad entry is caught here first.
            account_log::apply(None, &se, &[]).map_err(|_| "ledger_bad_entry")?;
            Ok(json!({"entry": B64.encode(se.encode().map_err(err)?)}))
        }
        // Adding this phone to an account that has entries, when no older phone is at hand: the
        // bare entry, for `/v1/ledger/cosign` (right after a password sign-in).
        "account_ledger_add_device" => {
            let account_id = text(a, "account_id")?;
            let mut l = ledger();
            let st = checked_state(&l, account_id)?;
            if st.deleted {
                return Err("ledger_deleted".into());
            }
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            if st.has_device(&dev.public().fingerprint()) {
                return Err("ledger_already_device".into());
            }
            if st.devices.len() >= MAX_DEVICES {
                return Err("ledger_full".into());
            }
            let entry = account_log::next_entry(
                &st,
                today(),
                Action::AddDevice {
                    device: dev.public().as_bytes().to_vec(),
                },
            );
            let out = postcard::to_stdvec(&entry).map_err(err)?;
            l.pending = Some(entry);
            Ok(json!({"entry": B64.encode(out)}))
        }
        // The node's co-signature (`node`, `signature`) on the waiting entry: the whole entry,
        // checked by the rules, for `/v1/ledger/entries`.
        "account_ledger_add_device_finish" => {
            let account_id = text(a, "account_id")?;
            let fp: [u8; 32] = fixed(bytes(a, "node")?)?;
            let node_sig = bytes(a, "signature")?;
            let mut l = ledger();
            let st = checked_state(&l, account_id)?;
            let entry = l.pending.take().ok_or("ledger_not_checked")?;
            let node = l.node.clone().ok_or("ledger_no_node")?;
            if fp != node.fingerprint() {
                return Err("ledger_node_changed".into());
            }
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            let sigs = Signatures {
                identity: Some(with_identity(|id| sign::identity(id, &entry).map_err(err))?),
                new_device: Some(sign::new_device(dev, &entry).map_err(err)?),
                node: Some((fp, node_sig)),
                ..Default::default()
            };
            let se = SignedEntry { entry, sigs };
            account_log::apply(Some(&st), &se, &trusted(&node)).map_err(|_| "ledger_bad_cosign")?;
            Ok(json!({"entry": B64.encode(se.encode().map_err(err)?)}))
        }
        // Signing out: this phone takes itself out of the ledger, so its key opens nothing
        // afterwards. Not when it is the account's last device (the ledger keeps one); then
        // `entry` is null.
        "account_ledger_leave" => {
            let account_id = text(a, "account_id")?;
            let l = ledger();
            let st = checked_state(&l, account_id)?;
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            let fp = dev.public().fingerprint();
            if st.deleted || !st.has_device(&fp) || st.devices.len() < 2 {
                return Ok(json!({"entry": null}));
            }
            let entry = account_log::next_entry(&st, today(), Action::RemoveDevice { device: fp });
            let sigs = Signatures {
                identity: Some(with_identity(|id| sign::identity(id, &entry).map_err(err))?),
                device: Some(sign::device(dev, &entry).map_err(err)?),
                ..Default::default()
            };
            let se = SignedEntry { entry, sigs };
            account_log::apply(Some(&st), &se, &[]).map_err(|_| "ledger_bad_entry")?;
            Ok(json!({"entry": B64.encode(se.encode().map_err(err)?)}))
        }
        // Taking another of the account's devices out of the ledger (Linked devices, "Remove"):
        // `device` is its fingerprint (base64) from `device_list`. Signed with the identity key
        // and this phone's device key; the server takes it only after a password or passkey
        // sign-in of the last few minutes. This phone takes itself out with
        // `account_ledger_leave` instead, and the last device stays.
        "account_ledger_remove_device" => {
            let account_id = text(a, "account_id")?;
            let target: account_log::Fingerprint = fixed(bytes(a, "device")?)?;
            let l = ledger();
            let st = checked_state(&l, account_id)?;
            let dev = l.device.as_ref().ok_or("no_device_key")?;
            let fp = dev.public().fingerprint();
            if st.deleted || !st.has_device(&fp) {
                return Err("ledger_not_a_device".into());
            }
            if target == fp {
                return Err("ledger_remove_self".into());
            }
            if !st.has_device(&target) {
                return Err("ledger_no_such_device".into());
            }
            let entry =
                account_log::next_entry(&st, today(), Action::RemoveDevice { device: target });
            let sigs = Signatures {
                identity: Some(with_identity(|id| sign::identity(id, &entry).map_err(err))?),
                device: Some(sign::device(dev, &entry).map_err(err)?),
                ..Default::default()
            };
            let se = SignedEntry { entry, sigs };
            account_log::apply(Some(&st), &se, &[]).map_err(|_| "ledger_bad_entry")?;
            Ok(json!({"entry": B64.encode(se.encode().map_err(err)?)}))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(seq: u64, day: u32, action: Action) -> Value {
        let se = SignedEntry {
            entry: Entry {
                account_id: "acc".into(),
                seq,
                prev: [0; 32],
                day,
                action,
            },
            sigs: Signatures::default(),
        };
        json!({"entry": B64.encode(se.encode().unwrap())})
    }

    #[test]
    fn a_reset_by_credential_is_found_with_its_day() {
        // Full review 2026-11-17: keys that came from a reset, which one node can sign alone,
        // are not reported as a plain "matches".
        let k = |b: u8| Identity::from_seed(&[b; 32]).public().as_bytes().to_vec();
        let create = entry(
            0,
            20_000,
            Action::Create {
                identity: k(1),
                device: k(2),
                label: [1; 32],
            },
        );
        let rename = entry(1, 20_010, Action::Rename { label: [2; 32] });
        assert_eq!(
            last_reset_day(&[create.clone(), rename.clone()]).unwrap(),
            None
        );
        let reset = entry(
            2,
            20_020,
            Action::Reset {
                identity: k(3),
                device: k(4),
                generation: 1,
            },
        );
        assert_eq!(
            last_reset_day(&[create, reset, rename]).unwrap(),
            Some(20_020)
        );
    }
}
