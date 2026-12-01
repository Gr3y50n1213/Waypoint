//! The bridge test harness: the Rust bridge does the secret work, as on a phone, and the real
//! server router carries the messages. Shared by the bridge's account and operator tests.
#![allow(dead_code)]

use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use std::path::PathBuf;
use tower::ServiceExt;
use waypoint_core::model::Sport;
use waypoint_core::store::Store;
use waypoint_ffi::api::dispatch;
use waypoint_server::{router, AppState, Config};

/// The bridge keeps one account state per process, as on a phone, so these tests take turns.
pub static ONE_AT_A_TIME: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

pub struct Phone {
    pub app: axum::Router,
    pub dir: PathBuf,
}

impl Phone {
    pub fn new(tag: &str) -> Self {
        let dir =
            std::env::temp_dir().join(format!("waypoint-ffi-test-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let state = AppState::open(Config::for_tests(dir.clone())).expect("open");
        Phone {
            app: router(state),
            dir,
        }
    }

    /// Calls the Rust bridge exactly as the Kotlin side does.
    pub fn core(&self, method: &str, args: Value) -> Result<Value, String> {
        let reply: Value = serde_json::from_str(&dispatch(method, &args.to_string())).unwrap();
        match reply.get("err") {
            Some(e) => Err(e.as_str().unwrap().to_string()),
            None => Ok(reply["ok"].clone()),
        }
    }

    pub async fn http(
        &self,
        method: Method,
        path: &str,
        body: Value,
        token: Option<&str>,
    ) -> (StatusCode, Value) {
        let mut req = Request::builder()
            .method(method)
            .uri(path)
            .header(header::CONTENT_TYPE, "application/json");
        if let Some(t) = token {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        let resp = self
            .app
            .clone()
            .oneshot(req.body(Body::from(body.to_string())).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    pub async fn sign_up(&self, user: &str, pw: &str) {
        let b = self
            .core("account_register_begin", json!({"password": pw}))
            .unwrap();
        let (s, r) = self
            .http(
                Method::POST,
                "/v1/auth/register/start",
                json!({"username": user, "message": b["message"]}),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::OK);
        let f = self
            .core(
                "account_register_finish",
                json!({"flow": b["flow"], "username": user, "message": r["message"]}),
            )
            .unwrap();
        let (s, _) = self
            .http(
                Method::POST,
                "/v1/auth/register/finish",
                json!({"username": user, "message": f["message"]}),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::CREATED);
    }

    /// Returns (session token, account id), or the code the app would show.
    pub async fn log_in(&self, user: &str, pw: &str) -> Result<(String, String), String> {
        let b = self.core("account_login_begin", json!({"password": pw}))?;
        let (s, r) = self
            .http(
                Method::POST,
                "/v1/auth/login/start",
                json!({"username": user, "message": b["message"]}),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::OK);
        let f = self.core(
            "account_login_finish",
            json!({"flow": b["flow"], "username": user, "message": r["message"]}),
        )?;
        let (s, done) = self
            .http(
                Method::POST,
                "/v1/auth/login/finish",
                json!({"login_id": r["login_id"], "message": f["message"]}),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::OK);
        let token = done["session_token"].as_str().unwrap().to_string();
        let id = done["account_id"].as_str().unwrap().to_string();
        let (s, stored) = self
            .http(Method::GET, "/v1/me/key-bundle", Value::Null, Some(&token))
            .await;
        let bundle = (s == StatusCode::OK).then(|| stored["bundle"].clone());
        let u = self.core(
            "account_unlock",
            json!({"flow": b["flow"], "account_id": id, "bundle": bundle}),
        )?;
        if !u["bundle"].is_null() {
            let (s, _) = self
                .http(
                    Method::PUT,
                    "/v1/me/key-bundle",
                    json!({"bundle": u["bundle"]}),
                    Some(&token),
                )
                .await;
            assert_eq!(s, StatusCode::NO_CONTENT);
        }
        Ok((token, id))
    }

    /// Makes a recovery key and stores it. Returns its text.
    pub async fn set_recovery(&self, token: &str, id: &str) -> String {
        let k = self
            .core("account_recovery_new", json!({"account_id": id}))
            .unwrap();
        let (s, _) = self
            .http(
                Method::PUT,
                "/v1/me/recovery",
                json!({"bundle": k["bundle"], "check": k["check"]}),
                Some(token),
            )
            .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        k["text"].as_str().unwrap().to_string()
    }

    /// Returns the new recovery key text, or the code the app would show.
    pub async fn recover(&self, user: &str, text: &str, new_pw: &str) -> Result<String, String> {
        let b = self.core(
            "account_recover_begin",
            json!({"password": new_pw, "recovery_text": text}),
        )?;
        let (s, r) = self
            .http(
                Method::POST,
                "/v1/auth/recover/start",
                json!({"username": user, "auth": b["auth"], "message": b["message"]}),
                None,
            )
            .await;
        if s != StatusCode::OK {
            return Err(format!("server {}", s.as_u16()));
        }
        let f = self.core(
            "account_recover_finish",
            json!({"flow": b["flow"], "username": user, "account_id": r["account_id"], "message": r["message"], "bundle": r["bundle"]}),
        )?;
        let (s, _) = self
            .http(
                Method::POST,
                "/v1/auth/recover/finish",
                json!({
                    "recovery_id": r["recovery_id"],
                    "message": f["message"],
                    "key_bundle": f["key_bundle"],
                    "recovery_bundle": f["recovery_bundle"],
                    "recovery_check": f["recovery_check"],
                }),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        Ok(f["recovery_text"].as_str().unwrap().to_string())
    }

    pub async fn change_password(
        &self,
        token: &str,
        user: &str,
        id: &str,
        new_pw: &str,
    ) -> StatusCode {
        let b = self
            .core("account_register_begin", json!({"password": new_pw}))
            .unwrap();
        let (s, r) = self
            .http(
                Method::POST,
                "/v1/me/password/start",
                json!({"message": b["message"]}),
                Some(token),
            )
            .await;
        if s != StatusCode::OK {
            return s;
        }
        let f = self
            .core(
                "account_register_finish",
                json!({"flow": b["flow"], "username": user, "account_id": id, "message": r["message"]}),
            )
            .unwrap();
        self.http(
            Method::POST,
            "/v1/me/password/finish",
            json!({"message": f["message"], "key_bundle": f["key_bundle"]}),
            Some(token),
        )
        .await
        .0
    }
}

impl Drop for Phone {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

pub async fn lock() -> tokio::sync::MutexGuard<'static, ()> {
    ONE_AT_A_TIME.lock().await
}

// ---------------------------------------------------------------------------------------------
// Sync between two phones that share one account. Each "device" has its own database file and
// its own database key; both open the same master key, as two logins of one account would.
// ---------------------------------------------------------------------------------------------

pub struct Device {
    pub db: PathBuf,
    pub key_hex: String,
    pub token: String,
    pub account_id: String,
}

#[derive(Default, Debug, PartialEq)]
pub struct Report {
    pub uploaded: usize,
    pub downloaded: usize,
    pub deleted_remote: usize,
    pub deleted_local: usize,
    pub kept_local: usize,
    pub refused: usize,
}

impl Device {
    pub fn new(p: &Phone, tag: &str, key_byte: u8, token: &str, account_id: &str) -> Self {
        let db = p.dir.join(format!("device-{tag}.db"));
        Device {
            db,
            key_hex: format!("{key_byte:02x}").repeat(32),
            token: token.into(),
            account_id: account_id.into(),
        }
    }

    pub fn store(&self) -> Store {
        let key = waypoint_core::crypto::SecretKey::from_bytes(
            [u8::from_str_radix(&self.key_hex[..2], 16).unwrap(); 32],
        );
        Store::open(&self.db, key).unwrap()
    }

    pub fn args(&self, extra: Value) -> Value {
        let mut v = json!({"db": self.db.to_str().unwrap(), "key_hex": self.key_hex});
        for (k, x) in extra.as_object().unwrap() {
            v[k] = x.clone();
        }
        v
    }

    pub fn add_activity(&self, name: &str, minutes: i64) -> String {
        let (act, meta) = waypoint_core::edit::manual_activity(
            name,
            Sport::Run,
            1_700_000_000_000,
            minutes * 60,
            Some(minutes as f64 * 100.0),
            "",
        )
        .unwrap();
        self.store()
            .insert_with_meta(&act, &meta)
            .unwrap()
            .to_string()
    }

    pub fn names(&self) -> Vec<String> {
        let mut n: Vec<String> = self
            .store()
            .load_all()
            .unwrap()
            .into_iter()
            .map(|(_, a)| a.name)
            .collect();
        n.sort();
        n
    }

    /// Does what the app's sync does, step for step.
    pub async fn sync(&self, p: &Phone) -> Result<Report, String> {
        let mut r = Report::default();
        let begin = p.core(
            "sync_begin",
            self.args(json!({"account_id": self.account_id})),
        )?;
        let mut cursor = begin["cursor"].as_i64().unwrap();
        for round in 0..2 {
            cursor = self.pull(p, cursor, &mut r).await?;
            let pending = p.core("sync_pending", self.args(json!({})))?;
            let mut conflicts = 0;
            for u in pending["uploads"].as_array().unwrap() {
                let packed = p.core(
                    "sync_pack",
                    self.args(
                        json!({"kind": u["kind"], "id": u["id"], "account_id": self.account_id}),
                    ),
                )?;
                let (s, body) = p
                    .http(
                        Method::PUT,
                        &format!("/v1/blobs/{}", u["id"].as_str().unwrap()),
                        json!({"kind": u["kind"], "wrapped_key": packed["wrapped_key"], "data": packed["data"], "base_seq": u["base_seq"]}),
                        Some(&self.token),
                    )
                    .await;
                match s {
                    StatusCode::OK => {
                        p.core("sync_uploaded", self.args(json!({"kind": u["kind"], "id": u["id"], "seq": body["seq"], "hash": packed["hash"], "counter": packed["counter"]})))?;
                        r.uploaded += 1;
                    }
                    StatusCode::CONFLICT => {
                        conflicts += 1;
                        self.settle(p, u, &body, &mut r).await?;
                    }
                    // Said no on another phone: as the app does (`_healthRefused`).
                    StatusCode::FORBIDDEN if body["error"] == "health backup is off" => {
                        p.core(
                            "sync_forget_health",
                            self.args(json!({"account_id": self.account_id})),
                        )?;
                    }
                    other => return Err(format!("upload {other} {body}")),
                }
            }
            for d in pending["deletes"].as_array().unwrap() {
                let tomb = p.core(
                    "sync_tombstone",
                    self.args(
                        json!({"kind": d["kind"], "id": d["id"], "account_id": self.account_id}),
                    ),
                )?;
                let (s, dbody) = p
                    .http(
                        Method::DELETE,
                        &format!("/v1/blobs/{}", d["id"].as_str().unwrap()),
                        json!({"kind": d["kind"], "tombstone": tomb["tombstone"]}),
                        Some(&self.token),
                    )
                    .await;
                if s == StatusCode::OK || s == StatusCode::NOT_FOUND {
                    p.core(
                        "sync_deleted",
                        self.args(
                            json!({"kind": d["kind"], "id": d["id"], "counter": tomb["counter"]}),
                        ),
                    )?;
                    r.deleted_remote += 1;
                } else if s == StatusCode::CONFLICT {
                    conflicts += 1;
                    self.settle(p, d, &dbody, &mut r).await?;
                } else {
                    return Err(format!("delete {s}"));
                }
            }
            if conflicts == 0 {
                break;
            }
            assert_eq!(round, 0, "a conflict that survives a second round");
        }
        // Catch the cursor up past our own uploads.
        self.pull(p, cursor, &mut r).await?;
        Ok(r)
    }

    /// After a clash, as the app does (`_settleClash`): the server's version is fetched and the
    /// core decides on it now, since the listing may never show it again. The counter the
    /// server says it holds is noted first.
    async fn settle(
        &self,
        p: &Phone,
        item: &Value,
        clash: &Value,
        r: &mut Report,
    ) -> Result<(), String> {
        let id = item["id"].as_str().unwrap();
        if clash["counter"].is_i64() {
            p.core(
                "sync_clash",
                self.args(json!({"kind": item["kind"], "id": id, "counter": clash["counter"]})),
            )?;
        }
        let (s, blob) = p
            .http(
                Method::GET,
                &format!("/v1/blobs/{id}"),
                Value::Null,
                Some(&self.token),
            )
            .await;
        if s != StatusCode::OK {
            return Ok(());
        }
        let d = p.core(
            "sync_decide",
            self.args(json!({"kind": blob["kind"], "id": id, "seq": blob["seq"], "deleted": false,
                             "counter": blob["counter"], "tombstone": null, "account_id": self.account_id})),
        )?;
        if d["action"] == "download" {
            p.core("sync_apply", self.args(json!({"kind": blob["kind"], "id": id, "seq": blob["seq"], "wrapped_key": blob["wrapped_key"], "data": blob["data"], "account_id": self.account_id})))?;
            r.downloaded += 1;
        }
        Ok(())
    }

    pub async fn pull(&self, p: &Phone, mut cursor: i64, r: &mut Report) -> Result<i64, String> {
        loop {
            let (s, list) = p
                .http(
                    Method::GET,
                    &format!("/v1/blobs?since={cursor}"),
                    Value::Null,
                    Some(&self.token),
                )
                .await;
            assert_eq!(s, StatusCode::OK);
            // As the app does: a changed count of "no"s forgets what was sent, before deciding.
            if let Some(cycle) = list["health_cycle"].as_i64() {
                p.core(
                    "sync_health_cycle",
                    self.args(json!({"account_id": self.account_id, "cycle": cycle})),
                )?;
            }
            for item in list["items"].as_array().unwrap() {
                let d = p.core(
                    "sync_decide",
                    self.args(json!({"kind": item["kind"], "id": item["id"], "seq": item["seq"], "deleted": item["deleted"],
                                     "counter": item["counter"], "tombstone": item["tombstone"], "account_id": self.account_id})),
                )?;
                match d["action"].as_str().unwrap() {
                    "download" => {
                        let (s, blob) = p
                            .http(
                                Method::GET,
                                &format!("/v1/blobs/{}", item["id"].as_str().unwrap()),
                                Value::Null,
                                Some(&self.token),
                            )
                            .await;
                        if s == StatusCode::OK {
                            p.core("sync_apply", self.args(json!({"kind": blob["kind"], "id": item["id"], "seq": blob["seq"], "wrapped_key": blob["wrapped_key"], "data": blob["data"], "account_id": self.account_id})))?;
                            r.downloaded += 1;
                        }
                    }
                    "delete_local" => r.deleted_local += 1,
                    "keep_local" => r.kept_local += 1,
                    "refused" => r.refused += 1,
                    _ => {}
                }
            }
            cursor = list["next"].as_i64().unwrap();
            p.core("sync_set_cursor", self.args(json!({"cursor": cursor})))?;
            if !list["more"].as_bool().unwrap() {
                return Ok(cursor);
            }
        }
    }
}

/// An account with two devices that have each opened its master key.
pub async fn two_devices(tag: &str) -> (Phone, Device, Device) {
    let p = Phone::new(tag);
    p.sign_up("runner", "pw").await;
    let (token, id) = p.log_in("runner", "pw").await.unwrap();
    // The identity keys sign every version (plan-d2.md, D2.1); the server checks with the
    // published ones.
    let made = p
        .core(
            "account_identity_create",
            json!({"account_id": id, "username": "runner"}),
        )
        .unwrap();
    let body = json!({"public": made["public"], "claim": made["claim"], "sealed": made["sealed"]});
    assert_eq!(
        p.http(Method::PUT, "/v1/me/identity", body, Some(&token))
            .await
            .0,
        StatusCode::CREATED
    );
    let a = Device::new(&p, "a", 1, &token, &id);
    let b = Device::new(&p, "b", 2, &token, &id);
    (p, a, b)
}
