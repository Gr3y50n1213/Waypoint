use std::net::SocketAddr;
use std::path::Path;
use waypoint_server::{maps, ops, push, relay, router, safety, AppState, Config};

const USAGE: &str = "waypoint-server: the Waypoint server

usage:
  waypoint-server [serve]          run the server (the default)
  waypoint-server health           ask the running server whether it is up (for Docker)
  waypoint-server doctor           check the setup and say what is wrong
  waypoint-server stats            counts of accounts and stored data (no names, no content)
  waypoint-server backup <folder>  copy the database and secrets into a new folder
  waypoint-server restore <folder> put a backup into an empty data folder (server stopped)
  waypoint-server deletions <backups folder>  note lately deleted accounts in each backup
  waypoint-server prune <backups folder>      remove safety copies older than 30 days
  waypoint-server cybertip status  child-safety reports to NCMEC: counts only (check: test the login, retry: try again)
  waypoint-server pool list        storage nodes (approve <id>, block <id>, resume after a restore)
  waypoint-server storage [id]     run a storage node (WAYPOINT_STORAGE_*), or print its id
  waypoint-server offsite key      make a backup key for off-site copies (write it down)
  waypoint-server offsite send <folder>         lock a backup folder and send it off-site
  waypoint-server offsite list                  the off-site copies kept
  waypoint-server offsite fetch <name> <folder> fetch a copy and unlock it, for restore
  waypoint-server version
  waypoint-server relay            run the Google push relay (WAYPOINT_RELAY_BIND, WAYPOINT_RELAY_TOKEN,
                                   WAYPOINT_FCM_CREDENTIALS); see docs/host-guide.md
  waypoint-server relay-health     ask the running relay whether it is up (for Docker)

admin (on the server only, never over the web):
  waypoint-server admin url                        the link to the review page (WAYPOINT_ADMIN_BIND)
  waypoint-server admin invite [count] [days]      make invite codes (registration = invite)
  waypoint-server admin reports                    report counts and what the system did (no names,
                                                   no content)
  waypoint-server admin hide <kind> <id>           hide a public item (post, comment, club,
  waypoint-server admin unhide <kind> <id>           event, segment, effort, route, challenge)
  waypoint-server admin clear-profile <username>   remove a profile's public text and photos
  waypoint-server admin suspend <username>         end its sessions; it may sign in only to appeal,
                                                   download its data or delete itself
  waypoint-server admin unsuspend <username>
  waypoint-server admin delete <username> --yes    delete an account and what is stored for it,
                                                   as its owner would. It cannot be undone

settings come from the environment: WAYPOINT_DATA, WAYPOINT_BIND, WAYPOINT_PUBLIC_URL,
WAYPOINT_REGISTRATION (open, invite or closed), WAYPOINT_TRUST_CLOUDFLARE, WAYPOINT_QUOTA_MB,
WAYPOINT_REQUESTS_PER_MINUTE, WAYPOINT_PUSH_RELAY_URL, WAYPOINT_PUSH_RELAY_TOKEN,
WAYPOINT_SMTP_URL, WAYPOINT_MAIL_FROM. See docs/host-guide.md.";

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let config = Config::from_env();
    let code = match args.first().map(String::as_str) {
        None | Some("serve") => serve(config),
        // Where this node stands in its cluster, before a hand-over (promote the one holding most).
        Some("cluster-status") => {
            match AppState::open(config.clone()).map(|s| s.cluster_status()) {
                Ok(Ok(Some((term, seq, promised, copy)))) => {
                    println!(
                        "{} at term {term}, entry {seq} (promised term {promised})",
                        if copy { "copy" } else { "primary" }
                    );
                    0
                }
                Ok(Ok(None)) => {
                    println!("a single node (not in a cluster)");
                    0
                }
                Ok(Err(e)) => {
                    eprintln!("waypoint-server: {e}");
                    1
                }
                Err(e) => {
                    eprintln!("waypoint-server: {e}");
                    1
                }
            }
        }
        // This node's public key, for the other nodes' WAYPOINT_CLUSTER setting.
        Some("node-key") => match AppState::open(config.clone()) {
            Ok(s) => {
                use base64::Engine;
                println!(
                    "{}",
                    base64::engine::general_purpose::STANDARD.encode(s.server_public().as_bytes())
                );
                0
            }
            Err(e) => {
                eprintln!("waypoint-server: {e}");
                1
            }
        },
        Some("health") => i32::from(!ops::health_check(&config.bind)),
        Some("relay") => relay::run_from_env(),
        Some("relay-health") => {
            let bind =
                std::env::var("WAYPOINT_RELAY_BIND").unwrap_or_else(|_| "127.0.0.1:8790".into());
            i32::from(!ops::health_check(&bind))
        }
        Some("doctor") => {
            let mut failed = false;
            for (ok, line) in ops::doctor(&config) {
                println!("{} {line}", if ok { "ok  " } else { "FIX " });
                failed |= !ok;
            }
            i32::from(failed)
        }
        Some("stats") => match ops::stats(&config) {
            Ok(rows) => {
                for (k, v) in rows {
                    println!("{k}: {v}");
                }
                0
            }
            Err(e) => {
                eprintln!("waypoint-server: {e}");
                1
            }
        },
        Some("backup") => folder_command(&args, |f| {
            ops::backup(&config, f).map(|files| {
                for f in files {
                    println!("wrote {}", f.display());
                }
            })
        }),
        Some("restore") => folder_command(&args, |f| ops::restore(&config, f)),
        Some("prune") => folder_command(&args, |f| {
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_err(|e| e.to_string())?;
            for name in ops::prune_safety_copies(f, now.as_millis() as u64)? {
                println!("removed {name}: a safety copy older than 30 days");
            }
            Ok(())
        }),
        Some("deletions") => folder_command(&args, |f| {
            waypoint_server::deletions::spread(&config, f).map(|_| ())
        }),
        Some("offsite") => offsite_command(&config, &args[1..]),
        Some("cybertip") => waypoint_server::cybertip_cases::command(&config, &args[1..]),
        Some("pool") => waypoint_server::pool::admin::command(&config, &args[1..]),
        Some("storage") => waypoint_server::pool::node::command(&args[1..]),
        Some("admin") => admin(&config, &args[1..]),
        Some("version") => {
            println!("waypoint-server {}", env!("CARGO_PKG_VERSION"));
            0
        }
        Some(_) => {
            eprintln!("{USAGE}");
            2
        }
    };
    std::process::exit(code);
}

fn admin(config: &Config, args: &[String]) -> i32 {
    // The link to the owner's review page, opened in a browser on this computer.
    if args.first().map(String::as_str) == Some("url") {
        let Some(bind) = &config.admin_bind else {
            eprintln!("The review page is off. Set WAYPOINT_ADMIN_BIND (for example 0.0.0.0:8788) and publish that port on 127.0.0.1 only.");
            return 1;
        };
        let port = bind.rsplit(':').next().unwrap_or("8788");
        return match waypoint_server::admin_web::token(&config.data_dir) {
            Ok(t) => {
                println!("http://127.0.0.1:{port}/?t={t}");
                0
            }
            Err(e) => {
                eprintln!("waypoint-server: {e}");
                1
            }
        };
    }
    let state = match AppState::open(config.clone()) {
        Ok(s) if matches!(s.cluster_status(), Ok(Some((_, _, _, true)))) => {
            // A copy's own changes are never sent anywhere: it would drift from the primary.
            eprintln!(
                "waypoint-server: this node copies a primary; run admin commands on the primary"
            );
            return 1;
        }
        Ok(s) => s,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            return 1;
        }
    };
    let arg = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    let result: Result<(), String> = match arg(0) {
        // Signed by this node's key, so outside the plain database call.
        "hide" => state.set_hidden(arg(1), arg(2), true),
        "unhide" => state.set_hidden(arg(1), arg(2), false),
        // Writes the ledger too, so outside the plain database call.
        "delete" if arg(2) == "--yes" => state
            .delete_account(arg(1))
            .map(|()| println!("the account was deleted")),
        "delete" => Err("this cannot be undone: add --yes after the username".into()),
        _ => state.with_db(|db| match arg(0) {
            "invite" => {
                let count = arg(1).parse().unwrap_or(1).clamp(1, 100);
                let days = arg(2).parse().unwrap_or(14).clamp(1, 365);
                safety::make_invites(db, count, days).map(|codes| {
                    for c in codes {
                        println!("{c}");
                    }
                    println!("(valid for {days} days; each works once)");
                })
            }
            // Counts and actions only (ADR 0029, safety review M7): never who reported whom, what
            // anyone wrote, or which item or member an action was about.
            "reports" => safety::report_counts(db).and_then(|rows| {
                if rows.is_empty() {
                    println!("no reports in the last 30 days");
                }
                for (kind, code, open, settled) in rows {
                    println!(
                        "{} {}: {open} open, {settled} settled",
                        safety::plain(&kind),
                        safety::plain(&code)
                    );
                }
                let actions = safety::recent_actions(db, 50)?;
                if !actions.is_empty() {
                    println!("what the system did lately:");
                }
                for (at, kind, action, why) in actions {
                    println!(
                        "  {at}  {} {}  ({})",
                        safety::plain(&kind),
                        safety::plain(&action),
                        safety::plain(&why)
                    );
                }
                Ok(())
            }),
            "clear-profile" => safety::clear_profile(db, arg(1)),
            "suspend" => safety::set_suspended(db, arg(1), true),
            "unsuspend" => safety::set_suspended(db, arg(1), false),
            _ => Err(USAGE.to_string()),
        }),
    };
    match result {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            1
        }
    }
}

/// Off-site backup copies (offsite.rs).
fn offsite_command(config: &Config, args: &[String]) -> i32 {
    let fail = |e: String| {
        eprintln!("waypoint-server: {e}");
        1
    };
    if args.first().map(String::as_str) == Some("key") {
        return match waypoint_server::offsite::new_key() {
            Ok(k) => {
                println!("{k}");
                eprintln!(
                    "Put this in deploy/secrets/offsite.env as WAYPOINT_OFFSITE_KEY, and write it down somewhere safe: without it no off-site copy can be opened."
                );
                0
            }
            Err(e) => fail(e),
        };
    }
    let off = match waypoint_server::offsite::Offsite::from_config(config) {
        Ok(Some(o)) => o,
        Ok(None) => {
            return fail("off-site copies are not set up (the WAYPOINT_OFFSITE_ settings)".into())
        }
        Err(e) => return fail(e),
    };
    let rt = match tokio::runtime::Runtime::new() {
        Ok(r) => r,
        Err(e) => return fail(e.to_string()),
    };
    let done = rt.block_on(async {
        match (args.first().map(String::as_str), args.get(1), args.get(2)) {
            (Some("send"), Some(folder), None) => {
                let sent = off.send(Path::new(folder)).await;
                // Noted for doctor and the owner's page, whichever way it went.
                let name = match &sent {
                    Ok((name, _)) => name.clone(),
                    Err(_) => String::new(),
                };
                ops::note_offsite(config, &name, sent.as_ref().err());
                sent.map(|(name, removed)| println!("sent {name}; removed {removed} older copies"))
            }
            (Some("list"), None, None) => off.list().await.map(|names| {
                for n in names {
                    println!("{n}");
                }
            }),
            (Some("fetch"), Some(name), Some(dest)) => {
                off.fetch(name, Path::new(dest)).await.map(|files| {
                    for f in files {
                        println!("wrote {f}");
                    }
                    println!("next, with the server stopped: waypoint-server restore {dest}");
                })
            }
            _ => Err(USAGE.to_string()),
        }
    });
    match done {
        Ok(()) => 0,
        Err(e) => fail(e),
    }
}

fn folder_command(args: &[String], run: impl FnOnce(&Path) -> Result<(), String>) -> i32 {
    let Some(folder) = args.get(1) else {
        eprintln!("{USAGE}");
        return 2;
    };
    match run(Path::new(folder)) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("waypoint-server: {e}");
            1
        }
    }
}

fn serve(config: Config) -> i32 {
    let rt = match tokio::runtime::Runtime::new() {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("waypoint-server: cannot start: {e}");
            return 1;
        }
    };
    rt.block_on(async {
        let state = match AppState::open(config.clone()) {
            Ok(s) => s,
            Err(e) => {
                eprintln!("waypoint-server: {e}");
                return 1;
            }
        };
        let listener = match tokio::net::TcpListener::bind(&config.bind).await {
            Ok(l) => l,
            Err(e) => {
                eprintln!("waypoint-server: cannot listen on {}: {e}", config.bind);
                return 1;
            }
        };
        // One line, no addresses of users and no request logging: logs are off by default
        // (PLAN.md 4.4).
        println!(
            "waypoint-server {} listening on {} (registration {}{})",
            env!("CARGO_PKG_VERSION"),
            config.bind,
            if config.registration_open { config.registration.as_str() } else { "closed" },
            match (&config.client_ip_header, config.trust_cloudflare) {
                (Some(_), _) => ", behind its own front proxy",
                (None, true) => ", behind Cloudflare",
                (None, false) => "",
            }
        );
        // Part of a cluster when WAYPOINT_CLUSTER says so (plan-d3.md); a single node otherwise. A
        // database that was in a cluster does not start alone by accident: it would drift from
        // the others. `single` takes it out for good.
        let setting = std::env::var("WAYPOINT_CLUSTER").unwrap_or_default();
        if setting.trim() == "single" {
            if let Err(e) = state.cluster_uninstall() {
                eprintln!("waypoint-server: cannot leave the cluster: {e}");
                return 1;
            }
        } else if setting.trim().is_empty() && matches!(state.cluster_status(), Ok(Some(_))) {
            eprintln!("waypoint-server: this database is part of a cluster; set WAYPOINT_CLUSTER (or `single` to leave it for good)");
            return 1;
        }
        let setting = if setting.trim() == "single" { String::new() } else { setting };
        match waypoint_server::cluster_net::role_from_setting(&setting) {
            Ok(Some(role)) => {
                if let Err(e) = waypoint_server::cluster_net::join(&state, role, std::time::Duration::from_secs(10)) {
                    eprintln!("waypoint-server: cannot join the cluster: {e}");
                    return 1;
                }
                println!("joined the cluster (WAYPOINT_CLUSTER)");
            }
            Ok(None) => {}
            Err(e) => {
                eprintln!("waypoint-server: WAYPOINT_CLUSTER: {e}");
                return 1;
            }
        }
        push::start(state.clone());
        maps::start_upkeep(state.clone());
        waypoint_server::start_moderation_upkeep(state.clone());
        waypoint_server::start_address_sweep(state.clone());
        waypoint_server::pool::work::start(state.clone());
        // The owner's review page, on its own port (this computer only).
        if let Some(bind) = config.admin_bind.clone() {
            match waypoint_server::admin_web::token(&config.data_dir) {
                Ok(token) => match tokio::net::TcpListener::bind(&bind).await {
                    Ok(l) => {
                        println!("owner's review page on {bind} (link: waypoint-server admin url)");
                        let admin = waypoint_server::admin_web::router(state.clone(), token);
                        tokio::spawn(async move {
                            if let Err(e) = axum::serve(l, admin).await {
                                eprintln!("waypoint-server: review page stopped: {e}");
                            }
                        });
                    }
                    Err(e) => eprintln!("waypoint-server: cannot open the review page on {bind}: {e}"),
                },
                Err(e) => eprintln!("waypoint-server: {e}"),
            }
        }
        let app = router(state).into_make_service_with_connect_info::<SocketAddr>();
        if let Err(e) = axum::serve(listener, app)
            .with_graceful_shutdown(shutdown_signal())
            .await
        {
            eprintln!("waypoint-server: {e}");
            return 1;
        }
        0
    })
}

/// Ctrl-C, or the stop signal Docker sends.
async fn shutdown_signal() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{signal, SignalKind};
        if let Ok(mut term) = signal(SignalKind::terminate()) {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {},
                _ = term.recv() => {},
            }
            return;
        }
    }
    let _ = tokio::signal::ctrl_c().await;
}
