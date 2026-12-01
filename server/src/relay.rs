//! The Google push relay (PLAN.md 8.4, `push.rs`). Phones with Google's push service are woken
//! through Firebase Cloud Messaging, which needs the app's Google credentials. Those live here,
//! in a small separate service, so the main server never holds them (and so other people's
//! servers could share one relay later). The relay knows only an FCM token and that something
//! changed: it sends a data message with no title, no text and no account, and the phone then
//! fetches and decrypts what is new from its own server.
//!
//! Run it with `waypoint-server relay`. Settings:
//! - `WAYPOINT_RELAY_BIND`: where to listen, default `127.0.0.1:8790`.
//! - `WAYPOINT_RELAY_TOKEN`: the shared secret; the main server sends it as
//!   `WAYPOINT_PUSH_RELAY_TOKEN`. At least 32 characters. Required.
//! - `WAYPOINT_FCM_CREDENTIALS`: the Firebase service-account key (a JSON file from the Firebase
//!   console, Project settings, Service accounts). Required.
//! - `WAYPOINT_FCM_URL`: Google's FCM address, for tests only.
//!
//! The main server posts `{"token": "..."}` to `/v1/ping`. Answers: 204 sent, 410 the token is
//! no longer valid (the server then forgets it), 502 Google did not take it this time.

use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const MAX_TOKEN: usize = 4096;
const SCOPE: &str = "https://www.googleapis.com/auth/firebase.messaging";
const DEFAULT_TOKEN_URI: &str = "https://oauth2.googleapis.com/token";
const DEFAULT_FCM_URL: &str = "https://fcm.googleapis.com";

/// The parts of a Firebase service-account key the relay uses.
#[derive(Deserialize)]
pub struct Credentials {
    pub project_id: String,
    pub client_email: String,
    /// A PEM block (PKCS#8 RSA), as Google writes it.
    pub private_key: String,
    #[serde(default)]
    pub token_uri: Option<String>,
}

pub struct Relay {
    secret_hash: [u8; 32],
    project_id: String,
    client_email: String,
    token_uri: String,
    fcm_url: String,
    key: ring::signature::RsaKeyPair,
    http: reqwest::Client,
    /// Google's access token and when it stops working (Unix ms).
    access: Mutex<Option<(String, u64)>>,
}

#[derive(Debug)]
pub enum RelayError {
    Setting(String),
}

impl std::fmt::Display for RelayError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RelayError::Setting(m) => write!(f, "{m}"),
        }
    }
}

fn sha(b: &[u8]) -> [u8; 32] {
    Sha256::digest(b).into()
}

fn now_s() -> u64 {
    crate::now_ms() / 1000
}

/// Reads the DER bytes out of a PEM private key.
fn pem_to_der(pem: &str) -> Option<Vec<u8>> {
    let body: String = pem
        .lines()
        .map(str::trim)
        .filter(|l| !l.starts_with("-----"))
        .collect();
    STANDARD.decode(body).ok()
}

impl Relay {
    pub fn new(
        secret: &str,
        creds: Credentials,
        fcm_url: Option<String>,
    ) -> Result<Self, RelayError> {
        if let Some(why) = crate::secret_check::weakness(secret, 32) {
            return Err(RelayError::Setting(format!("WAYPOINT_RELAY_TOKEN: {why}")));
        }
        let der = pem_to_der(&creds.private_key).ok_or_else(|| {
            RelayError::Setting("the service-account private key is not readable PEM".into())
        })?;
        let key = ring::signature::RsaKeyPair::from_pkcs8(&der).map_err(|e| {
            RelayError::Setting(format!("the service-account private key was refused: {e}"))
        })?;
        if creds.project_id.trim().is_empty() || creds.client_email.trim().is_empty() {
            return Err(RelayError::Setting(
                "the service-account key has no project_id or client_email".into(),
            ));
        }
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(15))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| RelayError::Setting(format!("cannot make the web client: {e}")))?;
        Ok(Relay {
            secret_hash: sha(secret.as_bytes()),
            project_id: creds.project_id,
            client_email: creds.client_email,
            token_uri: creds.token_uri.unwrap_or_else(|| DEFAULT_TOKEN_URI.into()),
            fcm_url: fcm_url
                .unwrap_or_else(|| DEFAULT_FCM_URL.into())
                .trim_end_matches('/')
                .to_string(),
            key,
            http,
            access: Mutex::new(None),
        })
    }

    /// The signed request for an access token (a JWT, RS256), valid for an hour.
    fn assertion(&self, now: u64) -> Option<String> {
        let header = URL_SAFE_NO_PAD.encode(br#"{"alg":"RS256","typ":"JWT"}"#);
        let claims = serde_json::json!({
            "iss": self.client_email,
            "scope": SCOPE,
            "aud": self.token_uri,
            "iat": now,
            "exp": now + 3600,
        });
        let claims = URL_SAFE_NO_PAD.encode(claims.to_string());
        let signed = format!("{header}.{claims}");
        let mut sig = vec![0; self.key.public().modulus_len()];
        self.key
            .sign(
                &ring::signature::RSA_PKCS1_SHA256,
                &ring::rand::SystemRandom::new(),
                signed.as_bytes(),
                &mut sig,
            )
            .ok()?;
        Some(format!("{signed}.{}", URL_SAFE_NO_PAD.encode(sig)))
    }

    /// An access token, reused until five minutes before it runs out.
    async fn access_token(&self) -> Option<String> {
        let now = now_s();
        if let Some((t, until)) = crate::lock(&self.access).as_ref() {
            if *until > now + 300 {
                return Some(t.clone());
            }
        }
        let jwt = self.assertion(now)?;
        let r = self
            .http
            .post(&self.token_uri)
            .form(&[
                ("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"),
                ("assertion", jwt.as_str()),
            ])
            .send()
            .await
            .ok()?;
        if !r.status().is_success() {
            eprintln!(
                "relay: Google refused the service-account key ({})",
                r.status()
            );
            return None;
        }
        #[derive(Deserialize)]
        struct Answer {
            access_token: String,
            #[serde(default)]
            expires_in: Option<u64>,
        }
        let a: Answer = r.json().await.ok()?;
        let until = now + a.expires_in.unwrap_or(3600);
        *crate::lock(&self.access) = Some((a.access_token.clone(), until));
        Some(a.access_token)
    }

    fn forget_access(&self) {
        *crate::lock(&self.access) = None;
    }

    /// Sends one empty wake-up to an FCM token.
    pub async fn send(&self, token: &str) -> Outcome {
        for attempt in 0..2 {
            let Some(access) = self.access_token().await else {
                return Outcome::Failed;
            };
            let body = serde_json::json!({
                "message": {
                    "token": token,
                    // Data only: Android shows nothing by itself, and the app decides what to show
                    // after it has fetched from its own server.
                    "data": { "w": "1" },
                    "android": { "priority": "high", "ttl": "86400s", "collapse_key": "wake" },
                }
            });
            let url = format!(
                "{}/v1/projects/{}/messages:send",
                self.fcm_url, self.project_id
            );
            let Ok(r) = self
                .http
                .post(&url)
                .bearer_auth(&access)
                .json(&body)
                .send()
                .await
            else {
                return Outcome::Failed;
            };
            let status = r.status().as_u16();
            if status == 200 {
                return Outcome::Sent;
            }
            if status == 401 && attempt == 0 {
                self.forget_access();
                continue;
            }
            let text = r.text().await.unwrap_or_default();
            return outcome_of(status, &text);
        }
        Outcome::Failed
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    Sent,
    /// The token is not valid any more (the app was removed, or the token was replaced).
    Gone,
    Failed,
}

/// What an FCM error means for the token.
fn outcome_of(status: u16, body: &str) -> Outcome {
    let code = serde_json::from_str::<serde_json::Value>(body)
        .ok()
        .and_then(|v| {
            v["error"]["details"]
                .as_array()?
                .iter()
                .find_map(|d| d["errorCode"].as_str().map(str::to_string))
        })
        .unwrap_or_default();
    match (status, code.as_str()) {
        (404, _) | (_, "UNREGISTERED") => Outcome::Gone,
        (400, "INVALID_ARGUMENT") | (403, "SENDER_ID_MISMATCH") => Outcome::Gone,
        _ => Outcome::Failed,
    }
}

#[derive(Deserialize)]
struct Ping {
    token: String,
}

async fn ping(State(r): State<Arc<Relay>>, headers: HeaderMap, Json(p): Json<Ping>) -> StatusCode {
    let given = headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .unwrap_or("");
    // Comparing hashes keeps the time taken independent of how much of the secret matched.
    if sha(given.as_bytes()) != r.secret_hash {
        return StatusCode::UNAUTHORIZED;
    }
    if p.token.is_empty() || p.token.len() > MAX_TOKEN || p.token.chars().any(char::is_control) {
        return StatusCode::BAD_REQUEST;
    }
    match r.send(&p.token).await {
        Outcome::Sent => StatusCode::NO_CONTENT,
        Outcome::Gone => StatusCode::GONE,
        Outcome::Failed => StatusCode::BAD_GATEWAY,
    }
}

async fn health() -> &'static str {
    "ok"
}

pub fn app(relay: Arc<Relay>) -> Router {
    Router::new()
        .route("/v1/ping", post(ping))
        .route("/v1/health", get(health))
        .layer(axum::extract::DefaultBodyLimit::max(8 * 1024))
        .with_state(relay)
}

/// `waypoint-server relay`: reads the settings and serves until stopped. Returns the exit code.
pub fn run_from_env() -> i32 {
    let env = |n: &str| {
        std::env::var(n)
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
    };
    let bind = env("WAYPOINT_RELAY_BIND").unwrap_or_else(|| "127.0.0.1:8790".into());
    let Some(secret) = env("WAYPOINT_RELAY_TOKEN") else {
        eprintln!("relay: set WAYPOINT_RELAY_TOKEN (the same secret as the server's WAYPOINT_PUSH_RELAY_TOKEN)");
        return 2;
    };
    let Some(path) = env("WAYPOINT_FCM_CREDENTIALS") else {
        eprintln!("relay: set WAYPOINT_FCM_CREDENTIALS to the Firebase service-account key file");
        return 2;
    };
    let creds: Credentials = match std::fs::read_to_string(&path).map(|t| serde_json::from_str(&t))
    {
        Ok(Ok(c)) => c,
        Ok(Err(e)) => {
            eprintln!("relay: the service-account key file is not valid JSON: {e}");
            return 2;
        }
        Err(e) => {
            eprintln!("relay: cannot read the service-account key file: {e}");
            return 2;
        }
    };
    let relay = match Relay::new(&secret, creds, env("WAYPOINT_FCM_URL")) {
        Ok(r) => Arc::new(r),
        Err(e) => {
            eprintln!("relay: {e}");
            return 2;
        }
    };
    let rt = match tokio::runtime::Runtime::new() {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("relay: {e}");
            return 1;
        }
    };
    rt.block_on(async move {
        let listener = match tokio::net::TcpListener::bind(&bind).await {
            Ok(l) => l,
            Err(e) => {
                eprintln!("relay: cannot listen on {bind}: {e}");
                return 1;
            }
        };
        eprintln!(
            "relay: listening on {bind} for project {}",
            relay.project_id
        );
        let shutdown = async {
            let _ = tokio::signal::ctrl_c().await;
        };
        match axum::serve(listener, app(relay))
            .with_graceful_shutdown(shutdown)
            .await
        {
            Ok(()) => 0,
            Err(e) => {
                eprintln!("relay: {e}");
                1
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fcm_errors_are_read() {
        let unregistered = r#"{"error":{"code":404,"status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}"#;
        assert_eq!(outcome_of(404, unregistered), Outcome::Gone);
        let invalid = r#"{"error":{"code":400,"details":[{"errorCode":"INVALID_ARGUMENT"}]}}"#;
        assert_eq!(outcome_of(400, invalid), Outcome::Gone);
        assert_eq!(outcome_of(429, "{}"), Outcome::Failed);
        assert_eq!(outcome_of(503, "not json"), Outcome::Failed);
        assert_eq!(
            outcome_of(
                403,
                r#"{"error":{"details":[{"errorCode":"SENDER_ID_MISMATCH"}]}}"#
            ),
            Outcome::Gone
        );
    }

    #[test]
    fn pem_bodies_are_read() {
        // Put together here so that no key-shaped text stands in the file.
        let label = "PRIVATE KEY";
        let pem = format!("-----BEGIN {label}-----\nAAEC\nAwQ=\n-----END {label}-----\n");
        assert_eq!(pem_to_der(&pem), Some(vec![0, 1, 2, 3, 4]));
    }
}
