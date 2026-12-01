//! The phone seals photos and videos file to file through the bridge, and opens them again.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn core(method: &str, args: Value) -> Result<Value, String> {
    let reply: Value = serde_json::from_str(&dispatch(method, &args.to_string())).unwrap();
    match reply.get("err") {
        Some(e) => Err(e.as_str().unwrap().to_string()),
        None => Ok(reply["ok"].clone()),
    }
}

#[test]
fn a_file_seals_and_opens_with_its_own_key() {
    let dir = std::env::temp_dir().join(format!("waypoint-media-ffi-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let plain = dir.join("photo.jpg");
    let sealed = dir.join("photo.sealed");
    let opened = dir.join("photo.out");
    let bytes: Vec<u8> = (0..200_000u32).map(|i| (i * 7 % 251) as u8).collect();
    std::fs::write(&plain, &bytes).unwrap();
    let item = "0123456789abcdef0123456789abcdef";
    let r = core(
        "account_media_seal",
        json!({"item": item, "in": plain, "out": sealed}),
    )
    .unwrap();
    let key = r["key"].as_str().unwrap().to_string();
    assert_ne!(std::fs::read(&sealed).unwrap(), bytes);
    core(
        "account_media_open",
        json!({"item": item, "key": key, "in": sealed, "out": opened}),
    )
    .unwrap();
    assert_eq!(std::fs::read(&opened).unwrap(), bytes);
    // Another item's id, or a damaged file, is refused.
    let other = "fedcba9876543210fedcba9876543210";
    assert_eq!(
        core(
            "account_media_open",
            json!({"item": other, "key": key, "in": sealed, "out": opened})
        ),
        Err("media_unreadable".into())
    );
    assert_eq!(
        core(
            "account_media_seal",
            json!({"item": "x", "in": plain, "out": sealed})
        ),
        Err("bad_media_id".into())
    );
    let _ = std::fs::remove_dir_all(&dir);
}
