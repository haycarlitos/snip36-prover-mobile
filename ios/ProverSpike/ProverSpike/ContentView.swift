import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var runner = ProverRunner()
    @State private var threads: UInt32 = 0
    @State private var exactPool = true
    /// The PIE to prove, without the .pie.zip suffix: in Documents, else in the bundle.
    @State private var fixture = "strk20-transfer"

    var body: some View {
        NavigationStack {
            Form {
                Section("Device") {
                    row("RAM", DeviceMemory.gb(DeviceMemory.physicalMemory))
                    row("Available to this app", DeviceMemory.gb(runner.availableNow))
                    row("Footprint now", DeviceMemory.gb(runner.footprintNow))
                    row("Thermal", DeviceMemory.thermalState())
                    row("Library", version())
                    row("Executor", executorVersion())
                }
                Section("Options") {
                    Stepper("Threads: \(threads == 0 ? "all" : String(threads))", value: $threads, in: 0...8)
                    Toggle("Exact-size column pool", isOn: $exactPool)
                }
                Section {
                    Button(runner.running ? "Proving..." : "Prove \(fixture)") {
                        runner.run(fixture: fixture, threads: threads, exactPool: exactPool)
                    }
                    .disabled(runner.running)
                    Text(runner.status).font(.footnote).foregroundStyle(.secondary)
                }
                if !runner.log.isEmpty {
                    Section("Log") {
                        ForEach(Array(runner.log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(.footnote, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle("SNIP-36 prover")
            .onAppear {
                runner.refresh()
                autostartIfAsked()
            }
        }
    }

    /// Launch arguments land in UserDefaults, so a run can be driven from the Mac without touching
    /// the screen: xcrun devicectl device process launch ... org.snip36.proverspike -autostart 1 -threads 4 -exact 0
    /// -fixture NAME proves Documents/NAME.pie.zip (or the bundled NAME.pie.zip).
    private func autostartIfAsked() {
        let d = UserDefaults.standard
        // -openURL URL hands a page to Safari, to measure the browser prover on the same device
        // without touching the screen.
        if let text = d.string(forKey: "openURL"), let url = URL(string: text) {
            UIApplication.shared.open(url)
            return
        }
        guard d.bool(forKey: "autostart"), !runner.running else { return }
        // Read into locals: a @State write is not guaranteed to read back inside the same call.
        let t = d.object(forKey: "threads") == nil ? threads : UInt32(max(0, min(8, d.integer(forKey: "threads"))))
        let e = d.object(forKey: "exact") == nil ? exactPool : d.bool(forKey: "exact")
        let f = (d.string(forKey: "fixture") ?? "").isEmpty ? fixture : d.string(forKey: "fixture")!
        threads = t
        exactPool = e
        fixture = f
        runner.note("launch arguments: \(ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "))")
        // Script-driven runs start from a clean Documents and consume a pushed PIE (-consumePie 1).
        // -executions N reads NAME.capture.json, runs the executor N times and, unless -prove 0,
        // proves the PIE it made.
        runner.run(fixture: f, threads: t, exactPool: e, consumePie: d.bool(forKey: "consumePie"), clearResults: true,
                   executions: d.integer(forKey: "executions"), prove: d.object(forKey: "prove") == nil || d.bool(forKey: "prove"))
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}
