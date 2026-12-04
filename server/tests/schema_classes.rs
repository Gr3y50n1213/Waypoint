//! PLAN.md 12.3: an automated check that the server stores no plaintext personal data.
//!
//! Every column of every table must be listed here with what it holds. A new column fails this
//! test until someone decides what it is, so personal data cannot be added to the server
//! quietly (security audit checklist, item 3). The classes:
//!
//! - Sealed: encrypted on the phone; the server has no key (checked by ffi/tests/operator_view.rs).
//! - SealedUnlessPublic: sealed, except for an item the person posted publicly.
//! - Public: public by the person's own choice (a public profile, route, segment, effort), or
//!   public by design (the account ledger).
//! - Keys: public keys, signatures, hashes and wrapped keys; they hold nothing readable.
//! - Seen: metadata the server must see to work (ids, times, sizes, who follows whom, settings),
//!   each told in docs/what-the-server-sees.md.
//! - Own: the server's own bookkeeping (limits, expiry times, work queues).
//! - Empty: no longer written, and emptied at start; kept so an older server can still open
//!   the database after a rollback.
//!
//! There is no class for readable personal content: a column that would hold some cannot be
//! listed until the design changes.
//!
//! Tables made only with clustering on (cluster.rs) are classified in `CLUSTER_COLUMNS` and
//! checked on a cluster node: the write log carries copies of the rows above, and never a row of
//! a node-local table (who reported whom stays on the node that took the report).
//!
//! Longer than the usual 400 lines on purpose: it is one table with a line per class of column.

mod common;
use axum::http::StatusCode;
use common::*;
use serde_json::json;
use waypoint_core::signed;

#[derive(Debug, Clone, Copy, PartialEq)]
enum Class {
    Sealed,
    SealedUnlessPublic,
    Public,
    Keys,
    Seen,
    Own,
    Empty,
}
use Class::*;

/// (table, class, columns). A table may appear more than once, one line per class.
const COLUMNS: &[(&str, Class, &[&str])] = &[
    ("account_email", Seen, &["account_id", "email", "verified"]),
    ("account_email", Keys, &["code_hash"]),
    (
        "account_email",
        Own,
        &["code_expires_ms", "attempts", "sends", "window_ms"],
    ),
    // The OPAQUE password file cannot give back the password; the recovery check is a check
    // value of an 11-group random key, too strong to guess.
    ("accounts", Seen, &["account_id", "created_ms", "suspended"]),
    ("accounts", Public, &["username"]),
    ("accounts", Keys, &["password_file", "recovery_check"]),
    ("accounts", Sealed, &["key_bundle", "recovery_bundle"]),
    ("accounts", Own, &["kdf_version"]),
    (
        "appeals",
        Seen,
        &["kind", "item_id", "account_id", "made_ms", "outcome"],
    ),
    (
        "blobs",
        Seen,
        &[
            "account_id",
            "blob_id",
            "kind",
            "seq",
            "size",
            "deleted",
            "updated_ms",
            "counter",
            "withdrawn",
        ],
    ),
    ("blobs", Sealed, &["wrapped_key", "body"]),
    ("blobs", Keys, &["tombstone"]),
    ("blocks", Seen, &["blocker_id", "blocked_id", "created_ms"]),
    (
        "challenge_entries",
        Seen,
        &["challenge_id", "account_id", "updated_ms"],
    ),
    ("challenge_entries", Public, &["display_name", "value"]),
    ("challenge_entries", Keys, &["signature"]),
    // A private club's challenge keeps its title only sealed (security audit M6).
    (
        "challenges",
        Seen,
        &[
            "challenge_id",
            "owner_id",
            "club_id",
            "kind",
            "sport",
            "target",
            "starts_ms",
            "ends_ms",
            "created_ms",
            "hidden",
            "title_epoch",
        ],
    ),
    ("challenges", Public, &["title"]),
    ("challenges", Sealed, &["title_sealed"]),
    ("challenges", Keys, &["signature"]),
    ("cheers", Seen, &["post_id", "account_id", "created_ms"]),
    (
        "child_holds",
        Seen,
        &[
            "hold_id",
            "kind",
            "item_id",
            "reporter_id",
            "started_ms",
            "until_ms",
            "outcome",
            "ended_ms",
            "owner_id",
        ],
    ),
    ("closed_mailboxes", Seen, &["mailbox", "owner_id"]),
    (
        "club_members",
        Seen,
        &["club_id", "account_id", "role", "status", "since_ms"],
    ),
    // A private club's name and description are empty here and kept only sealed (audit H2).
    (
        "clubs",
        Seen,
        &[
            "club_id",
            "is_public",
            "join_policy",
            "anchor",
            "created_ms",
            "updated_ms",
            "hidden",
            "info_epoch",
        ],
    ),
    ("clubs", Public, &["name", "description"]),
    ("clubs", Keys, &["public_key"]),
    ("clubs", Sealed, &["info_sealed"]),
    ("co_reports", Seen, &["a", "b", "at_ms"]),
    (
        "comments",
        Seen,
        &[
            "comment_id",
            "post_id",
            "author_id",
            "epoch",
            "created_ms",
            "hidden",
        ],
    ),
    ("comments", SealedUnlessPublic, &["body"]),
    ("comments", Keys, &["signature"]),
    (
        "conv_members",
        Seen,
        &[
            "conv_id",
            "account_id",
            "role",
            "joined_ms",
            "muted",
            "receipts",
            "read_seq",
            "cleared_seq",
            "accepted",
            "invited_by",
        ],
    ),
    (
        "conversations",
        Seen,
        &["conv_id", "kind", "created_by", "created_ms", "next_seq"],
    ),
    ("device_trust", Seen, &["account_id"]),
    ("device_trust", Keys, &["device_fp"]),
    ("effort_flags", Seen, &["effort_id", "account_id"]),
    (
        "efforts",
        Seen,
        &[
            "effort_id",
            "segment_id",
            "account_id",
            "created_ms",
            "hidden",
        ],
    ),
    ("efforts", Public, &["elapsed_ms", "day", "display_name"]),
    ("efforts", Keys, &["signature"]),
    (
        "events",
        Seen,
        &[
            "event_id",
            "owner_id",
            "club_id",
            "audience",
            "epoch",
            "starts_ms",
            "ends_ms",
            "created_ms",
            "hidden",
            "signed_by",
        ],
    ),
    ("events", SealedUnlessPublic, &["body"]),
    ("events", Keys, &["signature"]),
    ("feed_tokens", Seen, &["owner_id", "epoch"]),
    ("feed_tokens", Keys, &["hash", "signature"]),
    (
        "follows",
        Seen,
        &["follower_id", "followee_id", "accepted", "created_ms"],
    ),
    (
        "group_keys",
        Seen,
        &["scope", "epoch", "member_id", "created_ms", "sealed_by"],
    ),
    ("group_keys", Sealed, &["envelope"]),
    (
        "group_scopes",
        Seen,
        &["scope", "owner_id", "epoch", "needs_rotation", "updated_ms"],
    ),
    ("health_backup_off", Seen, &["account_id", "since_ms"]),
    ("health_backup_cycles", Seen, &["account_id", "cycles"]),
    (
        "held_evidence",
        Seen,
        &[
            "kind",
            "item_id",
            "post_id",
            "author_id",
            "epoch",
            "created_ms",
            "copied_ms",
            // A yes or no: whether this copy was readable by the server when it was taken.
            "readable",
        ],
    ),
    // The storage pool (ADR 0035): nodes, backup versions, copies and drop orders. A copy's key
    // unlocks only that locked copy of a backup the phone already sealed.
    ("pool_nodes", Keys, &["node_id", "public_key"]),
    ("pool_nodes", Seen, &["operator", "offered"]),
    ("pool_nodes", Own, &["state", "asked_ms", "decided_ms"]),
    ("pool_backups", Own, &["name", "parts", "size", "made_ms"]),
    ("pool_backups", Keys, &["key_id"]),
    (
        "pool_copies",
        Seen,
        &["piece_id", "name", "part", "node_id"],
    ),
    ("pool_copies", Keys, &["root"]),
    (
        "pool_copies",
        Own,
        &["len", "state", "placed_ms", "checked_ms", "served"],
    ),
    ("pool_seen", Keys, &["node_id"]),
    ("pool_seen", Own, &["counter", "seen_ms", "free"]),
    ("pool_drops", Seen, &["piece_id", "node_id"]),
    ("pool_drops", Own, &["since_ms"]),
    // Child-safety cases to report to NCMEC: the kind and id of the item and how sending is going.
    // No content; last_error is one of a fixed set of phrases (cybertip.rs `phrase`).
    (
        "cybertip_cases",
        Seen,
        &[
            "case_id",
            "kind",
            "item_id",
            "state",
            "report_id",
            "created_ms",
            "done_ms",
        ],
    ),
    (
        "cybertip_cases",
        Own,
        &["attempts", "attention", "next_ms", "last_error"],
    ),
    ("held_evidence", SealedUnlessPublic, &["body"]),
    ("held_evidence", Keys, &["signature"]),
    (
        "held_media",
        Seen,
        &["media_id", "post_id", "size", "created_ms", "copied_ms"],
    ),
    ("held_media", SealedUnlessPublic, &["bytes"]),
    ("hold_starters", Seen, &["hold_id", "reporter_id"]),
    ("identities", Seen, &["account_id", "created_ms"]),
    ("identities", Keys, &["public", "claim"]),
    ("identities", Sealed, &["sealed"]),
    ("inbox", Seen, &["id", "recipient_id", "created_ms"]),
    ("inbox", Sealed, &["note"]),
    ("invites", Seen, &["used_by"]),
    ("invites", Keys, &["code_hash"]),
    ("invites", Own, &["created_ms", "expires_ms", "used_ms"]),
    (
        "item_versions",
        Seen,
        &["kind", "item_id", "owner_id", "version", "deleted"],
    ),
    ("item_versions", Keys, &["stamp", "deletion"]),
    (
        "ledger_entries",
        Public,
        &["idx", "account_id", "day", "leaf", "entry"],
    ),
    ("ledger_heads", Public, &["size", "time_ms", "signed"]),
    ("ledger_labels", Public, &["label", "account_id"]),
    ("ledger_state", Public, &["account_id", "state"]),
    (
        "live_shares",
        Seen,
        &["share_id", "owner_id", "created_ms", "last_ms"],
    ),
    ("live_updates", Seen, &["share_id", "seq", "time_ms"]),
    ("live_updates", Sealed, &["body"]),
    ("live_viewers", Seen, &["share_id", "viewer_id"]),
    ("live_viewers", Sealed, &["envelope"]),
    (
        "mailboxes",
        Seen,
        &["mailbox", "epoch", "owner_id", "created_ms"],
    ),
    ("mailboxes", Sealed, &["envelope"]),
    (
        "media",
        Seen,
        &["media_id", "owner_id", "post_id", "size", "created_ms"],
    ),
    ("media", SealedUnlessPublic, &["bytes"]),
    ("media_spent", Own, &["media_id", "spent_ms"]),
    (
        "message_stops",
        Seen,
        &["reporter_id", "sender_id", "created_ms"],
    ),
    (
        "messages",
        Seen,
        &[
            "conv_id",
            "seq",
            "message_id",
            "sender_id",
            "epoch",
            "created_ms",
        ],
    ),
    ("messages", Sealed, &["body"]),
    ("messages", Keys, &["signature"]),
    (
        "mod_items",
        Seen,
        &[
            "kind",
            "item_id",
            "owner_id",
            "score",
            "state",
            "child_hold",
            "updated_ms",
            "rule",
            "due_ms",
            "decided",
        ],
    ),
    (
        "mod_log",
        Seen,
        &["id", "at_ms", "kind", "item_id", "action", "why"],
    ),
    (
        "notifications",
        Seen,
        &[
            "id",
            "account_id",
            "kind",
            "actor_id",
            "target",
            "created_ms",
            "read",
            "rule",
            "decided",
        ],
    ),
    (
        "passkeys",
        Seen,
        &[
            "credential_id",
            "account_id",
            "alg",
            "sign_count",
            "name",
            "created_ms",
            "last_used_ms",
        ],
    ),
    ("passkeys", Keys, &["public_key"]),
    ("passkeys", Sealed, &["bundle"]),
    // Fingerprints and copies of photos from public posts only, whose keys are in the post.
    ("photo_marks", Public, &["mark"]),
    ("photo_marks", Seen, &["kind", "item_id", "made_ms"]),
    ("photo_match_blurs", Seen, &["post_id", "source_id"]),
    ("photo_seen", Own, &["media_id", "seen_ms"]),
    ("photo_work", Own, &["job", "post_id", "queued_ms"]),
    ("photo_work_photos", Seen, &["post_id", "media_id"]),
    ("photo_work_photos", Public, &["media_key", "sealed"]),
    (
        "posts",
        Seen,
        &[
            "post_id",
            "owner_id",
            "kind",
            "audience",
            "epoch",
            "created_ms",
            "updated_ms",
            "hidden",
        ],
    ),
    ("posts", SealedUnlessPublic, &["body"]),
    ("posts", Keys, &["signature"]),
    // A private profile's bio, photo and cover are kept only locked for its followers.
    (
        "profiles",
        Seen,
        &[
            "account_id",
            "is_public",
            "findable",
            "photo_rev",
            "updated_ms",
            "followers_shown",
            "following_shown",
            "requests_shown",
            "avatar_epoch",
            "cover_epoch",
            "bio_locked_epoch",
            "medals_locked_epoch",
        ],
    ),
    (
        "profiles",
        Public,
        &["display_name", "bio", "medals_shown", "badge_club"],
    ),
    ("profiles", SealedUnlessPublic, &["avatar", "cover"]),
    (
        "profiles",
        Sealed,
        &["bio_sealed", "bio_locked", "medals_locked"],
    ),
    ("public_routes", Seen, &["owner_id", "hidden"]),
    (
        "public_routes",
        Public,
        &[
            "route_id",
            "name",
            "sport",
            "body",
            "distance_m",
            "min_lat",
            "min_lon",
            "max_lat",
            "max_lon",
            "created_ms",
        ],
    ),
    ("public_routes", Keys, &["signature"]),
    (
        "push_targets",
        Seen,
        &[
            "target_id",
            "account_id",
            "kind",
            "endpoint",
            "created_ms",
            "failures",
        ],
    ),
    ("push_targets", Keys, &["token_hash"]),
    (
        "reporter_stats",
        Seen,
        &["account_id", "upheld", "overturned"],
    ),
    (
        "reports",
        Seen,
        &[
            "report_id",
            "reporter_id",
            "target_kind",
            "target_id",
            "reason",
            "created_ms",
            "status",
            "code",
            "weight",
            "phone_check",
            "child_ok",
            "settled_ms",
            "credited",
            "target_owner",
        ],
    ),
    // What an older app sent of a sealed item it reported (safety.rs): dropped since the goals
    // check of 2026-11-25, and anything kept before is emptied at start (db.rs).
    ("reports", Empty, &["revealed"]),
    (
        "rsvps",
        Seen,
        &["event_id", "account_id", "status", "updated_ms"],
    ),
    ("segments", Seen, &["owner_id", "hidden"]),
    (
        "segments",
        Public,
        &[
            "segment_id",
            "name",
            "sport",
            "geometry",
            "distance_m",
            "min_lat",
            "min_lon",
            "max_lat",
            "max_lon",
            "created_ms",
        ],
    ),
    ("segments", Keys, &["signature"]),
    (
        "sessions",
        Seen,
        &[
            "account_id",
            "created_ms",
            "expires_ms",
            "via",
            "device_name",
            "last_seen_ms",
        ],
    ),
    ("sessions", Keys, &["token_hash", "device_fp"]),
    (
        "strikes",
        Seen,
        &[
            "strike_id",
            "account_id",
            "kind",
            "item_id",
            "given_ms",
            "cleared",
        ],
    ),
    ("verdicts", Seen, &["kind", "item_id", "hidden", "version"]),
    ("verdicts", Keys, &["node", "signature"]),
];

#[tokio::test]
async fn every_stored_column_is_classified() {
    let s = Server::new("schema");
    let conn = rusqlite::Connection::open(s.dir.join("waypoint.db")).unwrap();
    let tables: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    let mut stored = Vec::new();
    for t in &tables {
        let cols: Vec<String> = conn
            .prepare(&format!("SELECT name FROM pragma_table_info('{t}')"))
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        for c in cols {
            stored.push(format!("{t}.{c}"));
        }
    }
    let listed: Vec<(String, Class)> = COLUMNS
        .iter()
        .flat_map(|(t, class, cols)| cols.iter().map(move |c| (format!("{t}.{c}"), *class)))
        .collect();
    let missing: Vec<&String> = stored
        .iter()
        .filter(|c| !listed.iter().any(|(l, _)| l == *c))
        .collect();
    let stale: Vec<&String> = listed
        .iter()
        .map(|(l, _)| l)
        .filter(|l| !stored.contains(l))
        .collect();
    let mut twice: Vec<&String> = listed
        .iter()
        .map(|(l, _)| l)
        .filter(|l| listed.iter().filter(|(m, _)| m == *l).count() > 1)
        .collect();
    twice.dedup();
    assert!(
        missing.is_empty() && stale.is_empty() && twice.is_empty(),
        "columns not classified: {missing:#?}\nlisted but not stored: {stale:#?}\nlisted twice: {twice:#?}"
    );
}

/// The tables a node adds when it joins a cluster (cluster.rs SCHEMA).
const CLUSTER_COLUMNS: &[(&str, Class, &[&str])] = &[
    // Copies of rows of the tables above, as they were classified there, in the same database.
    ("cluster_log", Own, &["seq", "term", "created_ms"]),
    ("cluster_log", Seen, &["changeset"]),
    ("cluster_state", Own, &["k", "v"]),
    ("cluster_changes", Own, &["id", "tbl", "pk"]),
    ("cluster_quiet", Own, &["one"]),
];

#[tokio::test]
async fn on_a_cluster_node_the_log_is_classified_and_carries_no_report() {
    let s = Server::new("schema-cluster");
    s.state.cluster_primary(1).unwrap();
    let owner = s.person("troll").await;
    let reporter = s.person("rae").await;
    let id = new_id();
    let body = br#"{"text":"spam"}"#;
    let sig = owner
        .keys
        .sign(
            signed::POST_LABEL,
            &signed::post(&id, "note", "public", 0, body),
        )
        .unwrap();
    let (st, _) = s
        .put(
            &owner,
            &format!("/v1/posts/{id}"),
            json!({"kind": "note", "audience": "public", "epoch": 0, "body": b64(body), "signature": b64(&sig)}),
        )
        .await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, _) = s
        .post(
            &reporter,
            "/v1/reports",
            json!({"kind": "post", "id": id, "reason": "Spam", "code": "spam"}),
        )
        .await;
    assert_eq!(st, StatusCode::CREATED);

    let conn = rusqlite::Connection::open(s.dir.join("waypoint.db")).unwrap();
    for (t, _, cols) in CLUSTER_COLUMNS {
        let stored: Vec<String> = conn
            .prepare(&format!("SELECT name FROM pragma_table_info('{t}')"))
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert!(!stored.is_empty(), "{t} exists on a cluster node");
        let listed: Vec<&str> = CLUSTER_COLUMNS
            .iter()
            .filter(|(u, _, _)| u == t)
            .flat_map(|(_, _, c)| c.iter().copied())
            .collect();
        for c in &stored {
            assert!(listed.contains(&c.as_str()), "{t}.{c} not classified");
        }
        for c in *cols {
            assert!(
                stored.iter().any(|x| x == c),
                "{t}.{c} listed but not stored"
            );
        }
    }
    let log = s.state.cluster_log(0, 10_000).unwrap();
    assert!(!log.is_empty(), "the post was logged");
    for (_, seq, cs) in &log {
        for local in waypoint_server::cluster::NODE_LOCAL {
            assert!(
                !waypoint_server::cluster::touches(cs, local),
                "log entry {seq} carries {local}"
            );
        }
    }
    assert!(log
        .iter()
        .any(|(_, _, cs)| waypoint_server::cluster::touches(cs, "posts")));
}
