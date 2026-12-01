//! Waking phones (PLAN.md 8.4): a push carries **no content**, only "something changed"; the
//! app then fetches and decrypts what is new. Two kinds of target:
//! - **UnifiedPush**: the phone gives an https address on a push server of its user's choice
//!   (for example ntfy). Works without Google.
//! - **Relay**: for phones with Google's push service. The phone gives its FCM token, and this
//!   server asks a small relay that holds the Google credentials to send the ping
//!   (`WAYPOINT_PUSH_RELAY_URL`). Off until a relay is set up.
//!
//! Pings are coalesced: at most one per person every 20 seconds, however many things happen. Each
//! person is sent to apart from the others, to their newest few targets at once, so one person's
//! slow push server holds up nobody else.
//! Push addresses come from users, so the server refuses any that point at a private, local or
//! otherwise internal network address, and never follows redirects.

use crate::routes::{authenticate, ApiError, ApiResult, Shared};
use crate::{lock, now_ms};
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::put;
use axum::{Json, Router};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, OwnedSemaphorePermit, Semaphore};

const MIN_GAP_MS: u64 = 20_000;
const TICK: Duration = Duration::from_secs(2);
const MAX_ENDPOINT: usize = 1024;
const MAX_TOKEN: usize = 4096;
/// Failed sends in a row before a target is dropped.
const MAX_FAILURES: i64 = 10;
/// Push targets one account keeps, the newest: one for each phone it is signed in on.
const MAX_TARGETS: i64 = 10;
/// Accounts being sent to at once.
const SENDING_AT_ONCE: usize = 32;
/// How long looking a push server's name up may take.
const LOOKUP_TIMEOUT: Duration = Duration::from_secs(5);

pub fn routes() -> Router<Shared> {
    Router::new().route("/v1/push", put(register).delete(unregister).get(status))
}

/// Queues a wake-up for someone's phones. Does nothing when no push worker runs (tests, tools).
pub(crate) fn wake(s: &Shared, account_id: &str) {
    if let Some(tx) = lock(&s.push_tx).as_ref() {
        let _ = tx.send(account_id.to_string());
    }
}

#[derive(Deserialize)]
struct Register {
    /// "unifiedpush" or "relay".
    kind: String,
    /// The UnifiedPush address, or the FCM token for the relay.
    endpoint: String,
}

/// Registers this device's push target, replacing any it had.
async fn register(
    State(s): State<Shared>,
    headers: HeaderMap,
    Json(req): Json<Register>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let bad = |m| ApiError::new(StatusCode::BAD_REQUEST, m);
    match req.kind.as_str() {
        "unifiedpush" => {
            if req.endpoint.len() > MAX_ENDPOINT {
                return Err(bad("push address too long"));
            }
            check_address(&req.endpoint, s.config.allow_private_push)
                .await
                .map(|_| ())
                .map_err(bad)?;
        }
        "relay" => {
            if s.config.push_relay_url.is_none() {
                return Err(ApiError::new(
                    StatusCode::SERVICE_UNAVAILABLE,
                    "Google push is not set up on this server",
                ));
            }
            if req.endpoint.is_empty()
                || req.endpoint.len() > MAX_TOKEN
                || req.endpoint.chars().any(char::is_control)
            {
                return Err(bad("bad push token"));
            }
        }
        _ => return Err(bad("unknown push kind")),
    }
    let db = lock(&s.db);
    db.0.execute(
        "DELETE FROM push_targets WHERE token_hash = ?1",
        [&c.token_hash],
    )?;
    db.0.execute(
        "INSERT INTO push_targets (target_id, account_id, token_hash, kind, endpoint, created_ms)
         VALUES (lower(hex(randomblob(16))), ?1, ?2, ?3, ?4, ?5)",
        params![
            c.account_id,
            c.token_hash,
            req.kind,
            req.endpoint,
            now_ms() as i64
        ],
    )?;
    // Only the newest are kept: signing in again and again cannot queue endless sends.
    db.0.execute(
        "DELETE FROM push_targets WHERE account_id = ?1 AND target_id NOT IN (
            SELECT target_id FROM push_targets WHERE account_id = ?1
            ORDER BY created_ms DESC, rowid DESC LIMIT ?2)",
        params![c.account_id, MAX_TARGETS],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn unregister(State(s): State<Shared>, headers: HeaderMap) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    lock(&s.db).0.execute(
        "DELETE FROM push_targets WHERE token_hash = ?1",
        [&c.token_hash],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct Status {
    /// Whether this device has a push target.
    registered: bool,
    /// Whether the server can reach Google's push (through a relay).
    relay_available: bool,
}

async fn status(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Status> {
    let c = authenticate(&s, &headers)?;
    let registered = lock(&s.db).0.query_row(
        "SELECT EXISTS(SELECT 1 FROM push_targets WHERE token_hash = ?1)",
        [&c.token_hash],
        |r| r.get::<_, i64>(0),
    )? != 0;
    Ok(Json(Status {
        registered,
        relay_available: s.config.push_relay_url.is_some(),
    }))
}

/// Where a checked address goes: its host name and the public addresses it resolved to, so the
/// request is sent to exactly those (a name server cannot point a second lookup elsewhere).
pub(crate) struct Checked {
    host: String,
    addrs: Vec<std::net::SocketAddr>,
}

/// Refuses addresses the server must not be made to call: not https (unless private targets are
/// allowed, for tests), or any host that resolves to a loopback, private, link-local or other
/// internal address. Returns what it resolved to (none when private targets are allowed). The
/// address is read by the same parser the request is sent with, so the host checked is the host
/// reached (audit 2026-12-01).
pub(crate) async fn check_address(
    url: &str,
    allow_private: bool,
) -> Result<Option<Checked>, &'static str> {
    let parsed = reqwest::Url::parse(url).map_err(|_| "bad push address")?;
    match parsed.scheme() {
        "https" => {}
        "http" if allow_private => {}
        _ => return Err("push address must be https"),
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err("bad push address");
    }
    let host = parsed
        .host_str()
        .filter(|h| !h.is_empty())
        .ok_or("bad push address")?;
    if allow_private {
        return Ok(None);
    }
    // An IPv6 host is written in brackets in an address, and looked up without them.
    let name = host.trim_start_matches('[').trim_end_matches(']');
    let port = parsed.port_or_known_default().unwrap_or(443);
    let addrs: Vec<_> = tokio::time::timeout(LOOKUP_TIMEOUT, tokio::net::lookup_host((name, port)))
        .await
        .map_err(|_| "push address does not resolve")?
        .map_err(|_| "push address does not resolve")?
        .collect();
    if addrs.is_empty() || addrs.iter().any(|a| internal(a.ip())) {
        return Err("push address points to a private network");
    }
    Ok(Some(Checked {
        host: host.to_string(),
        addrs,
    }))
}

fn internal(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let o = v.octets();
            v.is_loopback()
                || v.is_private()
                || v.is_link_local()
                || v.is_unspecified()
                || v.is_broadcast()
                || v.is_multicast()
                || v.is_documentation()
                || o[0] == 0
                || (o[0] == 100 && (64..128).contains(&o[1])) // carrier-grade NAT
                || (o[0] == 198 && (o[1] == 18 || o[1] == 19)) // benchmarking
        }
        IpAddr::V6(v) => {
            let s = v.segments();
            v.is_loopback()
                || v.is_unspecified()
                || v.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00 // unique local
                || (s[0] & 0xffc0) == 0xfe80 // link local
                || (s[0] & 0xffc0) == 0xfec0 // old site-local
                || v.to_ipv4_mapped().map(|m| internal(IpAddr::V4(m))).unwrap_or(false)
                // NAT64 (64:ff9b::/96) and 6to4 (2002::/16) carry an IPv4 address that a host
                // on such a network reaches: refused whatever it is (security check, L6).
                || (s[0] == 0x64 && s[1] == 0xff9b)
                || s[0] == 0x2002
        }
    }
}

struct Target {
    id: String,
    kind: String,
    endpoint: String,
}

/// Starts the worker that sends pings. Call once, inside the server's runtime.
pub fn start(s: Shared) {
    let (tx, mut rx) = mpsc::unbounded_channel::<String>();
    *lock(&s.push_tx) = Some(tx);
    let client = match reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(10))
        .build()
    {
        Ok(c) => c,
        Err(e) => {
            eprintln!("waypoint-server: push is off: {e}");
            return;
        }
    };
    tokio::spawn(async move {
        let mut pending: HashMap<String, ()> = HashMap::new();
        let mut last: HashMap<String, u64> = HashMap::new();
        let mut tick = tokio::time::interval(TICK);
        let sending = Arc::new(Semaphore::new(SENDING_AT_ONCE));
        loop {
            tokio::select! {
                got = rx.recv() => match got {
                    Some(account) => { pending.insert(account, ()); }
                    None => return,
                },
                _ = tick.tick() => {
                    let now = now_ms();
                    let due: Vec<String> = pending
                        .keys()
                        .filter(|a| last.get(*a).map(|t| now.saturating_sub(*t) >= MIN_GAP_MS).unwrap_or(true))
                        .cloned()
                        .collect();
                    for account in due {
                        // With every place busy, the rest wait for the next tick.
                        let Ok(place) = sending.clone().try_acquire_owned() else {
                            break;
                        };
                        pending.remove(&account);
                        last.insert(account.clone(), now);
                        send_apart(&s, &client, account, place);
                    }
                    last.retain(|_, t| now.saturating_sub(*t) < MIN_GAP_MS);
                }
            }
        }
    });
}

/// Sends to one account's targets on a task of its own, holding one of the places until done.
fn send_apart(s: &Shared, client: &reqwest::Client, account: String, place: OwnedSemaphorePermit) {
    let (s, client) = (s.clone(), client.clone());
    tokio::spawn(async move {
        send_all(&s, &client, &account).await;
        drop(place);
    });
}

async fn send_all(s: &Shared, client: &reqwest::Client, account: &str) {
    let targets: Vec<Target> = {
        let db = lock(&s.db);
        let stmt = db.0.prepare(
            "SELECT target_id, kind, endpoint FROM push_targets WHERE account_id = ?1
             ORDER BY created_ms DESC, rowid DESC LIMIT ?2",
        );
        match stmt.and_then(|mut st| {
            st.query_map(params![account, MAX_TARGETS], |r| {
                Ok(Target {
                    id: r.get(0)?,
                    kind: r.get(1)?,
                    endpoint: r.get(2)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()
        }) {
            Ok(t) => t,
            Err(e) => {
                eprintln!("waypoint-server: push lookup failed: {e}");
                return;
            }
        }
    };
    let sends: Vec<_> = targets.iter().map(|t| send_one(s, client, t)).collect();
    let outcomes = futures_util::future::join_all(sends).await;
    for (t, outcome) in targets.iter().zip(outcomes) {
        record(s, &t.id, outcome);
    }
}

/// Notes how a send went: a target that is gone, or failed too often, is dropped.
fn record(s: &Shared, target_id: &str, outcome: Sent) {
    let db = lock(&s.db);
    let result = match outcome {
        Sent::Ok => db.0.execute(
            "UPDATE push_targets SET failures = 0 WHERE target_id = ?1",
            [target_id],
        ),
        Sent::Gone => {
            db.0.execute("DELETE FROM push_targets WHERE target_id = ?1", [target_id])
        }
        Sent::Failed => {
            db.0.execute(
                "UPDATE push_targets SET failures = failures + 1 WHERE target_id = ?1",
                [target_id],
            )
            .and_then(|_| {
                db.0.execute(
                    "DELETE FROM push_targets WHERE target_id = ?1 AND failures >= ?2",
                    params![target_id, MAX_FAILURES],
                )
            })
        }
    };
    if let Err(e) = result {
        eprintln!("waypoint-server: push bookkeeping failed: {e}");
    }
}

enum Sent {
    Ok,
    /// The push server says this address no longer exists.
    Gone,
    Failed,
}

async fn send_one(s: &Shared, client: &reqwest::Client, t: &Target) -> Sent {
    let request = match t.kind.as_str() {
        "unifiedpush" => {
            // Checked again at send time: a name can be pointed somewhere else after it was saved.
            // The request then goes to exactly the addresses that were checked.
            let checked = match check_address(&t.endpoint, s.config.allow_private_push).await {
                Ok(c) => c,
                Err(_) => return Sent::Gone,
            };
            let pinned;
            let use_client = match checked {
                Some(c) => {
                    pinned = match reqwest::Client::builder()
                        .redirect(reqwest::redirect::Policy::none())
                        .timeout(Duration::from_secs(10))
                        .resolve_to_addrs(&c.host, &c.addrs)
                        .build()
                    {
                        Ok(p) => p,
                        Err(_) => return Sent::Failed,
                    };
                    &pinned
                }
                None => client,
            };
            use_client
                .post(&t.endpoint)
                .header("TTL", "86400")
                .body("ping")
        }
        "relay" => match &s.config.push_relay_url {
            Some(url) => {
                let mut r = client
                    .post(url)
                    .json(&serde_json::json!({ "token": t.endpoint }));
                if let Some(secret) = &s.config.push_relay_token {
                    r = r.bearer_auth(secret);
                }
                r
            }
            None => return Sent::Failed,
        },
        _ => return Sent::Gone,
    };
    match request.send().await {
        Ok(r) if r.status().is_success() => Sent::Ok,
        Ok(r) if r.status().as_u16() == 404 || r.status().as_u16() == 410 => Sent::Gone,
        Ok(_) | Err(_) => Sent::Failed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn internal_addresses_are_recognised() {
        for ip in [
            "127.0.0.1",
            "10.1.2.3",
            "192.168.1.1",
            "172.16.0.1",
            "169.254.1.1",
            "0.0.0.0",
            "100.64.0.1",
            "::1",
            "fd00::1",
            "fe80::1",
            "::ffff:10.0.0.1",
            "64:ff9b::a00:1",
            "2002:a00:1::1",
            "fec0::1",
        ] {
            assert!(internal(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["1.1.1.1", "93.184.216.34", "2606:4700::1111"] {
            assert!(!internal(ip.parse().unwrap()), "{ip}");
        }
    }

    #[tokio::test]
    async fn only_public_https_addresses_are_accepted() {
        assert!(check_address("http://push.example.org/x", false)
            .await
            .is_err());
        assert!(check_address("https://127.0.0.1/x", false).await.is_err());
        assert!(check_address("https://localhost/x", false).await.is_err());
        assert!(check_address("https://[::1]:8443/x", false).await.is_err());
        assert!(check_address("https://user@host/x", false).await.is_err());
        assert!(check_address("ftp://x", false).await.is_err());
        // Tests may allow a local push server.
        assert!(check_address("http://127.0.0.1:9/x", true).await.is_ok());
    }
}
