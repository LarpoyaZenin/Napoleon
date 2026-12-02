import Foundation
import AppKit
import Darwin

/// Executes genuine Windows PC games through an installed Wine runtime.
///
/// Rules enforced here:
///  - Wine must be detected, validated (actual `wine --version` execution) AND
///    runnable (layout complete, Rosetta available when the binary is x86-64)
///    before this backend reports ready.
///  - Xbox GDK console executables are refused at the backend level too —
///    defense in depth on top of the compatibility classifier.
///  - A valid, isolated prefix is required before any launch.
public final class WineBackend: LaunchBackend {
    public nonisolated static let backendID = "wine"
    public nonisolated static let backendName = "Wine (Windows PC games)"

    private var detected: WineInstallation?

    public init() {}

    public var info: BackendInfo {
        guard let wine = detected else {
            return BackendInfo(
                id: Self.backendID,
                name: Self.backendName,
                status: .unavailable,
                formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
                note: "No Wine installation was detected. Install Wine yourself (e.g. `brew install --cask wine-stable`) or select an existing binary in the Runtime Manager. Napoleon never installs runtimes silently.")
        }
        // Honest, stage-by-stage availability.
        let status: BackendStatus = wine.isRunnable ? .ready : .unavailable
        var notes: [String] = [
            "\(wine.kind.provider) · \(wine.validationSummary)",
            "Binary: \(wine.binaryPath)",
        ]
        if let layout = wine.runtimeLayout, !layout.isComplete {
            notes.append("Runtime layout incomplete — missing \(layout.missingDescription).")
        }
        if wine.rosettaRequired {
            notes.append(RosettaDetector.isRosettaAvailable()
                ? "x86-64 binary executes through Rosetta 2."
                : "x86-64 binary requires Rosetta 2, which is not installed — this runtime cannot execute until Rosetta is installed.")
        }
        notes.append("Games run in isolated prefixes under \(WinePrefixManager.shared.prefixRoot.path). Not for Xbox GDK console builds.")
        return BackendInfo(
            id: Self.backendID,
            name: Self.backendName,
            status: status,
            formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
            note: notes.joined(separator: " "))
    }

    // MARK: Detection

    public func refresh() async {
        await RuntimeManager.shared.detectAll()
        detected = await RuntimeManager.shared.preferredWine()
    }

    // MARK: Compatibility gate

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        guard let wine = detected, wine.isRunnable else { return false }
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
        guard let wine = detected, wine.isRunnable else {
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

        if !(await WinePrefixManager.shared.isFullyInitialized(prefixURL)) {
            try await WinePrefixManager.shared.createPrefix(
                at: prefixURL, using: wineBinary, installation: wine)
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
            installation: wine,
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
/// backends. Uses the centralized RuntimeEnvironment builder; process creation
/// is verified before the caller reports success. No shell interpolation ever
/// happens — Foundation Process passes arguments verbatim, so paths with
/// spaces are safe.
@MainActor
enum WineProcessFactory {
    static func start(game: RunningGame,
                      wineBinary: URL,
                      installation: WineInstallation? = nil,
                      target: URL,
                      arguments: [String],
                      environment: [String: String],
                      workingDirectory: URL,
                      prefix: URL) throws {
        // Centralized runtime environment (PATH prepend, WINEPREFIX), with the
        // request's own overrides applied last.
        let runtimeEnvironment = RuntimeEnvironment.wineEnvironment(
            installation: installation,
            wineBinaryPath: wineBinary.path,
            prefixPath: prefix.path,
            overrides: environment)

        let process = Process()
        process.executableURL = wineBinary
        // Wine takes the target executable as its first argument.
        process.arguments = [target.path] + arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = runtimeEnvironment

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
            status: status.wineVersion != nil ? .ready : .unavailable,
            formats: [ExecutableFormat.peX64.label],
            note: "GPTK Wine \(status.wineVersion ?? "(version query failed)") at \(winePath). \(d3dNote)")
    }

    public func refresh() async {
        await RuntimeManager.shared.detectAll()
        status = await RuntimeManager.shared.gptk
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        guard let status, status.wineBinaryPath != nil, status.wineVersion != nil else { return false }
        guard file.format == .peX64 || file.format == .peX86 else { return false }
        let markers = Set(file.peAnalysis.markers.map { $0.lowercased() })
        let imports = Set(file.peAnalysis.imports.map { $0.lowercased() })
        let consoleEvidence = markers.union(imports)
            .intersection(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
        return consoleEvidence.isEmpty
    }

    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        guard let status, let winePath = status.wineBinaryPath, status.wineVersion != nil else {
            throw LaunchError.backendNotReady(Self.backendID)
        }

        let prefixURL: URL
        if let configured = request.prefixPath, !configured.isEmpty {
            prefixURL = URL(filePath: configured, directoryHint: .isDirectory)
        } else {
            prefixURL = await WinePrefixManager.shared.defaultPrefix(forGameNamed: request.titleName)
        }
        if !(await WinePrefixManager.shared.isFullyInitialized(prefixURL)) {
            try await WinePrefixManager.shared.createPrefix(
                at: prefixURL, using: URL(fileURLWithPath: winePath))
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
