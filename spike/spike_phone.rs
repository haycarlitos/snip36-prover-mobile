// SPDX-License-Identifier: Apache-2.0
// Measurement binary for kamui#44 step 3: the SNIP-36 recursive prover running natively on a
// phone, in one process, with no Python and no child processes.
//
//   spike_phone precomputes OUTPUT_DIR
//   spike_phone prove PIE_ZIP EXPECTED_OUTPUT_JSON OUTPUT_DIR
//   spike_phone verify PROOF_BIN EXPECTED_OUTPUT_JSON OUTPUT_DIR
//
// Env: STWO_EXACT_POOL=1 (exact-size column pool), SPIKE_THREADS (rayon threads, default: all cores), SPIKE_SAMPLE_MS (RSS sampling period,
// default 2000), SPIKE_STACK_MB (stack of the proving thread, default 64).
//
// Writes OUTPUT_DIR/result.json with wall times per step, the requested heap peak (counting
// allocator), the resident peak (VmHWM on Linux and Android, ps on macOS) and the RSS samples.
use std::alloc::{GlobalAlloc, Layout, System};
use std::error::Error;
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use cairo_vm::vm::runners::cairo_pie::CairoPie;
use privacy_circuit_verify::{PrivacyProofOutput, verify_recursive_circuit};
use privacy_prove::{prepare_recursive_prover_precomputes, privacy_recursive_prove};
use starknet_types_core::felt::Felt;

struct Counting;
static LIVE: AtomicUsize = AtomicUsize::new(0);
static PEAK: AtomicUsize = AtomicUsize::new(0);

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let p = unsafe { System.alloc(layout) };
        if !p.is_null() {
            bump(layout.size());
        }
        p
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        let p = unsafe { System.alloc_zeroed(layout) };
        if !p.is_null() {
            bump(layout.size());
        }
        p
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        LIVE.fetch_sub(layout.size(), Ordering::Relaxed);
        unsafe { System.dealloc(ptr, layout) }
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let p = unsafe { System.realloc(ptr, layout, new_size) };
        if !p.is_null() {
            LIVE.fetch_sub(layout.size(), Ordering::Relaxed);
            bump(new_size);
        }
        p
    }
}

fn bump(size: usize) {
    let live = LIVE.fetch_add(size, Ordering::Relaxed) + size;
    PEAK.fetch_max(live, Ordering::Relaxed);
}

#[global_allocator]
static ALLOC: Counting = Counting;

/// Resident set in kB (current, high-water mark) from the operating system.
fn resident_kb() -> (u64, u64) {
    if let Ok(status) = fs::read_to_string("/proc/self/status") {
        let field = |name: &str| {
            status
                .lines()
                .find(|l| l.starts_with(name))
                .and_then(|l| l.split_whitespace().nth(1))
                .and_then(|v| v.parse::<u64>().ok())
                .unwrap_or(0)
        };
        return (field("VmRSS:"), field("VmHWM:"));
    }
    // macOS: ps reports RSS in kB; there is no high-water mark, so the sampler keeps it.
    let out = std::process::Command::new("ps")
        .args(["-o", "rss=", "-p", &std::process::id().to_string()])
        .output()
        .ok();
    let rss = out
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .and_then(|s| s.trim().parse::<u64>().ok())
        .unwrap_or(0);
    (rss, 0)
}

fn mem_available_kb() -> u64 {
    fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|m| {
            m.lines()
                .find(|l| l.starts_with("MemAvailable:"))
                .and_then(|l| l.split_whitespace().nth(1))
                .and_then(|v| v.parse().ok())
        })
        .unwrap_or(0)
}

#[derive(Default)]
struct Samples {
    rows: Vec<serde_json::Value>,
    rss_peak_kb: u64,
    hwm_peak_kb: u64,
    mem_available_min_kb: u64,
}

fn start_sampler(started: Instant, stop: Arc<AtomicBool>, period: Duration) -> Arc<Mutex<Samples>> {
    let samples = Arc::new(Mutex::new(Samples { mem_available_min_kb: u64::MAX, ..Default::default() }));
    let out = samples.clone();
    let purge = env_usize("SPIKE_PURGE").unwrap_or(0) == 1;
    std::thread::Builder::new()
        .name("sampler".into())
        .spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                if purge {
                    bionic::purge();
                }
                let (rss, hwm) = resident_kb();
                let avail = mem_available_kb();
                let live = LIVE.load(Ordering::Relaxed);
                let peak = PEAK.load(Ordering::Relaxed);
                let t = started.elapsed().as_millis();
                eprintln!(
                    "SAMPLE t={t}ms rss={}MB hwm={}MB heap_live={}MB heap_peak={}MB mem_available={}MB",
                    rss / 1024,
                    hwm / 1024,
                    live >> 20,
                    peak >> 20,
                    avail / 1024
                );
                let mut s = out.lock().unwrap();
                s.rss_peak_kb = s.rss_peak_kb.max(rss);
                s.hwm_peak_kb = s.hwm_peak_kb.max(hwm);
                if avail > 0 {
                    s.mem_available_min_kb = s.mem_available_min_kb.min(avail);
                }
                s.rows.push(serde_json::json!({
                    "t_ms": t, "rss_kb": rss, "hwm_kb": hwm, "heap_live": live, "heap_peak": peak,
                    "mem_available_kb": avail,
                }));
                drop(s);
                std::thread::sleep(period);
            }
        })
        .expect("sampler thread");
    samples
}

fn env_usize(name: &str) -> Option<usize> {
    std::env::var(name).ok().and_then(|v| v.parse().ok())
}

// Bionic (Android) malloc knobs. M_DECAY_TIME 0 releases freed pages to the kernel at once instead
// of keeping them for reuse; M_PURGE forces that release now. Both change resident memory, never
// what the prover computes. Measurement-only: a library would decide this per host.
#[cfg(target_os = "android")]
mod bionic {
    unsafe extern "C" {
        fn mallopt(param: i32, value: i32) -> i32;
    }
    const M_DECAY_TIME: i32 = -100;
    const M_PURGE: i32 = -101;
    pub fn set_decay(seconds: i32) -> bool {
        unsafe { mallopt(M_DECAY_TIME, seconds) == 1 }
    }
    pub fn purge() -> bool {
        unsafe { mallopt(M_PURGE, 0) == 1 }
    }
}
#[cfg(not(target_os = "android"))]
mod bionic {
    pub fn set_decay(_seconds: i32) -> bool {
        false
    }
    pub fn purge() -> bool {
        false
    }
}

fn run(args: Vec<String>) -> Result<serde_json::Value, Box<dyn Error>> {
    let mode = args.get(1).cloned().unwrap_or_default();
    let (out_dir, pie_or_proof, expected_path): (PathBuf, Option<PathBuf>, Option<PathBuf>) = match mode.as_str() {
        "precomputes" if args.len() == 3 => (PathBuf::from(&args[2]), None, None),
        "prove" | "verify" if args.len() == 5 => {
            (PathBuf::from(&args[4]), Some(PathBuf::from(&args[2])), Some(PathBuf::from(&args[3])))
        }
        _ => {
            return Err("usage: spike_phone precomputes OUT | prove PIE EXPECTED OUT | verify PROOF EXPECTED OUT".into());
        }
    };
    fs::create_dir_all(&out_dir)?;

    let threads = env_usize("SPIKE_THREADS").unwrap_or_else(num_cpus_fallback);
    rayon::ThreadPoolBuilder::new()
        .num_threads(threads)
        .stack_size(16 << 20)
        .build_global()?;
    let decay = env_usize("SPIKE_DECAY").map(|d| (d as i32, bionic::set_decay(d as i32)));
    if let Some((d, ok)) = decay {
        eprintln!("KNOB M_DECAY_TIME={d} applied={ok}");
    }

    let started = Instant::now();
    let stop = Arc::new(AtomicBool::new(false));
    let period = Duration::from_millis(env_usize("SPIKE_SAMPLE_MS").unwrap_or(2000) as u64);
    let samples = start_sampler(started, stop.clone(), period);
    let mem_available_start_kb = mem_available_kb();

    let mut precomputes_ms = 0u128;
    let mut prove_ms = 0u128;
    let mut pie_steps = 0usize;
    let mut proof_output: Option<PrivacyProofOutput> = None;

    if mode == "precomputes" || mode == "prove" {
        let t = Instant::now();
        let pre = prepare_recursive_prover_precomputes()?;
        precomputes_ms = t.elapsed().as_millis();
        eprintln!("STEP precomputes_ms={precomputes_ms} heap_peak={}MB", PEAK.load(Ordering::Relaxed) >> 20);
        if mode == "prove" {
            let pie = CairoPie::read_zip_file(pie_or_proof.as_ref().unwrap())?;
            pie_steps = pie.execution_resources.n_steps;
            eprintln!("PIE steps={pie_steps}");
            let t = Instant::now();
            let result = privacy_recursive_prove(pie, pre)?;
            prove_ms = t.elapsed().as_millis();
            eprintln!("STEP prove_ms={prove_ms} heap_peak={}MB proof_bytes={}", PEAK.load(Ordering::Relaxed) >> 20, result.proof.len());
            fs::write(out_dir.join("proof.bin"), &result.proof)?;
            let felts: Vec<String> = result.output_preimage.iter().map(|f| format!("{f:#x}")).collect();
            fs::write(out_dir.join("output_preimage.json"), serde_json::to_vec_pretty(&felts)?)?;
            proof_output = Some(result);
        }
    } else {
        proof_output = Some(PrivacyProofOutput {
            proof: fs::read(pie_or_proof.as_ref().unwrap())?,
            output_preimage: Vec::new(),
        });
    }

    let mut verify_ms = 0u128;
    let mut output_matches = serde_json::Value::Null;
    if let Some(mut po) = proof_output.take() {
        let expected: Vec<Felt> = serde_json::from_slice(&fs::read(expected_path.as_ref().unwrap())?)?;
        if mode == "verify" {
            po.output_preimage = expected.clone();
        }
        output_matches = serde_json::Value::Bool(po.output_preimage == expected);
        if po.output_preimage != expected {
            eprintln!("WARN output preimage differs from the expected fixture");
        }
        let t = Instant::now();
        verify_recursive_circuit(&po)?;
        verify_ms = t.elapsed().as_millis();
        eprintln!("STEP verify_ms={verify_ms}");
        proof_output = Some(po);
    }

    stop.store(true, Ordering::Relaxed);
    std::thread::sleep(period.min(Duration::from_millis(200)));
    let (rss_now, hwm_now) = resident_kb();
    let s = samples.lock().unwrap();
    let heap_peak = PEAK.load(Ordering::Relaxed);
    let report = serde_json::json!({
        "mode": mode,
        "threads": threads,
        "stack_mb": env_usize("SPIKE_STACK_MB").unwrap_or(64),
        "knob_decay": decay.map(|(d, ok)| serde_json::json!({"seconds": d, "applied": ok})),
        "knob_purge": env_usize("SPIKE_PURGE").unwrap_or(0) == 1,
        "variant": std::env::var("SPIKE_VARIANT").unwrap_or_else(|_| "base".into()),
        "pie_steps": pie_steps,
        "proof_bytes": proof_output.as_ref().map(|p| p.proof.len()).unwrap_or(0),
        "proof_header_hex": proof_output.as_ref().map(|p| hex_prefix(&p.proof, 35)),
        "output_matches_expected": output_matches,
        "precomputes_ms": precomputes_ms,
        "prove_ms": prove_ms,
        "verify_ms": verify_ms,
        "total_ms": started.elapsed().as_millis(),
        "heap_peak_bytes": heap_peak,
        "heap_peak_gb": heap_peak as f64 / 1e9,
        "rss_peak_kb": s.rss_peak_kb.max(rss_now),
        "hwm_peak_kb": s.hwm_peak_kb.max(hwm_now),
        "rss_peak_gb": (s.rss_peak_kb.max(rss_now) as f64) * 1024.0 / 1e9,
        "hwm_peak_gb": (s.hwm_peak_kb.max(hwm_now) as f64) * 1024.0 / 1e9,
        "mem_available_start_kb": mem_available_start_kb,
        "mem_available_min_kb": if s.mem_available_min_kb == u64::MAX { 0 } else { s.mem_available_min_kb },
        "samples": s.rows,
        "os": std::env::consts::OS,
        "arch": std::env::consts::ARCH,
    });
    fs::write(out_dir.join("result.json"), serde_json::to_vec_pretty(&report)?)?;
    Ok(report)
}

fn hex_prefix(bytes: &[u8], n: usize) -> String {
    bytes.iter().take(n).map(|b| format!("{b:02x}")).collect()
}

fn num_cpus_fallback() -> usize {
    std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1)
}

fn main() {
    // STWO_EXACT_POOL=1: exact-size column pool (patch 0002), the knob the measurements name.
    stwo::prover::mempool::set_exact_pool(std::env::var("STWO_EXACT_POOL").map(|v| v == "1").unwrap_or(false));
    tracing_subscriber::fmt()
        .with_max_level(tracing::Level::INFO)
        .with_timer(tracing_subscriber::fmt::time::uptime())
        .with_writer(std::io::stderr)
        .init();
    let args: Vec<String> = std::env::args().collect();
    let stack = env_usize("SPIKE_STACK_MB").unwrap_or(64) << 20;
    // Never prove on the main thread: its stack is 1 MB on iOS and 8 MB on Linux; the WASM build
    // needed 8 MB and the recursion is deep.
    let worker = std::thread::Builder::new()
        .name("prover".into())
        .stack_size(stack)
        .spawn(move || run(args).map_err(|e| e.to_string()))
        .expect("prover thread");
    match worker.join() {
        Ok(Ok(report)) => {
            let summary = serde_json::json!({
                "mode": report["mode"], "threads": report["threads"], "pie_steps": report["pie_steps"],
                "proof_bytes": report["proof_bytes"], "output_matches_expected": report["output_matches_expected"],
                "precomputes_ms": report["precomputes_ms"], "prove_ms": report["prove_ms"],
                "verify_ms": report["verify_ms"], "total_ms": report["total_ms"],
                "heap_peak_gb": report["heap_peak_gb"], "rss_peak_gb": report["rss_peak_gb"],
                "hwm_peak_gb": report["hwm_peak_gb"], "mem_available_min_kb": report["mem_available_min_kb"],
            });
            println!("{summary}");
        }
        Ok(Err(e)) => {
            eprintln!("ERROR {e}");
            std::process::exit(1);
        }
        Err(_) => {
            eprintln!("ERROR prover thread panicked");
            std::process::exit(2);
        }
    }
}
