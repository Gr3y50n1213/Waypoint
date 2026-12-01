//! The follow list kept on this phone (plan-d4-follows.md, D4.4c): who you follow and who follows
//! you, sealed in the phone's database (`core/src/follow_list.rs`). The server keeps none of it.

use crate::api::open_store;
use serde_json::{json, Value};
use waypoint_core::follow_list::{Direction, Entry, FollowList, State};

type R = Result<Value, String>;

const NOTE: &str = "follow_list";

fn e(err: impl std::fmt::Display) -> String {
    err.to_string()
}

fn load(store: &waypoint_core::store::Store) -> Result<FollowList, String> {
    match store.sealed_note(NOTE).map_err(e)? {
        Some(b) => FollowList::from_json(&b).ok_or_else(|| "bad_follow_list".to_string()),
        None => Ok(FollowList::default()),
    }
}

fn direction(a: &Value) -> Result<Direction, String> {
    match a.get("direction").and_then(Value::as_str) {
        Some("following") => Ok(Direction::Following),
        Some("follower") => Ok(Direction::Follower),
        _ => Err("bad direction".into()),
    }
}

fn state_of(s: &str) -> Result<State, String> {
    match s {
        "requested" => Ok(State::Requested),
        "accepted" => Ok(State::Accepted),
        "removed" => Ok(State::Removed),
        _ => Err("bad state".into()),
    }
}

fn word(s: State) -> &'static str {
    match s {
        State::Requested => "requested",
        State::Accepted => "accepted",
        State::Removed => "removed",
    }
}

fn entry_json(d: &str, en: &Entry) -> Value {
    json!({
        "direction": d,
        "account_id": en.account_id,
        "username": en.username,
        "mailbox": en.mailbox,
        "state": word(en.state),
        "changed_ms": en.changed_ms,
    })
}

pub fn handle(method: &str, a: &Value) -> R {
    match method {
        // Everyone on the list, both directions; removed ones too with `all`.
        "sync_follows_get" => {
            let list = load(&open_store(a)?)?;
            let all = a.get("all").and_then(Value::as_bool).unwrap_or(false);
            let states: &[State] = if all {
                &[State::Requested, State::Accepted, State::Removed]
            } else {
                &[State::Requested, State::Accepted]
            };
            let mut out = Vec::new();
            for (d, dir) in [
                ("following", Direction::Following),
                ("follower", Direction::Follower),
            ] {
                for &st in states {
                    for en in list.list(dir, st) {
                        out.push(entry_json(d, en));
                    }
                }
            }
            Ok(json!({"entries": out}))
        }
        // Sets one person's state in one direction; an older change than the one held is ignored.
        "sync_follows_set" => {
            let store = open_store(a)?;
            let mut list = load(&store)?;
            let entry = Entry {
                account_id: a
                    .get("account_id")
                    .and_then(Value::as_str)
                    .ok_or("missing account_id")?
                    .to_string(),
                username: a
                    .get("username")
                    .and_then(Value::as_str)
                    .ok_or("missing username")?
                    .to_string(),
                mailbox: a
                    .get("mailbox")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                state: state_of(
                    a.get("state")
                        .and_then(Value::as_str)
                        .ok_or("missing state")?,
                )?,
                changed_ms: a
                    .get("changed_ms")
                    .and_then(Value::as_i64)
                    .ok_or("missing changed_ms")?,
            };
            let changed = list.set(direction(a)?, entry);
            if changed {
                store.set_sealed_note(NOTE, &list.to_json()).map_err(e)?;
            }
            Ok(json!({"changed": changed}))
        }
        // The whole list, for the sealed backup.
        "sync_follows_export" => {
            let list = load(&open_store(a)?)?;
            Ok(json!({"list": String::from_utf8_lossy(&list.to_json())}))
        }
        // Takes in another phone's copy from the backup: entry by entry, the newer change wins.
        "sync_follows_merge" => {
            let store = open_store(a)?;
            let mut list = load(&store)?;
            let other = a
                .get("list")
                .and_then(Value::as_str)
                .ok_or("missing list")?;
            let other = FollowList::from_json(other.as_bytes()).ok_or("bad_follow_list")?;
            let changed = list.merge(&other);
            if changed > 0 {
                store.set_sealed_note(NOTE, &list.to_json()).map_err(e)?;
            }
            Ok(json!({"changed": changed}))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}
