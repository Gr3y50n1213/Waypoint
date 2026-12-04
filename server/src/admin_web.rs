//! The server owner's page: what the moderation system did, as counts and a log without content
//! (ADR 0029: nobody reviews reported content), suspended accounts, and invite codes. It runs on
//! its own port (`WAYPOINT_ADMIN_BIND`, off unless set), which Docker publishes on this computer
//! only and the Cloudflare tunnel never forwards. Every request also needs the page's secret
//! token, kept in the data folder and printed by `waypoint-server admin url`, and must name this
//! computer as its host (so another web page cannot reach it through the browser). It never shows
//! who reported whom, what anyone wrote or revealed, or which item or member an action was about
//! (safety review M7).

use crate::safety;
use crate::{lock, now_ms, AppState};
use axum::extract::{Form, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Redirect, Response};
use axum::routing::{get, post};
use axum::Router;
use serde::Deserialize;
use std::path::Path;
use std::sync::Arc;

const TOKEN_FILE: &str = "admin-token";

/// The page's secret: made once, kept in the data folder.
pub fn token(data_dir: &Path) -> Result<String, String> {
    let f = data_dir.join(TOKEN_FILE);
    if let Ok(t) = std::fs::read_to_string(&f) {
        let t = t.trim().to_string();
        if t.len() == 32 && t.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Ok(t);
        }
    }
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).map_err(|_| "random number generator failed")?;
    let t: String = b.iter().map(|x| format!("{x:02x}")).collect();
    crate::write_private(&f, t.as_bytes())
        .map_err(|e| format!("cannot write the admin token: {e}"))?;
    Ok(t)
}

#[derive(Clone)]
struct Admin {
    state: Arc<AppState>,
    token: String,
}

pub fn router(state: Arc<AppState>, token: String) -> Router {
    Router::new()
        .route("/", get(page))
        .route("/act", post(act))
        .with_state(Admin { state, token })
}

#[derive(Deserialize)]
struct PageQuery {
    t: Option<String>,
    done: Option<String>,
    codes: Option<String>,
}

#[derive(Deserialize)]
struct Action {
    t: String,
    action: String,
    #[serde(default)]
    user: String,
    #[serde(default)]
    count: String,
    #[serde(default)]
    days: String,
}

/// Only this computer, by name, and the right token.
fn allowed(headers: &HeaderMap, token: &str, given: Option<&str>) -> bool {
    let host = headers
        .get(header::HOST)
        .and_then(|h| h.to_str().ok())
        .unwrap_or("");
    let name = host.rsplit_once(':').map(|(h, _)| h).unwrap_or(host);
    let local = matches!(name, "127.0.0.1" | "localhost" | "[::1]");
    let good = given.is_some_and(|g| {
        g.len() == token.len()
            && g.bytes()
                .zip(token.bytes())
                .fold(0u8, |a, (x, y)| a | (x ^ y))
                == 0
    });
    local && good
}

fn denied() -> Response {
    (
        StatusCode::FORBIDDEN,
        "Open this page with the link from: waypoint-server admin url",
    )
        .into_response()
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#39;")
}

fn suspended(db: &crate::db::Db) -> Vec<String> {
    let Ok(mut stmt) =
        db.0.prepare("SELECT username FROM accounts WHERE suspended = 1 ORDER BY username")
    else {
        return vec![];
    };
    stmt.query_map([], |r| r.get(0))
        .map(|rows| rows.flatten().collect())
        .unwrap_or_default()
}

fn when(ms: i64) -> String {
    let ago = (now_ms() as i64 - ms) / 60_000;
    match ago {
        i64::MIN..=0 => "just now".into(),
        1..=59 => format!("{ago} min ago"),
        60..=1439 => format!("{} h ago", ago / 60),
        _ => format!("{} days ago", ago / 1440),
    }
}

const STYLE: &str = "
:root { --bg:#F6F3EC; --surface:#fff; --ink:#1E2420; --muted:#5A625B; --line:#D5CFC0; --accent:#1D4E89; --danger:#B3261E; }
@media (prefers-color-scheme: dark) { :root { --bg:#0B0D0B; --surface:#141714; --ink:#ECE8DF; --muted:#A7AEA6; --line:#2C322C; --accent:#7DB2EE; --danger:#F2877F; } }
* { box-sizing: border-box; }
.warn { color: var(--danger); font-weight: 600; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 16px/1.45 system-ui, sans-serif; }
main { max-width: 880px; margin: 0 auto; padding: 24px 16px 64px; }
h1 { font-size: 28px; margin: 0 0 4px; } h2 { font-size: 18px; margin: 32px 0 8px; }
p.lead { color: var(--muted); margin: 0 0 16px; }
.card { background: var(--surface); border: 1px solid var(--line); border-radius: 16px; padding: 14px 16px; margin: 10px 0; }
.meta { color: var(--muted); font-size: 14px; }
.seen { white-space: pre-wrap; background: var(--bg); border-radius: 10px; padding: 8px 10px; margin: 8px 0; font-size: 14px; }
form.inline { display: inline; }
button { font: inherit; font-weight: 700; border-radius: 999px; padding: 8px 14px; border: 1px solid var(--line); background: var(--surface); color: var(--ink); cursor: pointer; margin: 6px 6px 0 0; }
button.main { background: var(--accent); color: var(--surface); border-color: var(--accent); }
button.danger { color: var(--danger); border-color: var(--danger); }
.done { background: var(--surface); border-left: 4px solid var(--accent); padding: 10px 14px; border-radius: 8px; margin: 12px 0; }
code { font-size: 15px; background: var(--surface); padding: 2px 6px; border-radius: 6px; border: 1px solid var(--line); }
input { font: inherit; width: 5em; padding: 6px 8px; border-radius: 10px; border: 1px solid var(--line); background: var(--surface); color: var(--ink); }
";

fn button(token: &str, label: &str, fields: &[(&str, &str)], class: &str) -> String {
    let hidden: String = fields
        .iter()
        .map(|(k, v)| format!("<input type=\"hidden\" name=\"{k}\" value=\"{}\">", esc(v)))
        .collect();
    format!(
        "<form class=\"inline\" method=\"post\" action=\"/act\"><input type=\"hidden\" name=\"t\" value=\"{}\">{hidden}<button class=\"{class}\">{}</button></form>",
        esc(token),
        esc(label)
    )
}

async fn page(State(a): State<Admin>, headers: HeaderMap, Query(q): Query<PageQuery>) -> Response {
    if !allowed(&headers, &a.token, q.t.as_deref()) {
        return denied();
    }
    let t = &a.token;
    let db = lock(&a.state.db);
    let counts = safety::report_counts(&db).unwrap_or_default();
    let actions = safety::recent_actions(&db, 100).unwrap_or_default();
    let mut html = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>Waypoint server owner</title><style>{STYLE}</style></head><body><main><h1>Your Waypoint server</h1><p class=\"lead\">What the moderation system did, and invite codes. Nobody reviews reported content (ADR 0029): this page shows counts and actions, never who reported whom or what anyone wrote.</p>"
    );
    // Backups: plain to see here when the last one failed or none is recent (review 2026-11-17).
    if let Some(b) = crate::ops::backup_status(&a.state.config) {
        let now = crate::now_ms();
        let class = if b.needs_attention(now) {
            "warn"
        } else {
            "meta"
        };
        html += &format!("<p class=\"{class}\">Backups: {}.</p>", esc(&b.line(now)));
    }
    if let Some(o) = crate::ops::offsite_status(&a.state.config) {
        let now = crate::now_ms();
        let class = if o.needs_attention(now) {
            "warn"
        } else {
            "meta"
        };
        let line = o.line_as("off-site copy", now);
        html += &format!("<p class=\"{class}\">Off site: {}.</p>", esc(&line));
    }
    if let Some(d) = &q.done {
        html += &format!("<div class=\"done\">{}</div>", esc(d));
    }
    if let Some(c) = &q.codes {
        html += "<div class=\"done\"><b>New invite codes</b> (each works once; they are shown only now):<br>";
        for code in c.split(',') {
            html += &format!("<code>{}</code> ", esc(code));
        }
        html += "</div>";
    }
    let open: i64 = counts.iter().map(|c| c.2).sum();
    let settled: i64 = counts.iter().map(|c| c.3).sum();
    html += &format!("<h2>Reports in the last 30 days ({open} open, {settled} settled)</h2>");
    if counts.is_empty() {
        html += "<p class=\"meta\">No reports.</p>";
    }
    for (kind, code, open, settled) in &counts {
        html += &format!(
            "<div class=\"card\">{} · {}: {open} open, {settled} settled</div>",
            esc(kind),
            esc(code)
        );
    }
    html += &format!("<h2>What the system did (latest {})</h2>", actions.len());
    if actions.is_empty() {
        html += "<p class=\"meta\">Nothing yet.</p>";
    }
    for (at, kind, action, why) in &actions {
        html += &format!(
            "<div class=\"card\">{} {} <span class=\"meta\">· {} · {}</span></div>",
            esc(kind),
            esc(action),
            esc(why),
            when(*at)
        );
    }
    let held = suspended(&db);
    html += &format!("<h2>Suspended accounts ({})</h2>", held.len());
    if held.is_empty() {
        html += "<p class=\"meta\">None. A suspended account is signed out; it may sign in again only to appeal, download its data or delete the account.</p>";
    }
    for u in &held {
        html += &format!(
            "<div class=\"card\">@{} {}</div>",
            esc(u),
            button(
                t,
                "Lift the suspension",
                &[("action", "unsuspend"), ("user", u)],
                ""
            )
        );
    }
    html += &format!(
        "<h2>Invite codes</h2><p class=\"meta\">Registration on this server is <b>{}</b>. Codes are needed when it is set to invite (WAYPOINT_REGISTRATION=invite).</p><form method=\"post\" action=\"/act\"><input type=\"hidden\" name=\"t\" value=\"{}\"><input type=\"hidden\" name=\"action\" value=\"invite\">Make <input name=\"count\" value=\"3\" inputmode=\"numeric\"> codes valid for <input name=\"days\" value=\"14\" inputmode=\"numeric\"> days <button class=\"main\">Make codes</button></form>",
        esc(&a.state.config.registration),
        esc(t)
    );
    html += "</main></body></html>";
    (
        [
            (header::CACHE_CONTROL, "no-store"),
            (header::REFERRER_POLICY, "no-referrer"),
            // Even if something slipped past the escaping it could not run or load anything, and
            // no other page can frame this one.
            (
                header::CONTENT_SECURITY_POLICY,
                "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
            ),
            (header::X_FRAME_OPTIONS, "DENY"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        ],
        Html(html),
    )
        .into_response()
}

async fn act(State(a): State<Admin>, headers: HeaderMap, Form(f): Form<Action>) -> Response {
    if !allowed(&headers, &a.token, Some(&f.t)) {
        return denied();
    }
    if a.state.db.copying.load(std::sync::atomic::Ordering::SeqCst) {
        // A copy's own changes are never sent anywhere: it would drift from the primary.
        return (
            axum::http::StatusCode::CONFLICT,
            "This node copies a primary. Use the primary's review page.",
        )
            .into_response();
    }
    let db = lock(&a.state.db);
    let mut codes = None;
    let result: Result<String, String> = match f.action.as_str() {
        // Reports are not acted on here (ADR 0029); a legal order is carried out with the
        // command line (`waypoint-server admin hide`, `clear-profile`, `suspend`).
        "unsuspend" => safety::set_suspended(&db, &f.user, false)
            .map(|_| format!("@{} is no longer suspended.", f.user)),
        "invite" => {
            let count = f.count.trim().parse().unwrap_or(3).clamp(1, 50);
            let days = f.days.trim().parse().unwrap_or(14).clamp(1, 365);
            safety::make_invites(&db, count, days).map(|c| {
                codes = Some(c.join(","));
                format!("{count} codes made, valid for {days} days.")
            })
        }
        _ => Err("unknown action".into()),
    };
    let done = match result {
        Ok(m) => m,
        Err(e) => format!("That did not work: {e}"),
    };
    let mut to = format!("/?t={}&done={}", a.token, urlencode(&done));
    if let Some(c) = codes {
        to += &format!("&codes={}", urlencode(&c));
    }
    Redirect::to(&to).into_response()
}

fn urlencode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}
