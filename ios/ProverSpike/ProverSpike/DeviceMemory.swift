import Foundation
import Darwin

/// Memory figures of this process as iOS accounts them. `phys_footprint` is what Jetsam compares
/// against the per-app limit; `os_proc_available_memory` is how much of that limit is left.
enum DeviceMemory {
    /// Bytes this process may still allocate before Jetsam kills it (0 when the kernel does not say).
    static func available() -> UInt64 {
        UInt64(os_proc_available_memory())
    }

    /// Current physical footprint and its peak, in bytes, from `task_info(TASK_VM_INFO)`.
    static func footprint() -> (now: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (UInt64(info.phys_footprint), UInt64(info.ledger_phys_footprint_peak))
    }

    static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    static func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func gb(_ bytes: UInt64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1e9)
    }
}
