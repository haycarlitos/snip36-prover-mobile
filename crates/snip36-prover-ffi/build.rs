//! Reads pins.json at build time so `version()` reports the prover revision the library was
//! built from, instead of a literal that can drift from the pin.
use std::{env, fs, path::PathBuf};

/// The first string value of `key` at or after the first mention of `section`.
fn pick(json: &str, section: &str, key: &str) -> String {
    // pins.json is small and ours; a serde dependency for three strings is not worth it.
    let json = &json[json.find(section).expect("section in pins.json")..];
    let needle = format!("\"{key}\": \"");
    let start = json
        .find(&needle)
        .map(|i| i + needle.len())
        .expect("key in pins.json");
    let end = json[start..].find('"').expect("closing quote") + start;
    json[start..end].to_string()
}

fn main() {
    let pins = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap()).join("../../pins.json");
    println!("cargo:rerun-if-changed={}", pins.display());
    let json = fs::read_to_string(&pins).expect("pins.json next to the workspace root");
    let rev = pick(&json, "\"proving\"", "rev");
    let release = pick(&json, "\"low_memory_patch\"", "release");
    let packed = pick(&json, "\"packed_traces_patch\"", "release");
    println!(
        "cargo:rustc-env=SNIP36_PROVING_REV={}",
        &rev[..rev.len().min(8)]
    );
    println!("cargo:rustc-env=SNIP36_LOW_MEMORY_RELEASE={release}");
    println!("cargo:rustc-env=SNIP36_PACKED_TRACES_RELEASE={packed}");
}
