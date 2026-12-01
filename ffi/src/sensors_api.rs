//! Bluetooth sensor messages to plain values for the phone (core sensors.rs and ble.rs): one call,
//! "sensor_parse", for every kind. Cadence and speed from cadence sensors and power meters need two
//! readings in a row: the phone keeps the small state this returns ("crank", "wheel") and passes it
//! back with the next message, so all the arithmetic stays in the tested core.

use serde_json::{json, Map, Value};
use waypoint_core::ble;
use waypoint_core::sensors::{self, RevRate, Revolutions};

/// A road bike's wheel (700 x 25c), when the person has not given theirs.
const DEFAULT_WHEEL_M: f64 = 2.105;

fn bytes(hex: &str) -> Result<Vec<u8>, String> {
    if !hex.len().is_multiple_of(2) || !hex.is_ascii() {
        return Err("hex must have an even number of characters".into());
    }
    (0..hex.len() / 2)
        .map(|i| {
            u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).map_err(|_| "not valid hex".to_string())
        })
        .collect()
}

fn state_of(v: Option<&Value>) -> (Option<Revolutions>, u32) {
    let Some(v) = v else { return (None, 0) };
    let last = match (
        v.get("count").and_then(Value::as_u64),
        v.get("time").and_then(Value::as_u64),
    ) {
        (Some(c), Some(t)) => Some(Revolutions {
            count: c as u32,
            time: t as u16,
        }),
        _ => None,
    };
    (
        last,
        v.get("unchanged").and_then(Value::as_u64).unwrap_or(0) as u32,
    )
}

/// Feeds one reading through a rate counter rebuilt from the state the phone kept. Returns the
/// revolutions per second (when known) and the state to keep.
fn rate(
    prev: Option<&Value>,
    now: Revolutions,
    ticks_per_s: f64,
    bits: u32,
) -> (Option<f64>, Value) {
    let (last, unchanged) = state_of(prev);
    let mut r = RevRate::resume(ticks_per_s, bits, last, unchanged);
    let rps = r.push(now);
    let (last, unchanged) = r.state();
    let last = last.unwrap_or(now);
    (
        rps,
        json!({"count": last.count, "time": last.time, "unchanged": unchanged}),
    )
}

pub(crate) fn parse(a: &Value) -> Result<Value, String> {
    let kind = a
        .get("kind")
        .and_then(Value::as_str)
        .ok_or("missing 'kind'")?;
    let data = bytes(
        a.get("hex")
            .and_then(Value::as_str)
            .ok_or("missing 'hex'")?,
    )?;
    let bad = || format!("not a {kind} message");
    let mut out = Map::new();
    let mut put = |k: &str, v: Value| {
        if !v.is_null() {
            out.insert(k.into(), v);
        }
    };
    match kind {
        "hr" => {
            let s = ble::parse_heart_rate(&data).ok_or_else(bad)?;
            if s.is_usable() {
                put("heart_bpm", json!(s.bpm));
            }
        }
        "footpod" => {
            let f = sensors::parse_footpod(&data).ok_or_else(bad)?;
            put("speed_ms", json!(f.speed_ms));
            put("cadence_spm", json!(f.cadence_spm));
            put("stride_m", json!(f.stride_m));
            put("distance_m", json!(f.distance_m));
            put("running", json!(f.running));
        }
        "cadence_speed" => {
            let c = sensors::parse_cadence_speed(&data).ok_or_else(bad)?;
            if let Some(crank) = c.crank {
                let (rps, st) = rate(a.get("crank"), crank, 1024.0, 16);
                put("cadence_rpm", json!(rps.map(|r| r * 60.0)));
                put("crank", st);
            }
            if let Some(wheel) = c.wheel {
                let circ = a
                    .get("wheel_m")
                    .and_then(Value::as_f64)
                    .filter(|w| (1.0..=3.5).contains(w))
                    .unwrap_or(DEFAULT_WHEEL_M);
                let (rps, st) = rate(a.get("wheel"), wheel, 1024.0, 32);
                put("speed_ms", json!(rps.map(|r| r * circ)));
                put("wheel", st);
            }
        }
        "power" => {
            let p = sensors::parse_power(&data).ok_or_else(bad)?;
            put("power_w", json!(p.power_w.max(0)));
            put("balance_pct", json!(p.balance_pct));
            if let Some(crank) = p.crank {
                let (rps, st) = rate(a.get("crank"), crank, 1024.0, 16);
                put("cadence_rpm", json!(rps.map(|r| r * 60.0)));
                put("crank", st);
            }
        }
        "treadmill" => {
            let t = sensors::parse_treadmill(&data).ok_or_else(bad)?;
            put("speed_ms", json!(t.speed_ms));
            put("distance_m", json!(t.distance_m));
            put("incline_pct", json!(t.incline_pct));
            put("elevation_gain_m", json!(t.elevation_gain_m));
            put("heart_bpm", json!(t.heart_bpm));
            put("power_w", json!(t.power_w.map(|w| w.max(0))));
        }
        "rower" => {
            let r = sensors::parse_rower(&data).ok_or_else(bad)?;
            put("speed_ms", json!(r.speed_ms));
            put("distance_m", json!(r.distance_m));
            // Strokes a minute, shown as the rowing cadence.
            put("cadence_rpm", json!(r.stroke_rate));
            put("power_w", json!(r.power_w.map(|w| w.max(0))));
            put("heart_bpm", json!(r.heart_bpm));
        }
        "cross_trainer" => {
            let c = sensors::parse_cross_trainer(&data).ok_or_else(bad)?;
            put("speed_ms", json!(c.speed_ms));
            put("distance_m", json!(c.distance_m));
            put("cadence_rpm", json!(c.steps_per_min));
            put("power_w", json!(c.power_w.map(|w| w.max(0))));
            put("heart_bpm", json!(c.heart_bpm));
        }
        "stair" => {
            let s = sensors::parse_stair_climber(&data).ok_or_else(bad)?;
            put("floors", json!(s.floors));
            put("cadence_rpm", json!(s.steps_per_min));
            put("elevation_gain_m", json!(s.elevation_gain_m));
            put("heart_bpm", json!(s.heart_bpm));
        }
        "bike" => {
            let b = sensors::parse_indoor_bike(&data).ok_or_else(bad)?;
            put("speed_ms", json!(b.speed_ms));
            put("cadence_rpm", json!(b.cadence_rpm));
            put("distance_m", json!(b.distance_m));
            put("power_w", json!(b.power_w.map(|w| w.max(0))));
            put("heart_bpm", json!(b.heart_bpm));
        }
        other => return Err(format!("unknown sensor kind '{other}'")),
    }
    Ok(Value::Object(out))
}
