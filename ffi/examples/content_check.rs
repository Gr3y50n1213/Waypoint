//! Runs the content check on 320 × 320 RGB files, to compare with NudeNet itself:
//! `cargo run --release -p waypoint-ffi --example content_check -- <model.onnx> <dir with .rgb files>`
//! Prints one JSON line per file: its name and the parts found.
use waypoint_ffi::content_api::NudityModel;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let model = NudityModel::load(&std::fs::read(&args[1]).expect("model file")).expect("model");
    let mut files: Vec<_> = std::fs::read_dir(&args[2])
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
        let found = model.find(&rgb).expect("run");
        let list: Vec<String> = found
            .iter()
            .map(|f| format!("[\"{}\",{:.4}]", f.label, f.score))
            .collect();
        println!(
            "{{\"file\":\"{}\",\"found\":[{}]}}",
            p.file_name().unwrap().to_string_lossy(),
            list.join(",")
        );
    }
}
