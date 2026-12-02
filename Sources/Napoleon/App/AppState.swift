import SwiftUI
import NapoleonCore

/// Central application state. All UI observes this single @MainActor object;
/// heavy work is delegated to core actors and services.
@MainActor
@Observable
public final class AppState {
    // MARK: Published state

    public private(set) var systemInfo: SystemInfo?
    public private(set) var report: ScanReport?
    public private(set) var titles: [GameTitle] = []
    public private(set) var isScanning = false
    public private(set) var backends: [BackendInfo] = []
    public private(set) var recentLogs: [LogEntry] = []
    public var selectedTitleID: String?

    // Execution state (mirrors the ExecutionManager for observation).
    public private(set) var runningGames: [RunningGame] = []
    public private(set) var launchHistory: [LaunchRecord] = []

    // Runtime state (mirrors the RuntimeManager).
    public private(set) var wineInstallations: [WineInstallation] = []
    public private(set) var gptkStatus: GPTKStatus?
    public private(set) var rosettaAvailable = false
    public private(set) var victoryInstallation: VIctoryInstallation?

    /// Last launch attempt message (success or honest failure reason).
    @ObservationIgnored
    public private(set) var lastLaunchMessage: String?

    // MARK: Services

    public let execution = ExecutionManager()
    private let scanner = GameScanner()
    private let runtime = RuntimeManager.shared
    private let victory = VIctoryRuntimeManager.shared

    // MARK: Settings keys

    public static let gameDirectoryKey = "napoleon.gameDirectory"
    public static let scanOnLaunchKey = "napoleon.scanOnLaunch"
    public static let verboseLoggingKey = "napoleon.verboseLogging"
    public static let accentKey = "napoleon.accent"
    public static let winePathKey = RuntimeManager.winePathKey
    public static let gptkPathKey = RuntimeManager.gptkPathKey
    public static let victoryPathKey = VIctoryRuntimeManager.victoryPathKey
    public static let prefixRootKey = WinePrefixManager.prefixRootKey

    public static func launchArgumentsKey(for executablePath: String) -> String {
        "napoleon.args." + executablePath
    }

    public static let defaultGameDirectory = FileManager.default
        .homeDirectoryForCurrentUser
        .appending(path: "Documents/Data", directoryHint: .isDirectory)

    public var gameDirectory: URL {
        if let raw = UserDefaults.standard.string(forKey: Self.gameDirectoryKey),
           !raw.isEmpty {
            return URL(filePath: raw, directoryHint: .isDirectory)
        }
        return Self.defaultGameDirectory
    }

    /// Owns the one-time startup work. It is deliberately an unstructured
    /// task: SwiftUI cancels a `.task` when its view is replaced during window
    /// restoration, and a cancelled bootstrap used to leave the app showing an
    /// empty, invalid library forever.
    private var bootstrapTask: Task<Void, Never>?

    public init() {
        backends = execution.backendInfos()
    }

    private func bootstrapRuntimes() async {
        await runtime.detectAll()
        await victory.detect()
        await execution.refreshBackends()
        backends = execution.backendInfos()
        wineInstallations = await runtime.wines
        gptkStatus = await runtime.gptk
        rosettaAvailable = await runtime.rosettaAvailable
        victoryInstallation = await victory.installation
    }

    // MARK: Lifecycle

    public func bootstrap() async {
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBootstrap()
        }
        bootstrapTask = task
        await task.value
    }

    private func performBootstrap() async {
        refreshHardware()
        await refreshLogs()
        await bootstrapRuntimes()
        let scanOnLaunch = UserDefaults.standard.object(forKey: Self.scanOnLaunchKey) as? Bool ?? true
        if scanOnLaunch {
            await rescan()
        } else {
            await LogStore.shared.add(level: .info, category: "scanner",
                                      message: "Launch scan disabled (scanOnLaunch = false)")
        }
        let titles = titles.count
        await LogStore.shared.add(level: .info, category: "app",
                                  message: "Startup complete: \(titles) title(s), game directory \(gameDirectory.path), valid=\(isGameDirectoryValid)")
    }

    // MARK: Hardware (sampled only while a view displays it)

    public func refreshHardware() {
        systemInfo = HardwareService.systemInfo()
    }

    /// Sampling loop for views that show live state (memory + execution).
    /// Cancels when the view disappears — no idle polling.
    public func memorySamplingTask() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshHardware()
                await self?.syncExecution()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    // MARK: Scanning

    public func rescan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        report = await scanner.scan(root: gameDirectory)
        titles = report?.titles ?? []
        selectedTitleID = nil
        await refreshLogs()
    }

    public func setGameDirectory(_ url: URL) async {
        let standardized = url.standardizedFileURL
        UserDefaults.standard.set(standardized.path, forKey: Self.gameDirectoryKey)
        await LogStore.shared.add(level: .info, category: "settings",
                                  message: "Game directory set to \(standardized.path)")
        await rescan()
    }

    // MARK: Runtime management

    public func refreshRuntimes() async {
        await runtime.detectAll(force: true)
        await victory.detect(force: true)
        await execution.refreshBackends()
        backends = execution.backendInfos()
        wineInstallations = await runtime.wines
        gptkStatus = await runtime.gptk
        rosettaAvailable = await runtime.rosettaAvailable
        victoryInstallation = await victory.installation
        await refreshLogs()
    }

    public func setVictoryPath(_ path: String?) async {
        await victory.configurePath(path)
        victoryInstallation = await victory.installation
        await execution.refreshBackends()
        backends = execution.backendInfos()
        await refreshLogs()
    }

    public func setWinePath(_ path: String?) async {
        UserDefaults.standard.set(path, forKey: Self.winePathKey)
        await refreshRuntimes()
    }

    public func setGPTKPath(_ path: String?) async {
        UserDefaults.standard.set(path, forKey: Self.gptkPathKey)
        await refreshRuntimes()
    }

    public var prefixRoot: URL {
        WinePrefixManager.shared.prefixRoot
    }

    public func listPrefixes() async -> [URL] {
        await WinePrefixManager.shared.listPrefixes()
    }

    public func createPrefix(at url: URL) async throws {
        // Requires a validated wine installation.
        guard let wine = wineInstallations.first(where: { $0.validated }) else {
            throw LaunchError.runtimeMissing("No validated Wine installation — a Wine runtime is required to initialize a prefix.")
        }
        try await WinePrefixManager.shared.createPrefix(at: url, using: URL(fileURLWithPath: wine.binaryPath))
        await refreshLogs()
    }

    public func deletePrefix(at url: URL) async throws {
        try await WinePrefixManager.shared.deletePrefix(at: url, confirmed: true)
        await refreshLogs()
    }

    // MARK: Launching

    /// Launches a title with a chosen backend. Throws honest errors.
    public func launch(_ title: GameTitle, backendID: String? = nil, arguments: [String] = []) async throws {
        // Resolve backend: explicit choice, else first ready candidate.
        let verdict = title.verdict
        let chosenID: String
        if let backendID, let backend = execution.backend(withID: backendID), backend.info.status == .ready {
            chosenID = backendID
        } else {
            guard let ready = verdict.candidateBackendIDs.first(where: { id in
                execution.backend(withID: id)?.info.status == .ready
            }) else {
                let message = "Launch refused — no ready backend for this title. Check the Runtime Manager."
                lastLaunchMessage = message
                throw LaunchError.backendNotReady(verdict.candidateBackendIDs.joined(separator: ", "))
            }
            chosenID = ready
        }

        guard let backend = execution.backend(withID: chosenID) else {
            throw LaunchError.noBackend(chosenID)
        }
        guard let exec = CompatibilityService.launchableExecutables(title.executables, backend: backend).first else {
            throw LaunchError.notLaunchable(title.name)
        }

        let storedArgs = arguments.isEmpty ? Self.storedArguments(for: exec.url.path) : arguments
        let request = LaunchRequest(
            titleName: title.name,
            file: exec,
            backendID: chosenID,
            arguments: storedArgs,
            environment: [:],
            workingDirectory: exec.url.deletingLastPathComponent(),
            prefixPath: nil)

        do {
            let game = try await execution.launch(request)
            lastLaunchMessage = "Launched \(title.name) via \(game.backendName) — pid \(game.pid)"
            syncExecutionState()
            await refreshLogs()
        } catch {
            lastLaunchMessage = "Launch failed — \(error.localizedDescription)"
            syncExecutionState()
            await refreshLogs()
            throw error
        }
    }

    public func stop(_ game: RunningGame) async {
        await execution.stop(game)
        lastLaunchMessage = "\(game.titleName): \(game.terminationReason ?? "stop requested")"
        syncExecutionState()
        await refreshLogs()
    }

    private func syncExecutionState() {
        runningGames = execution.running
        launchHistory = execution.history
    }

    /// Pulls the latest execution state (running list + outcomes).
    public func syncExecution() async {
        await execution.refreshRunning()
        syncExecutionState()
    }

    public func clearLaunchHistory() async {
        await execution.clearHistory()
        syncExecutionState()
    }

    public func exportHistoryText() async -> String {
        await execution.exportHistoryText()
    }

    public static func storedArguments(for executablePath: String) -> [String] {
        let key = launchArgumentsKey(for: executablePath)
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        return raw.isEmpty ? [] : raw.split(separator: " ").map(String.init)
    }

    public static func setStoredArguments(_ args: String, for executablePath: String) {
        UserDefaults.standard.set(args, forKey: launchArgumentsKey(for: executablePath))
    }

    // MARK: Diagnostics

    public func refreshLogs() async {
        recentLogs = await LogStore.shared.recent(120)
    }

    public var isGameDirectoryValid: Bool {
        report?.rootValid ?? false
    }

    /// Live launchability check for a title against the current backend set.
    public func isLaunchable(_ title: GameTitle) -> Bool {
        CompatibilityService.isLaunchable(title.verdict, backends: execution.backends)
    }
}
