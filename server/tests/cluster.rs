//! The cluster (plan-d3.md): writes on the primary are numbered in the write log and a copy that
//! applies the log in order answers the same.
mod common;

use axum::http::{Method, StatusCode};
use common::Server;

/// Ships every log entry the copy does not have yet, by hand (the network comes in stage 3).
fn ship(from: &Server, to: &Server, after: i64) -> i64 {
    let mut last = after;
    let mut prev = if after == 0 {
        0
    } else {
        from.state.cluster_log(after - 1, 1).unwrap()[0].0
    };
    for (term, seq, cs) in from.state.cluster_log(after, 1000).unwrap() {
        to.state.cluster_apply(term, seq, prev, &cs).unwrap();
        last = seq;
        prev = term;
    }
    last
}

#[tokio::test]
async fn what_the_primary_writes_the_copy_serves() {
    let a = Server::new("cluster-a");
    let b = Server::new("cluster-b");
    a.state.cluster_primary(1).unwrap();
    let olive = a.person("olive").await;
    a.profile(&olive, true).await;
    let shipped = ship(&a, &b, 0);
    assert!(shipped > 0, "writes were logged");

    // The copy serves the profile (read without sign-in: sign-ins stay on each node).
    let (st, view) = b.call(Method::GET, "/v1/people/olive", None, None).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(view["public"], true);
    let (_, on_a) = a.call(Method::GET, "/v1/people/olive", None, None).await;
    assert_eq!(view, on_a);
    // A sign-in is good on every node of the cluster.
    assert_eq!(b.get(&olive, "/v1/profile").await.0, StatusCode::OK);

    // Nothing new: nothing to ship; the same entry again is refused.
    assert_eq!(ship(&a, &b, shipped), shipped);
    let (term, seq, cs) = a.state.cluster_log(shipped - 1, 1).unwrap().remove(0);
    assert!(b.state.cluster_apply(term, seq, term, &cs).is_err());
}

/// A node answering on a real port on this PC; returns its address.
async fn listen(s: &Server) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = s.app.clone();
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    format!("http://{addr}")
}

async fn http(
    url: &str,
    method: reqwest::Method,
    path: &str,
    body: Option<serde_json::Value>,
    token: Option<&str>,
) -> (u16, serde_json::Value) {
    let mut r = reqwest::Client::new().request(method, format!("{url}{path}"));
    if let Some(t) = token {
        r = r.bearer_auth(t);
    }
    if let Some(b) = body {
        r = r.json(&b);
    }
    let resp = r.send().await.unwrap();
    let st = resp.status().as_u16();
    (st, resp.json().await.unwrap_or(serde_json::Value::Null))
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn three_nodes_a_write_is_answered_once_a_majority_holds_it_and_a_copy_passes_writes_on() {
    let a = Server::new("net-a");
    let (b, c) = (
        Server::sharing_secrets("net-b", &a),
        Server::sharing_secrets("net-c", &a),
    );
    let (ua, ub, uc) = (listen(&a).await, listen(&b).await, listen(&c).await);
    b.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    c.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    a.state
        .cluster_join_primary(
            1,
            vec![
                (ub.clone(), b.state.server_public()),
                (uc.clone(), c.state.server_public()),
            ],
            5_000,
        )
        .unwrap();

    // A write on the primary: by the time it is answered, a majority (two of three) holds it.
    let olive = a.person("olive").await;
    a.profile(&olive, true).await;
    let (st, on_a) = http(&ua, reqwest::Method::GET, "/v1/people/olive", None, None).await;
    assert_eq!(st, 200);
    let mut held = 0;
    for u in [&ub, &uc] {
        // Within a moment every copy has it.
        for _ in 0..50 {
            if http(u, reqwest::Method::GET, "/v1/people/olive", None, None)
                .await
                .1
                == on_a
            {
                held += 1;
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    }
    assert_eq!(held, 2, "every copy has it");

    // A write sent to a copy is passed on to the primary (with the sign-in, which only the
    // primary knows) and reaches everyone.
    let (st, _) = http(
        &ub,
        reqwest::Method::PUT,
        "/v1/profile",
        Some(serde_json::json!({"display_name": "Olive B", "public": true, "findable": true})),
        Some(&olive.token),
    )
    .await;
    assert_eq!(st, 200, "passed on to the primary");
    // The copy that passed it on holds it before answering: the person sees their own change there.
    assert_eq!(
        http(&ub, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"],
        "Olive B"
    );
    assert_eq!(
        http(&ua, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"],
        "Olive B"
    );
    for _ in 0..50 {
        if http(&uc, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"]
            == "Olive B"
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(
        http(&uc, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"],
        "Olive B"
    );

    // Someone who is not the primary cannot push entries to a copy.
    let (st, _) = http(
        &ub,
        reqwest::Method::POST,
        "/v1/cluster/append",
        Some(serde_json::json!({"term": 9, "entries": []})),
        None,
    )
    .await;
    assert_eq!(st, 401);
    a.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn two_nodes_with_the_copy_down_a_write_is_not_answered_as_safe() {
    let a = Server::new("net-d");
    let b = Server::new("net-e");
    let ua = listen(&a).await;
    // Made while A is still on its own.
    let olive = a.person("olive").await;
    // B's address answers nothing.
    a.state
        .cluster_join_primary(
            1,
            vec![("http://127.0.0.1:9".to_string(), b.state.server_public())],
            600,
        )
        .unwrap();
    let (st, body) = http(
        &ua,
        reqwest::Method::PUT,
        "/v1/profile",
        Some(serde_json::json!({"display_name": "Olive", "public": true, "findable": true})),
        Some(&olive.token),
    )
    .await;
    assert_eq!(st, 503, "{body}");
    assert_eq!(
        body["kept"], true,
        "kept on the primary: not a plain failure"
    );
    assert_eq!(
        http(&ua, reqwest::Method::GET, "/v1/health", None, None)
            .await
            .0,
        200,
        "reads go on"
    );
    a.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_hand_over_makes_a_copy_the_primary_and_the_old_term_is_refused() {
    let a = Server::new("ho-a");
    let (b, c) = (
        Server::sharing_secrets("ho-b", &a),
        Server::sharing_secrets("ho-c", &a),
    );
    let (ua, ub, uc) = (listen(&a).await, listen(&b).await, listen(&c).await);
    let (ka, kb, kc) = (
        a.state.server_public(),
        b.state.server_public(),
        c.state.server_public(),
    );
    b.state.cluster_join_copy(ua.clone(), ka.clone()).unwrap();
    c.state.cluster_join_copy(ua.clone(), ka.clone()).unwrap();
    a.state
        .cluster_join_primary(
            1,
            vec![(ub.clone(), kb.clone()), (uc.clone(), kc.clone())],
            5_000,
        )
        .unwrap();
    let olive = a.person("olive").await;
    a.profile(&olive, true).await;
    let old = a.state.cluster_log(0, 10_000).unwrap();
    let last_old = old.last().unwrap().1;
    // A hand-over goes to a copy that holds everything: a majority may have been A and C, so
    // wait (while A still sends) until B has it all too.
    let mut b_has_all = false;
    for _ in 0..200 {
        if b.state.cluster_log(0, 10_000).unwrap().last().map(|e| e.1) == Some(last_old) {
            b_has_all = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert!(b_has_all, "B caught up before the hand-over");

    // By hand: A steps down, B takes over with term 2, A and C follow B.
    a.state.cluster_leave();
    c.state.cluster_join_copy(ub.clone(), kb.clone()).unwrap();
    a.state.cluster_join_copy(ub.clone(), kb.clone()).unwrap();
    b.state
        .cluster_join_primary(
            2,
            vec![(ua.clone(), ka.clone()), (uc.clone(), kc.clone())],
            5_000,
        )
        .unwrap();

    // A write on the new primary reaches the old one, now a copy.
    let token = b.login("olive").await.0;
    let (st, _) = http(
        &ub,
        reqwest::Method::PUT,
        "/v1/profile",
        Some(serde_json::json!({"display_name": "Olive 2", "public": true, "findable": true})),
        Some(&token),
    )
    .await;
    assert_eq!(st, 200);
    for _ in 0..50 {
        if http(&ua, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"]
            == "Olive 2"
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(
        http(&ua, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .1["display_name"],
        "Olive 2"
    );

    // An entry from the old term (an old primary that did not hear) is refused.
    let next = c.state.cluster_log(0, 10_000).unwrap().last().unwrap().1 + 1;
    assert!(c.state.cluster_apply(1, next, 2, &[]).is_err());
    b.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_node_that_was_away_catches_up_on_everything_it_missed() {
    let a = Server::new("late-a");
    let (b, c) = (
        Server::sharing_secrets("late-b", &a),
        Server::sharing_secrets("late-c", &a),
    );
    let (ua, ub, uc) = (listen(&a).await, listen(&b).await, listen(&c).await);
    b.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    a.state
        .cluster_join_primary(
            1,
            vec![
                (ub.clone(), b.state.server_public()),
                (uc.clone(), c.state.server_public()),
            ],
            5_000,
        )
        .unwrap();
    // C is away (not a copy yet): A and B are a majority, so writes go on.
    let olive = a.person("olive").await;
    a.profile(&olive, true).await;
    let ben = a.person("ben").await;
    a.profile(&ben, false).await;
    assert_eq!(
        http(&uc, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .0,
        404,
        "C missed it"
    );

    // C comes back: it is sent everything from where it stands.
    c.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    let mut caught = false;
    for _ in 0..100 {
        let (o, b2) = (
            http(&uc, reqwest::Method::GET, "/v1/people/olive", None, None)
                .await
                .0,
            http(&uc, reqwest::Method::GET, "/v1/people/ben", None, None)
                .await
                .0,
        );
        if (o, b2) == (200, 200) {
            caught = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert!(caught, "C caught up");
    assert_eq!(
        c.state.cluster_log(0, 10_000).unwrap().len(),
        a.state.cluster_log(0, 10_000).unwrap().len()
    );
    let _ = ben;
    a.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn copies_set_up_in_a_loop_refuse_rather_than_pass_writes_around() {
    let a = Server::new("loop-a");
    let b = Server::sharing_secrets("loop-b", &a);
    let (ua, ub) = (listen(&a).await, listen(&b).await);
    // A mistake: each copy points at the other.
    a.state
        .cluster_join_copy(ub.clone(), b.state.server_public())
        .unwrap();
    b.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    let (st, _) = http(
        &ua,
        reqwest::Method::POST,
        "/v1/auth/login/start",
        Some(serde_json::json!({})),
        None,
    )
    .await;
    assert_eq!(st, 508, "refused, not passed around");
    a.state.cluster_leave();
    b.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_copy_refuses_a_primary_that_does_not_share_its_secrets() {
    let a = Server::new("sec-a");
    // Its own secrets, not A's.
    let b = Server::new("sec-b");
    let (ua, ub) = (listen(&a).await, listen(&b).await);
    let olive = a.person("olive").await;
    b.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    a.state
        .cluster_join_primary(1, vec![(ub.clone(), b.state.server_public())], 800)
        .unwrap();
    let (st, _) = http(
        &ua,
        reqwest::Method::PUT,
        "/v1/profile",
        Some(serde_json::json!({"display_name": "Olive", "public": true, "findable": true})),
        Some(&olive.token),
    )
    .await;
    assert_eq!(st, 503, "never held by the copy");
    assert_eq!(
        http(&ub, reqwest::Method::GET, "/v1/people/olive", None, None)
            .await
            .0,
        404
    );
    a.state.cluster_leave();
}

// ---- D6: attacks and failures on several nodes on this PC ----

/// Like `listen`, with a handle that stops the node answering (as if it were switched off).
async fn listen_stoppable(s: &Server) -> (String, tokio::task::JoinHandle<()>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = s.app.clone();
    let h = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    (format!("http://{addr}"), h)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_copy_switched_off_mid_writes_loses_nothing_answered_and_a_primary_alone_answers_nothing()
{
    let a = Server::new("d6-a");
    let (b, c) = (
        Server::sharing_secrets("d6-b", &a),
        Server::sharing_secrets("d6-c", &a),
    );
    let ua = listen(&a).await;
    let (ub, hb) = listen_stoppable(&b).await;
    let (uc, hc) = listen_stoppable(&c).await;
    b.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    c.state
        .cluster_join_copy(ua.clone(), a.state.server_public())
        .unwrap();
    a.state
        .cluster_join_primary(
            1,
            vec![
                (ub.clone(), b.state.server_public()),
                (uc.clone(), c.state.server_public()),
            ],
            3_000,
        )
        .unwrap();
    let olive = a.person("olive").await;
    // C goes away in the middle of a run of writes. Every write answered as done is already held
    // by a majority (the primary and one copy), so once C is gone B has each one the moment it
    // is answered: nothing answered is lost.
    for i in 0..6 {
        if i == 2 {
            hc.abort();
        }
        let name = format!("Olive {i}");
        let (st, body) = http(
            &ua,
            reqwest::Method::PUT,
            "/v1/profile",
            Some(serde_json::json!({"display_name": name, "public": true, "findable": true})),
            Some(&olive.token),
        )
        .await;
        assert_eq!(st, 200, "write {i}: {body}");
        if i >= 2 {
            // With C gone, the only other node that can make a majority is B.
            assert_eq!(
                http(&ub, reqwest::Method::GET, "/v1/people/olive", None, None)
                    .await
                    .1["display_name"],
                name.as_str(),
                "B holds write {i}"
            );
        }
    }
    // B goes too: the primary alone is not a majority, so it answers no write as safe.
    hb.abort();
    let (st, _) = http(
        &ua,
        reqwest::Method::PUT,
        "/v1/profile",
        Some(serde_json::json!({"display_name": "Lost", "public": true, "findable": true})),
        Some(&olive.token),
    )
    .await;
    assert_eq!(st, 503);
    assert_eq!(
        http(&ua, reqwest::Method::GET, "/v1/health", None, None)
            .await
            .0,
        200,
        "reads go on"
    );
    a.state.cluster_leave();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_node_outside_the_cluster_cannot_push_entries_even_signed_with_its_own_key() {
    let a = Server::new("d6-out-a");
    let b = Server::sharing_secrets("d6-out-b", &a);
    let ub = listen(&b).await;
    b.state
        .cluster_join_copy("http://127.0.0.1:9".into(), a.state.server_public())
        .unwrap();
    // An outsider with a key of its own signs a request the right way.
    let outsider = waypoint_core::identity::Identity::generate().unwrap();
    let body = b"anything at all".to_vec();
    let mut r = reqwest::Client::new()
        .post(format!("{ub}/v1/cluster/append"))
        .body(body.clone());
    for (k, v) in waypoint_server::cluster_net::sign(&outsider, "POST", "/v1/cluster/append", &body)
    {
        r = r.header(k, v);
    }
    assert_eq!(r.send().await.unwrap().status().as_u16(), 401);
    // Nothing was applied.
    assert_eq!(b.state.cluster_log(0, 10).unwrap().len(), 0);
    b.state.cluster_leave();
}

/// A photo or video as large as the primary takes also gets there through a copy.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_large_upload_is_passed_on_by_a_copy() {
    let a = Server::new("net-big-a");
    let b = Server::sharing_secrets("net-big-b", &a);
    let (ua, ub) = (listen(&a).await, listen(&b).await);
    b.state
        .cluster_join_copy(ua, a.state.server_public())
        .unwrap();
    a.state
        .cluster_join_primary(1, vec![(ub.clone(), b.state.server_public())], 60_000)
        .unwrap();
    // With two nodes a write is answered once both hold it, the sign-in included.
    let olive = a.person("olive").await;
    let url = format!(
        "{ub}/v1/media/{}?post={}",
        common::new_id(),
        common::new_id()
    );
    let video = vec![9u8; 33 * 1024 * 1024];
    let resp = reqwest::Client::new()
        .put(url)
        .bearer_auth(&olive.token)
        .body(video)
        .send()
        .await
        .unwrap();
    assert_eq!(resp.status().as_u16(), 204);
    a.state.cluster_leave();
    b.state.cluster_leave();
}
