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

    /// Last launch attempt message (success or honest failure reason).
    @ObservationIgnored
    public private(set) var lastLaunchMessage: String?

    // MARK: Services

    public let launchService = LaunchService()
    private let scanner = GameScanner()

    // MARK: Settings keys

    public static let gameDirectoryKey = "napoleon.gameDirectory"
    public static let scanOnLaunchKey = "napoleon.scanOnLaunch"
    public static let verboseLoggingKey = "napoleon.verboseLogging"
    public static let accentKey = "napoleon.accent"

    public static let defaultGameDirectory = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/Data", isDirectory: true)

    public var gameDirectory: URL {
        if let raw = UserDefaults.standard.string(forKey: Self.gameDirectoryKey),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return Self.defaultGameDirectory
    }

    public init() {
        backends = []
        Task { @MainActor in
            backends = launchService.backends.map(\.info)
        }
    }

    // MARK: Lifecycle

    public func bootstrap() async {
        refreshHardware()
        await refreshLogs()
        let scanOnLaunch = UserDefaults.standard.object(forKey: Self.scanOnLaunchKey) as? Bool ?? true
        if scanOnLaunch {
            await rescan()
        }
    }

    // MARK: Hardware (sampled only while a view displays it)

    public func refreshHardware() {
        systemInfo = HardwareService.systemInfo()
    }

    /// Sampling loop for views that show live memory. Cancels when the view
    /// disappears — no idle polling.
    public func memorySamplingTask() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshHardware()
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

    // MARK: Launching

    public func launch(_ title: GameTitle) async {
        do {
            let message = try await launchService.launch(title: title, gameRoot: gameDirectory)
            lastLaunchMessage = message
            await LogStore.shared.add(level: .info, category: "launch", message: message)
        } catch {
            let message = "Launch refused — \(error.localizedDescription)"
            lastLaunchMessage = message
            await LogStore.shared.add(level: .warning, category: "launch", message: message)
        }
        await refreshLogs()
    }

    // MARK: Diagnostics

    public func refreshLogs() async {
        recentLogs = await LogStore.shared.recent(120)
        await refreshBackendStatus()
    }

    private func refreshBackendStatus() async {
        backends = await launchService.backends.map(\.info)
    }

    public var isGameDirectoryValid: Bool {
        report?.rootValid ?? false
    }
}
