import Foundation
import AppKit
import Combine

public enum RunningGameState: String, Sendable {
    case launching
    case running
    case exitedNormally
    case terminatedByUser
    case crashed
    case interrupted
    case failedToStart

    public var label: String {
        switch self {
        case .launching: return "Launching"
        case .running: return "Running"
        case .exitedNormally: return "Exited"
        case .terminatedByUser: return "Stopped by user"
        case .crashed: return "Crashed"
        case .interrupted: return "Interrupted"
        case .failedToStart: return "Failed to start"
        }
    }
}

public struct ProcessStats: Sendable, Equatable {
    public let pid: Int32
    public let cpuPercent: Double
    /// Physical footprint (approximate RSS) in bytes.
    public let memoryBytes: UInt64
    /// Cumulative CPU seconds consumed since launch.
    public let cpuSeconds: Double
    public let sampledAt: Date

    public static let unavailable = ProcessStats(pid: 0, cpuPercent: 0, memoryBytes: 0,
                                                 cpuSeconds: 0, sampledAt: Date(timeIntervalSince1970: 0))
}

/// Tracks one running game process for its entire lifecycle.
/// All state lives on the main actor; heavy work is delegated to ProcessMonitor.
///
/// stdout/stderr are redirected to per-session log files on disk (no live pipe
/// handlers — bounded memory by design, and no handler/deallocation races).
@MainActor
public final class RunningGame: Identifiable, ObservableObject {
    public let id = UUID()
    public let titleName: String
    public let executableName: String
    public let executableURL: URL
    public let backendID: String
    public let backendName: String
    public let arguments: [String]
    public let workingDirectory: URL
    public let runtimeDescription: String
    public let startedAt = Date()

    /// The spawned process (native and wine-launcher cases).
    public private(set) var process: Process?
    /// For .app bundles launched through NSWorkspace.
    public private(set) var runningApplication: NSRunningApplication?

    public private(set) var pid: Int32 = 0
    @Published public internal(set) var state: RunningGameState = .launching
    @Published public internal(set) var stats: ProcessStats = .unavailable
    @Published public internal(set) var exitCode: Int32?
    @Published public internal(set) var terminationReason: String?
    /// Optional per-backend launch stage (set by XboxGDKBackend — see
    /// VIctoryLaunchStage). Only reported with real runtime evidence.
    @Published public internal(set) var stageDescription: String?
    private var stageTrackingEnabled = false

    private let stdoutLogURL: URL
    private let stderrLogURL: URL
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?

    init(titleName: String, file: DiscoveredFile, backendID: String, backendName: String,
         arguments: [String], workingDirectory: URL, runtimeDescription: String) {
        self.titleName = titleName
        self.executableName = file.name
        self.executableURL = file.url
        self.backendID = backendID
        self.backendName = backendName
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.runtimeDescription = runtimeDescription

        // Per-session log files.
        let stamp = ISO8601DateFormatter().string(from: startedAt)
            .replacingOccurrences(of: ":", with: "-")
        let safeName = titleName.replacingOccurrences(
            of: "[^A-Za-z0-9 -_]", with: "_", options: .regularExpression)
        let logsDirectory = RunningGame.logsDirectory
            .appendingPathComponent("\(safeName)-\(stamp)-\(id.uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        stdoutLogURL = logsDirectory.appending(path: "stdout.log")
        stderrLogURL = logsDirectory.appending(path: "stderr.log")
    }

    /// Default log root under Application Support.
    nonisolated static var logsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: "Napoleon/Logs", directoryHint: .isDirectory)
    }

    // MARK: Attach

    /// Wires the process and its log redirection. Called BEFORE run() —
    /// processIdentifier is still 0 at this point.
    func attach(process: Process) {
        self.process = process
        attachLogFiles(to: process)
        state = .launching
    }

    /// Called after a verified successful spawn: captures the real pid.
    func markSpawned() {
        guard let process, process.processIdentifier > 0 else { return }
        pid = Int32(process.processIdentifier)
        state = .running
    }

    func attach(application: NSRunningApplication) {
        self.runningApplication = application
        self.pid = application.processIdentifier
        state = .running
    }

    private func attachLogFiles(to process: Process) {
        let fm = FileManager.default
        for url in [stdoutLogURL, stderrLogURL] {
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: Data())
            }
        }
        stdoutHandle = try? FileHandle(forWritingTo: stdoutLogURL)
        stderrHandle = try? FileHandle(forWritingTo: stderrLogURL)
        if let stdoutHandle { process.standardOutput = stdoutHandle }
        if let stderrHandle { process.standardError = stderrHandle }
    }

    /// Metrics sampler entry point (internal to the engine).
    func updateStats(_ newStats: ProcessStats) {
        stats = newStats
    }

    // MARK: Lifecycle

    /// Enables launch-stage parsing of captured runtime output. Only backends
    /// with genuine stage evidence turn this on.
    func enableStageTracking() {
        stageTrackingEnabled = true
    }

    /// Parses the captured output for backend-reported launch stages. Called
    /// from the monitor loop; enriches crash reasons with the runtime's own
    /// failure message. Once VIctory reports import binding (its last setup
    /// step before spawning the title's main thread) and the process is
    /// still alive, the stage honestly becomes "title running". Polling
    /// stops once a terminal stage (exited/failed) is reported.
    private var stageSettled = false

    func pollStage() {
        guard stageTrackingEnabled, !stageSettled else { return }
        guard let report = VIctoryStageParser.parse(stdoutTail: logTail(maxBytes: 16384)) else { return }

        var stage = report.stage
        var detail = report.detail
        if stage == .importsBound, exitCode == nil, isAlive {
            stage = .titleRunning
            detail = "Title main thread running (VIctory bound imports; process alive)"
        }

        let description = "\(stage.label) — \(detail)"
        stageSettled = (stage == .exited || stage == .failed)
        guard stageDescription != description else { return }
        stageDescription = description
        if stage == .failed {
            switch state {
            case .crashed, .exitedNormally, .terminatedByUser:
                terminationReason = "\(report.detail) (exit code \(exitCode.map(String.init) ?? "—"))"
            default:
                break
            }
        }
    }

    /// Polls a process handle for exit and records it. Called from the main
    /// actor monitor loop — deliberately avoids creating Tasks from Process
    /// termination-handler threads.
    func pollExit() {
        guard exitCode == nil, let process, !process.isRunning else { return }
        // Flush any final buffered file data.
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil
        handleTermination(status: process.terminationStatus,
                          reason: process.terminationReason)
    }

    func handleTermination(status: Int32, reason: Process.TerminationReason) {
        exitCode = status
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil

        if state == .terminatedByUser {
            terminationReason = "Stopped by user (exit code \(status))"
        } else {
            switch reason {
            case .exit:
                state = status == 0 ? .exitedNormally : .crashed
                terminationReason = status == 0
                    ? "Exited normally"
                    : "Exited with error code \(status)"
            case .uncaughtSignal:
                state = .crashed
                terminationReason = "Terminated by signal (exit code \(status))"
            @unknown default:
                state = .crashed
                terminationReason = "Unknown termination (exit code \(status))"
            }
        }
        enrichTerminationReason()
    }

    /// Detects common Wine runtime failures in captured output and enriches
    /// the termination reason.
    func enrichTerminationReason() {
        guard let reason = terminationReason else { return }
        let output = logTail(maxBytes: 16384)
        if output.contains("err:module:import_dll") {
            terminationReason = reason + " — missing DLL dependency detected in runtime output"
        } else if output.contains("wine: could not load") || output.contains("wine: '/") {
            terminationReason = reason + " — runtime could not load the executable"
        }
    }

    /// True while the process (or its app) has not yet been reaped as exited.
    public var isAlive: Bool {
        if let process {
            return process.isRunning
        }
        if let app = runningApplication {
            return !app.isTerminated
        }
        // No handle (should not happen) — fall back to a signal probe.
        return pid > 0 && kill(pid, 0) == 0
    }

    public var runDuration: TimeInterval {
        Date().timeIntervalSince(startedAt)
    }

    // MARK: Diagnostics

    /// Reads the tail of the session's combined runtime output.
    public func logTail(maxBytes: Int = 8192) -> String {
        var text = ""
        for url in [stdoutLogURL, stderrLogURL] {
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            let trimmed = data.count > maxBytes ? data.suffix(maxBytes) : data
            if data.count > maxBytes { text += "… " }
            text += String(decoding: trimmed, as: UTF8.self)
            text += "\n"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Path of the session's log directory (for "open logs" UI actions).
    public var logDirectory: URL {
        stdoutLogURL.deletingLastPathComponent()
    }

    /// Builds a human-readable launch/execution report.
    public func diagnosticReport() -> String {
        var lines: [String] = []
        lines.append("Napoleon execution report")
        lines.append("─────────────────────────")
        lines.append("Session      : \(id.uuidString)")
        lines.append("Game         : \(titleName)")
        lines.append("Executable   : \(executableURL.path)")
        lines.append("Backend      : \(backendName) (\(backendID))")
        lines.append("Runtime      : \(runtimeDescription)")
        lines.append("Arguments    : \(arguments.isEmpty ? "(none)" : arguments.joined(separator: " "))")
        lines.append("Working dir  : \(workingDirectory.path)")
        lines.append("PID          : \(pid > 0 ? "\(pid)" : "—")")
        lines.append("Started      : \(startedAt)")
        lines.append("State        : \(state.label)")
        if let exit = exitCode { lines.append("Exit code    : \(exit)") }
        if let reason = terminationReason { lines.append("Termination  : \(reason)") }
        lines.append("Duration     : \(String(format: "%.1f", runDuration)) s")
        if stats != .unavailable {
            lines.append("CPU          : \(String(format: "%.1f", stats.cpuPercent)) %")
            lines.append("Memory       : \(ByteCountFormatter.string(fromByteCount: Int64(stats.memoryBytes), countStyle: .memory))")
        }
        lines.append("Logs         : \(logDirectory.path)")
        let log = logTail()
        if !log.isEmpty {
            lines.append("")
            lines.append("── Output tail ──")
            lines.append(log)
        }
        return lines.joined(separator: "\n")
    }
}
