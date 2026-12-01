//! Bluetooth sensor messages through the same interface the phone uses (sensor_parse): values in
//! plain units, and cadence and speed carried across messages by the state the phone keeps.

use serde_json::{json, Value};
use waypoint_ffi::api::dispatch;

fn call(args: Value) -> Value {
    serde_json::from_str(&dispatch("sensor_parse", &args.to_string())).unwrap()
}
fn ok(args: Value) -> Value {
    let r = call(args);
    assert!(r.get("err").is_none(), "failed: {r}");
    r["ok"].clone()
}
fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

#[test]
fn heart_rate_through_the_one_call() {
    assert_eq!(ok(json!({"kind": "hr", "hex": "0096"}))["heart_bpm"], 150);
    // Off the skin: no value rather than a wrong one.
    assert!(ok(json!({"kind": "hr", "hex": "0496"}))["heart_bpm"].is_null());
}

#[test]
fn a_cadence_sensor_across_messages_with_the_state_kept_by_the_phone() {
    // Crank data only: 100 revolutions at t = 0.
    let first = ok(json!({"kind": "cadence_speed", "hex": hex(&[0b10, 100, 0, 0, 0])}));
    assert!(
        first["cadence_rpm"].is_null(),
        "one reading: nothing to compare yet"
    );
    let state = first["crank"].clone();
    // 3 more in 2 s (2048 ticks of 1/1024 s): 90 rpm.
    let second = ok(
        json!({"kind": "cadence_speed", "hex": hex(&[0b10, 103, 0, 0x00, 0x08]), "crank": state}),
    );
    assert!((second["cadence_rpm"].as_f64().unwrap() - 90.0).abs() < 1e-9);
    // Pedalling stops: after a few repeats it says 0, not the last cadence.
    let mut s = second["crank"].clone();
    let mut last = Value::Null;
    for _ in 0..3 {
        let r = ok(
            json!({"kind": "cadence_speed", "hex": hex(&[0b10, 103, 0, 0x00, 0x08]), "crank": s}),
        );
        s = r["crank"].clone();
        last = r["cadence_rpm"].clone();
    }
    assert_eq!(last.as_f64(), Some(0.0));
}

#[test]
fn wheel_speed_uses_the_wheel_given() {
    let mut d = vec![0b01];
    d.extend(1000u32.to_le_bytes());
    d.extend(0u16.to_le_bytes());
    let a = ok(json!({"kind": "cadence_speed", "hex": hex(&d), "wheel_m": 2.0}));
    let mut e = vec![0b01];
    e.extend(1005u32.to_le_bytes());
    e.extend(1024u16.to_le_bytes()); // 5 turns in 1 s
    let b =
        ok(json!({"kind": "cadence_speed", "hex": hex(&e), "wheel": a["wheel"], "wheel_m": 2.0}));
    assert!((b["speed_ms"].as_f64().unwrap() - 10.0).abs() < 1e-9);
}

#[test]
fn a_treadmill_and_a_footpod_in_plain_units() {
    let flags: u16 = (1 << 2) | (1 << 3);
    let mut d = flags.to_le_bytes().to_vec();
    d.extend(1080u16.to_le_bytes());
    d.extend([0xB8, 0x0B, 0x00]);
    d.extend(20i16.to_le_bytes());
    d.extend(0i16.to_le_bytes());
    let t = ok(json!({"kind": "treadmill", "hex": hex(&d)}));
    assert!((t["speed_ms"].as_f64().unwrap() - 3.0).abs() < 1e-9);
    assert_eq!(t["distance_m"].as_f64(), Some(3000.0));
    assert_eq!(t["incline_pct"].as_f64(), Some(2.0));
    assert!(t.get("heart_bpm").is_none(), "absent fields are left out");

    let mut f = vec![0b010];
    f.extend((3 * 256u16).to_le_bytes());
    f.push(170);
    f.extend(1000u32.to_le_bytes());
    let p = ok(json!({"kind": "footpod", "hex": hex(&f)}));
    assert_eq!(p["cadence_spm"], 170);
    assert_eq!(p["distance_m"].as_f64(), Some(100.0));
}

#[test]
fn bad_input_is_refused_not_guessed() {
    assert!(call(json!({"kind": "treadmill", "hex": "00"}))["err"].is_string());
    assert!(call(json!({"kind": "toaster", "hex": "00"}))["err"]
        .as_str()
        .unwrap()
        .contains("unknown"));
    assert!(call(json!({"kind": "hr", "hex": "0"}))["err"].is_string());
}

#[test]
fn gym_machines_in_plain_units() {
    // A rowing machine: strokes a minute as cadence, distance and power from the machine.
    let flags: u16 = (1 << 2) | (1 << 5);
    let mut d = flags.to_le_bytes().to_vec();
    d.push(48); // 24 strokes a minute
    d.extend_from_slice(&50u16.to_le_bytes());
    d.extend_from_slice(&[0xF4, 0x01, 0x00]); // 500 m
    d.extend_from_slice(&200i16.to_le_bytes());
    let r = ok(json!({"kind": "rower", "hex": hex(&d)}));
    assert_eq!(r["cadence_rpm"], 24.0);
    assert_eq!(r["distance_m"], 500.0);
    assert_eq!(r["power_w"], 200);
    // A cross trainer (three flag bytes) and a stair climber, which gives no distance.
    let ct = ok(json!({"kind": "cross_trainer", "hex": "050000c80000"}));
    assert_eq!(ct["distance_m"], 200.0);
    let st = ok(json!({"kind": "stair", "hex": "00000a00"}));
    assert_eq!(st["floors"], 10);
    assert!(st.get("distance_m").is_none());
}
