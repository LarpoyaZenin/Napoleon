import Foundation
import Darwin
import Combine

/// Owns the game execution lifecycle:
/// validate → select backend → prepare environment → launch → verify process
/// creation → monitor → record → produce diagnostics.
/// Prevents duplicate launches; never blocks the UI.
@MainActor
public final class ExecutionManager: ObservableObject {
    public private(set) var backends: [any LaunchBackend]
    public private(set) var history: [LaunchRecord] = []

    @Published public private(set) var running: [RunningGame] = []

    private let historyStore: LaunchHistoryStore
    private let monitor = ProcessMonitor.shared
    private var monitorTask: Task<Void, Never>?
    private let logsDirectory: URL

    /// - Parameter historyDirectory: override used by tests so launch records
    ///   never leak into the user's real Application Support history.
    public init(historyDirectory: URL? = nil) {
        historyStore = LaunchHistoryStore(directory: historyDirectory)
        backends = [NativeMacBackend(), WineBackend(), GamePortingToolkitBackend(), XboxGDKBackend()]
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "Napoleon/Logs", directoryHint: .isDirectory)
        logsDirectory = base ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Napoleon/Logs")
        Task { @MainActor in
            await historyStore.reconcileInterruptedLaunches()
            history = await historyStore.all()
            for backend in backends { await backend.refresh() }
        }
    }

    // MARK: Backend access

    public func backend(withID id: String) -> (any LaunchBackend)? {
        backends.first { $0.info.id == id }
    }

    public func backendInfos() -> [BackendInfo] {
        backends.map(\.info)
    }

    /// Refreshes all backends (runtime detection/validation).
    public func refreshBackends() async {
        for backend in backends { await backend.refresh() }
    }

    /// Backends that can run this executable, in preference order.
    public func availableBackends(for file: DiscoveredFile) -> [any LaunchBackend] {
        backends.filter { $0.canLaunch(file) }
    }

    // MARK: Launch

    /// Launches a game using the requested backend. Throws honest errors and
    /// records the failed attempt in history.
    public func launch(_ request: LaunchRequest) async throws -> RunningGame {
        // 1) Duplicate prevention.
        if let existing = running.first(where: { $0.executableURL == request.file.url && $0.isAlive }) {
            throw LaunchError.alreadyRunning(existing.titleName)
        }

        // 2) Backend validation.
        guard let backend = backend(withID: request.backendID) else {
            throw LaunchError.noBackend(request.backendID)
        }
        guard backend.canLaunch(request.file) else {
            throw LaunchError.backendNotReady(request.backendID)
        }

        // 3) Pre-launch history entry (so failures are recorded too).
        var record = LaunchRecord(
            date: Date(),
            gameName: request.titleName,
            executablePath: request.file.url.path,
            backendID: request.backendID,
            backendName: backend.info.name,
            runtimeDescription: "(pending)",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory.path,
            pid: 0,
            launchDuration: 0,
            exitCode: nil,
            terminationReason: nil,
            errorText: nil,
            state: RunningGameState.launching.rawValue)

        do {
            let game = try await backend.launch(request)
            running.append(game)
            // The history row's identity must be the RunningGame's identity,
            // because the monitor later finishes the record by session ID.
            record.id = game.id
            record.pid = game.pid
            record.runtimeDescription = game.runtimeDescription
            record.state = RunningGameState.running.rawValue
            await historyStore.add(record)
            history = await historyStore.all()
            ensureMonitor()
            await LogStore.shared.add(level: .info, category: "execution",
                                      message: "Launched \(request.titleName) via \(game.backendName) — pid \(game.pid)")
            return game
        } catch {
            record.state = RunningGameState.failedToStart.rawValue
            record.errorText = error.localizedDescription
            await historyStore.add(record)
            history = await historyStore.all()
            await LogStore.shared.add(level: .error, category: "execution",
                                      message: "Launch failed for \(request.titleName): \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: Stop

    public func stop(_ game: RunningGame) async {
        guard let backend = backend(withID: game.backendID) else { return }
        await backend.stop(game)
        await recordOutcome(for: game)
        await refreshRunning()
    }

    private func recordOutcome(for game: RunningGame) async {
        await historyStore.finish(
            sessionID: game.id,
            exitCode: game.exitCode,
            terminationReason: game.terminationReason,
            state: game.state.rawValue,
            duration: game.runDuration)
        history = await historyStore.all()
    }

    // MARK: Monitoring

    /// Samples all running games every 2 seconds. The loop exists only while
    /// something is running — zero idle cost.
    private func ensureMonitor() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.running.isEmpty {
                await self.sampleAll()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            self?.monitorTask = nil
        }
    }

    private func sampleAll() async {
        for game in running {
            // Detect exits (process handles poll directly; bundles via isAlive).
            game.pollExit()
            game.pollStage()
            game.recordBundleExit()
            if game.isAlive, let stats = await monitor.sample(pid: game.pid) {
                game.updateStats(stats)
            }
        }
        await refreshRunning()
    }

    /// Removes finished games from the visible list and persists their outcomes.
    public func refreshRunning() async {
        // Record exit states before removing anything from the list.
        for game in running {
            game.pollExit()
            game.recordBundleExit()
        }
        let finished = running.filter { !$0.isAlive }
        for game in finished {
            game.pollStage()
            await recordOutcome(for: game)
            await monitor.forget(pid: game.pid)
            if let backend = backend(withID: game.backendID) {
                await backend.gameDidEnd(game)
            }
        }
        if !finished.isEmpty {
            let finishedIDs = Set(finished.map(\.id))
            running.removeAll { finishedIDs.contains($0.id) }
            await LogStore.shared.add(
                level: .info,
                category: "execution",
                message: finished.map { "\($0.titleName): \($0.terminationReason ?? "finished")" }.joined(separator: "; "))
        }
    }

    /// Cancels and joins the monitor task. Used by tests and shutdown paths
    /// to guarantee no background task outlives its owner.
    public func shutdownMonitor() async {
        monitorTask?.cancel()
        let task = monitorTask
        monitorTask = nil
        if let task { _ = await task.result }
        for game in running {
            await recordOutcome(for: game)
        }
        running = []
    }

    // MARK: Diagnostics


    public func clearHistory() async {
        await historyStore.clear()
        history = []
    }

    public func exportHistoryText() async -> String {
        await historyStore.exportText()
    }
}
