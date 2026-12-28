//! Reads pins.json at build time so `executor_version()` reports the sequencer revision the
//! library was built from.
use std::{env, fs, path::PathBuf};

fn main() {
    let pins = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap()).join("pins.json");
    println!("cargo:rerun-if-changed={}", pins.display());
    let json = fs::read_to_string(&pins).expect("pins.json next to Cargo.toml");
    let rev = json
        .split("\"rev\": \"")
        .nth(1)
        .and_then(|rest| rest.get(..8))
        .expect("sequencer.rev in pins.json");
    println!("cargo:rustc-env=SNIP36_SEQUENCER_REV={rev}");
}
