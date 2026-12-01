//! The automatic check for explicit photos (docs/design-content-check.md, approved by the owner
//! 2026-11-16): NudeNet 320n, run on the phone with tract (pure Rust). The phone's platform code
//! shrinks the photo to 320 × 320 (padded at the right and bottom with black, as NudeNet does)
//! and sends its RGB bytes; nothing about the photo or the score leaves the phone.
//!
//! The rule: a photo counts as explicit when a genital, anus, female breast or buttocks is
//! found *exposed* with enough confidence, after NudeNet's own overlap rule: genitals and anus
//! from [`EXPLICIT_AT`], breasts and buttocks from [`PARTIAL_AT`]. Covered parts, bellies,
//! feet, armpits and male chests never count, so swimwear, sports bras and shirtless runners
//! pass. Measured on 824 sports photos (2026-11-16): the only false flags were a man's chest
//! read as a breast and a bodybuilder's posing suit, at 0.59 to 0.62; none at 0.7.

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};
use tract_onnx::prelude::*;

/// The side of the square the model reads.
pub const SIZE: usize = 320;
/// Confidence from which exposed genitals or anus count (measured, see the module comment).
pub const EXPLICIT_AT: f32 = 0.6;
/// Confidence from which exposed breasts or buttocks count: higher, as swimwear, posing suits
/// and bare male chests score up to about 0.62 on these.
pub const PARTIAL_AT: f32 = 0.7;
/// NudeNet's candidate and overlap limits (its `_postprocess`).
const CANDIDATE_AT: f32 = 0.2;
const NMS_SCORE: f32 = 0.25;
const NMS_IOU: f32 = 0.45;

const LABELS: [&str; 18] = [
    "FEMALE_GENITALIA_COVERED",
    "FACE_FEMALE",
    "BUTTOCKS_EXPOSED",
    "FEMALE_BREAST_EXPOSED",
    "FEMALE_GENITALIA_EXPOSED",
    "MALE_BREAST_EXPOSED",
    "ANUS_EXPOSED",
    "FEET_EXPOSED",
    "BELLY_COVERED",
    "FEET_COVERED",
    "ARMPITS_COVERED",
    "ARMPITS_EXPOSED",
    "FACE_MALE",
    "BELLY_EXPOSED",
    "MALE_GENITALIA_EXPOSED",
    "ANUS_COVERED",
    "FEMALE_BREAST_COVERED",
    "BUTTOCKS_COVERED",
];
const EXPLICIT: [&str; 5] = [
    "FEMALE_GENITALIA_EXPOSED",
    "MALE_GENITALIA_EXPOSED",
    "ANUS_EXPOSED",
    "FEMALE_BREAST_EXPOSED",
    "BUTTOCKS_EXPOSED",
];

type Plan = std::sync::Arc<TypedSimplePlan>;

/// The loaded model, kept while the app runs.
pub struct NudityModel {
    plan: Plan,
}

/// One part found: its label and confidence.
#[derive(Debug, Clone, PartialEq)]
pub struct Found {
    pub label: &'static str,
    pub score: f32,
}

impl NudityModel {
    /// Loads the model (the fixed-shape 320n file shipped with the app).
    pub fn load(bytes: &[u8]) -> Result<Self, String> {
        let plan = tract_onnx::onnx()
            .model_for_read(&mut std::io::Cursor::new(bytes))
            .and_then(|m| m.with_input_fact(0, f32::fact([1, 3, SIZE, SIZE]).into()))
            .and_then(|m| m.into_optimized())
            .and_then(|m| m.into_runnable())
            .map_err(|e| format!("content_model_unreadable: {e}"))?;
        Ok(NudityModel { plan })
    }

    /// The parts found in a 320 × 320 RGB photo (`rgb`: 307,200 bytes, rows top to bottom).
    pub fn find(&self, rgb: &[u8]) -> Result<Vec<Found>, String> {
        if rgb.len() != SIZE * SIZE * 3 {
            return Err("content_bad_size".into());
        }
        let input = tract_ndarray::Array4::from_shape_fn((1, 3, SIZE, SIZE), |(_, c, y, x)| {
            rgb[(y * SIZE + x) * 3 + c] as f32 / 255.0
        });
        let out = self
            .plan
            .run(tvec!(Tensor::from(input).into()))
            .map_err(|e| format!("content_run_failed: {e}"))?;
        let view = out[0]
            .to_plain_array_view::<f32>()
            .map_err(|e| e.to_string())?;
        // [1, 4 + 18, anchors]: centre x, centre y, width, height, then a score per label.
        let anchors = view.shape()[2];
        let mut cands: Vec<([f32; 4], f32, usize)> = Vec::new();
        for a in 0..anchors {
            let (mut best, mut cls) = (0f32, 0usize);
            for (k, _) in LABELS.iter().enumerate() {
                let s = view[[0, 4 + k, a]];
                if s > best {
                    best = s;
                    cls = k;
                }
            }
            if best >= CANDIDATE_AT {
                let (cx, cy, w, h) = (
                    view[[0, 0, a]],
                    view[[0, 1, a]],
                    view[[0, 2, a]],
                    view[[0, 3, a]],
                );
                cands.push(([cx - w / 2.0, cy - h / 2.0, w, h], best, cls));
            }
        }
        Ok(nms(cands)
            .into_iter()
            .map(|(_, s, c)| Found {
                label: LABELS[c],
                score: s,
            })
            .collect())
    }
}

/// The highest confidence of an exposed explicit part (0 when none).
pub fn explicit_score(found: &[Found]) -> f32 {
    found
        .iter()
        .filter(|f| EXPLICIT.contains(&f.label))
        .map(|f| f.score)
        .fold(0.0, f32::max)
}

/// Whether what was found makes the photo explicit by the rule above.
pub fn is_explicit(found: &[Found]) -> bool {
    found.iter().any(|f| match f.label {
        "FEMALE_BREAST_EXPOSED" | "BUTTOCKS_EXPOSED" => f.score >= PARTIAL_AT,
        l if EXPLICIT.contains(&l) => f.score >= EXPLICIT_AT,
        _ => false,
    })
}

/// Keeps the best of overlapping boxes, whatever their label (OpenCV's NMSBoxes, as NudeNet).
fn nms(mut cands: Vec<([f32; 4], f32, usize)>) -> Vec<([f32; 4], f32, usize)> {
    cands.retain(|c| c.1 >= NMS_SCORE);
    cands.sort_by(|a, b| b.1.total_cmp(&a.1));
    let mut kept: Vec<([f32; 4], f32, usize)> = Vec::new();
    for c in cands {
        if kept.iter().all(|k| iou(&k.0, &c.0) <= NMS_IOU) {
            kept.push(c);
        }
    }
    kept
}

fn iou(a: &[f32; 4], b: &[f32; 4]) -> f32 {
    let (ax2, ay2, bx2, by2) = (a[0] + a[2], a[1] + a[3], b[0] + b[2], b[1] + b[3]);
    let w = (ax2.min(bx2) - a[0].max(b[0])).max(0.0);
    let h = (ay2.min(by2) - a[1].max(b[1])).max(0.0);
    let inter = w * h;
    let union = a[2] * a[3] + b[2] * b[3] - inter;
    if union <= 0.0 {
        0.0
    } else {
        inter / union
    }
}

/// The violence and gore check (docs/design-content-check.md): the image half of a small CLIP
/// model compares the photo with descriptions of graphic content and of normal sport (scraped
/// knees, road rash, red kit, boxing, mud). Run only when someone posts or reports a post (owner
/// 2026-11-16), never on every photo viewed. The descriptions were turned into numbers once on
/// the PC (`prompts.json`, shipped beside the model).
pub const CLIP_SIZE: usize = 224;
/// The share the graphic descriptions must take for a photo to count (measured, see the doc).
pub const VIOLENT_AT: f32 = 0.8;
const CLIP_MEAN: [f32; 3] = [0.481_454_66, 0.457_827_5, 0.408_210_73];
const CLIP_STD: [f32; 3] = [0.268_629_54, 0.261_302_6, 0.275_777_1];

pub struct ViolenceModel {
    plan: Plan,
    /// The descriptions' embeddings, unit length; the first `graphic` are the graphic ones.
    prompts: Vec<Vec<f32>>,
    graphic: usize,
    scale: f32,
}

impl ViolenceModel {
    /// Loads the image model and the descriptions (`prompts`: `{graphic, scale, embeds}`).
    pub fn load(bytes: &[u8], prompts: &str) -> Result<Self, String> {
        let p: Value = serde_json::from_str(prompts).map_err(|_| "content_prompts_unreadable")?;
        let graphic = p["graphic"].as_u64().ok_or("content_prompts_unreadable")? as usize;
        let scale = p["scale"].as_f64().ok_or("content_prompts_unreadable")? as f32;
        let prompts: Vec<Vec<f32>> = p["embeds"]
            .as_array()
            .ok_or("content_prompts_unreadable")?
            .iter()
            .map(|r| {
                r.as_array().map(|r| {
                    r.iter()
                        .filter_map(Value::as_f64)
                        .map(|x| x as f32)
                        .collect()
                })
            })
            .collect::<Option<_>>()
            .ok_or("content_prompts_unreadable")?;
        if graphic == 0 || graphic >= prompts.len() {
            return Err("content_prompts_unreadable".into());
        }
        let plan = tract_onnx::onnx()
            .model_for_read(&mut std::io::Cursor::new(bytes))
            .and_then(|m| m.with_input_fact(0, f32::fact([1, 3, CLIP_SIZE, CLIP_SIZE]).into()))
            .and_then(|m| m.into_optimized())
            .and_then(|m| m.into_runnable())
            .map_err(|e| format!("content_model_unreadable: {e}"))?;
        Ok(ViolenceModel {
            plan,
            prompts,
            graphic,
            scale,
        })
    }

    /// The share the graphic descriptions take for a 224 × 224 RGB photo (the phone resizes the
    /// short side to 224 and takes the middle square, as CLIP does).
    pub fn share(&self, rgb: &[u8]) -> Result<f32, String> {
        if rgb.len() != CLIP_SIZE * CLIP_SIZE * 3 {
            return Err("content_bad_size".into());
        }
        let input =
            tract_ndarray::Array4::from_shape_fn((1, 3, CLIP_SIZE, CLIP_SIZE), |(_, c, y, x)| {
                (rgb[(y * CLIP_SIZE + x) * 3 + c] as f32 / 255.0 - CLIP_MEAN[c]) / CLIP_STD[c]
            });
        let out = self
            .plan
            .run(tvec!(Tensor::from(input).into()))
            .map_err(|e| format!("content_run_failed: {e}"))?;
        let v = out[0]
            .to_plain_array_view::<f32>()
            .map_err(|e| e.to_string())?;
        let v: Vec<f32> = v.iter().copied().collect();
        if v.len() != self.prompts[0].len() {
            return Err("content_prompts_mismatch".into());
        }
        let norm = v.iter().map(|x| x * x).sum::<f32>().sqrt().max(1e-6);
        let logits: Vec<f32> = self
            .prompts
            .iter()
            .map(|p| self.scale * p.iter().zip(&v).map(|(a, b)| a * b).sum::<f32>() / norm)
            .collect();
        Ok(graphic_share(&logits, self.graphic))
    }
}

/// The softmax share of the first `graphic` logits.
pub fn graphic_share(logits: &[f32], graphic: usize) -> f32 {
    let max = logits.iter().copied().fold(f32::MIN, f32::max);
    let e: Vec<f32> = logits.iter().map(|l| (l - max).exp()).collect();
    e[..graphic].iter().sum::<f32>() / e.iter().sum::<f32>()
}

fn violence() -> &'static Mutex<Option<ViolenceModel>> {
    static M: OnceLock<Mutex<Option<ViolenceModel>>> = OnceLock::new();
    M.get_or_init(|| Mutex::new(None))
}

fn model() -> &'static Mutex<Option<NudityModel>> {
    static M: OnceLock<Mutex<Option<NudityModel>>> = OnceLock::new();
    M.get_or_init(|| Mutex::new(None))
}

pub fn handle(method: &str, a: &Value) -> Result<Value, String> {
    match method {
        // The model file the app keeps (copied from its assets): loaded once.
        "content_load" => {
            let path = a
                .get("path")
                .and_then(Value::as_str)
                .ok_or("missing path")?;
            let bytes = std::fs::read(path).map_err(|_| "content_model_missing")?;
            let m = NudityModel::load(&bytes)?;
            *model().lock().unwrap_or_else(|e| e.into_inner()) = Some(m);
            Ok(json!({}))
        }
        // One photo, 320 × 320 RGB in base64: whether it counts as explicit, and what was found.
        "content_nudity" => {
            let rgb = B64
                .decode(a.get("rgb").and_then(Value::as_str).ok_or("missing rgb")?)
                .map_err(|_| "not valid base64")?;
            let guard = model().lock().unwrap_or_else(|e| e.into_inner());
            let m = guard.as_ref().ok_or("content_not_loaded")?;
            let found = m.find(&rgb)?;
            let score = explicit_score(&found);
            Ok(json!({
                "explicit": is_explicit(&found),
                "score": score,
                "found": found.iter().map(|f| json!({"label": f.label, "score": f.score})).collect::<Vec<_>>(),
            }))
        }
        // The violence model and its descriptions, loaded once (when first needed).
        "content_load_violence" => {
            let path = a
                .get("path")
                .and_then(Value::as_str)
                .ok_or("missing path")?;
            let prompts = a
                .get("prompts")
                .and_then(Value::as_str)
                .ok_or("missing prompts")?;
            let bytes = std::fs::read(path).map_err(|_| "content_model_missing")?;
            let text = std::fs::read_to_string(prompts).map_err(|_| "content_prompts_missing")?;
            let m = ViolenceModel::load(&bytes, &text)?;
            *violence().lock().unwrap_or_else(|e| e.into_inner()) = Some(m);
            Ok(json!({}))
        }
        // Lets the violence model go (it holds about 350 MB while loaded).
        "content_unload_violence" => {
            *violence().lock().unwrap_or_else(|e| e.into_inner()) = None;
            Ok(json!({}))
        }
        // One photo, 224 × 224 RGB in base64: whether it looks violent or gory, and the share.
        "content_violence" => {
            let rgb = B64
                .decode(a.get("rgb").and_then(Value::as_str).ok_or("missing rgb")?)
                .map_err(|_| "not valid base64")?;
            let guard = violence().lock().unwrap_or_else(|e| e.into_inner());
            let m = guard.as_ref().ok_or("content_not_loaded")?;
            let share = m.share(&rgb)?;
            Ok(json!({"violent": share >= VIOLENT_AT, "share": share}))
        }
        other => Err(format!("unknown method '{other}'")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_exposed_explicit_parts_count() {
        let f = |label, score| Found { label, score };
        assert_eq!(
            explicit_score(&[f("FEMALE_BREAST_COVERED", 0.9), f("BELLY_EXPOSED", 0.8)]),
            0.0
        );
        assert_eq!(
            explicit_score(&[f("FACE_MALE", 0.9), f("BUTTOCKS_EXPOSED", 0.7)]),
            0.7
        );
    }

    #[test]
    fn breasts_and_buttocks_need_more_confidence_than_genitals() {
        let f = |label, score| Found { label, score };
        // The false flags measured on sports photos (a man's chest, a posing suit).
        assert!(!is_explicit(&[
            f("FEMALE_BREAST_EXPOSED", 0.623),
            f("FACE_FEMALE", 0.513)
        ]));
        assert!(!is_explicit(&[
            f("BUTTOCKS_EXPOSED", 0.611),
            f("FEMALE_BREAST_COVERED", 0.646)
        ]));
        assert!(is_explicit(&[f("FEMALE_BREAST_EXPOSED", 0.72)]));
        assert!(is_explicit(&[f("MALE_GENITALIA_EXPOSED", 0.61)]));
        assert!(!is_explicit(&[
            f("BELLY_EXPOSED", 0.95),
            f("FEMALE_GENITALIA_COVERED", 0.9)
        ]));
    }

    #[test]
    fn the_graphic_share_is_the_softmax_of_the_first_descriptions() {
        assert!((graphic_share(&[0.0, 0.0, 0.0, 0.0], 2) - 0.5).abs() < 1e-6);
        assert!(graphic_share(&[10.0, 0.0, 0.0], 1) > 0.99);
        assert!(graphic_share(&[0.0, 10.0, 10.0], 1) < 0.01);
    }

    #[test]
    fn overlapping_boxes_keep_the_best_whatever_the_label() {
        let kept = nms(vec![
            ([0.0, 0.0, 10.0, 10.0], 0.5, 3),
            ([1.0, 1.0, 10.0, 10.0], 0.8, 16),
            ([50.0, 50.0, 5.0, 5.0], 0.3, 7),
            ([90.0, 90.0, 5.0, 5.0], 0.22, 7),
        ]);
        assert_eq!(
            kept.iter().map(|k| k.2).collect::<Vec<_>>(),
            vec![16, 7],
            "the covered box wins, the weak one is dropped"
        );
    }
}
