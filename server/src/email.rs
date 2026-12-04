//! An optional email address on an account, confirmed with a six-digit code (docs/server-plan.md,
//! "Email"). Off until the host sets an SMTP service (`WAYPOINT_SMTP_URL`, `WAYPOINT_MAIL_FROM`).
//! An email address never decrypts anything and is never shown to other people.
//!
//! Codes: random, kept only as a hash, valid 15 minutes, 5 tries. At most 5 codes an hour per
//! account and to one address, and 10 from one network address; those counts are held in memory
//! apart from the account's row, so removing the email address does not start them again.

use crate::ratelimit::{costly, ClientAddr};
use crate::routes::{authenticate, ApiError, ApiResult, Shared, SignedIn};
use crate::{lock, now_ms};
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

const CODE_MS: i64 = 15 * 60_000;
const MAX_TRIES: i64 = 5;
const SENDS_PER_HOUR: i64 = 5;
/// Codes an hour for one account and to one email address ([`within_limits`]).
const PER_ACCOUNT_AND_RECIPIENT: u32 = 5;
/// Codes an hour asked for from one network address.
const PER_NETWORK_ADDRESS: u32 = 10;
/// For tests: mail is kept in the server's memory instead of being sent.
pub const TEST_OUTBOX: &str = "test:outbox";

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/me/email", get(status).put(set).delete(remove))
        .route("/v1/me/email/verify", post(verify))
}

fn configured(s: &Shared) -> bool {
    s.config.smtp_url.as_deref().is_some_and(sends_safely) && s.config.mail_from.is_some()
}

/// Whether mail sent with this setting cannot be read on the way: TLS from the start
/// (`smtps://`), required before anything is sent (`?tls=required`), or a mail server on this
/// computer. The connection carries the mail password and each code.
pub(crate) fn sends_safely(url: &str) -> bool {
    if url == TEST_OUTBOX {
        return true;
    }
    let Ok(u) = reqwest::Url::parse(url) else {
        return false;
    };
    match u.scheme() {
        "smtps" => true,
        "smtp" => {
            u.query_pairs().any(|(k, v)| k == "tls" && v == "required")
                || u.host_str().is_some_and(|h| {
                    h.eq_ignore_ascii_case("localhost")
                        || h.trim_matches(['[', ']'])
                            .parse::<std::net::IpAddr>()
                            .is_ok_and(|ip| ip.is_loopback())
                })
        }
        _ => false,
    }
}

fn valid_email(e: &str) -> bool {
    let parts: Vec<&str> = e.split('@').collect();
    e.len() <= 254
        && parts.len() == 2
        && !parts[0].is_empty()
        && parts[1].contains('.')
        && !parts[1].starts_with('.')
        && !parts[1].ends_with('.')
        // No quotes or backslashes either: lettre 0.11.23 can send a quoted local part to another
        // address (RUSTSEC-2026-0563), and no one needs one for a confirmation code.
        && !e.chars().any(|c| c.is_whitespace() || c.is_control() || matches!(c, '<' | '>' | ',' | ';' | '"' | '\\'))
}

fn code_hash(account: &str, code: &str) -> Vec<u8> {
    let mut h = Sha256::new();
    h.update(b"waypoint email code v1");
    h.update(account.as_bytes());
    h.update(code.as_bytes());
    h.finalize().to_vec()
}

fn new_code() -> Result<String, ApiError> {
    let mut b = [0u8; 4];
    getrandom::fill(&mut b).map_err(|_| ApiError::internal())?;
    Ok(format!("{:06}", u32::from_le_bytes(b) % 1_000_000))
}

/// Sends one plain-text email through the host's SMTP service.
pub(crate) async fn send_mail(
    s: &Shared,
    to: &str,
    subject: &str,
    body: &str,
) -> Result<(), String> {
    let (Some(url), Some(from)) = (&s.config.smtp_url, &s.config.mail_from) else {
        return Err("email is not set up".into());
    };
    if !sends_safely(url) {
        return Err("email is off: the setting would send the password unencrypted".into());
    }
    if url == TEST_OUTBOX {
        lock(&s.outbox).push((to.to_string(), format!("{subject}\n{body}")));
        return Ok(());
    }
    use lettre::{AsyncSmtpTransport, AsyncTransport, Message, Tokio1Executor};
    let msg = Message::builder()
        .from(from.parse().map_err(|_| "bad From address".to_string())?)
        .to(to.parse().map_err(|_| "bad address".to_string())?)
        .subject(subject)
        .body(body.to_string())
        .map_err(|e| e.to_string())?;
    let mailer = AsyncSmtpTransport::<Tokio1Executor>::from_url(url)
        .map_err(|e| e.to_string())?
        .build();
    mailer
        .send(msg)
        .await
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[derive(Serialize)]
struct Status {
    /// Whether this server can send email at all.
    available: bool,
    email: Option<String>,
    verified: bool,
}

async fn status(State(s): State<Shared>, headers: HeaderMap) -> ApiResult<Status> {
    let c = authenticate(&s, &headers)?;
    let row: Option<(String, i64)> = lock(&s.db)
        .0
        .query_row(
            "SELECT email, verified FROM account_email WHERE account_id = ?1",
            [&c.account_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    Ok(Json(Status {
        available: configured(&s),
        verified: row.as_ref().map(|r| r.1 != 0).unwrap_or(false),
        email: row.map(|r| r.0),
    }))
}

#[derive(Deserialize)]
struct SetEmail {
    email: String,
}

/// Counts one code against the caller's network address, account and the recipient, refusing it
/// past any of their hourly limits. The recipient is counted by a hash, never held readable.
fn within_limits(
    s: &Shared,
    from: Option<&ClientAddr>,
    account_id: &str,
    email: &str,
) -> Result<(), ApiError> {
    costly(s, from, "email-from", PER_NETWORK_ADDRESS)?;
    let account = ClientAddr(account_id.to_string());
    costly(s, Some(&account), "email-by", PER_ACCOUNT_AND_RECIPIENT)?;
    let hash = Sha256::digest(email.as_bytes());
    let recipient = ClientAddr(hash.iter().map(|b| format!("{b:02x}")).collect());
    costly(s, Some(&recipient), "email-to", PER_ACCOUNT_AND_RECIPIENT)
}

/// Sets (or changes) the address and sends a code to it. The address counts only once confirmed.
async fn set(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    from: Option<axum::Extension<ClientAddr>>,
    Json(req): Json<SetEmail>,
) -> Result<StatusCode, ApiError> {
    if !configured(&s) {
        return Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "email is not set up on this server",
        ));
    }
    let email = req.email.trim().to_lowercase();
    if !valid_email(&email) {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "that does not look like an email address",
        ));
    }
    within_limits(&s, from.as_ref().map(|f| &f.0), &c.account_id, &email)?;
    let now = now_ms() as i64;
    let code = new_code()?;
    {
        let db = lock(&s.db);
        let (sends, window): (i64, i64) =
            db.0.query_row(
                "SELECT sends, window_ms FROM account_email WHERE account_id = ?1",
                [&c.account_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?
            .unwrap_or((0, now));
        let (sends, window) = if now - window >= 3_600_000 {
            (0, now)
        } else {
            (sends, window)
        };
        if sends >= SENDS_PER_HOUR {
            return Err(ApiError::rate_limited(
                "too many codes, try later",
                ((window + 3_600_000 - now) / 1000).max(1) as u64,
            ));
        }
        db.0.execute(
            "INSERT INTO account_email (account_id, email, verified, code_hash, code_expires_ms, attempts, sends, window_ms)
             VALUES (?1, ?2, 0, ?3, ?4, 0, ?5, ?6)
             ON CONFLICT(account_id) DO UPDATE SET email = ?2, verified = 0, code_hash = ?3, code_expires_ms = ?4, attempts = 0, sends = ?5, window_ms = ?6",
            params![c.account_id, email, code_hash(&c.account_id, &code), now + CODE_MS, sends + 1, window],
        )?;
    }
    send_mail(
        &s,
        &email,
        "Your Waypoint code",
        &format!("Your code is {code}. It works for 15 minutes.\n\nIf you did not ask for this, you can ignore this email."),
    )
    .await
    .map_err(|e| {
        // Not the error itself: a mail server's refusal can quote the address.
        let _ = e;
        eprintln!("waypoint-server: sending an email failed");
        ApiError::new(StatusCode::BAD_GATEWAY, "the email could not be sent; try again later")
    })?;
    Ok(StatusCode::ACCEPTED)
}

#[derive(Deserialize)]
struct Verify {
    code: String,
}

async fn verify(
    State(s): State<Shared>,
    SignedIn(c): SignedIn,
    Json(req): Json<Verify>,
) -> Result<StatusCode, ApiError> {
    let db = lock(&s.db);
    let row: Option<(Option<Vec<u8>>, i64, i64)> =
        db.0.query_row(
            "SELECT code_hash, code_expires_ms, attempts FROM account_email WHERE account_id = ?1",
            [&c.account_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let wrong = || ApiError::new(StatusCode::BAD_REQUEST, "that code is wrong or has expired");
    let Some((Some(hash), expires, attempts)) = row else {
        return Err(wrong());
    };
    if attempts >= MAX_TRIES || now_ms() as i64 > expires {
        return Err(wrong());
    }
    db.0.execute(
        "UPDATE account_email SET attempts = attempts + 1 WHERE account_id = ?1",
        [&c.account_id],
    )?;
    let given = code_hash(&c.account_id, req.code.trim());
    let same = given.len() == hash.len()
        && given.iter().zip(&hash).fold(0u8, |d, (a, b)| d | (a ^ b)) == 0;
    if !same {
        return Err(wrong());
    }
    db.0.execute(
        "UPDATE account_email SET verified = 1, code_hash = NULL, code_expires_ms = 0, attempts = 0 WHERE account_id = ?1",
        [&c.account_id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn remove(State(s): State<Shared>, headers: HeaderMap) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    lock(&s.db).0.execute(
        "DELETE FROM account_email WHERE account_id = ?1",
        [&c.account_id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_are_checked() {
        assert!(valid_email("maria@example.org"));
        for bad in [
            "maria",
            "maria@",
            "@example.org",
            "maria@example",
            "a b@example.org",
            "a@b@c.org",
            "x@.org",
            "x@org.",
            "x<y>@example.org",
            "\"a\"@example.org",
            "a\\b@example.org",
        ] {
            assert!(!valid_email(bad), "{bad}");
        }
    }

    #[test]
    fn codes_are_six_digits_and_hashed_per_account() {
        let c = new_code().unwrap();
        assert_eq!(c.len(), 6);
        assert!(c.bytes().all(|b| b.is_ascii_digit()));
        assert_ne!(code_hash("a", "123456"), code_hash("b", "123456"));
    }
}
