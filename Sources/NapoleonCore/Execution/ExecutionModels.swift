import Foundation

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

// MARK: - Compatibility statuses (execution-aware)

public enum CompatibilityStatus: String, Sendable, CaseIterable {
    case supportedNative
    case rosettaRequired
    case windowsPCGame
    case windowsGDKConsole
    case dataOnly
    case unknown

    public var label: String {
        switch self {
        case .supportedNative: return "Supported"
        case .rosettaRequired: return "Requires Rosetta 2"
        case .windowsPCGame: return "Windows PC game"
        case .windowsGDKConsole: return "Console build — not runnable on macOS"
        case .dataOnly: return "Data / system image only"
        case .unknown: return "Unrecognized format"
        }
    }
}

// MARK: - Launch request

public struct LaunchRequest: Sendable {
    public let titleName: String
    public let file: DiscoveredFile
    public let backendID: String
    public let arguments: [String]
    public let environment: [String: String]
    public let workingDirectory: URL
    /// Wine/GPTK prefix directory (nil for native execution).
    public let prefixPath: String?

    public init(titleName: String, file: DiscoveredFile, backendID: String,
                arguments: [String], environment: [String: String],
                workingDirectory: URL, prefixPath: String?) {
        self.titleName = titleName
        self.file = file
        self.backendID = backendID
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.prefixPath = prefixPath
    }
}

// MARK: - Errors

public enum LaunchError: LocalizedError {
    case incompatible(CompatibilityVerdict)
    case noBackend(String)
    case backendNotReady(String)
    case notLaunchable(String)
    case alreadyRunning(String)
    case runtimeMissing(String)
    case processSpawnFailed(String)
    case prefixInvalid(String)

    public var errorDescription: String? {
        switch self {
        case .incompatible(let verdict): return verdict.headline
        case .noBackend(let name): return "No execution backend is available for \(name)."
        case .backendNotReady(let id): return "Backend '\(id)' is not ready — check the Runtime Manager."
        case .notLaunchable(let name): return "\(name) cannot be launched in its current state."
        case .alreadyRunning(let name): return "\(name) is already running. Napoleon prevents duplicate instances."
        case .runtimeMissing(let detail): return detail
        case .processSpawnFailed(let detail): return "Process creation failed: \(detail)"
        case .prefixInvalid(let path): return "Wine prefix is not valid: \(path)"
        }
    }
}
