//! `waypoint-server pool ...`, on the server only (ADR 0035): the owner decides which storage
//! nodes may hold parts of the backup, and gets the server back from them.

use crate::{now_ms, AppState, Config};
use waypoint_core::identity::{fingerprint_hex, FINGERPRINT_LEN};

use super::{part, recover, store, work};

const USAGE: &str =
    "usage: waypoint-server pool list | approve <node id> [operator name] | block <node id> | forget <node id> | resume | recover <new folder> [minutes]";

/// A node id as `list` prints it: 64 hex characters.
fn parse_id(text: &str) -> Option<[u8; FINGERPRINT_LEN]> {
    if text.len() != 2 * FINGERPRINT_LEN || !text.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut out = [0u8; FINGERPRINT_LEN];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

/// Gets the server back from the storage nodes. Runs before anything opens the data folder: on a
/// new computer there is none, and opening one would make new secrets.
fn recover_command(config: &Config, args: &[String]) -> i32 {
    let (Some(folder), Some(key)) = (args.get(1), config.offsite_key.as_deref()) else {
        eprintln!("waypoint-server: set WAYPOINT_OFFSITE_KEY to the backup key you wrote down, then: pool recover <new folder> [minutes]");
        return 2;
    };
    let minutes: u64 = args.get(2).and_then(|m| m.parse().ok()).unwrap_or(15);
    let folder = std::path::PathBuf::from(folder);
    let run = async {
        let recovery = recover::Recovery::new(key, &folder)?;
        let listener = tokio::net::TcpListener::bind(&config.bind)
            .await
            .map_err(|e| {
                format!(
                    "cannot listen on {} (is the server still running?): {e}",
                    config.bind
                )
            })?;
        println!(
            "waiting for storage nodes on {}; this takes at least {minutes} minutes",
            config.bind
        );
        recover::run(
            recovery,
            listener,
            std::time::Duration::from_secs(minutes.saturating_mul(60)),
        )
        .await
    };
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build();
    match runtime
        .map_err(|e| e.to_string())
        .and_then(|r| r.block_on(run))
    {
        Ok(name) => {
            let dated = part::order_of(&name).map_or_else(String::new, work::when);
            println!(
                "recovered the newest whole copy ({name}, dated {dated}) into {}",
                folder.display()
            );
            println!("now: waypoint-server restore {} (then delete that folder: it holds the server's secrets)", folder.display());
            0
        }
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            1
        }
    }
}

/// What `pool resume` says once the recovery mark is gone.
fn resumed(pool_on: bool) -> &'static str {
    if pool_on {
        "recovery ended: check the list above (block any node that should be, approve any that is waiting again); orders go out again"
    } else {
        "recovery ended, but the pool is OFF: set WAYPOINT_POOL=on and restart the server, or nothing is kept"
    }
}

pub fn command(config: &Config, args: &[String]) -> i32 {
    if args.first().is_some_and(|a| a == "recover") {
        return recover_command(config, args);
    }
    let state = match AppState::open(config.clone()) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            return 1;
        }
    };
    // A copy in a cluster never changes copied tables by itself.
    if matches!(state.cluster_status(), Ok(Some((_, _, _, true)))) {
        eprintln!("waypoint-server: this node copies a primary; run pool commands on the primary");
        return 1;
    }
    let arg = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    let result: Result<(), String> = match arg(0) {
        "list" => state.with_db(|db| {
            let nodes = store::nodes(db).map_err(|e| e.to_string())?;
            if nodes.is_empty() {
                println!("no storage nodes have asked to join");
            }
            let present = work::backup_key(config).map(|k| work::key_id(&k));
            for b in store::backups(db).map_err(|e| e.to_string())? {
                let earlier = present.as_ref().is_some_and(|id| *id != b.key_id);
                println!(
                    "copy made {}: {} of {} parts held{}",
                    work::when(b.made_ms),
                    b.held,
                    b.parts,
                    if earlier {
                        " (locked with an earlier backup key)"
                    } else {
                        ""
                    }
                );
            }
            for n in nodes {
                let id: [u8; FINGERPRINT_LEN] =
                    n.id.try_into().map_err(|_| "a bad node id".to_string())?;
                println!(
                    "{}  {:<8}  {:>6} GB  {:>6} parts  {}",
                    fingerprint_hex(&id),
                    n.state,
                    n.offered >> 30,
                    n.copies,
                    n.operator
                );
            }
            Ok(())
        }),
        "approve" | "block" | "forget" => match parse_id(arg(1)) {
            Some(id) => state.with_db(|db| {
                let name = args.get(2..).map(|rest| rest.join(" ")).unwrap_or_default();
                let found = match arg(0) {
                    "approve" => {
                        let label = Some(name.as_str()).filter(|n| !n.trim().is_empty());
                        store::approve(db, &id, label, now_ms() as i64)
                    }
                    "block" => store::block(db, &id, now_ms() as i64),
                    _ => store::forget(db, &id),
                }
                .map_err(|e| e.to_string())?;
                if found {
                    println!("{} done", arg(0));
                    Ok(())
                } else {
                    Err("nothing changed: no such node, a name that cannot be used, or (forget) an approved node (block it first)".into())
                }
            }),
            None => Err("give the node id as `pool list` shows it".into()),
        },
        "resume" => {
            // Said first, because a restore can bring back decisions made before a later block.
            state.with_db(|db| {
                for n in store::nodes(db).unwrap_or_default() {
                    println!("{:<8}  {}", n.state, n.operator);
                }
            });
            store::end_recovery(&config.data_dir)
                .map(|()| println!("{}", resumed(config.pool)))
                .map_err(|e| e.to_string())
        }
        _ => {
            eprintln!("{USAGE}");
            return 2;
        }
    };
    match result {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resume_does_not_promise_orders_while_the_pool_is_off() {
        assert!(super::resumed(true).contains("orders go out again"));
        assert!(!super::resumed(false).contains("orders go out"));
        assert!(super::resumed(false).contains("WAYPOINT_POOL=on"));
    }

    #[test]
    fn a_node_id_is_read_exactly_as_printed() {
        let id = [0xabu8; FINGERPRINT_LEN];
        assert_eq!(parse_id(&fingerprint_hex(&id)), Some(id));
        assert_eq!(parse_id("abc"), None);
        assert_eq!(parse_id(&"zz".repeat(FINGERPRINT_LEN)), None);
        assert_eq!(parse_id(&format!("{} ", fingerprint_hex(&id))), None);
    }
}
