//! Host-only binding generator:
//! `cargo run -p snip36-prover-ffi --features cli --bin uniffi-bindgen -- generate --library <dylib> --language swift|kotlin --out-dir <dir>`
fn main() {
    uniffi::uniffi_bindgen_main()
}
