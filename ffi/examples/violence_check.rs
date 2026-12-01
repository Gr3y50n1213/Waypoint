//! Runs the violence check on 224 × 224 RGB files, to compare with the measurement on the PC:
//! `cargo run --release -p waypoint-ffi --example violence_check -- <model.onnx> <prompts.json> <dir>`
//! Prints one JSON line per file: its name, the graphic share and the time taken.
use std::time::Instant;
use waypoint_ffi::content_api::ViolenceModel;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let t = Instant::now();
    let model = ViolenceModel::load(
        &std::fs::read(&args[1]).expect("model file"),
        &std::fs::read_to_string(&args[2]).expect("prompts file"),
    )
    .expect("model");
    eprintln!("loaded in {:?}", t.elapsed());
    let mut files: Vec<_> = std::fs::read_dir(&args[3])
        .expect("dir")
        .flatten()
        .map(|e| e.path())
        .collect();
    files.sort();
    for p in files
        .into_iter()
        .filter(|p| p.extension().is_some_and(|e| e == "rgb"))
    {
        let rgb = std::fs::read(&p).expect("rgb");
        let t = Instant::now();
        let share = model.share(&rgb).expect("run");
        println!(
            "{{\"file\":\"{}\",\"share\":{:.4},\"ms\":{}}}",
            p.file_name().unwrap().to_string_lossy(),
            share,
            t.elapsed().as_millis()
        );
    }
}
