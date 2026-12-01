//! A second person for testing clubs between two accounts on a real server: the same Rust bridge
//! the phones use does all the locking, opening and signing; only the screens are missing.
//!
//! cargo run -p waypoint-ffi --example person_b -- <server> <username> <password> <club name>
//!
//! It signs up (or logs in), publishes its identity keys, waits to be invited to the named
//! club, joins, waits for the club key, then opens the club's posts and events (checking every
//! signature), answers Going, shares an activity, cheers and comments on the first post, joins
//! the first open challenge and publishes a time on the first segment it finds near Mount
//! Rainier. Each step prints one line.

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde_json::{json, Value};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use waypoint_ffi::api::dispatch;

struct B {
    http: reqwest::Client,
    base: String,
    token: Option<String>,
}

fn core(method: &str, args: Value) -> Result<Value, String> {
    let reply: Value = serde_json::from_str(&dispatch(method, &args.to_string())).unwrap();
    match reply.get("err") {
        Some(e) => Err(e.as_str().unwrap_or("?").to_string()),
        None => Ok(reply["ok"].clone()),
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

fn new_id() -> String {
    // 32 hex characters, unique within and across test runs.
    static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let k = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed) as u128;
    let n = (now_ms() as u128) << 40 | (std::process::id() as u128) << 8 | k;
    format!("{:032x}", n ^ 0x5a5a_5a5a_5a5a_5a5a_5a5a_5a5a_5a5a_5a5a)
}

impl B {
    async fn call(&self, method: reqwest::Method, path: &str, body: Value) -> (u16, Value) {
        let mut r = self.http.request(method, format!("{}{path}", self.base));
        if let Some(t) = &self.token {
            r = r.bearer_auth(t);
        }
        if !body.is_null() {
            r = r.json(&body);
        }
        let resp = r.send().await.expect("server reachable");
        let s = resp.status().as_u16();
        let v = resp.json::<Value>().await.unwrap_or(Value::Null);
        (s, v)
    }
    async fn get(&self, path: &str) -> (u16, Value) {
        self.call(reqwest::Method::GET, path, Value::Null).await
    }
}

async fn wait<F, Fut>(what: &str, mut check: F) -> Value
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Option<Value>>,
{
    println!("waiting: {what}");
    for _ in 0..600 {
        if let Some(v) = check().await {
            return v;
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
    }
    panic!("gave up waiting: {what}");
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (base, user, pw, club_name) = (&args[1], &args[2], &args[3], &args[4]);
    let mut b = B {
        http: reqwest::Client::new(),
        base: base.trim_end_matches('/').into(),
        token: None,
    };
    use reqwest::Method as M;

    // ---- account ----
    let reg = core("account_register_begin", json!({"password": pw})).unwrap();
    let (s, r) = b
        .call(
            M::POST,
            "/v1/auth/register/start",
            json!({"username": user, "message": reg["message"]}),
        )
        .await;
    if s == 200 {
        let f = core(
            "account_register_finish",
            json!({"flow": reg["flow"], "username": user, "message": r["message"]}),
        )
        .unwrap();
        let (s, _) = b
            .call(
                M::POST,
                "/v1/auth/register/finish",
                json!({"username": user, "message": f["message"]}),
            )
            .await;
        println!("signed up @{user}: {s}");
    } else {
        println!("@{user} exists ({s}); logging in");
    }
    let l = core("account_login_begin", json!({"password": pw})).unwrap();
    let (_, r) = b
        .call(
            M::POST,
            "/v1/auth/login/start",
            json!({"username": user, "message": l["message"]}),
        )
        .await;
    let f = core(
        "account_login_finish",
        json!({"flow": l["flow"], "username": user, "message": r["message"]}),
    )
    .unwrap();
    let (s, done) = b
        .call(
            M::POST,
            "/v1/auth/login/finish",
            json!({"login_id": r["login_id"], "message": f["message"]}),
        )
        .await;
    assert_eq!(s, 200, "login");
    b.token = Some(done["session_token"].as_str().unwrap().into());
    let me = done["account_id"].as_str().unwrap().to_string();
    let (s, stored) = b.get("/v1/me/key-bundle").await;
    let bundle = (s == 200).then(|| stored["bundle"].clone());
    let u = core(
        "account_unlock",
        json!({"flow": l["flow"], "account_id": me, "bundle": bundle}),
    )
    .unwrap();
    if !u["bundle"].is_null() {
        b.call(M::PUT, "/v1/me/key-bundle", json!({"bundle": u["bundle"]}))
            .await;
    }
    let (s, mine) = b.get("/v1/me/identity").await;
    if s == 200 && mine["sealed"].is_string() {
        core(
            "account_identity_open",
            json!({"account_id": me, "sealed": mine["sealed"], "public": mine["public"]}),
        )
        .unwrap();
        println!("identity keys opened");
    } else {
        let id = core(
            "account_identity_create",
            json!({"account_id": me, "username": user}),
        )
        .unwrap();
        let (s, _) = b
            .call(
                M::PUT,
                "/v1/me/identity",
                json!({"public": id["public"], "claim": id["claim"], "sealed": id["sealed"]}),
            )
            .await;
        println!("identity keys published: {s}");
    }

    // ---- invitation ----
    let club = wait("an invitation to the club", || async {
        let (_, l) = b.get("/v1/clubs").await;
        l["clubs"]
            .as_array()?
            .iter()
            .find(|c| c["name"] == club_name.as_str())
            .cloned()
    })
    .await;
    let cid = club["id"].as_str().unwrap().to_string();
    let (s, j) = b
        .call(M::POST, &format!("/v1/clubs/{cid}/join"), Value::Null)
        .await;
    println!("joined {club_name}: {s} {}", j["status"]);

    // ---- the club key, sealed to us by an admin ----
    let scope = format!("club/{cid}");
    let env = wait("the club key from an admin", || async {
        let (_, k) = b.get(&format!("/v1/clubs/{cid}/keys")).await;
        k["keys"]
            .as_array()?
            .iter()
            .max_by_key(|e| e["epoch"].as_i64())
            .cloned()
    })
    .await;
    let epoch = env["epoch"].as_i64().unwrap();
    let sealer = env["sealed_by"].as_str().unwrap().to_string();
    let (_, their) = b.get(&format!("/v1/people/{sealer}/identity")).await;
    core("account_group_open", json!({
        "scope": scope, "epoch": epoch, "account_id": me,
        "sender_account_id": env["sealed_by_account_id"], "sender_public": their["public"], "envelope": env["envelope"],
    }))
    .unwrap();
    println!(
        "opened the club key (epoch {epoch}), sealed by @{sealer} and checked against their keys"
    );

    // With "events" as a fifth argument: answer the club's events and stop.
    if args.get(5).map(String::as_str) == Some("events") {
        let ev = wait("an event in the club", || async {
            let (_, e) = b.get(&format!("/v1/clubs/{cid}/events")).await;
            let list = e["events"].as_array()?.clone();
            (!list.is_empty()).then_some(Value::Array(list))
        })
        .await;
        for e in ev.as_array().unwrap() {
            let opened = core(
                "account_content_open",
                json!({"scope": scope, "epoch": e["epoch"], "item": e["id"], "sealed": e["body"]}),
            )
            .unwrap();
            let j: Value =
                serde_json::from_slice(&B64.decode(opened["body"].as_str().unwrap()).unwrap())
                    .unwrap();
            let (s, _) = b
                .call(
                    M::PUT,
                    &format!("/v1/events/{}/rsvp", e["id"].as_str().unwrap()),
                    json!({"status": "going"}),
                )
                .await;
            println!(
                "event \"{}\" at {}: opened with the club key, answered Going ({s})",
                j["title"].as_str().unwrap_or("?"),
                j["place"].as_str().unwrap_or("?")
            );
        }
        println!("done");
        return;
    }

    // ---- posts: check each signature, then open it ----
    let posts = wait("a post in the club", || async {
        let (_, p) = b.get(&format!("/v1/clubs/{cid}/posts")).await;
        let list = p["posts"].as_array()?.clone();
        (!list.is_empty()).then_some(Value::Array(list))
    })
    .await;
    let mut first: Option<Value> = None;
    for p in posts.as_array().unwrap() {
        let (_, keys) = b
            .get(&format!(
                "/v1/people/{}/identity",
                p["owner"].as_str().unwrap()
            ))
            .await;
        let ok = core("account_verify", json!({
            "kind": "post", "public": keys["public"], "id": p["id"], "post_kind": p["kind"],
            "audience": p["audience"], "epoch": p["epoch"], "body": p["body"], "signature": p["signature"],
        }))
        .unwrap()["ok"]
            .as_bool()
            .unwrap();
        let opened = core(
            "account_content_open",
            json!({"scope": scope, "epoch": p["epoch"], "item": p["id"], "sealed": p["body"]}),
        )
        .unwrap();
        let a: Value =
            serde_json::from_slice(&B64.decode(opened["body"].as_str().unwrap()).unwrap()).unwrap();
        println!(
            "post by @{}: \"{}\" {} m, signature {}",
            p["owner"].as_str().unwrap(),
            a["name"].as_str().unwrap_or("?"),
            a["distance_m"],
            if ok { "checks out" } else { "WRONG" }
        );
        first.get_or_insert(p.clone());
    }
    let first = first.unwrap();
    let pid = first["id"].as_str().unwrap();

    // ---- cheer and a comment locked with the club key ----
    let (s, _) = b
        .call(M::POST, &format!("/v1/posts/{pid}/cheer"), Value::Null)
        .await;
    println!("cheered: {s}");
    let cid2 = new_id();
    let text = B64.encode(json!({"v": 1, "text": "Nice run! See you Saturday."}).to_string());
    let body = core(
        "account_content_seal",
        json!({"scope": scope, "epoch": first["epoch"], "item": cid2, "body": text}),
    )
    .unwrap()["sealed"]
        .clone();
    let sig = core("account_sign", json!({"kind": "comment", "id": cid2, "post_id": pid, "epoch": first["epoch"], "body": body})).unwrap()["signature"].clone();
    let (s, _) = b
        .call(
            M::PUT,
            &format!("/v1/posts/{pid}/comments/{cid2}"),
            json!({"epoch": first["epoch"], "body": body, "signature": sig}),
        )
        .await;
    println!("commented (locked): {s}");

    // ---- events ----
    let (_, ev) = b.get(&format!("/v1/clubs/{cid}/events")).await;
    for e in ev["events"].as_array().cloned().unwrap_or_default() {
        let opened = core(
            "account_content_open",
            json!({"scope": scope, "epoch": e["epoch"], "item": e["id"], "sealed": e["body"]}),
        )
        .unwrap();
        let j: Value =
            serde_json::from_slice(&B64.decode(opened["body"].as_str().unwrap()).unwrap()).unwrap();
        let (s, _) = b
            .call(
                M::PUT,
                &format!("/v1/events/{}/rsvp", e["id"].as_str().unwrap()),
                json!({"status": "going"}),
            )
            .await;
        println!(
            "event \"{}\" at {}: answered Going ({s})",
            j["title"].as_str().unwrap_or("?"),
            j["place"].as_str().unwrap_or("?")
        );
    }

    // ---- share an activity with the club ----
    let post = new_id();
    let act = json!({
        "v": 1, "name": "Ridge loop", "sport": "run", "start_ms": now_ms() - 3_600_000,
        "distance_m": 8200.0, "moving_s": 2760.0, "elapsed_s": 2900.0, "ascent_m": 140.0,
        "avg_hr": null, "max_hr": null, "efforts": 0, "manual": false, "route_hidden": false, "track": [],
    });
    let body = core(
        "account_content_seal",
        json!({"scope": scope, "epoch": epoch, "item": post, "body": B64.encode(act.to_string())}),
    )
    .unwrap()["sealed"]
        .clone();
    let audience = format!("club:{cid}");
    let sig = core("account_sign", json!({"kind": "post", "id": post, "post_kind": "activity", "audience": audience, "epoch": epoch, "body": body})).unwrap()["signature"].clone();
    let (s, _) = b
        .call(M::PUT, &format!("/v1/posts/{post}"), json!({"kind": "activity", "audience": audience, "epoch": epoch, "body": body, "signature": sig}))
        .await;
    println!("shared \"Ridge loop\" with the club (locked): {s}");

    // ---- a challenge ----
    let (_, ch) = b.get("/v1/challenges").await;
    if let Some(c) = ch["challenges"]
        .as_array()
        .and_then(|l| l.iter().find(|c| c["joined"] == false).cloned())
    {
        let id = c["id"].as_str().unwrap();
        let (value, at) = (8200_i64, now_ms());
        let sig = core(
            "account_sign",
            json!({"kind": "entry", "challenge_id": id, "value": value, "updated_ms": at}),
        )
        .unwrap()["signature"]
            .clone();
        let (s, _) = b
            .call(
                M::PUT,
                &format!("/v1/challenges/{id}/entry"),
                json!({"display_name": user, "value": value, "updated_ms": at, "signature": sig}),
            )
            .await;
        println!(
            "joined challenge \"{}\" with {value} (signed): {s}",
            c["title"].as_str().unwrap_or("?")
        );
    }

    // ---- a segment time ----
    let seg = wait("a segment near Mount Rainier", || async {
        let (_, l) = b.get("/v1/segments?bbox=46.5,-122.2,47.3,-121.2").await;
        l["segments"].as_array()?.first().cloned()
    })
    .await;
    let sid = seg["id"].as_str().unwrap();
    let effort = new_id();
    // A believable run pace: 5 minutes a kilometre.
    let ms = (seg["distance_m"].as_f64().unwrap() * 300.0) as i64;
    let day = "2026-11-04";
    let sig = core(
        "account_sign",
        json!({"kind": "effort", "id": effort, "segment_id": sid, "elapsed_ms": ms, "day": day}),
    )
    .unwrap()["signature"]
        .clone();
    let (s, _) = b
        .call(
            M::PUT,
            &format!("/v1/segments/{sid}/efforts/{effort}"),
            json!({"elapsed_ms": ms, "day": day, "display_name": user, "signature": sig}),
        )
        .await;
    println!(
        "published a time on \"{}\": {} s ({s})",
        seg["name"].as_str().unwrap_or("?"),
        ms / 1000
    );
    println!("done");
}
