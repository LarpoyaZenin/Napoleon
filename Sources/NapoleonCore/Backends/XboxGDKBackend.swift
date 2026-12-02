import Foundation
import Darwin

/// Experimental execution backend for Xbox GDK console executables through
/// the external VIctory project (halfwave50/VIctory-macOS, GPL-3.0).
///
/// How execution actually works (traced from VIctory's source):
///   Napoleon spawns VIctory's own Wine (`target/wine-cx`, CrossOver Wine
///   with ntdll/wineserver patches + SDL2) running VIctory's `victory.exe`
///   — a Rust loader/HLE host built for x86-64 Windows. The title is NEVER
///   run by Wine as an ordinary PE: victory.exe maps the console executable
///   into its own address space, patches Rosetta-incompatible code, binds
///   imports against VIctory's Xbox HLE modules plus D3DMetal-backed D3D12,
///   and then runs the title's main thread.
///
/// Rules:
///   - This backend is exclusively for console-marked GDK executables
///     (the mirror image of WineBackend, which refuses them).
///   - It reports ready only when every required VIctory component is
///     detected and validated on disk.
///   - It never builds, modifies, or installs anything in the VIctory tree.
///   - A missing or incomplete VIctory installation means refusal — the
///     honest "no legitimate path on this machine" behavior is preserved.
public final class XboxGDKBackend: LaunchBackend {
    public nonisolated static let backendID = "victory-xbox"
    public nonisolated static let backendName = "VIctory — Xbox GDK (experimental)"

    private var installation: VIctoryInstallation?
    /// Test injection: when set, refresh() keeps this installation instead of
    /// querying the shared runtime manager.
    private let testInstallation: VIctoryInstallation?
    /// Games this backend currently tracks, for prefix-scoped cleanup.
    private var activeGameIDs: Set<UUID> = []
    /// Injectable pre-validation hook (tests); production runs a real
    /// `victory.exe run <exe>` dry pass.
    nonisolated(unsafe) var prevalidationRunner: (@Sendable ([String]) async -> (code: Int32, output: String)?)?

    public init(testInstallation: VIctoryInstallation? = nil) {
        self.testInstallation = testInstallation
        self.installation = testInstallation
    }

    // MARK: Backend info

    public var info: BackendInfo {
        guard let installation else {
            return BackendInfo(
                id: Self.backendID,
                name: Self.backendName,
                status: .unavailable,
                formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
                note: "VIctory was not detected. VIctory (github.com/halfwave50/VIctory-macOS) is an external, separately installed compatibility project; Napoleon never installs it. Select its checkout in the Runtime Manager, or build it with ./setup.sh, to enable experimental Xbox GDK execution.")
        }
        let status: BackendStatus = installation.isRunnable ? .ready : .unavailable
        var notes: [String] = [
            installation.isRunnable
                ? "Validated: \(installation.wineVersion ?? "Wine") + D3DMetal + victory.exe, patched Wine stamp present."
                : "Not runnable — missing: \(installation.missingSummary).",
            "Xbox GDK titles run through VIctory's own loader/HLE host (victory.exe) under VIctory's patched CrossOver Wine with D3DMetal, launched via VIctory's official tools/macos/victory.sh. Napoleon does not modify VIctory.",
            "Experimental: presented frames have been demonstrated upstream, with known initialization crashes (victory-image, dbghelp.dll). Napoleon reports VIctory's real output stages and never claims compatibility it has not seen.",
        ]
        notes.append("Checkout: \(installation.rootPath)")
        return BackendInfo(id: Self.backendID, name: Self.backendName, status: status,
                           formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
                           note: notes.joined(separator: " "))
    }

    // MARK: Detection

    public func refresh() async {
        if testInstallation != nil { return }
        await VIctoryRuntimeManager.shared.detect()
        installation = await VIctoryRuntimeManager.shared.installation
    }

    // MARK: Compatibility gate (console executables ONLY)

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        guard let installation, installation.isRunnable else { return false }
        switch file.format {
        case .peX64, .peX86:
            // This backend exists for console-marked GDK executables. An
            // ordinary Windows PE belongs to the Wine/GPTK backends.
            let markers = Set(file.peAnalysis.markers.map { $0.lowercased() })
            let imports = Set(file.peAnalysis.imports.map { $0.lowercased() })
            let consoleEvidence = markers.union(imports)
                .intersection(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
            return !consoleEvidence.isEmpty
        default:
            return false
        }
    }

    // MARK: Launch

    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        guard let installation, installation.isRunnable else {
            throw LaunchError.backendNotReady(Self.backendID)
        }

        // Stage 2 → 3: the required runtime is detected (validated above);
        // run VIctory's own compatibility validation — a dry pass over the
        // title (`victory.exe run <exe>` without --execute) that hashes the
        // image, checks the startup archive, and binds every import. It
        // reports missing title DLLs and unknown builds WITHOUT starting the
        // game. Skippable with NAPOLEON_VICTORY_DRYRUN=0 in request env.
        let dryRun = request.environment["NAPOLEON_VICTORY_DRYRUN"] != "0"
        if dryRun, let runner = prevalidationRunner {
            let result = await runner(["run", request.file.url.path])
            if let result, result.code != 0 {
                throw LaunchError.notLaunchable(
                    "\(request.titleName): VIctory's compatibility validation failed (exit \(result.code)): \(String(result.output.suffix(600)))")
            }
            if let result, result.code == 0,
               result.output.contains("missing dlls") {
                throw LaunchError.notLaunchable(
                    "\(request.titleName): the title package is incomplete — VIctory reports missing title DLLs: \(String(result.output.suffix(600)))")
            }
        } else if dryRun, let result = await VIctoryRuntimeManager.shared.runVictory(
            ["run", request.file.url.path], timeout: 300) {
            if result.code != 0 {
                throw LaunchError.notLaunchable(
                    "\(request.titleName): VIctory's compatibility validation failed (exit \(result.code)): \(String(result.output.suffix(600)))")
            }
            if result.output.contains("missing dlls") {
                throw LaunchError.notLaunchable(
                    "\(request.titleName): the title package is incomplete — VIctory reports missing title DLLs: \(String(result.output.suffix(600)))")
            }
        }

        // Wine prefix: VIctory owns and normally manages its own
        // (target/wineprefix-play). Napoleon initializes it once with the
        // same Wine if it does not exist yet — never touching VIctory's
        // existing prefix.
        let prefixURL = URL(fileURLWithPath: installation.winePrefixPath, isDirectory: true)
        if !FileManager.default.fileExists(atPath: prefixURL.appending(path: "drive_c").path) {
            let environment = VIctoryEnvironment.wineEnvironment(installation: installation)
            let boot = await ShellRunner.run(
                executable: URL(fileURLWithPath: installation.winePath),
                arguments: ["wineboot", "--init"],
                environment: environment,
                timeout: 300)
            guard FileManager.default.fileExists(atPath: prefixURL.appending(path: "drive_c").path) else {
                throw LaunchError.prefixInvalid(
                    "VIctory's Wine prefix could not be initialized: \(String(boot.output.suffix(400)))")
            }
            await LogStore.shared.add(level: .info, category: "prefix",
                                      message: "Initialized VIctory's Wine prefix at \(prefixURL.path)")
        }

        let game = RunningGame(
            titleName: request.titleName,
            file: request.file,
            backendID: Self.backendID,
            backendName: "VIctory (Xbox GDK)",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            runtimeDescription: "VIctory loader/HLE via \(installation.wineVersion ?? "CrossOver Wine") · D3DMetal · prefix \(prefixURL.lastPathComponent)")
        game.enableStageTracking()

        // Spawn VIctory's official launcher: run --execute <exe>
        // [-- <title args>]. Working directory preserved; stdout/stderr
        // captured into the session's log files by RunningGame.
        try Self.spawn(
            game: game,
            installation: installation,
            request: request)

        activeGameIDs.insert(game.id)
        await LogStore.shared.add(level: .info, category: "launch",
                                  message: "VIctory launch: \(request.file.name) pid \(game.pid) (Xbox GDK — experimental)")
        return game
    }

    /// Spawns VIctory through its OFFICIAL launcher:
    ///   /bin/sh <root>/tools/macos/victory.sh run --execute <exe> [-- <args>]
    /// with the VIctory repository as the working directory (the script cds
    /// to its root itself; Napoleon sets it explicitly too). The script
    /// execs VIctory's Wine, so the tracked pid becomes the Wine process.
    /// The script's incremental cargo check is a no-op for an up-to-date
    /// build (verified on this machine); Napoleon never builds — victory.exe
    /// must already exist, which validation guarantees.
    @MainActor
    private static func spawn(game: RunningGame, installation: VIctoryInstallation,
                              request: LaunchRequest) throws {
        let environment = VIctoryEnvironment.wineEnvironment(
            installation: installation,
            overrides: request.environment.filter { $0.key != "NAPOLEON_VICTORY_DRYRUN" })

        var arguments: [String] = ["run", "--execute", request.file.url.path]
        if !request.arguments.isEmpty {
            arguments.append("--")
            arguments.append(contentsOf: request.arguments)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [installation.launcherScriptPath] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: installation.rootPath, isDirectory: true)
        process.environment = environment

        // Attach log redirection BEFORE spawning (same contract as the
        // Wine/Native backends), then verify the spawn.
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

    // MARK: Stop

    public func stop(_ game: RunningGame) async {
        game.state = .terminatedByUser
        // Wine hosts the whole title inside the spawned process tree, but
        // wineserver may daemonize — kill the tree, then (best effort, only
        // when no other VIctory game is active) end the prefix's processes.
        if game.pid > 0 {
            await ProcessTerminator.stopTree(pid: game.pid)
        }
        activeGameIDs.remove(game.id)
        await ProcessMonitor.shared.forget(pid: game.pid)
        await endIdlePrefix()
    }

    public func gameDidEnd(_ game: RunningGame) async {
        activeGameIDs.remove(game.id)
        await ProcessMonitor.shared.forget(pid: game.pid)
        await endIdlePrefix()
    }

    /// `wine -k` ends every process in a wineprefix. VIctory's prefix is
    /// dedicated to VIctory titles, so this is scoped — and it only runs
    /// when Napoleon has no other VIctory game running.
    private func endIdlePrefix() async {
        guard activeGameIDs.isEmpty, let installation else { return }
        _ = await ShellRunner.run(
            executable: URL(fileURLWithPath: installation.winePath),
            arguments: ["-k"],
            environment: VIctoryEnvironment.wineEnvironment(installation: installation),
            timeout: 15)
    }
}
