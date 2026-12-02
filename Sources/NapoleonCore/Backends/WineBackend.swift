import Foundation
import AppKit
import Darwin

/// Executes genuine Windows PC games through an installed Wine runtime.
///
/// Rules enforced here:
///  - Wine must be detected AND validated (`wine --version` succeeds) before
///    this backend reports ready.
///  - Xbox GDK console executables are refused at the backend level too —
///    defense in depth on top of the compatibility classifier.
///  - A valid, isolated prefix is required before any launch.
public final class WineBackend: LaunchBackend {
    public nonisolated static let backendID = "wine"
    public nonisolated static let backendName = "Wine (Windows PC games)"

    private var detected: WineInstallation?
    private var prefixReady: [String: Bool] = [:]

    public init() {}

    public var info: BackendInfo {
        guard let wine = detected else {
            return BackendInfo(
                id: Self.backendID,
                name: Self.backendName,
                status: .unavailable,
                formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
                note: "No validated Wine installation was found. Install Wine (e.g. `brew install --cask wine-stable`) or point Settings → Runtimes at an existing wine binary. Napoleon never installs runtimes silently.")
        }
        let archNote = wine.architecture.contains("Rosetta")
            ? "Runs under Rosetta 2." : "Native \(wine.architecture) build."
        return BackendInfo(
            id: Self.backendID,
            name: Self.backendName,
            status: wine.validated ? .ready : .unavailable,
            formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
            note: "\(wine.description) at \(wine.binaryPath). \(archNote) Games run in isolated prefixes under \(WinePrefixManager.shared.prefixRoot.path). Not for Xbox GDK console builds.")
    }

    // MARK: Detection

    public func refresh() async {
        await RuntimeManager.shared.detectAll()
        detected = await RuntimeManager.shared.preferredWine()
    }

    // MARK: Compatibility gate

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        guard detected?.validated == true else { return false }
        switch file.format {
        case .peX64, .peX86:
            // Defense in depth: never launch console-marked executables even
            // if a caller passes one directly.
            let markers = Set(file.peAnalysis.markers.map { $0.lowercased() })
            let imports = Set(file.peAnalysis.imports.map { $0.lowercased() })
            let consoleEvidence = markers.union(imports)
                .intersection(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
            return consoleEvidence.isEmpty
        default:
            return false
        }
    }

    // MARK: Launch

    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        guard let wine = detected, wine.validated else {
            throw LaunchError.backendNotReady(Self.backendID)
        }

        let wineBinary = URL(fileURLWithPath: wine.binaryPath)

        // Prefix: the request's configured prefix, else an isolated per-game prefix.
        let prefixURL: URL
        if let configured = request.prefixPath, !configured.isEmpty {
            prefixURL = URL(filePath: configured, directoryHint: .isDirectory)
        } else {
            prefixURL = await WinePrefixManager.shared.defaultPrefix(forGameNamed: request.titleName)
        }

        if !(await WinePrefixManager.shared.isValidPrefix(prefixURL)) {
            try await WinePrefixManager.shared.createPrefix(at: prefixURL, using: wineBinary)
        }

        let game = RunningGame(
            titleName: request.titleName,
            file: request.file,
            backendID: Self.backendID,
            backendName: "Wine",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            runtimeDescription: "\(wine.description) · prefix \(prefixURL.lastPathComponent)")

        try WineProcessFactory.start(
            game: game,
            wineBinary: wineBinary,
            target: request.file.url,
            arguments: request.arguments,
            environment: request.environment,
            workingDirectory: request.workingDirectory,
            prefix: prefixURL)

        await LogStore.shared.add(level: .info, category: "launch",
                                  message: "Wine launch: \(request.file.name) pid \(game.pid) prefix \(prefixURL.lastPathComponent)")
        return game
    }

    // MARK: Stop

    public func stop(_ game: RunningGame) async {
        game.state = .terminatedByUser
        if let process = game.process {
            await ProcessTerminator.stop(pid: game.pid) { process.isRunning }
        }
        await ProcessMonitor.shared.forget(pid: game.pid)
    }
}

// MARK: - Shared Wine process factory

/// Constructs and starts the wine launcher process for both Wine-family
/// backends. Process creation is verified before the caller reports success.
@MainActor
enum WineProcessFactory {
    static func start(game: RunningGame,
                      wineBinary: URL,
                      target: URL,
                      arguments: [String],
                      environment: [String: String],
                      workingDirectory: URL,
                      prefix: URL) throws {
        let process = Process()
        process.executableURL = wineBinary
        // Wine takes the target executable as its first argument.
        process.arguments = [target.path] + arguments
        process.currentDirectoryURL = workingDirectory
        var merged = ProcessInfo.processInfo.environment
        merged["WINEPREFIX"] = prefix.path
        for (key, value) in environment { merged[key] = value }
        process.environment = merged

        // Attach log redirection BEFORE spawning.
        game.attach(process: process)
        do {
            try process.run()
        } catch {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed(error.localizedDescription)
        }
        guard process.processIdentifier > 0 else {
            game.state = .failedToStart
            throw LaunchError.processSpawnFailed("No process identifier was returned by the runtime.")
        }
        game.markSpawned()
    }
}

// MARK: - Game Porting Toolkit / D3DMetal backend

/// Wine execution using Apple's Game Porting Toolkit runtime when (and only
/// when) a GPTK installation with its Wine component is detected on disk.
/// D3DMetal availability is reported from detected component files; the
/// backend never claims D3DMetal is "active" beyond what path detection shows.
public final class GamePortingToolkitBackend: LaunchBackend {
    public nonisolated static let backendID = "gptk"
    public nonisolated static let backendName = "Game Porting Toolkit (D3DMetal)"

    private var status: GPTKStatus?

    public init() {}

    public var info: BackendInfo {
        guard let status else {
            return BackendInfo(
                id: Self.backendID,
                name: Self.backendName,
                status: .unavailable,
                formats: [ExecutableFormat.peX64.label],
                note: "Game Porting Toolkit has not been detected yet. Use Refresh in the Runtime Manager.")
        }
        guard let winePath = status.wineBinaryPath else {
            return BackendInfo(
                id: Self.backendID,
                name: Self.backendName,
                status: .unavailable,
                formats: [ExecutableFormat.peX64.label],
                note: "A GPTK root was found at \(status.rootPath) but no Wine binary inside it. GPTK must be installed from Apple's developer downloads; Napoleon does not download proprietary Apple components.")
        }
        let d3dNote = status.d3dmetalDetected
            ? "D3DMetal components detected: \(status.d3dmetalPaths.prefix(2).joined(separator: ", "))."
            : "D3DMetal components were NOT found in the GPTK tree; Direct3D translation cannot be confirmed."
        return BackendInfo(
            id: Self.backendID,
            name: Self.backendName,
            status: .ready,
            formats: [ExecutableFormat.peX64.label],
            note: "GPTK Wine \(status.wineVersion ?? "(version query failed)") at \(winePath). \(d3dNote)")
    }

    public func refresh() async {
        await RuntimeManager.shared.detectAll()
        status = await RuntimeManager.shared.gptk
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        guard let status, status.wineBinaryPath != nil else { return false }
        guard file.format == .peX64 || file.format == .peX86 else { return false }
        let markers = Set(file.peAnalysis.markers.map { $0.lowercased() })
        let imports = Set(file.peAnalysis.imports.map { $0.lowercased() })
        let consoleEvidence = markers.union(imports)
            .intersection(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
        return consoleEvidence.isEmpty
    }

    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        guard let status, let winePath = status.wineBinaryPath else {
            throw LaunchError.backendNotReady(Self.backendID)
        }

        let prefixURL: URL
        if let configured = request.prefixPath, !configured.isEmpty {
            prefixURL = URL(filePath: configured, directoryHint: .isDirectory)
        } else {
            prefixURL = await WinePrefixManager.shared.defaultPrefix(forGameNamed: request.titleName)
        }
        if !(await WinePrefixManager.shared.isValidPrefix(prefixURL)) {
            try await WinePrefixManager.shared.createPrefix(at: prefixURL, using: URL(fileURLWithPath: winePath))
        }

        let game = RunningGame(
            titleName: request.titleName,
            file: request.file,
            backendID: Self.backendID,
            backendName: "Game Porting Toolkit",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            runtimeDescription: "GPTK Wine \(status.wineVersion ?? "?") · D3DMetal \(status.d3dmetalDetected ? "components present" : "NOT confirmed") · prefix \(prefixURL.lastPathComponent)")

        try WineProcessFactory.start(
            game: game,
            wineBinary: URL(fileURLWithPath: winePath),
            target: request.file.url,
            arguments: request.arguments,
            environment: request.environment,
            workingDirectory: request.workingDirectory,
            prefix: prefixURL)

        await LogStore.shared.add(level: .info, category: "launch",
                                  message: "GPTK launch: \(request.file.name) pid \(game.pid)")
        return game
    }

    public func stop(_ game: RunningGame) async {
        game.state = .terminatedByUser
        if let process = game.process {
            await ProcessTerminator.stop(pid: game.pid) { process.isRunning }
        }
        await ProcessMonitor.shared.forget(pid: game.pid)
    }
}
