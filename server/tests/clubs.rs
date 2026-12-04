//! Clubs, club keys, club posts, events and RSVPs; and messages.

mod common;

use axum::http::StatusCode;
use common::*;
use serde_json::{json, Value};
use waypoint_core::crypto::SecretKey;
use waypoint_core::envelope::{self, Scope};
use waypoint_core::identity::{fingerprint_hex, Identity};
use waypoint_core::signed;

async fn make_club(s: &Server, owner: &Person, public: bool, policy: &str) -> (String, Identity) {
    let club_keys = Identity::generate().unwrap();
    let body = json!({"public_key": b64(club_keys.public().as_bytes()), "name": "Paris Dawn Runners", "description": "Early runs", "public": public, "join_policy": policy});
    let (st, c) = s.post(owner, "/v1/clubs", body.clone()).await;
    assert_eq!(st, StatusCode::OK);
    let id = c["id"].as_str().unwrap().to_string();
    assert_eq!(
        id,
        fingerprint_hex(&club_keys.public().fingerprint()),
        "the id comes from the club's keys"
    );
    assert_eq!(c["role"], "owner");
    assert_eq!(
        s.post(owner, "/v1/clubs", body).await.0,
        StatusCode::CONFLICT
    );
    (id, club_keys)
}

fn seal(sender: &Person, to: &Person, scope_name: &str, epoch: u64, key: &SecretKey) -> Value {
    let scope = Scope {
        name: scope_name,
        epoch,
        sender_account: &sender.id,
        recipient_account: &to.id,
    };
    json!({"username": to.name, "envelope": b64(&envelope::seal_to(&sender.keys, &to.keys.public(), &scope, key).unwrap())})
}

fn names(v: &Value, key: &str) -> Vec<String> {
    v[key]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| {
            m["username"]
                .as_str()
                .unwrap_or_else(|| m.as_str().unwrap())
                .to_string()
        })
        .collect()
}

#[tokio::test]
async fn joining_requests_invitations_roles_and_leaving() {
    let s = Server::new("clubs");
    let owner = s.person("olga").await;
    let joiner = s.person("pete").await;
    let asker = s.person("quin").await;
    let invitee = s.person("rae").await;
    let (open_id, _) = make_club(&s, &owner, true, "open").await;

    // Open club: join at once; found by search.
    assert_eq!(
        s.post(&joiner, &format!("/v1/clubs/{open_id}/join"), json!({}))
            .await
            .1["status"],
        "active"
    );
    let (_, found) = s.get(&asker, "/v1/clubs?q=dawn").await;
    assert_eq!(found["clubs"][0]["members"], 2);
    let (_, mine) = s.get(&joiner, "/v1/clubs").await;
    assert_eq!(mine["clubs"][0]["status"], "active");

    // Request club: an admin approves.
    let (req_id, _) = {
        let k = Identity::generate().unwrap();
        let (_, c) = s.post(&owner, "/v1/clubs", json!({"public_key": b64(k.public().as_bytes()), "name": "Trail Crew", "public": true, "join_policy": "request"})).await;
        (c["id"].as_str().unwrap().to_string(), k)
    };
    assert_eq!(
        s.post(&asker, &format!("/v1/clubs/{req_id}/join"), json!({}))
            .await
            .1["status"],
        "requested"
    );
    assert_eq!(
        s.get(&owner, "/v1/notifications").await.1["notifications"][0]["kind"],
        "club_request"
    );
    assert_eq!(
        s.get(&asker, &format!("/v1/clubs/{req_id}/members"))
            .await
            .0,
        StatusCode::FORBIDDEN,
        "not a member yet"
    );
    assert_eq!(
        names(
            &s.get(
                &owner,
                &format!("/v1/clubs/{req_id}/members?status=requested")
            )
            .await
            .1,
            "members"
        ),
        ["quin"]
    );
    assert_eq!(
        s.post(
            &joiner,
            &format!("/v1/clubs/{req_id}/members/quin/approve"),
            json!({})
        )
        .await
        .0,
        StatusCode::FORBIDDEN,
        "only admins"
    );
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{req_id}/members/quin/approve"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&asker, "/v1/notifications").await.1["notifications"][0]["kind"],
        "club_approved"
    );

    // Private, invitation-only club: hidden from strangers; joining needs an invitation.
    let (priv_id, _) = {
        let k = Identity::generate().unwrap();
        let (_, c) = s.post(&owner, "/v1/clubs", json!({"public_key": b64(k.public().as_bytes()), "name": "Family", "public": false, "join_policy": "invite"})).await;
        (c["id"].as_str().unwrap().to_string(), k)
    };
    assert_eq!(
        s.get(&invitee, &format!("/v1/clubs/{priv_id}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert!(s.get(&invitee, "/v1/clubs?q=family").await.1["clubs"]
        .as_array()
        .unwrap()
        .is_empty());
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{priv_id}/members/rae/invite"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&invitee, &format!("/v1/clubs/{priv_id}")).await.1["status"],
        "invited"
    );
    assert_eq!(
        s.post(&invitee, &format!("/v1/clubs/{priv_id}/join"), json!({}))
            .await
            .1["status"],
        "active"
    );

    // Roles: only the owner gives admin; admins cannot remove the owner.
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{open_id}/members/pete/make_admin"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.post(
            &joiner,
            &format!("/v1/clubs/{open_id}/members/olga/remove"),
            json!({})
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.post(
            &joiner,
            &format!("/v1/clubs/{open_id}/members/pete/make_owner"),
            json!({})
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    // The owner cannot leave a club with others in it; they hand it over first.
    assert_eq!(
        s.post(&owner, &format!("/v1/clubs/{open_id}/leave"), json!({}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{open_id}/members/pete/make_owner"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&joiner, &format!("/v1/clubs/{open_id}")).await.1["role"],
        "owner"
    );
    assert_eq!(
        s.post(&owner, &format!("/v1/clubs/{open_id}/leave"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Only the owner deletes.
    assert_eq!(
        s.delete(&owner, &format!("/v1/clubs/{req_id}")).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&asker, &format!("/v1/clubs/{req_id}")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn a_private_club_keeps_no_readable_name_only_a_sealed_one_for_its_members() {
    let s = Server::new("clubinfo");
    let owner = s.person("ora").await;
    let member = s.person("pip").await;
    let (id, _) = make_club(&s, &owner, false, "invite").await;
    // The name and description an app sent are not kept for a private club.
    let (_, club) = s.get(&owner, &format!("/v1/clubs/{id}")).await;
    assert_eq!(
        (club["name"].as_str(), club["description"].as_str()),
        (Some(""), Some(""))
    );
    s.post(
        &owner,
        &format!("/v1/clubs/{id}/members/pip/invite"),
        json!({}),
    )
    .await;
    s.post(&member, &format!("/v1/clubs/{id}/join"), json!({}))
        .await;
    let scope = format!("club/{id}");
    let key = envelope::new_group_key().unwrap();
    // Sealed details need the current key: none yet, so refused.
    let info = |epoch: u64| json!({"sealed": b64(&envelope::seal_content(&key, &scope, epoch, "info", br#"{"name":"Dawn","description":"Early"}"#).unwrap()), "epoch": epoch});
    assert_eq!(
        s.put(&owner, &format!("/v1/clubs/{id}/info"), info(1))
            .await
            .0,
        StatusCode::CONFLICT
    );
    let start = json!({"epoch": 1, "envelopes": [seal(&owner, &owner, &scope, 1, &key), seal(&owner, &member, &scope, 1, &key)]});
    assert_eq!(
        s.post(&owner, &format!("/v1/clubs/{id}/keys"), start)
            .await
            .0,
        StatusCode::CREATED
    );
    assert_eq!(
        s.put(&member, &format!("/v1/clubs/{id}/info"), info(1))
            .await
            .0,
        StatusCode::FORBIDDEN,
        "admins only"
    );
    assert_eq!(
        s.put(&owner, &format!("/v1/clubs/{id}/info"), info(2))
            .await
            .0,
        StatusCode::CONFLICT,
        "not the current key"
    );
    assert_eq!(
        s.put(&owner, &format!("/v1/clubs/{id}/info"), info(1))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (_, seen) = s.get(&member, &format!("/v1/clubs/{id}")).await;
    assert_eq!(seen["info_epoch"], 1);
    let opened =
        envelope::open_content(&key, &scope, 1, "info", &unb64(&seen["info_sealed"])).unwrap();
    assert_eq!(opened, br#"{"name":"Dawn","description":"Early"}"#);
    assert_eq!(seen["name"], "", "still nothing readable");
    // An edit cannot put a readable name back on a private club.
    let edit = json!({"name": "Dawn Runners", "description": "x", "join_policy": "invite"});
    assert_eq!(
        s.put(&owner, &format!("/v1/clubs/{id}"), edit).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&owner, &format!("/v1/clubs/{id}")).await.1["name"],
        ""
    );
    // A public club has no sealed details.
    let (pid, _) = make_club(&s, &owner, true, "open").await;
    assert_eq!(
        s.put(&owner, &format!("/v1/clubs/{pid}/info"), info(1))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn a_private_club_challenge_keeps_its_title_sealed() {
    let s = Server::new("clubchallenge");
    let owner = s.person("rae").await;
    let (id, _) = make_club(&s, &owner, false, "invite").await;
    let scope = format!("club/{id}");
    let key = envelope::new_group_key().unwrap();
    let start = json!({"epoch": 1, "envelopes": [seal(&owner, &owner, &scope, 1, &key)]});
    assert_eq!(
        s.post(&owner, &format!("/v1/clubs/{id}/keys"), start)
            .await
            .0,
        StatusCode::CREATED
    );
    let now = 1_900_000_000_000i64;
    let ch = |cid: &str, extra: Value| {
        let mut v = json!({"id": cid, "title": "100 km in November", "kind": "distance", "sport": "run", "target": 100_000, "starts_ms": now, "ends_ms": now + 86_400_000, "club_id": id});
        v.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        v
    };
    let cid = new_id();
    let sealed = b64(&envelope::seal_content(
        &key,
        &scope,
        1,
        &format!("challenge/{cid}"),
        b"100 km in November",
    )
    .unwrap());
    assert_eq!(
        s.post(&owner, "/v1/challenges", ch(&cid, json!({})))
            .await
            .0,
        StatusCode::BAD_REQUEST,
        "a readable title only is refused"
    );
    assert_eq!(
        s.post(
            &owner,
            "/v1/challenges",
            ch(&cid, json!({"title_sealed": sealed, "title_epoch": 2}))
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.post(
            &owner,
            "/v1/challenges",
            ch(&cid, json!({"title_sealed": sealed, "title_epoch": 1}))
        )
        .await
        .0,
        StatusCode::CREATED
    );
    let (_, got) = s.get(&owner, &format!("/v1/challenges/{cid}")).await;
    assert_eq!(got["title"], "", "nothing readable kept");
    assert_eq!(
        (got["title_sealed"].as_str(), got["title_epoch"].as_i64()),
        (Some(sealed.as_str()), Some(1))
    );
}

#[tokio::test]
async fn a_private_club_shares_a_key_and_its_posts_reach_members_only() {
    let s = Server::new("clubkeys");
    let owner = s.person("sid").await;
    let member = s.person("tam").await;
    let outsider = s.person("uma").await;
    let (id, _) = make_club(&s, &owner, false, "invite").await;
    s.post(
        &owner,
        &format!("/v1/clubs/{id}/members/tam/invite"),
        json!({}),
    )
    .await;
    s.post(&member, &format!("/v1/clubs/{id}/join"), json!({}))
        .await;

    let scope = format!("club/{id}");
    let key = envelope::new_group_key().unwrap();
    let start = json!({"epoch": 1, "envelopes": [seal(&owner, &owner, &scope, 1, &key), seal(&owner, &member, &scope, 1, &key)]});
    assert_eq!(
        s.post(&member, &format!("/v1/clubs/{id}/keys"), start.clone())
            .await
            .0,
        StatusCode::FORBIDDEN,
        "admins hand out keys"
    );
    assert_eq!(
        s.post(&owner, &format!("/v1/clubs/{id}/keys"), start)
            .await
            .0,
        StatusCode::CREATED
    );
    let (_, mine) = s.get(&member, &format!("/v1/clubs/{id}/keys")).await;
    assert_eq!(
        mine["keys"][0]["sealed_by"], "sid",
        "who sealed it, to check its signature"
    );
    let sealer = waypoint_core::identity::PublicIdentity::from_bytes(&unb64(
        &s.get(&member, "/v1/people/sid/identity").await.1["public"],
    ))
    .unwrap();
    let sc = Scope {
        name: &scope,
        epoch: 1,
        sender_account: &owner.id,
        recipient_account: &member.id,
    };
    let opened = envelope::open_from(
        &member.keys,
        &sealer,
        &sc,
        &unb64(&mine["keys"][0]["envelope"]),
    )
    .unwrap();
    assert_eq!(opened.as_bytes(), key.as_bytes());

    // A post to the club, sealed under the club key.
    let pid = new_id();
    let audience = format!("club:{id}");
    let body = envelope::seal_content(&key, &scope, 1, &pid, b"Saturday long run").unwrap();
    let sig = member
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&pid, "note", &audience, 1, &body),
        )
        .unwrap();
    let post = json!({"kind": "note", "audience": audience, "epoch": 1, "body": b64(&body), "signature": b64(&sig)});
    assert_eq!(
        s.put(&member, &format!("/v1/posts/{pid}"), post).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&owner, &format!("/v1/clubs/{id}/posts")).await.1["posts"][0]["id"],
        pid
    );
    assert!(
        s.get(&owner, "/v1/feed").await.1["posts"]
            .as_array()
            .unwrap()
            .iter()
            .any(|p| p["id"] == pid),
        "club posts are in members' Feed"
    );
    assert_eq!(
        s.get(&outsider, &format!("/v1/posts/{pid}")).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        s.get(&outsider, &format!("/v1/clubs/{id}/posts")).await.0,
        StatusCode::NOT_FOUND
    );

    // Removing a member drops their keys and asks for a new epoch.
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{id}/members/tam/remove"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let (_, st) = s.get(&owner, &format!("/v1/clubs/{id}/keys/status")).await;
    assert_eq!(st["needs_rotation"], true);
    assert_eq!(
        s.get(&member, &format!("/v1/clubs/{id}/keys")).await.0,
        StatusCode::NOT_FOUND
    );
    // They keep their own post (they wrote it) but lose the club's.
    assert_eq!(
        s.get(&member, &format!("/v1/posts/{pid}")).await.0,
        StatusCode::OK
    );
    assert_eq!(
        s.get(&member, &format!("/v1/clubs/{id}/posts")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn events_and_rsvps() {
    let s = Server::new("events");
    let owner = s.person("val").await;
    let member = s.person("wes").await;
    let stranger = s.person("xia").await;
    let (club, _) = make_club(&s, &owner, true, "open").await;
    s.post(&member, &format!("/v1/clubs/{club}/join"), json!({}))
        .await;
    let eid = new_id();
    let now = 1_900_000_000_000_i64;
    let ev = json!({"audience": format!("club:{club}"), "epoch": 0, "body": b64(b"{\"title\":\"Hill repeats\"}"), "starts_ms": now, "ends_ms": now + 3_600_000});
    assert_eq!(
        s.put(&member, &format!("/v1/events/{eid}"), ev.clone())
            .await
            .0,
        StatusCode::FORBIDDEN,
        "club events need an admin"
    );
    assert_eq!(
        s.put(&owner, &format!("/v1/events/{eid}"), ev).await.0,
        StatusCode::NO_CONTENT
    );
    let bad =
        json!({"audience": "public", "body": b64(b"x"), "starts_ms": now, "ends_ms": now - 1});
    assert_eq!(
        s.put(&owner, &format!("/v1/events/{}", new_id()), bad)
            .await
            .0,
        StatusCode::BAD_REQUEST
    );

    assert_eq!(
        s.put(
            &member,
            &format!("/v1/events/{eid}/rsvp"),
            json!({"status": "going"})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.put(
            &member,
            &format!("/v1/events/{eid}/rsvp"),
            json!({"status": "perhaps"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (_, e) = s.get(&member, &format!("/v1/events/{eid}")).await;
    assert_eq!(
        (e["going"].as_i64(), e["my_rsvp"].as_str()),
        (Some(1), Some("going"))
    );
    assert_eq!(
        s.get(&owner, &format!("/v1/events/{eid}/rsvps")).await.1["going"],
        json!(["wes"])
    );
    assert_eq!(
        s.get(&owner, "/v1/notifications").await.1["notifications"][0]["kind"],
        "rsvp"
    );
    assert_eq!(
        s.get(&member, "/v1/events").await.1["events"][0]["id"],
        eid,
        "upcoming for members"
    );
    assert_eq!(
        s.get(&stranger, &format!("/v1/events/{eid}")).await.0,
        StatusCode::NOT_FOUND
    );
    // A personal public event is visible to anyone.
    let pe = new_id();
    s.put(
        &stranger,
        &format!("/v1/events/{pe}"),
        json!({"audience": "public", "body": b64(b"meet up"), "starts_ms": now, "ends_ms": now}),
    )
    .await;
    assert_eq!(
        s.get(&owner, &format!("/v1/events/{pe}")).await.0,
        StatusCode::OK
    );
    assert_eq!(
        s.delete(&owner, &format!("/v1/events/{pe}")).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        s.delete(&stranger, &format!("/v1/events/{pe}")).await.0,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn messages_are_sealed_ordered_and_only_for_members() {
    let s = Server::new("messages");
    let a = s.person("yan").await;
    let b = s.person("zoe").await;
    let c = s.person("abe").await;
    s.profile(&b, true).await;
    s.profile(&c, true).await;
    s.follow(&a, &b).await;
    let conv = new_id();
    let scope = format!("conversation/{conv}");
    let key = envelope::new_group_key().unwrap();

    // Someone the server's follow list does not connect you with: a chat request, which stays
    // out of their chats (and their notices) until their phone accepts it (plan-d4-follows.md).
    let req_id = new_id();
    let req_scope = format!("conversation/{req_id}");
    let to_stranger = json!({"id": req_id, "members": ["abe"], "envelopes": [seal(&a, &a, &req_scope, 1, &key), seal(&a, &c, &req_scope, 1, &key)]});
    assert_eq!(
        s.post(&a, "/v1/conversations", to_stranger).await.0,
        StatusCode::OK
    );
    assert!(s.get(&c, "/v1/conversations").await.1["conversations"]
        .as_array()
        .unwrap()
        .is_empty());
    let (_, reqs) = s.get(&c, "/v1/conversations?requests=true").await;
    assert_eq!(reqs["conversations"][0]["id"], json!(req_id));
    // It says who asked, so the phone decides by that and not by who else is in it.
    assert_eq!(reqs["conversations"][0]["invited_by"], "yan");
    assert_eq!(
        s.post(&c, &format!("/v1/conversations/{req_id}/accept"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (_, now) = s.get(&c, "/v1/conversations").await;
    assert_eq!(now["conversations"][0]["id"], json!(req_id));
    // Declining is leaving it.
    assert_eq!(
        s.post(&c, &format!("/v1/conversations/{req_id}/leave"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.post(&a, &format!("/v1/conversations/{req_id}/leave"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    // Every member needs an envelope.
    let missing =
        json!({"id": conv, "members": ["zoe"], "envelopes": [seal(&a, &a, &scope, 1, &key)]});
    assert_eq!(
        s.post(&a, "/v1/conversations", missing).await.0,
        StatusCode::BAD_REQUEST
    );
    let start = json!({"id": conv, "members": ["zoe"], "envelopes": [seal(&a, &a, &scope, 1, &key), seal(&a, &b, &scope, 1, &key)]});
    let (st, r) = s.post(&a, "/v1/conversations", start).await;
    assert_eq!((st, r["kind"].as_str()), (StatusCode::OK, Some("direct")));
    assert_eq!(
        s.get(&b, "/v1/notifications").await.1["notifications"][0]["kind"],
        "conversation"
    );

    // Send two messages; the second is sent twice (a lost answer) and keeps its place.
    let mut seqs = Vec::new();
    let m2 = new_id();
    for (mid, text) in [
        (new_id(), "hi"),
        (m2.clone(), "run tomorrow?"),
        (m2.clone(), "run tomorrow?"),
    ] {
        let body = envelope::seal_content(&key, &scope, 1, &mid, text.as_bytes()).unwrap();
        let sig = a
            .keys
            .sign(
                signed::MESSAGE_LABEL,
                &signed::chat_message(&mid, &conv, 1, &body),
            )
            .unwrap();
        let (st, r) = s
            .put(
                &a,
                &format!("/v1/conversations/{conv}/messages/{mid}"),
                json!({"epoch": 1, "body": b64(&body), "signature": b64(&sig)}),
            )
            .await;
        assert_eq!(st, StatusCode::OK);
        seqs.push(r["seq"].as_i64().unwrap());
    }
    assert_eq!(seqs, [1, 2, 2]);
    let (_, list) = s.get(&b, "/v1/conversations").await;
    assert_eq!(list["conversations"][0]["unread"], 2);
    let (_, msgs) = s
        .get(&b, &format!("/v1/conversations/{conv}/messages"))
        .await;
    let last = &msgs["messages"][1];
    assert_eq!(
        envelope::open_content(
            &key,
            &scope,
            1,
            last["id"].as_str().unwrap(),
            &unb64(&last["body"])
        )
        .unwrap(),
        b"run tomorrow?"
    );
    assert_eq!(
        s.get(&b, &format!("/v1/conversations/{conv}/messages?after=1"))
            .await
            .1["messages"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    // A wrong key epoch or a forged signature is refused.
    let mid = new_id();
    let body = envelope::seal_content(&key, &scope, 1, &mid, b"x").unwrap();
    let sig = c
        .keys
        .sign(
            signed::MESSAGE_LABEL,
            &signed::chat_message(&mid, &conv, 1, &body),
        )
        .unwrap();
    assert_eq!(
        s.put(
            &b,
            &format!("/v1/conversations/{conv}/messages/{mid}"),
            json!({"epoch": 1, "body": b64(&body), "signature": b64(&sig)})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        s.put(
            &b,
            &format!("/v1/conversations/{conv}/messages/{mid}"),
            json!({"epoch": 2, "body": b64(&body), "signature": b64(&sig)})
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    // Read markers, and turning them off.
    s.post(
        &b,
        &format!("/v1/conversations/{conv}/read"),
        json!({"seq": 2}),
    )
    .await;
    assert_eq!(
        s.get(&a, &format!("/v1/conversations/{conv}")).await.1["read"],
        json!([["zoe", 2]])
    );
    s.put(
        &b,
        &format!("/v1/conversations/{conv}/settings"),
        json!({"muted": true, "receipts": false}),
    )
    .await;
    assert_eq!(
        s.get(&a, &format!("/v1/conversations/{conv}")).await.1["read"],
        json!([])
    );
    // Outsiders see nothing.
    assert_eq!(
        s.get(&c, &format!("/v1/conversations/{conv}/messages"))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    // Leaving drops keys and asks for a new epoch; the last to leave removes the conversation.
    assert_eq!(
        s.post(&b, &format!("/v1/conversations/{conv}/leave"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        s.get(&a, &format!("/v1/conversations/{conv}/keys/status"))
            .await
            .1["needs_rotation"],
        true
    );
    assert_eq!(
        s.post(&a, &format!("/v1/conversations/{conv}/leave"), json!({}))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert!(s.get(&a, "/v1/conversations").await.1["conversations"]
        .as_array()
        .unwrap()
        .is_empty());
}

#[tokio::test]
async fn deleting_a_chat_hides_it_for_you_only_and_a_new_message_brings_it_back() {
    let s = Server::new("delete-chat");
    let a = s.person("yan").await;
    let b = s.person("zoe").await;
    let c = s.person("abe").await;
    s.profile(&b, true).await;
    s.follow(&a, &b).await;
    let conv = new_id();
    let scope = format!("conversation/{conv}");
    let key = envelope::new_group_key().unwrap();
    let start = json!({"id": conv, "members": ["zoe"], "envelopes": [seal(&a, &a, &scope, 1, &key), seal(&a, &b, &scope, 1, &key)]});
    assert_eq!(
        s.post(&a, "/v1/conversations", start).await.0,
        StatusCode::OK
    );
    let send = |who: &Person, text: &str| {
        let mid = new_id();
        let body = envelope::seal_content(&key, &scope, 1, &mid, text.as_bytes()).unwrap();
        let sig = who
            .keys
            .sign(
                signed::MESSAGE_LABEL,
                &signed::chat_message(&mid, &conv, 1, &body),
            )
            .unwrap();
        (
            format!("/v1/conversations/{conv}/messages/{mid}"),
            json!({"epoch": 1, "body": b64(&body), "signature": b64(&sig)}),
        )
    };
    for text in ["hi", "run tomorrow?"] {
        let (path, body) = send(&a, text);
        assert_eq!(s.put(&a, &path, body).await.0, StatusCode::OK);
    }

    // Someone outside the chat cannot delete it for anyone, nor can a caller with no account.
    assert_eq!(
        s.call(
            axum::http::Method::POST,
            &format!("/v1/conversations/{conv}/clear"),
            Some(json!({"up_to": 2})),
            None
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        s.post(
            &c,
            &format!("/v1/conversations/{conv}/clear"),
            json!({"up_to": 2})
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );

    // Zoe deletes it: her list says so, her history is gone, Yan's is not.
    assert_eq!(
        s.post(
            &b,
            &format!("/v1/conversations/{conv}/clear"),
            json!({"up_to": 99})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let (_, list) = s.get(&b, "/v1/conversations").await;
    assert_eq!(
        list["conversations"][0]["cleared_seq"], 2,
        "clamped to the newest message"
    );
    assert_eq!(list["conversations"][0]["unread"], 0);
    assert!(s
        .get(&b, &format!("/v1/conversations/{conv}/messages"))
        .await
        .1["messages"]
        .as_array()
        .unwrap()
        .is_empty());
    assert_eq!(
        s.get(&a, &format!("/v1/conversations/{conv}/messages"))
            .await
            .1["messages"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    // Asking for less does not bring anything back.
    s.post(
        &b,
        &format!("/v1/conversations/{conv}/clear"),
        json!({"up_to": 0}),
    )
    .await;
    assert_eq!(
        s.get(&b, "/v1/conversations").await.1["conversations"][0]["cleared_seq"],
        2
    );

    // Yan writes again: it reaches Zoe, with only the new message.
    let (path, body) = send(&a, "still on?");
    s.put(&a, &path, body).await;
    let (_, list) = s.get(&b, "/v1/conversations").await;
    assert_eq!(
        (
            list["conversations"][0]["last_seq"].as_i64(),
            list["conversations"][0]["unread"].as_i64()
        ),
        (Some(3), Some(1))
    );
    let msgs = s
        .get(&b, &format!("/v1/conversations/{conv}/messages"))
        .await
        .1;
    assert_eq!(msgs["messages"].as_array().unwrap().len(), 1);
    assert_eq!(msgs["messages"][0]["seq"], 3);

    // Once both have deleted up to a message, the server keeps it no longer.
    s.post(
        &a,
        &format!("/v1/conversations/{conv}/clear"),
        json!({"up_to": 2}),
    )
    .await;
    let kept: Vec<i64> = s
        .get(&a, &format!("/v1/conversations/{conv}/messages"))
        .await
        .1["messages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["seq"].as_i64().unwrap())
        .collect();
    assert_eq!(kept, [3]);
    let db = rusqlite::Connection::open(s.dir.join("waypoint.db")).unwrap();
    let stored: i64 = db
        .query_row("SELECT COUNT(*) FROM messages", [], |r| r.get(0))
        .unwrap();
    assert_eq!(stored, 1, "the two both deleted are gone from the server");
}

#[tokio::test]
async fn a_club_beside_a_name_only_when_chosen_public_and_still_a_member() {
    let s = Server::new("club-badge");
    let owner = s.person("olga").await;
    let pete = s.person("pete").await;
    let viewer = s.person("vic").await;
    for p in [&owner, &pete, &viewer] {
        s.profile(p, true).await;
    }
    let (open_id, _) = make_club(&s, &owner, true, "open").await;
    let (secret_id, _) = {
        let k = Identity::generate().unwrap();
        let (_, c) = s.post(&owner, "/v1/clubs", json!({"public_key": b64(k.public().as_bytes()), "name": "Quiet Ones", "public": false, "join_policy": "invite"})).await;
        (c["id"].as_str().unwrap().to_string(), k)
    };
    assert!(
        s.get(&viewer, "/v1/people/olga")
            .await
            .1
            .get("badge")
            .is_none(),
        "nothing unless chosen"
    );
    // Not a member, a private club, or no such club: refused.
    assert_eq!(
        s.put(&pete, "/v1/profile/badge", json!({"club_id": open_id}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&owner, "/v1/profile/badge", json!({"club_id": secret_id}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&owner, "/v1/profile/badge", json!({"club_id": "nope"}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    // A member of the public club: shown to anyone.
    s.post(&pete, &format!("/v1/clubs/{open_id}/join"), json!({}))
        .await;
    let (st, mine) = s
        .put(&pete, "/v1/profile/badge", json!({"club_id": open_id}))
        .await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(mine["badge"]["name"], "Paris Dawn Runners");
    assert_eq!(
        s.get(&viewer, "/v1/people/pete").await.1["badge"]["club_id"],
        open_id
    );
    // Leaving the club takes it away at once.
    s.post(&pete, &format!("/v1/clubs/{open_id}/leave"), json!({}))
        .await;
    assert!(
        s.get(&viewer, "/v1/people/pete")
            .await
            .1
            .get("badge")
            .is_none(),
        "no longer a member"
    );
    // Going private drops the choice; a private profile cannot choose one.
    s.post(&pete, &format!("/v1/clubs/{open_id}/join"), json!({}))
        .await;
    assert_eq!(
        s.put(&pete, "/v1/profile/badge", json!({"club_id": open_id}))
            .await
            .0,
        StatusCode::OK
    );
    s.profile(&pete, false).await;
    s.profile(&pete, true).await;
    assert!(
        s.get(&viewer, "/v1/people/pete")
            .await
            .1
            .get("badge")
            .is_none(),
        "cleared when it went private"
    );
    s.profile(&pete, false).await;
    assert_eq!(
        s.put(&pete, "/v1/profile/badge", json!({"club_id": open_id}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        s.put(&pete, "/v1/profile/badge", json!({"club_id": ""}))
            .await
            .0,
        StatusCode::OK,
        "clearing is always allowed"
    );
}

#[tokio::test]
async fn deleting_a_club_keeps_what_a_child_safety_hold_holds() {
    // Independent review 2026-11-25 (S1): deleting a club removed its held posts, their photos
    // and held comments, which every other delete keeps in the evidence store.
    let s = Server::new("club-held");
    let owner = s.person("ola").await;
    let member = s.person("pat").await;
    let (id, _) = make_club(&s, &owner, false, "invite").await;
    let scope = format!("club:{id}");
    s.state.with_db(|db| {
        let c = db.conn();
        for (post, held) in [("p-held", 1), ("p-free", 0)] {
            c.execute(
                "INSERT INTO posts (post_id, owner_id, kind, audience, epoch, body, signature, created_ms, updated_ms)
                 VALUES (?1, ?2, 'note', ?3, 1, x'5345414c4544', x'01', 1, 1)",
                rusqlite::params![post, owner.id, scope],
            )
            .unwrap();
            c.execute(
                "INSERT INTO media (media_id, owner_id, post_id, bytes, size, created_ms) VALUES (?1, ?2, ?3, x'50484f544f', 5, 1)",
                rusqlite::params![format!("m-{post}"), owner.id, post],
            )
            .unwrap();
            if held == 1 {
                c.execute(
                    "INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('post', ?1, ?2, 'hidden', 1, 1)",
                    rusqlite::params![post, owner.id],
                )
                .unwrap();
            }
        }
        // A held comment by a member under the post that is not itself held.
        c.execute(
            "INSERT INTO comments (comment_id, post_id, author_id, epoch, body, signature, created_ms)
             VALUES ('c-held', 'p-free', ?1, 1, x'434f4d4d454e54', x'01', 1)",
            [&member.id],
        )
        .unwrap();
        c.execute(
            "INSERT INTO mod_items (kind, item_id, owner_id, state, child_hold, updated_ms) VALUES ('comment', 'c-held', ?1, 'hidden', 1, 1)",
            [&member.id],
        )
        .unwrap();
    });
    assert_eq!(
        s.delete(&owner, &format!("/v1/clubs/{id}")).await.0,
        StatusCode::NO_CONTENT
    );
    let kept: Vec<(String, String)> = s.state.with_db(|db| {
        let c = db.conn();
        let mut st = c
            .prepare("SELECT kind, item_id FROM held_evidence ORDER BY kind, item_id")
            .unwrap();
        let rows = st
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        rows
    });
    assert_eq!(
        kept,
        [
            ("comment".to_string(), "c-held".to_string()),
            ("post".to_string(), "p-held".to_string())
        ],
        "the held post and the held comment are kept; the free post is not"
    );
    let media: Vec<String> = s.state.with_db(|db| {
        let c = db.conn();
        let mut st = c.prepare("SELECT media_id FROM held_media").unwrap();
        let rows = st
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        rows
    });
    assert_eq!(media, ["m-p-held"], "the held post's photo is kept with it");
    let posts: i64 = s.state.with_db(|db| {
        db.conn()
            .query_row("SELECT COUNT(*) FROM posts", [], |r| r.get(0))
            .unwrap()
    });
    assert_eq!(posts, 0, "the club's posts are still deleted");
}

#[tokio::test]
async fn joining_again_changes_nobodys_role() {
    let s = Server::new("club-rejoin");
    let owner = s.person("olga").await;
    let admin = s.person("pete").await;
    let (id, _) = make_club(&s, &owner, true, "open").await;
    let join = format!("/v1/clubs/{id}/join");
    assert_eq!(s.post(&admin, &join, json!({})).await.1["status"], "active");
    assert_eq!(
        s.post(
            &owner,
            &format!("/v1/clubs/{id}/members/pete/make_admin"),
            json!({})
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let told = |v: Value| {
        v["notifications"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|n| n["kind"] == "club_join")
            .count()
    };
    let before = told(s.get(&owner, "/v1/notifications").await.1);
    // An owner who pressed Join became an ordinary member: the club then had no owner, could not
    // be deleted or hidden after reports, and no longer counted as theirs.
    for who in [&owner, &admin] {
        assert_eq!(s.post(who, &join, json!({})).await.1["status"], "active");
    }
    assert_eq!(
        s.get(&owner, "/v1/clubs").await.1["clubs"][0]["role"],
        "owner"
    );
    assert_eq!(
        s.get(&admin, "/v1/clubs").await.1["clubs"][0]["role"],
        "admin"
    );
    assert_eq!(
        told(s.get(&owner, "/v1/notifications").await.1),
        before,
        "nobody new joined"
    );
}

#[tokio::test]
async fn a_message_id_already_used_is_refused_not_answered_as_sent() {
    let s = Server::new("message-ids");
    let a = s.person("yan").await;
    let b = s.person("zoe").await;
    s.profile(&a, true).await;
    s.profile(&b, true).await;
    s.follow(&a, &b).await;
    s.follow(&b, &a).await;
    let key = envelope::new_group_key().unwrap();
    // Two chats between the same two people.
    let (one, two) = (new_id(), new_id());
    for (owner, other, other_name, id) in [(&a, &b, "zoe", &one), (&b, &a, "yan", &two)] {
        let scope = format!("conversation/{id}");
        let start = json!({"id": id, "members": [other_name], "envelopes": [seal(owner, owner, &scope, 1, &key), seal(owner, other, &scope, 1, &key)]});
        assert!(s
            .post(owner, "/v1/conversations", start)
            .await
            .0
            .is_success());
    }
    let mid = new_id();
    let send = |who: &Person, conv: &str| {
        let scope = format!("conversation/{conv}");
        let body = envelope::seal_content(&key, &scope, 1, &mid, b"hello").unwrap();
        let sig = who
            .keys
            .sign(
                signed::MESSAGE_LABEL,
                &signed::chat_message(&mid, conv, 1, &body),
            )
            .unwrap();
        (
            format!("/v1/conversations/{conv}/messages/{mid}"),
            json!({"epoch": 1, "body": b64(&body), "signature": b64(&sig)}),
        )
    };
    let (path, body) = send(&a, &one);
    assert_eq!(s.put(&a, &path, body).await.0, StatusCode::OK);
    // Someone else reusing the id in that chat is told no, not that it was sent.
    let (path, body) = send(&b, &one);
    assert_eq!(s.put(&b, &path, body).await.0, StatusCode::CONFLICT);
    // In another chat it is refused too, never a server error.
    let (path, body) = send(&a, &two);
    assert_eq!(s.put(&a, &path, body).await.0, StatusCode::CONFLICT);
}
