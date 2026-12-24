//! Reads pins.json at build time so `version()` reports the prover revision the library was
//! built from, instead of a literal that can drift from the pin.
use std::{env, fs, path::PathBuf};

fn pick(json: &str, key: &str) -> String {
    // pins.json is small and ours; a serde dependency for two strings is not worth it.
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
    let rev = pick(&json, "rev");
    let release = pick(&json, "release");
    println!(
        "cargo:rustc-env=SNIP36_PROVING_REV={}",
        &rev[..rev.len().min(8)]
    );
    println!("cargo:rustc-env=SNIP36_LOW_MEMORY_RELEASE={release}");
}
