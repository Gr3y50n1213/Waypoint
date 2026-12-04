//! A per-address request limit, so one client cannot flood the server. Counted in one-minute
//! windows. Behind a front proxy (a Cloudflare Tunnel, or a node's own Caddy) every request arrives
//! from the proxy, so the client's own address is read from the header that proxy sets
//! (`WAYPOINT_CLIENT_IP_HEADER`, or `CF-Connecting-IP` with `WAYPOINT_TRUST_CLOUDFLARE`), and only
//! when the host has said so; otherwise anyone could set it.
//! Addresses are kept in memory only and never written down: each one only until its window
//! ends (a minute for requests, an hour for map files and costly work, a day for new accounts),
//! then dropped by the tidy-up that runs every minute ([`start_sweep`]), so at most a minute
//! later, whether or not anything else is counted.

use crate::routes::{ApiError, Shared};
use crate::{lock, now_ms};
use axum::extract::{ConnectInfo, Request, State};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::Mutex;

const WINDOW_MS: u64 = 60_000;
/// The window for whole map and path data files.
const HOUR_MS: u64 = 3_600_000;
/// The window for new accounts.
const DAY_MS: u64 = 24 * HOUR_MS;
/// Addresses tracked at once before old windows are dropped.
const MAX_TRACKED: usize = 100_000;

#[derive(Default)]
pub struct Windows {
    counts: HashMap<String, (u64, u32)>,
    /// When ended windows were last dropped.
    tidied: u64,
    /// How long this table's windows are, learnt from what is counted in it.
    window: u64,
}

impl Windows {
    /// Counts one request. `Err(seconds)` when the address has used up this minute.
    pub fn hit(&mut self, who: &str, now: u64, limit: u32) -> Result<(), u64> {
        if let Some(wait) = self.full(who, now, limit, WINDOW_MS) {
            return Err(wait);
        }
        self.add(who, now, WINDOW_MS);
        Ok(())
    }

    /// Seconds to wait when the address has used up its `window`, or none.
    pub fn full(&self, who: &str, now: u64, limit: u32, window: u64) -> Option<u64> {
        let &(start, n) = self.counts.get(who)?;
        let gone = now.saturating_sub(start);
        (gone < window && n >= limit).then(|| (window - gone).div_ceil(1000).max(1))
    }

    /// Takes one place in the address's `window` before the work is done: `Ok` with when that
    /// window began (for [`Windows::refund`]), `Err` with the seconds to wait when it is full.
    pub fn reserve(&mut self, who: &str, now: u64, limit: u32, window: u64) -> Result<u64, u64> {
        if let Some(wait) = self.full(who, now, limit, window) {
            return Err(wait);
        }
        self.add(who, now, window);
        Ok(self.counts.get(who).map_or(now, |e| e.0))
    }

    /// Gives back a place taken in the window that began at `start`; nothing once that window is
    /// over. An address with nothing counted is forgotten.
    pub fn refund(&mut self, who: &str, start: u64) {
        let unused = match self.counts.get_mut(who) {
            Some(e) if e.0 == start => {
                e.1 = e.1.saturating_sub(1);
                e.1 == 0
            }
            _ => false,
        };
        if unused {
            self.counts.remove(who);
        }
    }

    /// Counts one for the address in a `window` long count.
    pub fn add(&mut self, who: &str, now: u64, window: u64) {
        self.window = self.window.max(window);
        // Addresses whose window has ended are dropped, so none is kept longer than its window
        // plus a minute (the privacy policy says so).
        if now.saturating_sub(self.tidied) >= WINDOW_MS || self.counts.len() >= MAX_TRACKED {
            self.counts
                .retain(|_, (start, _)| now.saturating_sub(*start) < window);
            self.tidied = now;
        }
        // Still full (a flood of addresses): the oldest tenth goes, never everyone, so a flood
        // cannot reset the limits of the addresses already counted (security check, L2).
        if self.counts.len() >= MAX_TRACKED {
            let mut starts: Vec<u64> = self.counts.values().map(|(s, _)| *s).collect();
            starts.sort_unstable();
            let cut = starts[starts.len() / 10];
            self.counts.retain(|_, (start, _)| *start > cut);
        }
        let e = self.counts.entry(who.to_string()).or_insert((now, 0));
        if now.saturating_sub(e.0) >= window {
            *e = (now, 0);
        }
        e.1 += 1;
    }
}

impl Windows {
    /// Drops every address whose window has ended.
    pub fn drop_ended(&mut self, now: u64) {
        let window = self.window;
        self.counts
            .retain(|_, (start, _)| now.saturating_sub(*start) < window);
    }
}

/// Every minute, drops the addresses whose window has ended from every table. Counting alone only
/// tidies the table it counts in, so a quiet one (new accounts, map files) would keep an address
/// until something else was counted there, which could be days.
pub fn start_sweep(s: Shared) {
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(std::time::Duration::from_millis(WINDOW_MS)).await;
            let now = now_ms();
            for table in [&s.rate, &s.tile_rate, &s.signups, &s.costly, &s.map_files] {
                lock(table).drop_ended(now);
            }
        }
    });
}

/// The caller's address, worked out once per request: the outer limit stores it, and the limits
/// inside reuse it (so a forwarded client's signature is checked once, plan-d3.md).
fn client(s: &Shared, req: &Request) -> String {
    if let Some(ClientAddr(a)) = req.extensions().get::<ClientAddr>() {
        return a.clone();
    }
    network(&raw_client(s, req))
}

/// One home or phone network counts once: an IPv6 address is counted by its /64 network (each
/// home or phone gets a whole /64, so counting addresses one by one gave one person endless
/// addresses); IPv4 addresses are counted as they are.
fn network(addr: &str) -> String {
    match addr.parse::<std::net::IpAddr>() {
        Ok(std::net::IpAddr::V6(v6)) if v6.to_ipv4_mapped().is_none() => {
            let s = v6.segments();
            format!("{:x}:{:x}:{:x}:{:x}::/64", s[0], s[1], s[2], s[3])
        }
        Ok(std::net::IpAddr::V6(v6)) => v6
            .to_ipv4_mapped()
            .map_or_else(|| addr.to_string(), |v4| v4.to_string()),
        _ => addr.to_string(),
    }
}

fn raw_client(s: &Shared, req: &Request) -> String {
    let path = req
        .uri()
        .path_and_query()
        .map(|p| p.as_str())
        .unwrap_or("/");
    if let Some(c) =
        crate::cluster_net::forwarded_client(s, req.method().as_str(), path, req.headers())
    {
        return c;
    }
    if let Some(h) = s.config.client_address_header() {
        if let Some(ip) = req
            .headers()
            .get(h)
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|v| !v.is_empty() && v.len() <= 64)
        {
            return ip.to_string();
        }
    }
    req.extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|c| c.0.ip().to_string())
        .unwrap_or_else(|| "unknown".into())
}

/// Map tiles, squares and path data. They come in bursts (a phone saving Terrain and Satellite
/// for a place asks for hundreds of pictures), so they have their own allowance and can never
/// use up the one for signing in, searching, posting and syncing.
fn is_map(path: &str) -> bool {
    path.starts_with("/v1/tiles/")
        || path.starts_with("/v1/maps/")
        || path.starts_with("/v1/routing/")
}

/// The caller's address as the limits count it, for handlers that limit costly work themselves.
#[derive(Clone)]
pub(crate) struct ClientAddr(pub String);

/// Sign-ins one address may start in an hour: each is held until used or run out, and the
/// ceiling on those is shared by everyone.
pub(crate) const SIGN_IN_STARTS_PER_HOUR: u32 = 300;

/// Counts one piece of costly work (`what`: a new map square, a path data file, a pairing) for
/// the caller's address, refusing it past `per_hour` (0 is no limit).
pub(crate) fn costly(
    s: &Shared,
    addr: Option<&ClientAddr>,
    what: &str,
    per_hour: u32,
) -> Result<(), ApiError> {
    if per_hour == 0 {
        return Ok(());
    }
    let who = format!("{what}:{}", addr.map_or("unknown", |a| a.0.as_str()));
    let now = now_ms();
    let mut t = lock(&s.costly);
    if let Some(wait) = t.full(&who, now, per_hour, HOUR_MS) {
        return Err(ApiError::rate_limited(
            "too many new requests of this kind from here, try again later",
            wait,
        ));
    }
    t.add(&who, now, HOUR_MS);
    Ok(())
}

pub async fn limit(State(s): State<Shared>, mut req: Request, next: Next) -> Response {
    // Handed on, so handlers with limits of their own count the same address.
    let addr = client(&s, &req);
    req.extensions_mut().insert(ClientAddr(addr.clone()));
    let map = is_map(req.uri().path());
    let per_minute = if map {
        s.config.tiles_per_minute
    } else {
        s.config.requests_per_minute
    };
    if per_minute == 0 {
        return next.run(req).await;
    }
    let who = addr;
    let table = if map { &s.tile_rate } else { &s.rate };
    let verdict = lock(table).hit(&who, now_ms(), per_minute);
    match verdict {
        Ok(()) => next.run(req).await,
        Err(secs) => ApiError::rate_limited("too many requests, slow down", secs).into_response(),
    }
}

/// One place taken in an address's count before the work is done, given back when dropped
/// unless the work counted ([`Place::settle`]). Taken first, so requests held open together
/// cannot all pass the check before any of them is counted.
struct Place<'a> {
    table: &'a Mutex<Windows>,
    who: String,
    start: u64,
    kept: bool,
}

impl<'a> Place<'a> {
    fn take(table: &'a Mutex<Windows>, who: String, limit: u32, window: u64) -> Result<Self, u64> {
        let start = lock(table).reserve(&who, now_ms(), limit, window)?;
        Ok(Place {
            table,
            who,
            start,
            kept: false,
        })
    }

    /// Keeps the place when the work `counts`; otherwise it is given back.
    fn settle(mut self, counts: bool) {
        self.kept = counts;
    }
}

impl Drop for Place<'_> {
    fn drop(&mut self) {
        if !self.kept {
            lock(self.table).refund(&self.who, self.start);
        }
    }
}

/// Whole map squares and path data files are big, and anyone may fetch them (no account), so
/// each address may fetch `WAYPOINT_MAP_FILES_PER_HOUR` an hour (60 by default; 0 is no limit).
/// Only files actually sent count: "being prepared" and "you have it already" do not.
pub async fn map_files(State(s): State<Shared>, req: Request, next: Next) -> Response {
    let per_hour = s.config.map_files_per_hour;
    if per_hour == 0 {
        return next.run(req).await;
    }
    let who = client(&s, &req);
    let place = match Place::take(&s.map_files, who, per_hour, HOUR_MS) {
        Ok(place) => place,
        Err(wait) => {
            return ApiError::rate_limited("too many map downloads, try again later", wait)
                .into_response()
        }
    };
    let resp = next.run(req).await;
    place.settle(resp.status() == axum::http::StatusCode::OK);
    resp
}

/// New accounts per address per day (`WAYPOINT_SIGNUPS_PER_DAY`). Only accounts actually made
/// count; a name already taken or a mistyped invite does not.
pub async fn signups(State(s): State<Shared>, req: Request, next: Next) -> Response {
    let per_day = s.config.signups_per_day;
    if per_day == 0 {
        return next.run(req).await;
    }
    let who = client(&s, &req);
    let place = match Place::take(&s.signups, who, per_day, DAY_MS) {
        Ok(place) => place,
        Err(wait) => {
            return ApiError::rate_limited(
                "too many new accounts from here today, try again tomorrow",
                wait,
            )
            .into_response()
        }
    };
    let resp = next.run(req).await;
    place.settle(resp.status() == axum::http::StatusCode::CREATED);
    resp
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_address_gets_its_own_minute() {
        let mut w = Windows::default();
        for _ in 0..3 {
            assert!(w.hit("a", 1_000, 3).is_ok());
        }
        let wait = w.hit("a", 1_000, 3).unwrap_err();
        assert!((59..=60).contains(&wait));
        assert!(
            w.hit("b", 1_000, 3).is_ok(),
            "another address is unaffected"
        );
        assert!(w.hit("a", 61_001, 3).is_ok(), "a new minute starts over");
    }

    #[test]
    fn ended_counts_go_even_when_nothing_else_is_counted() {
        let mut w = Windows::default();
        w.add("a", 0, DAY_MS);
        w.add("b", HOUR_MS, DAY_MS);
        w.drop_ended(DAY_MS - 1);
        assert_eq!(w.counts.len(), 2, "both windows still run");
        w.drop_ended(DAY_MS);
        assert_eq!(w.counts.keys().collect::<Vec<_>>(), ["b"]);
        w.drop_ended(DAY_MS + HOUR_MS);
        assert!(w.counts.is_empty(), "no address is left behind");
    }

    #[test]
    fn map_requests_are_told_apart() {
        assert!(is_map("/v1/tiles/satellite/12/1/2"));
        assert!(is_map("/v1/maps/n48e002"));
        assert!(is_map("/v1/routing/E5_N45.rd5"));
        assert!(!is_map("/v1/me"));
        assert!(!is_map("/v1/profiles/search"));
        assert!(!is_map("/v1/tilesx"));
    }

    #[test]
    fn an_hour_long_count_for_map_files() {
        let mut w = Windows::default();
        assert_eq!(w.full("a", 0, 2, HOUR_MS), None);
        w.add("a", 0, HOUR_MS);
        w.add("a", 10, HOUR_MS);
        let wait = w.full("a", 1_000, 2, HOUR_MS).unwrap();
        assert!((3_598..=3_600).contains(&wait));
        assert_eq!(
            w.full("a", HOUR_MS + 1, 2, HOUR_MS),
            None,
            "the next hour starts over"
        );
        assert_eq!(w.full("b", 1_000, 2, HOUR_MS), None);
    }

    #[test]
    fn addresses_are_dropped_when_their_window_ends() {
        let mut w = Windows::default();
        w.add("a", 0, DAY_MS);
        w.add("b", DAY_MS - 1, DAY_MS);
        w.add("c", DAY_MS + WINDOW_MS, DAY_MS);
        assert!(!w.counts.contains_key("a"), "a day old: gone");
        assert!(w.counts.contains_key("b") && w.counts.contains_key("c"));
    }

    #[test]
    fn the_table_cannot_grow_without_limit() {
        let mut w = Windows::default();
        for i in 0..(MAX_TRACKED + 10) {
            let _ = w.hit(&i.to_string(), 0, 5);
        }
        assert!(w.counts.len() <= MAX_TRACKED);
    }
}
