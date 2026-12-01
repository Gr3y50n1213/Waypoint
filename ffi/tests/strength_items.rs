//! Strength routines and your own exercises through the JSON interface: kept as sealed items,
//! offered to sync like activities, and refused when they are not what they claim to be.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn call(method: &str, args: Value) -> Value {
    serde_json::from_str(&dispatch(method, &args.to_string())).unwrap()
}
fn ok(method: &str, args: Value) -> Value {
    let r = call(method, args);
    assert!(r.get("err").is_none(), "{method} failed: {r}");
    r["ok"].clone()
}

const KEY: &str = "0f0e0d0c0b0a09080706050403020100ffeeddccbbaa99887766554433221100";

#[test]
fn routines_are_kept_listed_synced_and_deleted() {
    let dir = std::env::temp_dir().join(format!(
        "waypoint-ffi-{}-strength-items",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("w.db").to_string_lossy().to_string();
    let routine = json!({"type": "routine", "v": 1, "name": "Push day", "exercises": []});
    let id = ok(
        "strength_put",
        json!({"db": db, "key_hex": KEY, "item": routine}),
    )["id"]
        .as_str()
        .unwrap()
        .to_string();
    // Changed under the same id: replaced, not added.
    let renamed = json!({"type": "routine", "v": 1, "name": "Push A", "exercises": []});
    ok(
        "strength_put",
        json!({"db": db, "key_hex": KEY, "id": id, "item": renamed}),
    );
    let mine = json!({"type": "exercise", "v": 1, "id": "own:1", "name": "Sled push"});
    ok(
        "strength_put",
        json!({"db": db, "key_hex": KEY, "item": mine}),
    );
    let list = ok("strength_list", json!({"db": db, "key_hex": KEY}));
    let list = list.as_array().unwrap();
    assert_eq!(list.len(), 2);
    let names: Vec<_> = list.iter().map(|x| x["item"]["name"].clone()).collect();
    assert!(names.contains(&json!("Push A")) && names.contains(&json!("Sled push")));

    // Both are offered for backup, as kind "strength".
    ok(
        "sync_begin",
        json!({"db": db, "key_hex": KEY, "account_id": "a"}),
    );
    let pending = ok("sync_pending", json!({"db": db, "key_hex": KEY}));
    let kinds: Vec<_> = pending["uploads"]
        .as_array()
        .unwrap()
        .iter()
        .map(|u| u["kind"].clone())
        .collect();
    assert_eq!(kinds, vec![json!("strength"), json!("strength")]);

    // A kind from a newer app is skipped, never an error that stops the sync.
    let decided = ok(
        "sync_decide",
        json!({"db": db, "key_hex": KEY, "kind": "yoga_plan", "id": id, "seq": 9, "deleted": false}),
    );
    assert_eq!(decided["action"], "skip");

    // Anything that is not a routine or an exercise is refused.
    let bad = call(
        "strength_put",
        json!({"db": db, "key_hex": KEY, "item": {"type": "activity"}}),
    );
    assert!(bad.get("err").is_some());

    ok(
        "strength_delete",
        json!({"db": db, "key_hex": KEY, "id": id}),
    );
    assert_eq!(
        ok("strength_list", json!({"db": db, "key_hex": KEY}))
            .as_array()
            .unwrap()
            .len(),
        1
    );
    // Only the item still here is offered.
    let pending = ok("sync_pending", json!({"db": db, "key_hex": KEY}));
    assert_eq!(pending["uploads"].as_array().unwrap().len(), 1);
    let _ = std::fs::remove_dir_all(&dir);
}
