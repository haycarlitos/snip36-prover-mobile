//! execute_capture CAPTURE_JSON [PIE_ZIP] [REPEATS]: executes a capture with the library API,
//! writes the PIE for prove_fixture and prints its SHA-256 (to compare with pins.json) and times.
use sha2::{Digest, Sha256};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().collect();
    let file = args
        .get(1)
        .ok_or("usage: execute_capture CAPTURE_JSON [PIE_ZIP] [REPEATS]")?;
    let capture: serde_json::Value = serde_json::from_slice(&std::fs::read(file)?)?;
    let part = |name: &str| serde_json::to_vec(&capture[name]);
    for _ in 0..args.get(3).map_or(Ok(1), |n| n.parse())? {
        let done =
            snip36_executor::execute(part("proof_input")?, part("class_input")?, part("request")?)?;
        println!(
            "{{\"pie_sha256\":\"{:x}\",\"pie_bytes\":{},\"preexecute_ms\":{},\"virtual_os_ms\":{}}}",
            Sha256::digest(&done.pie_zip),
            done.pie_zip.len(),
            done.preexecute_ms,
            done.virtual_os_ms
        );
        if let Some(path) = args.get(2) {
            std::fs::write(path, &done.pie_zip)?;
        }
    }
    Ok(())
}
