// memhog MB [SECONDS]: allocates MB megabytes, touches every page every 5 s so the kernel cannot
// swap them out quietly, and exits after SECONDS (default: forever). Prints its RSS once a minute.
use std::time::{Duration, Instant};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mb: usize = args.get(1).and_then(|v| v.parse().ok()).expect("usage: memhog MB [SECONDS]");
    let seconds: u64 = args.get(2).and_then(|v| v.parse().ok()).unwrap_or(u64::MAX);
    let bytes = mb << 20;
    let mut buf = vec![0u8; bytes];
    let started = Instant::now();
    let mut stamp: u8 = 1;
    let mut last_print = Instant::now() - Duration::from_secs(60);
    loop {
        for i in (0..bytes).step_by(4096) {
            buf[i] = stamp;
        }
        stamp = stamp.wrapping_add(1);
        if last_print.elapsed() >= Duration::from_secs(60) {
            let rss = std::fs::read_to_string("/proc/self/status")
                .ok()
                .and_then(|s| s.lines().find(|l| l.starts_with("VmRSS:")).map(|l| l.to_string()))
                .unwrap_or_default();
            eprintln!("memhog {mb} MB alive {}s {rss}", started.elapsed().as_secs());
            last_print = Instant::now();
        }
        if started.elapsed().as_secs() >= seconds {
            break;
        }
        std::thread::sleep(Duration::from_secs(5));
    }
}
