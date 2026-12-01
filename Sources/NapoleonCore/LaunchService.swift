import Foundation
import AppKit

// MARK: - Backend descriptors

public enum BackendStatus: String, Sendable {
    case ready
    case unavailable
    case disabled

    public var label: String {
        switch self {
        case .ready: return "Ready"
        case .unavailable: return "Unavailable"
        case .disabled: return "Disabled"
        }
    }
}

public struct BackendInfo: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let status: BackendStatus
    public let formats: [String]
    public let note: String

    public init(id: String, name: String, status: BackendStatus, formats: [String], note: String) {
        self.id = id
        self.name = name
        self.status = status
        self.formats = formats
        self.note = note
    }
}

// MARK: - Backend protocol

/// All backends run on the main actor: launching is a quick, privileged-ish
/// operation and this keeps process bookkeeping race-free.
@MainActor
public protocol LaunchBackend: AnyObject {
    var info: BackendInfo { get }
    func canLaunch(_ file: DiscoveredFile) -> Bool
    func launch(_ file: DiscoveredFile, workingDirectory: URL) async throws -> String
}

// MARK: - Native Mach-O backend

/// Executes native macOS Mach-O binaries (ARM64, universal, x86-64 via Rosetta).
public final class NativeMachOBackend: LaunchBackend {
    public private(set) var runningProcesses: [Int32: Process] = [:]

    public init() {}

    public var info: BackendInfo {
        let rosettaNote = RosettaDetector.isRosettaAvailable()
            ? "Rosetta 2 is installed for Intel binaries."
            : "Rosetta 2 is not installed; Intel-only binaries will fail to launch."
        return BackendInfo(
            id: "native-macho",
            name: "Native macOS execution",
            status: .ready,
            formats: [ExecutableFormat.machOArm64.label, ExecutableFormat.machOUniversal.label, ExecutableFormat.machOX86_64.label],
            note: "Launches Mach-O binaries directly on Apple Silicon. " + rosettaNote)
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        switch file.format {
        case .machOArm64, .machOUniversal, .machOX86_64: return true
        default: return false
        }
    }

    public func launch(_ file: DiscoveredFile, workingDirectory: URL) async throws -> String {
        let process = Process()
        process.executableURL = file.url
        process.currentDirectoryURL = workingDirectory
        process.arguments = []

        let pidBox = PIDBox()
        process.terminationHandler = { [weak self] p in
            pidBox.set(p.processIdentifier)
            Task { @MainActor in
                self?.runningProcesses.removeValue(forKey: p.processIdentifier)
            }
        }
        try process.run()
        if process.processIdentifier > 0 {
            runningProcesses[process.processIdentifier] = process
        }
        let detail = file.format == .machOX86_64 ? " (via Rosetta 2)" : ""
        return "Launched \(file.name) — pid \(process.processIdentifier)\(detail)"
    }
}

/// Small Sendable box for capturing the pid from a termination handler.
final class PIDBox: @unchecked Sendable {
    private var value: Int32 = 0
    private let lock = NSLock()
    func set(_ v: Int32) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int32 { lock.lock(); defer { lock.unlock() }; return value }
}

// MARK: - Rosetta detection (honest, checked at runtime)

public enum RosettaDetector {
    public static func isRosettaAvailable() -> Bool {
        // /usr/libexec/rosetta is the runtime directory Rosetta installs into.
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: "/usr/libexec/rosetta", isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}

// MARK: - Windows compatibility backend

/// Reports availability honestly: it checks the machine for known compatibility
/// layers and stays "unavailable" if none exists. It never launches by itself
/// unless an installed backend is found AND the user has enabled it in settings.
public final class WindowsCompatBackend: LaunchBackend {
    public private(set) var detectedTool: String?

    public init() {
        let fm = FileManager.default
        let candidates = [
            ("/Applications/Wine.app/Contents/MacOS/wine64", "Wine"),
            ("/Applications/Wine Stable.app/Contents/MacOS/wine", "Wine Stable"),
            ("/Applications/CrossOver.app/Contents/MacOS/CrossOver", "CrossOver"),
            ("/Applications/Whisky.app/Contents/MacOS/Whisky", "Whisky"),
        ]
        for (path, name) in candidates where fm.fileExists(atPath: path) {
            detectedTool = "\(name) (\(path))"
            break
        }
    }

    public var info: BackendInfo {
        BackendInfo(
            id: "windows-compat-layer",
            name: "Windows compatibility layer",
            status: .unavailable,
            formats: [ExecutableFormat.peX64.label, ExecutableFormat.peX86.label],
            note: detectedTool == nil
                ? "No Windows compatibility layer is installed. Windows PE binaries cannot be executed by Napoleon without one, and even then only genuine Windows titles — never Xbox GDK console builds."
                : "Detected \(detectedTool!), but execution is disabled by default. Games must be verified Windows titles; Xbox console builds remain unsupported regardless of this backend.")
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool {
        // Deliberately false: execution stays opt-in until a verified backend
        // is configured by the user in Settings.
        false
    }

    public func launch(_ file: DiscoveredFile, workingDirectory: URL) async throws -> String {
        throw LaunchError.noBackend(file.name)
    }
}

// MARK: - Xbox console backend

/// Always unavailable. Exists to state the technical truth in the UI.
public final class XboxConsoleBackend: LaunchBackend {
    public init() {}

    public var info: BackendInfo {
        BackendInfo(
            id: "xbox-console",
            name: "Xbox Series X|S console execution",
            status: .unavailable,
            formats: [ExecutableFormat.xboxXVD.label],
            note: "Requires Xbox Series X|S hardware. Console-only system libraries (d3d12_xs, gameos.xvd) have no macOS equivalent and cannot be emulated or virtualized legitimately on Apple Silicon.")
    }

    public func canLaunch(_ file: DiscoveredFile) -> Bool { false }

    public func launch(_ file: DiscoveredFile, workingDirectory: URL) async throws -> String {
        throw LaunchError.incompatible(CompatibilityVerdict(
            status: .incompatibleConsole,
            headline: "Xbox console titles require Xbox hardware",
            details: ["This title cannot be executed from macOS."],
            candidateBackendIDs: []))
    }
}

// MARK: - Errors

public enum LaunchError: LocalizedError {
    case incompatible(CompatibilityVerdict)
    case noBackend(String)
    case notLaunchable(String)

    public var errorDescription: String? {
        switch self {
        case .incompatible(let verdict):
            return verdict.headline
        case .noBackend(let name):
            return "No execution backend is available for \(name)."
        case .notLaunchable(let name):
            return "\(name) cannot be launched in its current state."
        }
    }
}

// MARK: - Service

public final class LaunchService: @unchecked Sendable {
    @MainActor public let backends: [any LaunchBackend]

    @MainActor
    public init() {
        backends = [NativeMachOBackend(), WindowsCompatBackend(), XboxConsoleBackend()]
    }

    /// Launches a title if and only if a legitimate backend exists for it.
    /// This is the single entry point; it refuses incompatible titles up front.
    @MainActor
    public func launch(title: GameTitle, gameRoot: URL) async throws -> String {
        guard CompatibilityService.isLaunchable(title.verdict) else {
            throw LaunchError.incompatible(title.verdict)
        }
        guard let exec = title.executables.first(where: {
            $0.format == .machOArm64 || $0.format == .machOUniversal || $0.format == .machOX86_64
        }) else {
            throw LaunchError.notLaunchable(title.name)
        }
        let workingDir = exec.url.deletingLastPathComponent()
        for backend in backends where backend.canLaunch(exec) {
            return try await backend.launch(exec, workingDirectory: workingDir)
        }
        throw LaunchError.noBackend(exec.name)
    }
}
