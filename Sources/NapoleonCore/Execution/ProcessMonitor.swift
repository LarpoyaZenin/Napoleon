import Foundation
import Darwin

/// Samples real per-process metrics (CPU seconds, physical footprint) using
/// proc_pid_rusage. CPU percent is derived from the delta between samples —
/// no fabricated numbers. Unmeasurable metrics are reported as unavailable.
public actor ProcessMonitor {
    public static let shared = ProcessMonitor()
    private var lastCPURunning = [Int32: Double]() // pid -> cpu seconds at last sample

    public init() {}

    /// Returns stats for a pid, or nil when the process is gone or unreadable.
    public func sample(pid: Int32) -> ProcessStats? {
        guard pid > 0, isAlive(pid) else {
            lastCPURunning.removeValue(forKey: pid)
            return nil
        }
        var usage = rusage_info_v2()
        let result: Int32 = withUnsafeMutableBytes(of: &usage) { raw in
            proc_pid_rusage(pid, RUSAGE_INFO_V2,
                            raw.baseAddress?.assumingMemoryBound(to: Optional<UnsafeMutableRawPointer>.self))
        }
        guard result == 0 else { return nil }

        // proc_pid_rusage reports CPU times in nanoseconds.
        let cpuSeconds = Double(usage.ri_user_time + usage.ri_system_time) / 1_000_000_000.0
        let previous = lastCPURunning[pid]
        lastCPURunning[pid] = cpuSeconds

        let cpuPercent: Double
        if let previous {
            cpuPercent = max(0, cpuSeconds - previous) * 100.0 / Double(ProcessMonitor.sampleInterval)
        } else {
            cpuPercent = 0 // first sample: baseline only
        }

        return ProcessStats(
            pid: pid,
            cpuPercent: cpuPercent,
            memoryBytes: UInt64(usage.ri_phys_footprint),
            cpuSeconds: cpuSeconds,
            sampledAt: Date())
    }

    /// Processes Napoleon no longer tracks should not keep monitor memory.
    public func forget(pid: Int32) {
        lastCPURunning.removeValue(forKey: pid)
    }

    public func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    static let sampleInterval: Double = 2.0
}
