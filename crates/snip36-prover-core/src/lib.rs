//! In-process SNIP-36 recursive prover, the core of `snip36-prover-mobile`.
//!
//! The library proves a Cairo PIE (the output of the privacy virtual OS, produced by the host:
//! Kamui's keychain, Bramble, Chipi) and verifies proofs. It never sees a JWT, a pepper or a key:
//! the trust boundary is the PIE in, the proof out.
//!
//! Proofs are byte-identical to the stock StarkWare prover at the pinned revision (see
//! `pins.json`); the memory knobs below change where bytes live, never which bytes come out.

use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use cairo_vm::vm::runners::cairo_pie::CairoPie;
use privacy_circuit_verify::{PrivacyProofOutput, verify_recursive_circuit};
use privacy_prove::{
    RecursiveProverPrecomputes, prepare_recursive_prover_precomputes, privacy_recursive_prove,
};
use starknet_types_core::felt::Felt;

/// The first 35 bytes of a proof: the circuit header the relay matches against the circuits it
/// accepts (Kamui relays two of them since its PR #188).
pub const HEADER_LEN: usize = 35;

#[derive(Debug, thiserror::Error)]
pub enum ProverError {
    #[error("the PIE is not a valid Cairo PIE zip: {0}")]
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

/// Options for one proof. Defaults: all cores, exact-size column pool on, 64 MiB prover stack.
#[derive(Debug, Clone)]
pub struct ProveOptions {
    /// rayon threads; `None` = all cores. Fewer threads cost time, not memory, on this prover.
    pub threads: Option<usize>,
    /// Allocate columns at their exact size instead of reserving capacity for the next size.
    /// Measured on a Galaxy S24 Ultra: resident peak 2.75 GB instead of 3.66 GB, same time, same
    /// bytes. Set per proof through `stwo::prover::mempool::set_exact_pool` (patch
    /// `0002-exact-pool-switch`); the browser prover does the same unconditionally since v2.0.1.
    pub exact_pool: bool,
    /// Stack of the thread the proof runs on. iOS gives the main thread 1 MiB; never prove there.
    pub stack_bytes: usize,
}

impl Default for ProveOptions {
    fn default() -> Self {
        Self {
            threads: None,
            exact_pool: true,
            stack_bytes: 64 << 20,
        }
    }
}

/// A finished proof.
#[derive(Debug, Clone)]
pub struct ProofResult {
    /// The proof as the relay wants it; `proof[..HEADER_LEN]` is the circuit header.
    pub proof: Vec<u8>,
    /// The public output preimage, as 0x-prefixed hex felts.
    pub output_preimage: Vec<String>,
    pub pie_steps: usize,
    pub precomputes_ms: u64,
    pub prove_ms: u64,
}

impl ProofResult {
    pub fn header(&self) -> &[u8] {
        &self.proof[..HEADER_LEN.min(self.proof.len())]
    }
}

static PRECOMPUTES: OnceLock<Mutex<Option<Arc<RecursiveProverPrecomputes>>>> = OnceLock::new();

/// Worker stack for the rayon pool (the spike measured with this value).
const WORKER_STACK: usize = 16 << 20;

/// Runs `f` inside a rayon pool of its own, with `threads` workers (`None` = all cores), so the
/// thread count is per call and nothing here touches rayon's global pool. The calling thread joins
/// the pool (`use_current_thread`), so the serial parts of the prover run on it: callers give it a
/// large stack.
fn with_pool<R: Send>(
    threads: Option<usize>,
    f: impl FnOnce() -> R + Send,
) -> Result<R, ProverError> {
    let mut b = rayon::ThreadPoolBuilder::new()
        .stack_size(WORKER_STACK)
        .use_current_thread();
    if let Some(t) = threads {
        b = b.num_threads(t.max(1));
    }
    let pool = b.build().map_err(|e| ProverError::Prove(e.to_string()))?;
    Ok(pool.install(f))
}

fn precomputes_locked() -> Result<Arc<RecursiveProverPrecomputes>, ProverError> {
    let slot = PRECOMPUTES.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().unwrap();
    if let Some(p) = guard.as_ref() {
        return Ok(p.clone());
    }
    let p = prepare_recursive_prover_precomputes()
        .map_err(|e| ProverError::Precomputes(e.to_string()))?;
    *guard = Some(p.clone());
    Ok(p)
}

/// The circuit precomputes (twiddles, preprocessed traces): built once per process, about 0.1 s,
/// then shared by every proof. Call it early to take it off the critical path. Safe to call
/// repeatedly and from any thread.
pub fn prepare() -> Result<Arc<RecursiveProverPrecomputes>, ProverError> {
    with_pool(None, precomputes_locked)?
}

/// Proves a Cairo PIE (zip bytes) on a dedicated thread with a large stack and its own rayon pool.
pub fn prove_pie(pie_zip: &[u8], opts: &ProveOptions) -> Result<ProofResult, ProverError> {
    // A process-wide switch read on every pool allocation, so each proof gets the mode it asked
    // for. Proofs do not run concurrently in one process (the precomputes lock serializes them).
    stwo::prover::mempool::set_exact_pool(opts.exact_pool);
    let pie = CairoPie::from_bytes(pie_zip).map_err(|e| ProverError::InvalidPie(e.to_string()))?;
    let pie_steps = pie.execution_resources.n_steps;
    let threads = opts.threads;

    let handle = std::thread::Builder::new()
        .name("snip36-prover".into())
        .stack_size(opts.stack_bytes.max(8 << 20))
        .spawn(move || {
            with_pool(threads, move || {
                let t0 = Instant::now();
                let pre = precomputes_locked()?;
                let precomputes_ms = t0.elapsed().as_millis() as u64;
                let t1 = Instant::now();
                let out = privacy_recursive_prove(pie, pre)
                    .map_err(|e| ProverError::Prove(e.to_string()))?;
                Ok::<_, ProverError>((out, precomputes_ms, t1.elapsed().as_millis() as u64))
            })?
        })
        .map_err(|e| ProverError::Prove(e.to_string()))?;
    let (out, precomputes_ms, prove_ms) = handle.join().map_err(|_| ProverError::Panicked)??;
    Ok(ProofResult {
        proof: out.proof,
        output_preimage: out
            .output_preimage
            .iter()
            .map(|f: &Felt| format!("{f:#x}"))
            .collect(),
        pie_steps,
        precomputes_ms,
        prove_ms,
    })
}

/// Verifies a proof against its public output preimage with the stock verifier.
pub fn verify(proof: &[u8], output_preimage: &[String]) -> Result<(), ProverError> {
    let felts = output_preimage
        .iter()
        .map(|s| Felt::from_hex(s).map_err(|e| ProverError::Verify(e.to_string())))
        .collect::<Result<Vec<_>, _>>()?;
    let po = PrivacyProofOutput {
        proof: proof.to_vec(),
        output_preimage: felts,
    };
    verify_recursive_circuit(&po).map_err(|e| ProverError::Verify(e.to_string()))
}
