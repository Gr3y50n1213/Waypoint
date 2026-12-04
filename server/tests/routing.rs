//! Path data (routing.rs): fetched once from the source while the phone waits, then served from
//! the server's own copy to anyone (no account); a phone with a current copy is told so; open
//! sea is "none here"; a server without a source says so.

mod common;

use axum::body::Body;
use axum::http::{Method, Request, StatusCode};
use axum::routing::get;
use axum::Router;
use common::*;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use tower::ServiceExt;

async fn source() -> (String, Arc<AtomicUsize>) {
    let hits = Arc::new(AtomicUsize::new(0));
    let h = hits.clone();
    let app = Router::new().route(
        "/segments4/{file}",
        get(
            move |axum::extract::Path(file): axum::extract::Path<String>| {
                let h = h.clone();
                async move {
                    h.fetch_add(1, Ordering::SeqCst);
                    if file == "E5_N45.rd5" {
                        (StatusCode::OK, vec![7u8; 300_000])
                    } else {
                        (StatusCode::NOT_FOUND, Vec::new())
                    }
                }
            },
        ),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (format!("http://{addr}/segments4"), hits)
}

async fn get_file(s: &Server, p: &Person, path: &str) -> (StatusCode, Vec<u8>) {
    s.raw(Method::GET, path, &p.token).await
}

#[tokio::test]
async fn a_square_is_fetched_once_then_served_from_the_copy() {
    let (url, hits) = source().await;
    let s = Server::with("routing-fetch", |mut c| {
        c.routing_source = Some(url);
        c
    });
    let me = s.person("maria").await;
    let (st, _) = get_file(&s, &me, "/v1/routing/E5_N45.rd5").await;
    assert_eq!(st, StatusCode::ACCEPTED, "fetched in the background first");
    let mut body = Vec::new();
    for _ in 0..100 {
        let (st, b) = get_file(&s, &me, "/v1/routing/E5_N45.rd5").await;
        if st == StatusCode::OK {
            body = b;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(body.len(), 300_000);
    assert!(body.iter().all(|b| *b == 7));
    let (st, b) = get_file(&s, &me, "/v1/routing/E5_N45.rd5").await;
    assert_eq!((st, b.len()), (StatusCode::OK, 300_000));
    assert_eq!(hits.load(Ordering::SeqCst), 1, "the source is asked once");

    // No account needed, and a phone whose copy is from today is told it has it.
    let ask = |have: Option<String>| {
        let app = s.app.clone();
        async move {
            let mut req = Request::builder().uri("/v1/routing/E5_N45.rd5");
            if let Some(h) = have {
                req = req.header("x-map-have", h);
            }
            let resp = app.oneshot(req.body(Body::empty()).unwrap()).await.unwrap();
            let v = resp
                .headers()
                .get("x-map-version")
                .map(|v| v.to_str().unwrap().to_string());
            (resp.status(), v)
        }
    };
    let (st, version) = ask(None).await;
    assert_eq!(st, StatusCode::OK);
    let version = version.expect("a version");
    assert_eq!(ask(Some(version)).await.0, StatusCode::NOT_MODIFIED);
    assert_eq!(ask(Some("20000101".into())).await.0, StatusCode::OK);
}

#[tokio::test]
async fn only_a_few_new_squares_are_fetched_at_once() {
    // A source that never finishes, so every fetch stays in progress.
    let app = Router::new().route(
        "/segments4/{file}",
        get(|| async {
            tokio::time::sleep(std::time::Duration::from_secs(600)).await;
            (StatusCode::OK, vec![1u8; 10])
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let s = Server::with("routing-busy", |mut c| {
        c.routing_source = Some(format!("http://{addr}/segments4"));
        c
    });
    let me = s.person("maria").await;
    assert_eq!(
        get_file(&s, &me, "/v1/routing/E0_N0.rd5").await.0,
        StatusCode::ACCEPTED
    );
    assert_eq!(
        get_file(&s, &me, "/v1/routing/E5_N0.rd5").await.0,
        StatusCode::ACCEPTED
    );
    // A third waits: the storage limit counts only finished files.
    assert_eq!(
        get_file(&s, &me, "/v1/routing/E10_N0.rd5").await.0,
        StatusCode::SERVICE_UNAVAILABLE
    );
    // One already being fetched is still "come back in a while".
    assert_eq!(
        get_file(&s, &me, "/v1/routing/E0_N0.rd5").await.0,
        StatusCode::ACCEPTED
    );
}

#[tokio::test]
async fn open_sea_bad_names_and_no_source_are_told_apart() {
    let (url, _) = source().await;
    let s = Server::with("routing-sea", |mut c| {
        c.routing_source = Some(url);
        c
    });
    let me = s.person("maria").await;
    assert_eq!(
        get_file(&s, &me, "/v1/routing/W40_N30.rd5").await.0,
        StatusCode::ACCEPTED
    );
    let mut last = StatusCode::ACCEPTED;
    for _ in 0..100 {
        last = get_file(&s, &me, "/v1/routing/W40_N30.rd5").await.0;
        if last != StatusCode::ACCEPTED {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(
        last,
        StatusCode::GONE,
        "nothing for this square in the public build"
    );
    assert_eq!(
        get_file(&s, &me, "/v1/routing/E3_N45.rd5").await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        get_file(&s, &me, "/v1/routing/..%2Fsecret").await.0,
        StatusCode::BAD_REQUEST
    );
    // No account is needed.
    assert_eq!(
        s.call(Method::GET, "/v1/routing/E5_N45.rd5", None, None)
            .await
            .0,
        StatusCode::ACCEPTED
    );

    let off = Server::new("routing-off");
    let you = off.person("jordan").await;
    assert_eq!(
        get_file(&off, &you, "/v1/routing/E5_N45.rd5").await.0,
        StatusCode::NOT_FOUND
    );
}

/// Old copies are fetched again in the background, but no more of them at once than new squares:
/// each may be hundreds of megabytes on its way to the disk, and anyone may ask.
#[tokio::test]
async fn old_copies_are_refreshed_only_a_few_at_a_time() {
    let hits = Arc::new(AtomicUsize::new(0));
    let h = hits.clone();
    let app = Router::new().route(
        "/segments4/{file}",
        get(move || {
            let h = h.clone();
            async move {
                h.fetch_add(1, Ordering::SeqCst);
                tokio::time::sleep(std::time::Duration::from_secs(600)).await;
                (StatusCode::OK, vec![1u8; 10])
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let s = Server::with("routing-stale", |mut c| {
        c.routing_source = Some(format!("http://{addr}/segments4"));
        c
    });
    let me = s.person("maria").await;
    let dir = s.dir.join("routing");
    std::fs::create_dir_all(&dir).unwrap();
    let old = std::time::SystemTime::now() - std::time::Duration::from_secs(30 * 86_400);
    let squares = ["E0_N0.rd5", "E5_N0.rd5", "E10_N0.rd5", "E15_N0.rd5"];
    for name in squares {
        std::fs::write(dir.join(name), b"kept").unwrap();
        std::fs::File::options()
            .write(true)
            .open(dir.join(name))
            .unwrap()
            .set_modified(old)
            .unwrap();
    }
    for name in squares {
        let (st, body) = get_file(&s, &me, &format!("/v1/routing/{name}")).await;
        assert_eq!((st, &body[..]), (StatusCode::OK, &b"kept"[..]));
    }
    tokio::time::sleep(std::time::Duration::from_millis(1500)).await;
    assert_eq!(hits.load(Ordering::SeqCst), 2);
}
