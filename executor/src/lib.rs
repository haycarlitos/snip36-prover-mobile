//! Runs one Starknet transaction through the SNIP-36 virtual OS inside the calling process and
//! returns its Cairo PIE, which `snip36-prover-core` (`prove_pie`) turns into a proof.
//!
//! The work is done by `browser_virtual_os`, the crate `snip-36-prover-wasm` runs in the browser:
//! it authenticates the supplied state against the block header, compiles the Sierra classes,
//! executes the transaction with Blockifier and runs the virtual OS on the result. This crate adds
//! a native entry point, typed errors and the UniFFI surface.
//!
//! No network and no logging. The host reads the state, for one block, and passes it in. When a
//! read is missing the call fails with [`ExecutorError::MissingState`]; fetch it and call again.
//!
//! The transaction may hold secrets (a STRK20 viewing key travels in its calldata), so no error
//! carries the underlying message: revert reasons and parser errors can quote calldata.

uniffi::setup_scaffolding!();

use std::sync::Once;
use std::time::Instant;

use browser_virtual_os::{execute_hints, public_execution::create_public_hints};

const THREAD_NAME: &str = "snip36-executor";
/// Sierra compilation and the VM recurse deeply; iOS gives secondary threads 512 KiB. Untouched
/// stack pages cost no memory.
const STACK_BYTES: usize = 64 << 20;
/// How the executor's state reader reports a value it was not given.
const STATE_MISS: &str = "BROWSER_STATE_MISS:";

/// A value the execution needs and the inputs do not have. Felts are 0x-prefixed hex.
#[derive(Debug, Clone, PartialEq, Eq, serde::Deserialize, uniffi::Enum)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum StateRead {
    Nonce { address: String },
    ClassHash { address: String },
    Storage { address: String, key: String },
    Class { class_hash: String },
    CompiledClassHash { class_hash: String },
}

/// Why no PIE was produced. The messages are fixed: see the crate documentation.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum ExecutorError {
    #[error("the execution reads state that the inputs do not include")]
    MissingState { read: StateRead },
    #[error("an input is not the JSON the executor expects")]
    InvalidInput,
    #[error("the inputs were rejected or the transaction failed validation")]
    Rejected,
    #[error("the transaction reverted")]
    Reverted,
    #[error("the virtual OS run failed")]
    VirtualOs,
    #[error("the executor thread panicked")]
    Panicked,
    #[error("the executor thread could not be started")]
    ThreadStart,
}

/// The PIE of one executed transaction.
#[derive(Clone, uniffi::Record)]
pub struct Execution {
    /// Cairo PIE as zip bytes, the input of the prover's `prove_pie`. Treat it like the
    /// transaction: it contains the full execution trace data, secrets included.
    pub pie_zip: Vec<u8>,
    /// The virtual OS output as 0x-prefixed hex felts.
    pub output: Vec<String>,
    /// State authentication, class compilation and Blockifier execution.
    pub preexecute_ms: u64,
    /// The virtual OS run and the PIE's compression.
    pub virtual_os_ms: u64,
}

/// Executes the transaction in `request` on the state in `proof_input` and `class_input` (UTF-8
/// JSON, the formats of `snip-36-prover-wasm`; see docs/executor.md). Blocks the caller for the
/// whole execution: call it from a background thread. The work runs on its own large-stack thread.
#[uniffi::export]
pub fn execute(
    proof_input: Vec<u8>,
    class_input: Vec<u8>,
    request: Vec<u8>,
) -> Result<Execution, ExecutorError> {
    silence_own_panics();
    std::thread::Builder::new()
        .name(THREAD_NAME.into())
        .stack_size(STACK_BYTES)
        .spawn(move || run(&proof_input, &class_input, &request))
        .map_err(|_| ExecutorError::ThreadStart)?
        .join()
        .unwrap_or(Err(ExecutorError::Panicked))
}

/// The library version and the sequencer revision it was built from. Not `version`: Swift compiles
/// these bindings and the prover's, which has one, into the same module.
#[uniffi::export]
pub fn executor_version() -> String {
    format!(
        "snip36-executor {} (sequencer {})",
        env!("CARGO_PKG_VERSION"),
        env!("SNIP36_SEQUENCER_REV")
    )
}

fn run(proof: &[u8], classes: &[u8], request: &[u8]) -> Result<Execution, ExecutorError> {
    let started = Instant::now();
    let hints = {
        let (hints, _report) =
            create_public_hints(proof, classes, request).map_err(|e| classify(e.as_ref()))?;
        serde_json::to_vec(&hints).map_err(|_| ExecutorError::VirtualOs)?
    };
    let preexecute_ms = started.elapsed().as_millis() as u64;

    let started = Instant::now();
    let (pie_zip, output) = execute_hints(&hints).map_err(|_| ExecutorError::VirtualOs)?;
    let output = serde_json::from_str(&output).map_err(|_| ExecutorError::VirtualOs)?;
    Ok(Execution {
        pie_zip,
        output,
        preexecute_ms,
        virtual_os_ms: started.elapsed().as_millis() as u64,
    })
}

/// Maps the executor's boxed error to ours, dropping its text.
fn classify(error: &(dyn std::error::Error + 'static)) -> ExecutorError {
    let text = error.to_string();
    if let Some(read) = missing_read(&text) {
        ExecutorError::MissingState { read }
    } else if error.is::<serde_json::Error>() {
        ExecutorError::InvalidInput
    } else if text.starts_with("Public virtual invocation reverted:") {
        ExecutorError::Reverted
    } else {
        ExecutorError::Rejected
    }
}

/// The state read named in an error, which wraps it in the errors of the calls it happened in.
fn missing_read(text: &str) -> Option<StateRead> {
    let json = &text[text.find(STATE_MISS)? + STATE_MISS.len()..];
    let end = json.find('}')? + 1;
    serde_json::from_str(&json[..end]).ok()
}

/// The default panic hook prints the panic message, which can quote the inputs. Panics of the
/// executor thread print nothing; every other thread keeps the hook that was there.
fn silence_own_panics() {
    static HOOK: Once = Once::new();
    HOOK.call_once(|| {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            if std::thread::current().name() != Some(THREAD_NAME) {
                previous(info);
            }
        }));
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_missing_read_inside_a_wrapped_error() {
        let text = "Error in the called contract (0x1):\nFailed to read from state: \
                    BROWSER_STATE_MISS:{\"address\":\"0x1\",\"key\":\"0x2\",\"kind\":\"storage\"}.\nmore";
        assert_eq!(
            missing_read(text),
            Some(StateRead::Storage {
                address: "0x1".into(),
                key: "0x2".into()
            })
        );
        assert_eq!(missing_read("reverted"), None);
        assert_eq!(
            missing_read("BROWSER_STATE_MISS:{\"kind\":\"other\"}"),
            None
        );
    }
}
