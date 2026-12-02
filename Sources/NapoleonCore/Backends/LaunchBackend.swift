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
}

/// Default no-op refresh for simple backends.
extension LaunchBackend {
    public func refresh() async {}
}

public enum ProcessTerminator {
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
