import Foundation

/// A real execution backend. Every backend states its actual capabilities and
/// limitations; availability is verified, never assumed.
@MainActor
public protocol LaunchBackend: AnyObject {
    var info: BackendInfo { get }
    /// Refreshes backend state (detection, validation). Async where validation
    /// requires inspecting runtimes or running version queries.
    func refresh() async
    func canLaunch(_ file: DiscoveredFile) -> Bool
    func launch(_ request: LaunchRequest) async throws -> RunningGame
    /// Requests graceful termination of a game this backend started.
    func stop(_ game: RunningGame) async
    /// Called once when a game this backend started has exited or been
    /// stopped. Backends use it for cleanup (e.g. ending lingering runtime
    /// helpers). Default: nothing.
    func gameDidEnd(_ game: RunningGame) async
}

extension LaunchBackend {
    public func gameDidEnd(_ game: RunningGame) async {}
}

/// Default no-op refresh for simple backends.
extension LaunchBackend {
    public func refresh() async {}
}

public enum ProcessTerminator {
    /// All processes whose parent chain leads to `pid` (excluding `pid`),
    /// via the kernel process table. Used to avoid orphaned runtime helpers
    /// (e.g. wineserver) when stopping a Wine-hosted game.
    @MainActor
    public static func descendantPIDs(of pid: Int32) -> [Int32] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Grow the buffer by 10% for processes created between the two calls.
        let count = size / MemoryLayout<kinfo_proc>.stride
        var buffer = [kinfo_proc](repeating: kinfo_proc(), count: count + count / 10 + 1)
        size = buffer.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &buffer, &size, nil, 0) == 0 else { return [] }
        var children: [Int32: [Int32]] = [:]
        for proc in buffer where proc.kp_proc.p_pid > 0 {
            children[proc.kp_eproc.e_ppid, default: []].append(proc.kp_proc.p_pid)
        }
        var descendants: Set<Int32> = []
        var queue = children[pid] ?? []
        while let next = queue.popLast() {
            guard descendants.insert(next).inserted else { continue }
            queue.append(contentsOf: children[next] ?? [])
        }
        return descendants.sorted()
    }

    /// Stops a process tree: children first, then the root, each with the
    /// escalating SIGTERM → SIGKILL treatment. Best effort — verification
    /// uses signal probing, so an exited process is never touched.
    @MainActor
    public static func stopTree(pid: Int32) async {
        guard pid > 0 else { return }
        let descendants = descendantPIDs(of: pid)
        // Reverse order: leaves first so nothing respawns a parent's work.
        for child in descendants.reversed() {
            kill(child, SIGTERM)
        }
        try? await Task.sleep(nanoseconds: 750_000_000)
        for child in descendants where kill(child, 0) == 0 {
            kill(child, SIGKILL)
        }
        await stop(pid: pid) { kill(pid, 0) == 0 }
    }

    /// Escalating graceful termination for a process Napoleon owns:
    /// SIGINT → SIGTERM → SIGKILL, with verification between steps.
    @MainActor
    public static func stop(pid: Int32, isRunning: @MainActor () -> Bool) async {
        guard pid > 0 else { return }
        // 1) SIGINT — lets well-behaved apps run their exit handlers.
        if isRunning() { kill(pid, SIGINT) }
        for _ in 0..<6 {
            if !isRunning() { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // 2) SIGTERM
        if isRunning() { kill(pid, SIGTERM) }
        for _ in 0..<6 {
            if !isRunning() { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // 3) SIGKILL — last resort, still only our pid.
        if isRunning() { kill(pid, SIGKILL) }
        for _ in 0..<6 {
            if !isRunning() { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}
