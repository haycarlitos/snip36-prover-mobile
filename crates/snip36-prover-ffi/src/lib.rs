//! UniFFI surface of `snip36-prover-core`: the functions Swift (iOS) and Kotlin (Android) call.
//!
//! Everything here is a thin, owned-data mirror of the core API. Proof bytes cross the boundary
//! as `Vec<u8>`, felts as 0x-prefixed hex strings. The host app owns every secret; this library
//! never sees a JWT, a pepper or a key: a PIE comes in, a proof goes out.
//!
//! Names on the other side (from `uniffi.toml`): Kotlin package `org.snip36.prover`, Swift module
//! `Snip36Prover`. The generated files are produced by `scripts/build-android-lib.sh` and
//! `scripts/build-ios-lib.sh`, never committed.

uniffi::setup_scaffolding!();

use snip36_prover_core as core;

/// Errors of one call. The strings carry the prover's own message.
#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum ProverError {
    #[error("invalid PIE: {0}")]
    InvalidPie(String),
    #[error("precomputes failed: {0}")]
    Precomputes(String),
    #[error("proving failed: {0}")]
    Prove(String),
    #[error("verification failed: {0}")]
    Verify(String),
    #[error("the prover thread panicked")]
    Panicked,
}

impl From<core::ProverError> for ProverError {
    fn from(e: core::ProverError) -> Self {
        match e {
            core::ProverError::InvalidPie(s) => Self::InvalidPie(s),
            core::ProverError::Precomputes(s) => Self::Precomputes(s),
            core::ProverError::Prove(s) => Self::Prove(s),
            core::ProverError::Verify(s) => Self::Verify(s),
            core::ProverError::Panicked => Self::Panicked,
        }
    }
}

/// Options for one proof. `threads = 0` means all cores. Fewer threads cost time, not memory, on
/// this prover (measured at 1, 2, 4 and 8 threads: the resident peak does not move).
#[derive(Debug, Clone, uniffi::Record)]
pub struct ProveOptions {
    #[uniffi(default = 0)]
    pub threads: u32,
    /// Exact-size column pool: 2.75 GB resident peak instead of 3.66 GB on a Galaxy S24 Ultra,
    /// same bytes, same time. Leave it on.
    #[uniffi(default = true)]
    pub exact_pool: bool,
    /// Stack of the proving thread in MiB. iOS gives the main thread 1 MiB; the library never
    /// proves on the caller's thread.
    #[uniffi(default = 64)]
    pub stack_mib: u32,
}

impl Default for ProveOptions {
    fn default() -> Self {
        Self {
            threads: 0,
            exact_pool: true,
            stack_mib: 64,
        }
    }
}

/// A finished proof: the bytes the relay wants, the public output preimage, and timings.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ProofResult {
    pub proof: Vec<u8>,
    /// Public output preimage as 0x-prefixed hex felts.
    pub output_preimage: Vec<String>,
    pub pie_steps: u64,
    pub precomputes_ms: u64,
    pub prove_ms: u64,
}

/// Length of the circuit header at the start of every proof (35 bytes). The relay matches it
/// against the circuits it accepts; the host decides what to do with a proof it does not know.
#[uniffi::export]
pub fn header_len() -> u32 {
    core::HEADER_LEN as u32
}

/// The circuit header of a proof: its first `header_len()` bytes.
#[uniffi::export]
pub fn header(proof: Vec<u8>) -> Vec<u8> {
    proof[..core::HEADER_LEN.min(proof.len())].to_vec()
}

/// Builds the circuit precomputes once per process (about 0.1 s on a phone) so the first proof
/// does not pay for them. Safe to call more than once.
#[uniffi::export]
pub fn prepare() -> Result<(), ProverError> {
    core::prepare().map(|_| ()).map_err(Into::into)
}

/// Proves a Cairo PIE (the zip bytes). Blocks the calling thread for the whole proof (44 to 60 s
/// on a Galaxy S24 Ultra for a STRK20 transfer): call it from a background thread or a worker,
/// never from the UI thread. The proof itself runs on a dedicated large-stack thread.
#[uniffi::export]
pub fn prove_pie(pie_zip: Vec<u8>, options: ProveOptions) -> Result<ProofResult, ProverError> {
    let opts = core::ProveOptions {
        threads: if options.threads == 0 {
            None
        } else {
            Some(options.threads as usize)
        },
        exact_pool: options.exact_pool,
        stack_bytes: (options.stack_mib.max(8) as usize) << 20,
    };
    let r = core::prove_pie(&pie_zip, &opts)?;
    Ok(ProofResult {
        proof: r.proof,
        output_preimage: r.output_preimage,
        pie_steps: r.pie_steps as u64,
        precomputes_ms: r.precomputes_ms,
        prove_ms: r.prove_ms,
    })
}

/// Verifies a proof against its output preimage with the stock verifier (about 1 s on a phone).
#[uniffi::export]
pub fn verify(proof: Vec<u8>, output_preimage: Vec<String>) -> Result<(), ProverError> {
    core::verify(&proof, &output_preimage).map_err(Into::into)
}

/// Peak resident memory of this process so far, in bytes (`ru_maxrss`). On Android it is what
/// the low-memory killer sees; on iOS prefer `available_memory()` before proving.
#[uniffi::export]
pub fn peak_rss_bytes() -> u64 {
    let mut ru: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: rusage is a plain C struct; getrusage fills it for the calling process.
    if unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut ru) } != 0 {
        return 0;
    }
    let maxrss = ru.ru_maxrss as u64;
    // Apple reports bytes, Linux and Android kilobytes.
    if cfg!(any(target_os = "ios", target_os = "macos")) {
        maxrss
    } else {
        maxrss * 1024
    }
}

/// Memory the OS still allows this process to allocate before it is killed, in bytes.
/// iOS: `os_proc_available_memory()` (Jetsam limit minus footprint; 0 when unknown).
/// Android and others: `MemAvailable` from `/proc/meminfo`, which is a system-wide figure, not
/// the per-app limit; the host should treat it as an upper bound.
#[uniffi::export]
pub fn available_memory_bytes() -> u64 {
    available_memory_impl()
}

#[cfg(target_os = "ios")]
fn available_memory_impl() -> u64 {
    unsafe extern "C" {
        fn os_proc_available_memory() -> usize;
    }
    // SAFETY: plain libc call, available since iOS 13.
    unsafe { os_proc_available_memory() as u64 }
}

#[cfg(any(target_os = "android", target_os = "linux"))]
fn available_memory_impl() -> u64 {
    std::fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|s| {
            s.lines()
                .find(|l| l.starts_with("MemAvailable:"))
                .and_then(|l| {
                    l.split_whitespace()
                        .nth(1)
                        .and_then(|k| k.parse::<u64>().ok())
                        .map(|k| k * 1024)
                })
        })
        .unwrap_or(0)
}

#[cfg(not(any(target_os = "ios", target_os = "android", target_os = "linux")))]
fn available_memory_impl() -> u64 {
    0
}

/// The library version and the prover it was built from: the `starkware-libs/proving` revision
/// the low-memory patch release and the browser prover release whose packed traces it builds on,
/// all read from `pins.json` by `build.rs`.
#[uniffi::export]
pub fn version() -> String {
    format!(
        "snip36-prover-mobile {} / starkware-libs/proving {} + low-memory {} + packed traces (snip-36-prover-wasm {}) + exact-pool switch",
        env!("CARGO_PKG_VERSION"),
        env!("SNIP36_PROVING_REV"),
        env!("SNIP36_LOW_MEMORY_RELEASE"),
        env!("SNIP36_PACKED_TRACES_RELEASE")
    )
}
