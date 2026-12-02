import Foundation

/// One component of VIctory's Xbox compatibility stack, with an honest
/// per-component status. A component is never reported present beyond what
/// the filesystem or an executed probe shows.
public struct VIctoryComponent: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable {
        case ok
        case missing
        case invalid
    }

    public let id: String
    public let name: String
    public let state: State
    public let detail: String
    public let path: String?

    public static func ok(_ name: String, detail: String, path: String?) -> VIctoryComponent {
        VIctoryComponent(id: name, name: name, state: .ok, detail: detail, path: path)
    }
    public static func missing(_ name: String, detail: String, path: String?) -> VIctoryComponent {
        VIctoryComponent(id: name, name: name, state: .missing, detail: detail, path: path)
    }
    public static func invalid(_ name: String, detail: String, path: String?) -> VIctoryComponent {
        VIctoryComponent(id: name, name: name, state: .invalid, detail: detail, path: path)
    }
}

/// A discovered VIctory installation with all validated components.
public struct VIctoryInstallation: Sendable, Equatable, Identifiable {
    public let id: String
    /// The VIctory checkout root (contains the `.victory-root` marker).
    public let rootPath: String
    public let launcherScriptPath: String
    public let winePath: String
    public let wineVersion: String?
    public let wineArchitecture: String
    public let victoryExePath: String
    public let d3dmetalPath: String?
    public let d3dmetalVersion: String?
    /// Contents of the `.victory-patches` stamp file (empty when missing).
    public let patchStamp: String?
    public let winePrefixPath: String
    public let dxcHelperPath: String?
    public let components: [VIctoryComponent]
    public let rosettaRequired: Bool

    public var isRunnable: Bool {
        missingRequired.isEmpty
    }

    /// Components that block Xbox GDK execution, in report order.
    public var missingRequired: [VIctoryComponent] {
        components.filter { $0.state != .ok }
    }

    public var missingSummary: String {
        missingRequired.map { "\($0.name) (\($0.detail))" }.joined(separator: "; ")
    }

    public var provider: String { "VIctory (halfwave50) — GPL external tool" }
}

/// Launch stages Napoleon can genuinely report for a VIctory-run Xbox title.
/// Every stage maps to real VIctory stdout evidence (apps/victory/src/run.rs);
/// nothing is invented.
public enum VIctoryLaunchStage: String, Sendable {
    case spawned                      // process created; no VIctory output yet
    case executableRecognized         // "build …" / "masked stores …"
    case imageMapped                  // "mapped at …"
    case importsBound                 // "bound …" lines / "console …" / "title …"
    case titleRunning                 // alive, later output without exit marker
    case exited                       // "title exited with N"
    case failed                       // missing dlls, startup-archive or panic errors

    public var label: String {
        switch self {
        case .spawned: return "Process spawned"
        case .executableRecognized: return "Executable recognized and hashed"
        case .imageMapped: return "Title image mapped"
        case .importsBound: return "Imports bound (HLE + host + title DLLs)"
        case .titleRunning: return "Title running"
        case .exited: return "Title exited"
        case .failed: return "Initialization failed"
        }
    }
}

/// Maps VIctory's real stdout lines to launch stages. VIctory prints these
/// from apps/victory/src/run.rs; the parser claims only what appears there.
public enum VIctoryStageParser {

    public struct Report: Sendable, Equatable {
        public let stage: VIctoryLaunchStage
        public let detail: String
        public let exitCode: Int32?
    }

    /// Ordered failure evidence — evaluated before progress evidence so a
    /// failing run is always reported as failing.
    private static let failureEvidence: [(String, String)] = [
        ("missing dlls", "The package is missing title DLLs (VIctory: \"missing dlls\")"),
        ("Cannot find startup archive", "Startup archive missing or in a nested folder"),
        ("Invalid RPF9", "Startup archive header is invalid"),
        ("title main thread panicked", "The title's main thread panicked"),
        ("AVX2", "CPU feature check failed (AVX2)"),
        ("does not apply", "Configuration check failed"),
    ]

    public static func parse(stdoutTail: String) -> Report? {
        guard !stdoutTail.isEmpty else { return nil }

        for (marker, message) in failureEvidence where stdoutTail.contains(marker) {
            var exitCode: Int32?
            if let range = stdoutTail.range(of: "title exited with "),
               let code = Int(stdoutTail[range.upperBound...].prefix(while: { $0.isNumber })) {
                exitCode = Int32(code)
            }
            return Report(stage: .failed, detail: message, exitCode: exitCode)
        }

        if let range = stdoutTail.range(of: "title exited with "),
           let code = Int(stdoutTail[range.upperBound...].prefix(while: { $0.isNumber })) {
            return Report(stage: .exited,
                          detail: "VIctory reported: title exited with \(code)",
                          exitCode: Int32(code))
        }

        // Progress evidence, in VIctory's own output order.
        if stdoutTail.contains("title          ") || stdoutTail.contains("console        ") {
            return Report(stage: .importsBound, detail: "Console drives mounted, imports bound", exitCode: nil)
        }
        if stdoutTail.contains("mapped at      ") {
            return Report(stage: .imageMapped, detail: "Title image mapped into the host", exitCode: nil)
        }
        if stdoutTail.contains("build          ") || stdoutTail.contains("masked stores  ") {
            return Report(stage: .executableRecognized,
                          detail: "Executable hashed and prepared (VIctory loader)", exitCode: nil)
        }
        return nil
    }
}
