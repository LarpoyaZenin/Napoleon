import Foundation

/// Compatibility facade over the ExecutionManager.
/// The old one-shot launch API (used by the CLI and external callers) now
/// delegates to the full execution engine, preserving its semantics:
/// incompatible titles are refused with the honest verdict.
@available(*, deprecated, message: "Use ExecutionManager for the full lifecycle API.")
@MainActor
public final class LaunchService {
    private let manager = ExecutionManager()

    public init() {}

    public var backends: [BackendInfo] {
        get async {
            await manager.refreshBackends()
            return manager.backendInfos()
        }
    }

    /// Launches a title if and only if a ready backend exists for it.
    /// Returns a human-readable result message.
    public func launch(title: GameTitle, gameRoot: URL) async throws -> String {
        guard CompatibilityService.isLaunchable(title.verdict, backends: manager.backends) else {
            throw LaunchError.incompatible(title.verdict)
        }
        guard let backendID = title.verdict.candidateBackendIDs.first(where: { id in
            manager.backend(withID: id)?.info.status == .ready
        }), let backend = manager.backend(withID: backendID) else {
            throw LaunchError.noBackend(title.name)
        }
        guard let exec = CompatibilityService.launchableExecutables(title.executables, backend: backend).first else {
            throw LaunchError.notLaunchable(title.name)
        }
        let request = LaunchRequest(
            titleName: title.name,
            file: exec,
            backendID: backendID,
            arguments: [],
            environment: [:],
            workingDirectory: exec.url.deletingLastPathComponent(),
            prefixPath: nil)
        let game = try await manager.launch(request)
        return "Launched \(title.name) via \(game.backendName) — pid \(game.pid)"
    }
}
