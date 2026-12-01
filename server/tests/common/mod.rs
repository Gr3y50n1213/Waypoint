//! Shared test harness for the social tests: a real server router on a temporary database, real
//! accounts made with the same OPAQUE client the app uses, and real identity keys.
#![allow(dead_code)]

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use tower::ServiceExt;
use waypoint_core::account::client;
use waypoint_core::identity::Identity;
use waypoint_server::{router, AppState, Config};

static COUNTER: AtomicU32 = AtomicU32::new(0);

pub struct Server {
    pub app: axum::Router,
    pub dir: PathBuf,
    pub state: std::sync::Arc<AppState>,
}

/// A person on the server: session, account id, name, and identity keys (published).
pub struct Person {
    pub token: String,
    pub id: String,
    pub name: String,
    pub keys: Identity,
}

impl Server {
    pub fn new(tag: &str) -> Self {
        Self::with(tag, |c| c)
    }

    /// Another node of the same cluster: it starts with `from`'s password and name secrets (the
    /// project's nodes share them; each has its own node key).
    #[allow(dead_code)]
    pub fn sharing_secrets(tag: &str, from: &Server) -> Self {
        let dir = std::env::temp_dir().join(format!(
            "waypoint-social-{tag}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::SeqCst)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        for f in ["opaque-setup.bin", "name-key.bin"] {
            std::fs::copy(from.dir.join(f), dir.join(f)).unwrap();
        }
        let state = AppState::open(Config::for_tests(dir.clone())).expect("open");
        Server {
            app: router(state.clone()),
            dir,
            state,
        }
    }

    pub fn with(tag: &str, adjust: impl FnOnce(Config) -> Config) -> Self {
        let dir = std::env::temp_dir().join(format!(
            "waypoint-social-{tag}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::SeqCst)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let state = AppState::open(adjust(Config::for_tests(dir.clone()))).expect("open");
        Server {
            app: router(state.clone()),
            dir,
            state,
        }
    }

    pub async fn call(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
        token: Option<&str>,
    ) -> (StatusCode, Value) {
        let bytes = body
            .map(|b| serde_json::to_vec(&b).unwrap())
            .unwrap_or_default();
        let mut req = Request::builder().method(method).uri(path);
        if !bytes.is_empty() {
            req = req.header(header::CONTENT_TYPE, "application/json");
        }
        if let Some(t) = token {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        let resp = self
            .app
            .clone()
            .oneshot(req.body(Body::from(bytes)).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        let body = resp.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&body).unwrap_or(Value::Null))
    }

    /// Like `call`, with extra headers.
    pub async fn call_with(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
        token: Option<&str>,
        extra: &[(&str, &str)],
    ) -> (StatusCode, Value) {
        let bytes = body
            .map(|b| serde_json::to_vec(&b).unwrap())
            .unwrap_or_default();
        let mut req = Request::builder().method(method).uri(path);
        if !bytes.is_empty() {
            req = req.header(header::CONTENT_TYPE, "application/json");
        }
        if let Some(t) = token {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        for (k, v) in extra {
            req = req.header(*k, *v);
        }
        let resp = self
            .app
            .clone()
            .oneshot(req.body(Body::from(bytes)).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        let body = resp.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&body).unwrap_or(Value::Null))
    }

    /// The answer as bytes (files rather than JSON).
    pub async fn raw(&self, method: Method, path: &str, token: &str) -> (StatusCode, Vec<u8>) {
        let req = Request::builder()
            .method(method)
            .uri(path)
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        let resp = self
            .app
            .clone()
            .oneshot(req.body(Body::empty()).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        (
            status,
            resp.into_body()
                .collect()
                .await
                .unwrap()
                .to_bytes()
                .to_vec(),
        )
    }

    pub async fn get(&self, p: &Person, path: &str) -> (StatusCode, Value) {
        self.call(Method::GET, path, None, Some(&p.token)).await
    }
    pub async fn post(&self, p: &Person, path: &str, body: Value) -> (StatusCode, Value) {
        self.call(Method::POST, path, Some(body), Some(&p.token))
            .await
    }
    pub async fn put(&self, p: &Person, path: &str, body: Value) -> (StatusCode, Value) {
        self.call(Method::PUT, path, Some(body), Some(&p.token))
            .await
    }
    pub async fn delete(&self, p: &Person, path: &str) -> (StatusCode, Value) {
        self.call(Method::DELETE, path, None, Some(&p.token)).await
    }

    /// The answer to a sign-up challenge, as the app finds it (null when none is asked).
    pub async fn pow(&self) -> Value {
        let (_, c) = self.call(Method::GET, "/v1/auth/pow", None, None).await;
        let bits = c["bits"].as_u64().unwrap_or(0) as u32;
        if bits == 0 {
            return Value::Null;
        }
        let challenge = B64.decode(c["challenge"].as_str().unwrap()).unwrap();
        json!({"challenge": c["challenge"], "nonce": waypoint_core::pow::solve(&challenge, bits).unwrap()})
    }

    /// Registers, logs in and publishes identity keys, as the app does on first sign-in.
    pub async fn person(&self, name: &str) -> Person {
        let pw = b"pw";
        let c1 = client::register_start(pw).unwrap();
        let (_, r1) = self
            .call(
                Method::POST,
                "/v1/auth/register/start",
                Some(json!({"username": name, "message": B64.encode(&c1.message)})),
                None,
            )
            .await;
        let c2 = c1
            .finish(
                pw,
                name.as_bytes(),
                &B64.decode(
                    r1["message"]
                        .as_str()
                        .unwrap_or_else(|| panic!("register {name}: {r1}")),
                )
                .unwrap(),
            )
            .unwrap();
        let (s, _) = self.call(Method::POST, "/v1/auth/register/finish", Some(json!({"username": name, "message": B64.encode(&c2.message), "pow": self.pow().await})), None).await;
        assert_eq!(s, StatusCode::CREATED, "register {name}");
        let (token, id) = self.login(name).await;
        let p = Person {
            token,
            id,
            name: name.into(),
            keys: Identity::generate().unwrap(),
        };
        let (s, _) = self
            .put(
                &p,
                "/v1/me/identity",
                json!({
                    "public": B64.encode(p.keys.public().as_bytes()),
                    "claim": B64.encode(p.keys.claim(&p.id, name).unwrap()),
                    "sealed": B64.encode(vec![1u8; 73]),
                }),
            )
            .await;
        assert_eq!(s, StatusCode::CREATED);
        p
    }

    /// A new session for an existing person, by password: the session token and account id.
    pub async fn login(&self, name: &str) -> (String, String) {
        let pw = b"pw";
        let l1 = client::login_start(pw).unwrap();
        let (_, o) = self
            .call(
                Method::POST,
                "/v1/auth/login/start",
                Some(json!({"username": name, "message": B64.encode(&l1.message)})),
                None,
            )
            .await;
        let done = l1
            .finish(
                pw,
                name.as_bytes(),
                &B64.decode(o["message"].as_str().unwrap()).unwrap(),
            )
            .unwrap();
        let (s, r) = self
            .call(
                Method::POST,
                "/v1/auth/login/finish",
                Some(json!({"login_id": o["login_id"], "message": B64.encode(&done.message)})),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::OK, "login {name}");
        (
            r["session_token"].as_str().unwrap().into(),
            r["account_id"].as_str().unwrap().into(),
        )
    }

    pub async fn profile(&self, p: &Person, public: bool) {
        let (s, _) = self
            .put(
                p,
                "/v1/profile",
                json!({"display_name": p.name, "public": public, "findable": true}),
            )
            .await;
        assert_eq!(s, StatusCode::OK);
    }

    /// `fan` follows `owner`; approved at once when `owner` is private.
    pub async fn follow(&self, fan: &Person, owner: &Person) {
        let (s, r) = self
            .post(fan, &format!("/v1/follow/{}", owner.name), json!({}))
            .await;
        assert_eq!(s, StatusCode::OK);
        if r["state"] == "requested" {
            let (s, _) = self
                .post(
                    owner,
                    &format!("/v1/requests/{}/approve", fan.name),
                    json!({}),
                )
                .await;
            assert_eq!(s, StatusCode::NO_CONTENT);
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

pub fn b64(bytes: &[u8]) -> String {
    B64.encode(bytes)
}

pub fn unb64(v: &Value) -> Vec<u8> {
    B64.decode(v.as_str().expect("base64 text")).unwrap()
}

/// A fresh random 32-hex id, as the app makes for items.
pub fn new_id() -> String {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).unwrap();
    b.iter().map(|x| format!("{x:02x}")).collect()
}
