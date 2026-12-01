//! The Google push relay against a stand-in for Google: the access-token request must be a
//! correctly signed JWT for the service account, and the message must carry no content.
//! `tests/data/relay_test_key.pem` is a throwaway key made for this test only.

use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use waypoint_server::relay::{app, Credentials, Relay};

const SECRET: &str = "relay-test-Kq7RZt2mWx9vLp4NcY8hJd3bFs6G";

#[derive(Default)]
struct Google {
    token_requests: usize,
    sends: Vec<serde_json::Value>,
    /// Answer 401 to the next send, as if the access token had expired.
    expire_next: bool,
    public_key: Vec<u8>,
    base: String,
}

type G = Arc<Mutex<Google>>;

fn key_pem() -> String {
    std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/data/relay_test_key.pem"
    ))
    .unwrap()
}

fn der(pem: &str) -> Vec<u8> {
    use base64::engine::general_purpose::STANDARD;
    let body: String = pem.lines().filter(|l| !l.starts_with("-----")).collect();
    STANDARD.decode(body).unwrap()
}

async fn token(State(g): State<G>, body: String) -> (StatusCode, Json<serde_json::Value>) {
    let form: HashMap<String, String> = body
        .split('&')
        .filter_map(|kv| kv.split_once('='))
        .map(|(k, v)| (k.to_string(), urlencoding_decode(v)))
        .collect();
    assert_eq!(
        form["grant_type"],
        "urn:ietf:params:oauth:grant-type:jwt-bearer"
    );
    let jwt = &form["assertion"];
    let parts: Vec<&str> = jwt.split('.').collect();
    assert_eq!(parts.len(), 3);
    let mut g = g.lock().unwrap();
    // The signature must verify with the service account's public key.
    let key = ring::signature::UnparsedPublicKey::new(
        &ring::signature::RSA_PKCS1_2048_8192_SHA256,
        g.public_key.clone(),
    );
    let signed = format!("{}.{}", parts[0], parts[1]);
    key.verify(
        signed.as_bytes(),
        &URL_SAFE_NO_PAD.decode(parts[2]).unwrap(),
    )
    .expect("signature verifies");
    let header: serde_json::Value =
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(parts[0]).unwrap()).unwrap();
    assert_eq!(header["alg"], "RS256");
    let claims: serde_json::Value =
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(parts[1]).unwrap()).unwrap();
    assert_eq!(claims["iss"], "relay@test-project.iam.gserviceaccount.com");
    assert_eq!(
        claims["scope"],
        "https://www.googleapis.com/auth/firebase.messaging"
    );
    assert_eq!(claims["aud"], format!("{}/token", g.base));
    assert_eq!(
        claims["exp"].as_u64().unwrap() - claims["iat"].as_u64().unwrap(),
        3600
    );
    g.token_requests += 1;
    let n = g.token_requests;
    (
        StatusCode::OK,
        Json(serde_json::json!({ "access_token": format!("access-{n}"), "expires_in": 3599 })),
    )
}

/// Just enough percent-decoding for the JWT (which uses only - and _ beyond letters and digits).
fn urlencoding_decode(v: &str) -> String {
    let mut out = Vec::new();
    let b = v.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() + 1 {
            let h = u8::from_str_radix(&v[i + 1..i + 3], 16).unwrap();
            out.push(h);
            i += 3;
        } else if b[i] == b'+' {
            out.push(b' ');
            i += 1;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap()
}

async fn send(
    State(g): State<G>,
    headers: HeaderMap,
    Json(body): Json<serde_json::Value>,
) -> (StatusCode, String) {
    let mut g = g.lock().unwrap();
    let auth = headers["authorization"].to_str().unwrap().to_string();
    assert!(auth.starts_with("Bearer access-"), "{auth}");
    if g.expire_next {
        g.expire_next = false;
        return (StatusCode::UNAUTHORIZED, "{}".into());
    }
    g.sends.push(body.clone());
    match body["message"]["token"].as_str().unwrap() {
        "gone-token" => (
            StatusCode::NOT_FOUND,
            r#"{"error":{"code":404,"status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}"#.into(),
        ),
        "busy-token" => (StatusCode::SERVICE_UNAVAILABLE, "{}".into()),
        _ => (StatusCode::OK, r#"{"name":"projects/test-project/messages/1"}"#.into()),
    }
}

async fn serve(router: Router) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    format!("http://{addr}")
}

async fn setup() -> (G, String) {
    let g: G = Arc::new(Mutex::new(Google::default()));
    let google = Router::new()
        .route("/token", post(token))
        .route("/v1/projects/test-project/messages:send", post(send))
        .with_state(g.clone());
    let base = serve(google).await;
    let pem = key_pem();
    {
        let mut gg = g.lock().unwrap();
        gg.base = base.clone();
        let kp = ring::signature::RsaKeyPair::from_pkcs8(&der(&pem)).unwrap();
        gg.public_key = ring::signature::KeyPair::public_key(&kp).as_ref().to_vec();
    }
    let creds = Credentials {
        project_id: "test-project".into(),
        client_email: "relay@test-project.iam.gserviceaccount.com".into(),
        private_key: pem,
        token_uri: Some(format!("{base}/token")),
    };
    let relay = Arc::new(Relay::new(SECRET, creds, Some(base.clone())).unwrap());
    let url = serve(app(relay)).await;
    (g, url)
}

async fn ping(url: &str, secret: &str, token: &str) -> u16 {
    reqwest::Client::new()
        .post(format!("{url}/v1/ping"))
        .bearer_auth(secret)
        .json(&serde_json::json!({ "token": token }))
        .send()
        .await
        .unwrap()
        .status()
        .as_u16()
}

#[tokio::test]
async fn a_ping_reaches_google_with_no_content() {
    let (g, url) = setup().await;
    assert_eq!(ping(&url, SECRET, "phone-token").await, 204);
    let g = g.lock().unwrap();
    assert_eq!(g.sends.len(), 1);
    let m = &g.sends[0]["message"];
    assert_eq!(m["token"], "phone-token");
    assert!(m.get("notification").is_none(), "no title or text: {m}");
    assert_eq!(m["data"], serde_json::json!({ "w": "1" }));
    assert_eq!(m["android"]["priority"], "high");
}

#[tokio::test]
async fn the_access_token_is_reused_and_renewed_when_refused() {
    let (g, url) = setup().await;
    assert_eq!(ping(&url, SECRET, "a").await, 204);
    assert_eq!(ping(&url, SECRET, "b").await, 204);
    assert_eq!(g.lock().unwrap().token_requests, 1, "reused while valid");
    g.lock().unwrap().expire_next = true;
    assert_eq!(
        ping(&url, SECRET, "c").await,
        204,
        "retried once with a new token"
    );
    assert_eq!(g.lock().unwrap().token_requests, 2);
}

#[tokio::test]
async fn gone_and_busy_tokens_are_told_apart() {
    let (_g, url) = setup().await;
    assert_eq!(
        ping(&url, SECRET, "gone-token").await,
        410,
        "the server forgets it"
    );
    assert_eq!(
        ping(&url, SECRET, "busy-token").await,
        502,
        "the server tries again later"
    );
}

#[tokio::test]
async fn only_the_server_with_the_secret_may_ask() {
    let (g, url) = setup().await;
    assert_eq!(
        ping(&url, "wrong-secret-wrong-secret-wrong-secret", "x").await,
        401
    );
    assert_eq!(ping(&url, "", "x").await, 401);
    assert_eq!(ping(&url, SECRET, "").await, 400);
    assert_eq!(ping(&url, SECRET, "bad\ntoken").await, 400);
    assert!(g.lock().unwrap().sends.is_empty());
}

#[test]
fn a_short_secret_or_a_bad_key_is_refused_at_start() {
    let creds = || Credentials {
        project_id: "p".into(),
        client_email: "e@x".into(),
        private_key: key_pem(),
        token_uri: None,
    };
    assert!(Relay::new("short", creds(), None).is_err());
    assert!(Relay::new("changemechangemechangemechangeme", creds(), None).is_err());
    let mut bad = creds();
    // Put together here so that no key-shaped text stands in the file.
    let label = "PRIVATE KEY";
    bad.private_key = format!("-----BEGIN {label}-----\nAAAA\n-----END {label}-----");
    assert!(Relay::new(SECRET, bad, None).is_err());
    assert!(Relay::new(SECRET, creds(), None).is_ok());
}
