import Foundation
import Darwin

/// One recorded launch session. Codable for persistence and export.
public struct LaunchRecord: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var date: Date
    public var gameName: String
    public var executablePath: String
    public var backendID: String
    public var backendName: String
    public var runtimeDescription: String
    public var arguments: [String]
    public var workingDirectory: String
    public var pid: Int32
    public var launchDuration: TimeInterval
    public var exitCode: Int32?
    public var terminationReason: String?
    public var errorText: String?
    public var state: String

    public init(id: UUID = UUID(), date: Date, gameName: String, executablePath: String,
                backendID: String, backendName: String, runtimeDescription: String,
                arguments: [String], workingDirectory: String, pid: Int32,
                launchDuration: TimeInterval, exitCode: Int32?, terminationReason: String?,
                errorText: String?, state: String) {
        self.id = id
        self.date = date
        self.gameName = gameName
        self.executablePath = executablePath
        self.backendID = backendID
        self.backendName = backendName
        self.runtimeDescription = runtimeDescription
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.pid = pid
        self.launchDuration = launchDuration
        self.exitCode = exitCode
        self.terminationReason = terminationReason
        self.errorText = errorText
        self.state = state
    }

    public var outcomeLabel: String {
        if let errorText, !errorText.isEmpty { return "Failed — \(errorText)" }
        switch state {
        case RunningGameState.running.rawValue, RunningGameState.launching.rawValue:
            return "Running"
        case RunningGameState.exitedNormally.rawValue:
            return "Exited normally (code \(exitCode ?? 0))"
        case RunningGameState.terminatedByUser.rawValue:
            return "Stopped by user"
        case RunningGameState.crashed.rawValue:
            return "Crashed (code \(exitCode ?? -1))"
        case RunningGameState.interrupted.rawValue:
            return "Interrupted — Napoleon exited before this launch ended"
        case RunningGameState.failedToStart.rawValue:
            return "Failed to start"
        default:
            return state
        }
    }
}

/// Persists launch history as JSON under Application Support, capped.
public actor LaunchHistoryStore {
    private var records: [LaunchRecord] = []
    private let capacity = 100
    private let fileURL: URL
    private var loaded = false

    public init(directory: URL? = nil) {
        let base = directory ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Napoleon", directoryHint: .isDirectory))
        self.fileURL = base?.appendingPathComponent("LaunchHistory.json") ?? URL(fileURLWithPath: "/tmp/napoleon-launch-history.json")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([LaunchRecord].self, from: data) else { return }
        records = stored
    }

    public func all() -> [LaunchRecord] {
        loadIfNeeded()
        return records
    }

    /// Repairs records that still claim to be running after Napoleon was
    /// quit or crashed. A launch with no live process can never be resumed, so
    /// leaving it as "Running" in the UI would be a lie.
    public func reconcileInterruptedLaunches() {
        loadIfNeeded()
        var changed = false
        for index in records.indices {
            guard records[index].state == RunningGameState.running.rawValue
                    || records[index].state == RunningGameState.launching.rawValue else { continue }
            let pid = records[index].pid
            let alive = pid > 0 && kill(pid, 0) == 0
            if !alive {
                records[index].state = RunningGameState.interrupted.rawValue
                records[index].terminationReason = "Napoleon was not running when this launch ended"
                changed = true
            }
        }
        if changed { persist() }
    }

    public func add(_ record: LaunchRecord) {
        loadIfNeeded()
        records.insert(record, at: 0)
        if records.count > capacity {
            records.removeLast(records.count - capacity)
        }
        persist()
    }

    /// Updates the matching record's outcome fields (exit code, reason, state).
    public func finish(sessionID: UUID, exitCode: Int32?, terminationReason: String?,
                       state: String, duration: TimeInterval) {
        loadIfNeeded()
        guard let index = records.firstIndex(where: { $0.id == sessionID }) else { return }
        records[index].exitCode = exitCode
        records[index].terminationReason = terminationReason
        records[index].state = state
        records[index].launchDuration = duration
        persist()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NapLog.log(.error, "history", "Could not persist launch history: \(error.localizedDescription)")
        }
    }

    public func clear() {
        records = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    public func exportText() -> String {
        loadIfNeeded()
        guard !records.isEmpty else { return "No launch history recorded." }
        var lines: [String] = []
        lines.append("Napoleon launch history — \(Date())")
        lines.append("─────────────────────────────────────────")
        for record in records {
            lines.append("")
            lines.append("[\(record.date)] \(record.gameName)")
            lines.append("  Backend : \(record.backendName) — \(record.runtimeDescription)")
            lines.append("  Exec    : \(record.executablePath)")
            lines.append("  Args    : \(record.arguments.isEmpty ? "(none)" : record.arguments.joined(separator: " "))")
            lines.append("  Workdir : \(record.workingDirectory)")
            lines.append("  PID     : \(record.pid)")
            lines.append("  Outcome : \(record.outcomeLabel)")
            lines.append("  Duration: \(String(format: "%.1f", record.launchDuration)) s")
        }
        return lines.joined(separator: "\n")
    }
}
