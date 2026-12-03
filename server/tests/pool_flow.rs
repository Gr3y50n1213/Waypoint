//! Storage nodes against a core over real connections (ADR 0035's test list): a server that is
//! lost comes back from its nodes with only the backup key, also after a try that was stopped and
//! past a copy that is no backup; a changed part is caught and placed again; old copies leave the
//! nodes; a node the core forgot joins again; the recovery identity can only ask for parts back;
//! forged, replayed and foreign requests are refused.

mod common;
use axum::http::{Method, StatusCode};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use common::*;
use serde_json::json;
use std::path::{Path, PathBuf};
use std::time::Duration;
use waypoint_core::crypto::SecretKey;
use waypoint_core::identity::{fingerprint_hex, Identity};
use waypoint_server::pool::node::{Node, Settings};
use waypoint_server::pool::{part, recover, store, wire, work};

const BLOB: &str = "0123456789abcdef0123456789abcdef";
const OTHER: &str = "fedcba9876543210fedcba9876543210";
const DAY_MS: u64 = 24 * 3_600_000;

struct Core {
    s: Server,
    url: String,
    key: String,
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64
}

async fn core(tag: &str, pool: bool) -> Core {
    let key = waypoint_server::offsite::new_key().unwrap();
    let with = key.clone();
    let s = Server::with(tag, move |mut c| {
        c.pool = pool;
        c.offsite_key = Some(with);
        c
    });
    let url = serve(s.app.clone()).await;
    Core { s, url, key }
}

/// Serves an app on this computer only, on a port of its own.
async fn serve(app: axum::Router) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
        )
        .await
        .unwrap()
    });
    url
}

fn folder(c: &Core, name: &str) -> PathBuf {
    c.s.dir.join("nodes").join(name)
}

fn node_at(c: &Core, url: &str, name: &str) -> Node {
    Node::open(Settings::new(url, folder(c, name), store::MIN_OFFERED, name).unwrap()).unwrap()
}

fn node(c: &Core, name: &str) -> Node {
    node_at(c, &c.url, name)
}

fn id_bytes(hex: &str) -> Vec<u8> {
    (0..32)
        .map(|i| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).unwrap())
        .collect()
}

/// Joins, gets approved, and reports in once.
async fn ready(c: &Core, name: &str) -> Node {
    let mut n = node(c, name);
    assert_eq!(
        n.step().await.unwrap(),
        300,
        "waits for the owner to decide"
    );
    let id = id_bytes(&n.id_hex());
    c.s.state
        .with_db(|db| assert!(store::approve(db, &id, None, now() as i64).unwrap()));
    n.step().await.unwrap();
    n
}

fn count(c: &Core, sql: &str) -> i64 {
    c.s.state
        .with_db(|db| db.conn().query_row(sql, [], |r| r.get(0)).unwrap())
}

fn held(c: &Core) -> i64 {
    count(c, "SELECT COUNT(*) FROM pool_copies WHERE state = 'held'")
}

fn key_bytes(c: &Core) -> [u8; 32] {
    let bytes: Vec<u8> = (0..32)
        .map(|i| u8::from_str_radix(&c.key[2 * i..2 * i + 2], 16).unwrap())
        .collect();
    bytes.try_into().unwrap()
}

fn plan(c: &Core) -> usize {
    let id = work::key_id(&key_bytes(c));
    c.s.state
        .with_db(|db| work::plan(db, &c.s.dir, &id, now() as i64, true).unwrap())
}

/// Makes a copy dated `days_ago` days back. Returns its name and how many parts it has.
fn make_copy(c: &Core, days_ago: u64) -> (String, i64) {
    let name = work::make_copy(&c.s.state, now() - days_ago * DAY_MS)
        .unwrap()
        .unwrap();
    let parts = c.s.state.with_db(|db| {
        store::backups(db)
            .unwrap()
            .into_iter()
            .find(|b| b.name == name)
            .unwrap()
            .parts
    });
    (name, i64::from(parts))
}

fn pieces(c: &Core, name: &str) -> Vec<PathBuf> {
    std::fs::read_dir(folder(c, name).join("pieces"))
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect()
}

async fn put_blob(c: &Core, p: &Person, id: &str, bytes: &[u8]) {
    let (st, r) = c
        .s
        .put(
            p,
            &format!("/v1/blobs/{id}"),
            json!({"kind": "activity", "wrapped_key": B64.encode(b"key"), "data": B64.encode(bytes), "base_seq": 0}),
        )
        .await;
    assert_eq!(st, StatusCode::OK, "{r}");
}

/// Three steps: take the store orders, then the checks, then nothing left.
async fn work_through(n: &mut Node) {
    for _ in 0..3 {
        n.step().await.unwrap();
    }
}

/// Which part of its copy a piece on a node is.
fn part_of(piece: &Path) -> u32 {
    let bytes = std::fs::read(piece).unwrap();
    part::read_label(&bytes).unwrap().0.part
}

/// A recovery into `out`, running, and where it listens.
async fn recovering(
    key: &str,
    out: &Path,
) -> (tokio::task::JoinHandle<Result<String, String>>, String) {
    let recovery = recover::Recovery::new(key, out).unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let running = tokio::spawn(recover::run(recovery, listener, Duration::ZERO));
    (running, url)
}

/// More turns than a recovery that can finish ever needs, even in an unoptimised build.
const PLENTY: usize = 200;

/// The nodes take their turns until the recovery is done or `turns` have gone by.
async fn turns(
    nodes: &mut [Node],
    running: &tokio::task::JoinHandle<Result<String, String>>,
    turns: usize,
) {
    for _ in 0..turns {
        for n in nodes.iter_mut() {
            // Once the copy is whole the recovery server stops answering.
            let _ = n.step().await;
        }
        if running.is_finished() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(300)).await;
    }
}

/// A server with two blobs of `len` bytes, copied once and held by the nodes called `names`.
async fn placed(tag: &str, len: usize, names: &[&str]) -> (Core, String, i64) {
    let c = core(tag, true).await;
    let pat = c.s.person("pat").await;
    put_blob(&c, &pat, BLOB, &varied(len, 1)).await;
    put_blob(&c, &pat, OTHER, &varied(len, 2)).await;
    let mut nodes = Vec::new();
    for name in names {
        nodes.push(ready(&c, name).await);
    }
    let (copy, parts) = make_copy(&c, 0);
    plan(&c);
    for n in &mut nodes {
        work_through(n).await;
    }
    assert_eq!(held(&c), names.len() as i64 * parts);
    (c, copy, parts)
}

fn varied(len: usize, seed: u32) -> Vec<u8> {
    let mut x = seed;
    (0..len)
        .map(|_| {
            x = x.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (x >> 16) as u8
        })
        .collect()
}

#[tokio::test]
async fn a_server_that_is_lost_comes_back_from_its_storage_nodes_with_only_the_backup_key() {
    let c = core("flow-recover", true).await;
    let pat = c.s.person("pat").await;
    let first = varied(5 << 20, 1);
    let second = varied(5 << 20, 2);
    put_blob(&c, &pat, BLOB, &first).await;
    put_blob(&c, &pat, OTHER, &second).await;

    let names = ["n1", "n2", "n3"];
    let mut nodes = Vec::new();
    for name in names {
        nodes.push(ready(&c, name).await);
    }
    let (copy, parts) = make_copy(&c, 0);
    assert!(parts >= 2, "big enough to be cut up: {parts}");
    assert_eq!(plan(&c) as i64, 3 * parts);
    assert_eq!(plan(&c), 0, "nothing more to place");
    for n in &mut nodes {
        work_through(n).await;
    }
    assert_eq!(held(&c), 3 * parts, "every part passed its first check");
    let id = work::key_id(&key_bytes(&c));
    let health = c.s.state.with_db(|db| work::health(db, Some(&id)).unwrap());
    assert_eq!(health.complete, 1);
    assert!(health.newest_complete.is_some());
    for name in names {
        for piece in pieces(&c, name) {
            let bytes = std::fs::read(piece).unwrap();
            assert!(!bytes.windows(64).any(|w| w == &first[..64]), "locked");
        }
    }

    // The server is gone. One node is gone too, and another has a damaged part.
    drop(nodes);
    std::fs::remove_dir_all(folder(&c, "n1")).unwrap();
    let damaged = pieces(&c, "n2").remove(0);
    let mut bytes = std::fs::read(&damaged).unwrap();
    let last = bytes.len() - 1;
    bytes[last] ^= 1;
    std::fs::write(&damaged, bytes).unwrap();

    // A new computer with only the backup key.
    let out = c.s.dir.join("recovered");
    let (running, url) = recovering(&c.key, &out).await;
    let mut nodes = [node_at(&c, &url, "n2"), node_at(&c, &url, "n3")];
    turns(&mut nodes, &running, PLENTY).await;
    assert_eq!(running.await.unwrap().unwrap(), copy);
    assert!(!out.join(".parts").exists());
    assert_eq!(
        pieces(&c, "n3").len() as i64,
        parts,
        "the node kept them all"
    );

    // Restored, the same person signs in and reads what they backed up.
    let restored = c.s.dir.join("restored");
    let config = waypoint_server::Config::for_tests(restored.clone());
    waypoint_server::ops::restore(&config, &out).unwrap();
    // The database and the secrets are readable by their owner only.
    #[cfg(unix)]
    for folder in [&out, &restored] {
        use std::os::unix::fs::PermissionsExt;
        for e in std::fs::read_dir(folder).unwrap() {
            let e = e.unwrap();
            if e.path().is_file() && e.file_name() != "pool-recovery" {
                let mode = e.metadata().unwrap().permissions().mode();
                assert_eq!(mode & 0o077, 0, "{:?}", e.file_name());
            }
        }
    }
    let back = Server::with("flow-recovered", move |mut c| {
        c.data_dir = restored;
        c
    });
    let (token, id) = back.login("pat").await;
    assert_eq!(id, pat.id);
    for (blob, bytes) in [(BLOB, &first), (OTHER, &second)] {
        let (st, r) = back
            .call(
                Method::GET,
                &format!("/v1/blobs/{blob}"),
                None,
                Some(&token),
            )
            .await;
        assert_eq!(st, StatusCode::OK, "{r}");
        assert_eq!(&B64.decode(r["data"].as_str().unwrap()).unwrap(), bytes);
    }
}

#[tokio::test]
async fn a_recovery_that_was_stopped_goes_on_where_it_was() {
    let (c, copy, parts) = placed("flow-again", 5 << 20, &["n1", "n2"]).await;
    assert!(parts >= 2);
    // The first node has lost one part, so one try with it alone cannot finish.
    let gone = pieces(&c, "n1").remove(0);
    let missing = part_of(&gone);
    std::fs::remove_file(gone).unwrap();
    let out = c.s.dir.join("recovered");
    let (running, url) = recovering(&c.key, &out).await;
    turns(&mut [node_at(&c, &url, "n1")], &running, 5).await;
    assert!(!running.is_finished());
    running.abort();
    let _ = running.await;

    // The second node now has only the part that was missing: the rest must be remembered.
    for piece in pieces(&c, "n2") {
        if part_of(&piece) != missing {
            std::fs::remove_file(piece).unwrap();
        }
    }
    let (running, url) = recovering(&c.key, &out).await;
    turns(&mut [node_at(&c, &url, "n2")], &running, PLENTY).await;
    assert!(running.is_finished(), "the parts from the first try count");
    assert_eq!(running.await.unwrap().unwrap(), copy);
    waypoint_server::ops::verify_backup(&out).unwrap();
}

#[tokio::test]
async fn a_newer_copy_that_is_no_backup_is_passed_over() {
    let (c, copy, _) = placed("flow-fallback", 1000, &["only"]).await;
    // Two more "copies" that open with the key but hold no backup: one just made, one dated far
    // ahead.
    let key = SecretKey::from_bytes(key_bytes(&c));
    for (made, id) in [(now() + 1000, "ab"), (now() + 400 * DAY_MS, "cd")] {
        let label = part::Label {
            name: part::copy_name(made as i64).unwrap(),
            part: 0,
            parts: 1,
        };
        let junk = part::lock(&key, &label, b"not a backup at all").unwrap();
        let at = folder(&c, "only").join("pieces").join(id.repeat(32));
        std::fs::write(at, junk).unwrap();
    }
    let out = c.s.dir.join("recovered");
    let (running, url) = recovering(&c.key, &out).await;
    turns(&mut [node_at(&c, &url, "only")], &running, PLENTY).await;
    assert!(running.is_finished(), "it goes on to the copy that works");
    assert_eq!(running.await.unwrap().unwrap(), copy);
    waypoint_server::ops::verify_backup(&out).unwrap();
    assert!(!out.join(".opening").exists());
}

#[tokio::test]
async fn a_node_the_core_has_forgotten_joins_again() {
    let c = core("flow-forgotten", true).await;
    c.s.person("pat").await;
    let mut n = ready(&c, "only").await;
    // As after restoring a backup made before this node joined.
    c.s.state.with_db(|db| {
        db.conn().execute("DELETE FROM pool_nodes", []).unwrap();
    });
    assert!(n.step().await.is_err());
    assert_eq!(n.step().await.unwrap(), 300, "waiting to be approved again");
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_nodes"), 1);
}

#[tokio::test]
async fn a_changed_part_is_placed_again_and_old_copies_leave_the_nodes() {
    let c = core("flow-repair", true).await;
    c.s.person("pat").await;
    let mut n = ready(&c, "only").await;
    let (_, parts) = make_copy(&c, 3);
    assert_eq!(parts, 1);
    assert_eq!(plan(&c), 1);
    work_through(&mut n).await;
    assert_eq!(held(&c), 1);

    // Its part is changed on disk: the next check catches it, and it is placed again.
    let path = pieces(&c, "only").remove(0);
    let mut broken = std::fs::read(&path).unwrap();
    for b in broken.iter_mut().step_by(100) {
        *b ^= 1;
    }
    std::fs::write(&path, broken).unwrap();
    c.s.state.with_db(|db| {
        db.conn()
            .execute("UPDATE pool_copies SET checked_ms = 0", [])
            .unwrap()
    });
    n.step().await.unwrap();
    assert_eq!(held(&c), 0, "the changed part no longer counts");
    assert_eq!(plan(&c), 1);
    work_through(&mut n).await;
    assert_eq!(held(&c), 1);
    assert!(!path.exists(), "the broken piece was ordered away");

    // Three more days of copies: only the newest three stay, on the core and on the node.
    for days_ago in (0..3).rev() {
        make_copy(&c, days_ago);
        plan(&c);
        work_through(&mut n).await;
    }
    assert_eq!(pieces(&c, "only").len(), 4);
    plan(&c);
    n.step().await.unwrap();
    assert_eq!(pieces(&c, "only").len(), 3);
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_backups"), 3);
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_drops"), 0);
    assert_eq!(
        std::fs::read_dir(c.s.dir.join(work::DIR)).unwrap().count(),
        3,
        "the old copy's files are gone from the core too"
    );
}

#[tokio::test]
async fn a_silent_node_is_replaced_and_catches_up_on_drops_when_it_returns() {
    let c = core("flow-silent", true).await;
    c.s.person("pat").await;
    let mut nodes = Vec::new();
    for name in ["a", "b", "c"] {
        nodes.push(ready(&c, name).await);
    }
    make_copy(&c, 0);
    assert_eq!(plan(&c), 3);
    for n in &mut nodes {
        work_through(n).await;
    }
    assert_eq!(held(&c), 3);

    // Node c has not been heard from for over a week.
    let away = id_bytes(&nodes[2].id_hex());
    c.s.state.with_db(|db| {
        db.conn()
            .execute(
                "UPDATE pool_seen SET seen_ms = 0 WHERE node_id = ?1",
                [&away],
            )
            .unwrap();
        db.conn()
            .execute(
                "UPDATE pool_copies SET placed_ms = 0 WHERE node_id = ?1",
                [&away],
            )
            .unwrap();
    });
    let mut d = ready(&c, "d").await;
    assert_eq!(plan(&c), 1, "its part is placed again on d");
    work_through(&mut d).await;
    assert_eq!(held(&c), 3);

    assert_eq!(pieces(&c, "c").len(), 1);
    nodes[2].step().await.unwrap();
    assert!(pieces(&c, "c").is_empty());
}

/// A node driven request by request.
struct Hand {
    key: Identity,
    id: String,
    core_id: String,
    url: String,
    counter: std::cell::Cell<u64>,
}

async fn identity_at(url: &str) -> String {
    let v: serde_json::Value = reqwest::get(format!("{url}/v1/manifest"))
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let body: serde_json::Value = serde_json::from_str(v["signed_body"].as_str().unwrap()).unwrap();
    body["server_fingerprint"].as_str().unwrap().to_string()
}

impl Hand {
    async fn approved(c: &Core, seed: u8) -> Hand {
        let key = Identity::from_seed(&[seed; 32]);
        let id = fingerprint_hex(&key.public().fingerprint());
        c.s.state.with_db(|db| {
            let name = format!("hand {seed}");
            let at = now() as i64;
            store::ask(db, key.public().as_bytes(), &name, store::MIN_OFFERED, at).unwrap();
            store::approve(db, &id_bytes(&id), None, at).unwrap();
        });
        Hand {
            key,
            id,
            core_id: identity_at(&c.url).await,
            url: c.url.clone(),
            counter: std::cell::Cell::new(100),
        }
    }

    /// One request signed for `core` with `counter`: the status and the body.
    async fn send_as(
        &self,
        method: &str,
        path: &str,
        core: &str,
        counter: u64,
        body: &[u8],
    ) -> (u16, Vec<u8>) {
        let message = wire::request_message(method, path, core, counter, body);
        let signature = B64.encode(self.key.sign(wire::REQUEST_LABEL, &message).unwrap());
        let response = reqwest::Client::new()
            .request(method.parse().unwrap(), format!("{}{path}", self.url))
            .header(wire::NODE_HEADER, &self.id)
            .header(wire::COUNTER_HEADER, counter)
            .header(wire::SIGNATURE_HEADER, signature)
            .body(body.to_vec())
            .send()
            .await
            .unwrap();
        let status = response.status().as_u16();
        (status, response.bytes().await.unwrap().to_vec())
    }

    /// A poll signed for `core` with `counter`: the status.
    async fn poll_as(&self, core: &str, counter: u64) -> u16 {
        self.send_as("POST", "/v1/pool/poll", core, counter, br#"{"free":0}"#)
            .await
            .0
    }

    async fn send(&self, method: &str, path: &str, body: &[u8]) -> (u16, Vec<u8>) {
        self.counter.set(self.counter.get() + 1);
        self.send_as(method, path, &self.core_id, self.counter.get(), body)
            .await
    }

    /// Asks for work: the orders, unsigned parts only.
    async fn orders(&self) -> Vec<wire::Order> {
        let free = format!(r#"{{"free":{}}}"#, store::MIN_OFFERED);
        let (status, body) = self.send("POST", "/v1/pool/poll", free.as_bytes()).await;
        assert_eq!(status, 200);
        let work: wire::Work = serde_json::from_slice(&body).unwrap();
        work.orders
            .iter()
            .map(|o| serde_json::from_str(&o.order).unwrap())
            .collect()
    }
}

#[tokio::test]
async fn forged_replayed_and_foreign_requests_are_refused() {
    let c = core("flow-guard", true).await;
    c.s.person("pat").await;
    let mut honest = ready(&c, "honest").await;
    make_copy(&c, 0);
    assert_eq!(plan(&c), 1);
    let piece: String = c.s.state.with_db(|db| {
        db.conn()
            .query_row("SELECT piece_id FROM pool_copies", [], |r| r.get(0))
            .unwrap()
    });

    // Another approved node, driven by hand.
    let hand = Hand::approved(&c, 9).await;
    let core_id = hand.core_id.clone();
    assert_eq!(hand.poll_as(&core_id, 5).await, 200);
    // Every answer brings the recovery key of the present backup key, signed for this node.
    let (_, body) = hand
        .send_as("POST", "/v1/pool/poll", &core_id, 50, br#"{"free":0}"#)
        .await;
    let offered = serde_json::from_slice::<wire::Work>(&body)
        .unwrap()
        .recovery
        .unwrap();
    let expected = Identity::derived(&key_bytes(&c), wire::RECOVERY_IDENTITY).public();
    assert_eq!(offered.key, B64.encode(expected.as_bytes()));
    assert_eq!(hand.poll_as(&core_id, 50).await, 409, "replayed");
    assert_eq!(hand.poll_as(&core_id, 4).await, 409, "an older counter");
    assert_eq!(
        hand.poll_as(&"0".repeat(64), 51).await,
        401,
        "signed for another core"
    );
    let theirs = format!("/v1/pool/piece/{piece}");
    assert_eq!(
        hand.send_as("GET", &theirs, &hand.core_id, 52, b"").await.0,
        404,
        "another node's piece"
    );
    let dropped: &[u8] = br#"{"pieces":[]}"#;
    assert_eq!(
        hand.send_as("POST", "/v1/pool/dropped", &hand.core_id, 53, dropped)
            .await
            .0,
        204
    );
    let (st, _) =
        c.s.call(
            Method::POST,
            "/v1/pool/poll",
            Some(json!({"free": 1})),
            None,
        )
        .await;
    assert_eq!(st, StatusCode::UNAUTHORIZED, "unsigned");

    // The honest node still gets its part.
    work_through(&mut honest).await;
    assert_eq!(held(&c), 1);

    // With the pool off there is nothing there at all.
    let off = core("flow-off", false).await;
    let mut n = node(&off, "x");
    assert!(n.step().await.is_err());
    assert_eq!(count(&off, "SELECT COUNT(*) FROM pool_nodes"), 0);
}

#[tokio::test]
async fn the_recovery_identity_only_asks_for_parts_and_a_wrong_key_gets_nothing() {
    let c = core("flow-impostor", true).await;
    c.s.person("pat").await;
    let mut n = ready(&c, "only").await;
    make_copy(&c, 0);
    plan(&c);
    work_through(&mut n).await;
    let path = pieces(&c, "only").remove(0);
    let piece = path.file_name().unwrap().to_string_lossy().into_owned();
    drop(n);

    // Another key: its recovery identity is not the pinned one, so the node tells it nothing.
    let other = waypoint_server::offsite::new_key().unwrap();
    let out = c.s.dir.join("wrong");
    let recovery = recover::Recovery::new(&other, &out).unwrap();
    let url = serve(recovery.router()).await;
    assert!(node_at(&c, &url, "only").step().await.is_err());
    assert_eq!(recovery.best(), None);
    assert_eq!(recovery.newest_arriving(), None);

    // Someone holding the right key, ordering a deletion: refused.
    let identity = Identity::derived(&key_bytes(&c), wire::RECOVERY_IDENTITY);
    let fingerprint = fingerprint_hex(&identity.public().fingerprint());
    let node_id = node(&c, "only").id_hex();
    let order = serde_json::to_string(&wire::Order {
        kind: wire::Kind::Drop,
        piece,
        chunks: Vec::new(),
        term: 0,
    })
    .unwrap();
    let signature = identity
        .sign(wire::ORDER_LABEL, &wire::order_message(&node_id, &order))
        .unwrap();
    let work = serde_json::to_value(wire::Work {
        state: "recovery".into(),
        orders: vec![wire::SignedOrder {
            order,
            signature: B64.encode(signature),
        }],
        recovery: None,
        wait_s: 1,
    })
    .unwrap();
    let manifest = json!({"signed_body": json!({"server_fingerprint": fingerprint}).to_string()});
    let hostile = axum::Router::new()
        .route(
            "/v1/manifest",
            axum::routing::get(move || {
                let manifest = manifest.clone();
                async move { axum::Json(manifest) }
            }),
        )
        .route(
            "/v1/pool/recover/held",
            axum::routing::post(move || {
                let work = work.clone();
                async move { axum::Json(work) }
            }),
        );
    let url = serve(hostile).await;
    node_at(&c, &url, "only").step().await.unwrap();
    assert!(
        path.exists(),
        "nothing is deleted for the recovery identity"
    );

    // And the right recovery will not write into a folder with something in it.
    std::fs::create_dir_all(c.s.dir.join("used")).unwrap();
    std::fs::write(c.s.dir.join("used").join("x"), b"x").unwrap();
    assert!(recover::Recovery::new(&c.key, &c.s.dir.join("used")).is_err());
}

#[tokio::test]
async fn a_node_cannot_re_roll_its_checks_or_fetch_a_part_for_ever() {
    let c = core("flow-dodge", true).await;
    c.s.person("pat").await;
    let hand = Hand::approved(&c, 3).await;
    // It reports in with room, so it is given a part.
    assert!(hand.orders().await.is_empty());
    make_copy(&c, 0);
    assert_eq!(plan(&c), 1);

    // It takes the part and never answers: the same chunks each time, then it is gone.
    let piece = hand.orders().await.remove(0).piece;
    let path = format!("/v1/pool/piece/{piece}");
    assert_eq!(hand.send("GET", &path, b"").await.0, 200);
    let first = hand.orders().await.remove(0);
    assert_eq!(first.kind, wire::Kind::Check);
    for _ in 1..3 {
        assert_eq!(hand.orders().await.remove(0).chunks, first.chunks);
    }
    assert!(hand.orders().await.is_empty(), "asked enough");
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_copies"), 0);
    let told = hand.orders().await.remove(0);
    assert_eq!((told.kind, told.piece), (wire::Kind::Drop, piece));

    // A part is given out only a few times.
    assert_eq!(plan(&c), 1);
    let piece = hand
        .orders()
        .await
        .into_iter()
        .find(|o| o.kind == wire::Kind::Store)
        .unwrap()
        .piece;
    let path = format!("/v1/pool/piece/{piece}");
    for _ in 0..3 {
        assert_eq!(hand.send("GET", &path, b"").await.0, 200);
    }
    assert_eq!(hand.send("GET", &path, b"").await.0, 404);
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_copies"), 0);
}

#[tokio::test]
async fn no_orders_during_recovery_and_a_blocked_node_is_told_to_drop() {
    let c = core("flow-block", true).await;
    c.s.person("pat").await;
    let mut n = ready(&c, "only").await;
    make_copy(&c, 0);
    assert_eq!(plan(&c), 1);

    store::start_recovery(&c.s.dir).unwrap();
    work_through(&mut n).await;
    assert!(pieces(&c, "only").is_empty(), "no orders at all");
    store::end_recovery(&c.s.dir).unwrap();
    work_through(&mut n).await;
    assert_eq!(held(&c), 1);

    let id = id_bytes(&n.id_hex());
    c.s.state
        .with_db(|db| assert!(store::block(db, &id, now() as i64).unwrap()));
    // Even a node started again after the block learns what to drop.
    let mut again = node(&c, "only");
    assert_eq!(again.step().await.unwrap(), 300);
    assert!(pieces(&c, "only").is_empty());
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_drops"), 0);
    assert_eq!(plan(&c), 0, "a blocked node gets nothing new");
}

#[tokio::test]
async fn one_address_cannot_bring_new_nodes_without_end() {
    let c = core("flow-flood", true).await;
    for i in 0..5 {
        assert_eq!(node(&c, &format!("f{i}")).step().await.unwrap(), 300);
    }
    let said = node(&c, "f5").step().await.unwrap_err();
    assert!(said.contains("429"), "{said}");
    assert_eq!(count(&c, "SELECT COUNT(*) FROM pool_nodes"), 5);
    // A node already recorded is not limited by it.
    assert_eq!(node(&c, "f0").step().await.unwrap(), 300);
}
