import Foundation

// MARK: - App identity

public enum AppInfo {
    public static let name = "Napoleon"
    public static let version = "0.1.0"
}

// MARK: - File classification

/// Semantic category assigned to every discovered file.
public enum FileCategory: String, Sendable, CaseIterable, Codable {
    case executable
    case library
    case archive
    case consoleImage
    case manifest
    case resource
    case other

    public var label: String {
        switch self {
        case .executable: return "Executable"
        case .library: return "Library"
        case .archive: return "Game archive"
        case .consoleImage: return "Console OS image"
        case .manifest: return "Manifest / config"
        case .resource: return "Resource"
        case .other: return "Other"
        }
    }
}

/// Detected binary format of an executable-class file.
public enum ExecutableFormat: String, Sendable {
    case peX64
    case peX86
    case peArm64
    case machOArm64
    case machOX86_64
    case machOUniversal
    case xboxXVD
    case unknown

    public var label: String {
        switch self {
        case .peX64: return "Windows PE32+ (x86-64)"
        case .peX86: return "Windows PE32 (x86)"
        case .peArm64: return "Windows PE32+ (ARM64)"
        case .machOArm64: return "Mach-O (ARM64, native)"
        case .machOX86_64: return "Mach-O (x86-64, Intel)"
        case .machOUniversal: return "Mach-O universal binary"
        case .xboxXVD: return "Xbox virtual disk (.xvd)"
        case .unknown: return "Unknown"
        }
    }

    public var isExecutable: Bool {
        switch self {
        case .peX64, .peX86, .peArm64, .machOArm64, .machOX86_64, .machOUniversal:
            return true
        case .xboxXVD, .unknown:
            return false
        }
    }
}

// MARK: - PE analysis result

/// Result of parsing a PE (or Mach-O) binary header, plus discovered markers.
public struct PEAnalysis: Sendable, Hashable {
    public let format: ExecutableFormat
    public let subsystem: UInt16?
    /// DLL names parsed from the PE import table (best effort).
    public let imports: [String]
    /// Known string markers found inside the binary (console/GDK signatures).
    public let markers: [String]

    public init(format: ExecutableFormat, subsystem: UInt16?, imports: [String], markers: [String]) {
        self.format = format
        self.subsystem = subsystem
        self.imports = imports
        self.markers = markers
    }

    public static let none = PEAnalysis(format: .unknown, subsystem: nil, imports: [], markers: [])
}

// MARK: - Discovered files & titles

public struct DiscoveredFile: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let relativePath: String
    public let url: URL
    public let size: Int64
    public let category: FileCategory
    public let format: ExecutableFormat
    public let peAnalysis: PEAnalysis

    public init(id: String, name: String, relativePath: String, url: URL,
                size: Int64, category: FileCategory, format: ExecutableFormat,
                peAnalysis: PEAnalysis) {
        self.id = id
        self.name = name
        self.relativePath = relativePath
        self.url = url
        self.size = size
        self.category = category
        self.format = format
        self.peAnalysis = peAnalysis
    }
}

// MARK: - Compatibility

public enum CompatibilityStatus: String, Sendable, CaseIterable {
    case supported
    case rosettaRequired
    case incompatibleConsole
    case incompatibleWindows
    case dataOnly
    case unknown

    public var label: String {
        switch self {
        case .supported: return "Supported"
        case .rosettaRequired: return "Requires Rosetta 2"
        case .incompatibleConsole: return "Console build — not runnable on macOS"
        case .incompatibleWindows: return "Requires Windows"
        case .dataOnly: return "Data / system image only"
        case .unknown: return "Unrecognized format"
        }
    }
}

public struct CompatibilityVerdict: Sendable, Hashable {
    public let status: CompatibilityStatus
    public let headline: String
    public let details: [String]
    public let candidateBackendIDs: [String]

    public init(status: CompatibilityStatus, headline: String,
                details: [String], candidateBackendIDs: [String]) {
        self.status = status
        self.headline = headline
        self.details = details
        self.candidateBackendIDs = candidateBackendIDs
    }
}

// MARK: - Game title

public struct GameTitle: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let directory: URL
    public let executables: [DiscoveredFile]
    public let verdict: CompatibilityVerdict
    public let totalBytes: Int64
    public let fileCount: Int

    public init(id: String, name: String, directory: URL, executables: [DiscoveredFile],
                verdict: CompatibilityVerdict, totalBytes: Int64, fileCount: Int) {
        self.id = id
        self.name = name
        self.directory = directory
        self.executables = executables
        self.verdict = verdict
        self.totalBytes = totalBytes
        self.fileCount = fileCount
    }
}

// MARK: - Scan report

public struct ScanReport: Sendable {
    public let root: URL
    public let scannedAt: Date
    public let titles: [GameTitle]
    public let fileCount: Int
    public let totalBytes: Int64
    public let categoryCounts: [FileCategory: Int]
    public let errors: [String]
    public let rootValid: Bool

    public init(root: URL, scannedAt: Date, titles: [GameTitle], fileCount: Int,
                totalBytes: Int64, categoryCounts: [FileCategory: Int],
                errors: [String], rootValid: Bool) {
        self.root = root
        self.scannedAt = scannedAt
        self.titles = titles
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.categoryCounts = categoryCounts
        self.errors = errors
        self.rootValid = rootValid
    }
}

// MARK: - Hardware

public struct SystemInfo: Sendable, Equatable {
    public let macOSVersion: String
    public let chip: String
    public let architecture: String
    public let model: String
    public let memoryTotal: UInt64
    public let memoryUsed: UInt64
    public let gpuName: String

    public init(macOSVersion: String, chip: String, architecture: String, model: String,
                memoryTotal: UInt64, memoryUsed: UInt64, gpuName: String) {
        self.macOSVersion = macOSVersion
        self.chip = chip
        self.architecture = architecture
        self.model = model
        self.memoryTotal = memoryTotal
        self.memoryUsed = memoryUsed
        self.gpuName = gpuName
    }

    public var memoryUsedFraction: Double {
        guard memoryTotal > 0 else { return 0 }
        return Double(memoryUsed) / Double(memoryTotal)
    }
}

// MARK: - Logging

public enum LogLevel: String, Sendable, CaseIterable {
    case info, warning, error, debug
}

public struct LogEntry: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let date: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(id: UUID = UUID(), date: Date = Date(), level: LogLevel,
                category: String, message: String) {
        self.id = id
        self.date = date
        self.level = level
        self.category = category
        self.message = message
    }
}
