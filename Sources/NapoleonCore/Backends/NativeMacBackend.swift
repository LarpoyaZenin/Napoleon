import Foundation
import AppKit
import Darwin

/// Executes native macOS games: Mach-O executables (ARM64, universal, Intel via
/// Rosetta) and application bundles (.app via NSWorkspace).
/// Process creation is verified before the game is reported as running.
public final class NativeMacBackend: LaunchBackend {
    public nonisolated static let backendID = "native-macos"

    public init() {}

    public var info: BackendInfo {
        let rosettaNote = RosettaDetector.isRosettaAvailable()
            ? "Rosetta 2 is installed for Intel binaries."
            : "Rosetta 2 is not installed; Intel-only binaries will fail to launch."
        return BackendInfo(
            id: Self.backendID,
            name: "Native macOS execution",
            status: .ready,
            formats: [
                ExecutableFormat.machOArm64.label,
                ExecutableFormat.machOUniversal.label,
                ExecutableFormat.machOX86_64.label,
            ],
            note: "Launches Mach-O executables and .app bundles directly on Apple Silicon. " + rosettaNote)
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        switch file.format {
        case .machOArm64, .machOUniversal, .machOX86_64: return true
        default: return false
        }
    }

    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        let file = request.file
        let runtime = file.format == .machOX86_64
            ? "macOS (Rosetta 2 x86-64 translation)"
            : "macOS native (ARM64)"

        let game = RunningGame(
            titleName: request.titleName,
            file: file,
            backendID: Self.backendID,
            backendName: "Native macOS",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            runtimeDescription: runtime)

        if file.url.pathExtension.lowercased() == "app" {
            return try await launchBundle(game: game, request: request)
        }
        return try launchExecutable(game: game, request: request)
    }

    // MARK: Plain executable

    private func launchExecutable(game: RunningGame, request: LaunchRequest) throws -> RunningGame {
        let process = Process()
        process.executableURL = request.file.url
        process.currentDirectoryURL = request.workingDirectory
        process.arguments = request.arguments
        if !request.environment.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            for (key, value) in request.environment { merged[key] = value }
            process.environment = merged
        }

        // Attach log redirection BEFORE spawning so the child never inherits
        // Napoleon's own standard streams.
        game.attach(process: process)
        do {
            try process.run()
        } catch {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed(error.localizedDescription)
        }
        // Verify real process creation before reporting success.
        guard process.processIdentifier > 0 else {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed("No process identifier was returned.")
        }
        game.markSpawned()
        return game
    }

    // MARK: Application bundle

    /// Locked box for the NSWorkspace completion handler (which runs on an
    /// internal queue).
    private final class BundleLaunchBox: @unchecked Sendable {
        private let lock = NSLock()
        private var app: NSRunningApplication?
        private var error: Error?
        private var done = false

        func complete(app: NSRunningApplication?, error: Error?) {
            lock.lock()
            self.app = app
            self.error = error
            self.done = true
            lock.unlock()
        }

        /// Returns the result exactly once, or nil while still pending.
        func take() -> (app: NSRunningApplication?, error: Error?)? {
            lock.lock()
            defer { lock.unlock() }
            guard done else { return nil }
            done = false
            return (app, error)
        }
    }

    private func launchBundle(game: RunningGame, request: LaunchRequest) async throws -> RunningGame {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = request.arguments
        configuration.createsNewApplicationInstance = true // each Play is a new instance
        if !request.environment.isEmpty {
            configuration.environment = request.environment
        }

        let box = BundleLaunchBox()
        NSWorkspace.shared.openApplication(at: request.file.url, configuration: configuration) { app, error in
            box.complete(app: app, error: error)
        }

        // Bounded wait for the completion handler (bundle spawn is fast, but
        // not synchronous).
        let deadline = Date().addingTimeInterval(10)
        var result: (app: NSRunningApplication?, error: Error?)?
        while result == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            result = box.take()
        }

        guard let (app, error) = result else {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed(
                "NSWorkspace did not return a running application instance within 10 s.")
        }
        if let error {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed(error.localizedDescription)
        }
        guard let app, app.processIdentifier > 0 else {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed(
                "No running application instance was returned by NSWorkspace.")
        }
        game.attach(application: app)
        return game
    }

    // MARK: Stop

    public func stop(_ game: RunningGame) async {
        game.state = .terminatedByUser
        if let process = game.process {
            await ProcessTerminator.stop(pid: game.pid) { process.isRunning }
        } else if game.pid > 0 {
            // .app bundle: escalate on the pid we created only.
            await ProcessTerminator.stop(pid: game.pid) { kill(game.pid, 0) == 0 }
        }
        await ProcessMonitor.shared.forget(pid: game.pid)
    }
}

extension RunningGame {
    /// .app bundles terminate asynchronously (no Process handle); the
    /// ExecutionManager's monitor loop detects the exit via isAlive.
    func recordBundleExit() {
        guard exitCode == nil, runningApplication != nil, state == .running else { return }
        if let app = runningApplication, app.isTerminated {
            exitCode = 0
            state = .exitedNormally
            terminationReason = "Application exited"
        }
    }
}

// MARK: - Rosetta detection (verified at runtime)

public enum RosettaDetector {
    public static func isRosettaAvailable() -> Bool {
        // The Rosetta runtime installs into /usr/libexec/rosetta.
        var isDirectory: ObjCBool = false
        let dirExists = FileManager.default.fileExists(atPath: "/usr/libexec/rosetta", isDirectory: &isDirectory)
            && isDirectory.boolValue
        return dirExists
    }
}
