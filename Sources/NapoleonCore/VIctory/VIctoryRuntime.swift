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

/// Maps VIctory's real stdout lines to launch stages. Markers verified
/// against an actual run of `victory.exe run <exe>` on this machine:
///   build Series 1.0.2.1 (b99f…) / masked stores … / mapped at 0x… /
///   title 7952987A, storage … / console Xbox Series X /
///   bound game_scarlett_master.exe: 92 hle, 423 host, 72 title, 0 missing /
///   title exited with N / not executing (pass --execute…)
/// Failures appear as `missing dlls …`, `Error: … startup archive …`,
/// `Error: title main thread panicked`, or the AVX2 check. The parser
/// claims only what appears there — nothing is invented.
public enum VIctoryStageParser {

    public struct Report: Sendable, Equatable {
        public let stage: VIctoryLaunchStage
        public let detail: String
        public let exitCode: Int32?
    }

    /// Ordered failure evidence — evaluated before progress evidence so a
    /// failing run is always reported as failing.
    private static let failureEvidence: [(String, String)] = [
        (#"^missing dlls\s+"#, "The package is missing title DLLs (VIctory: missing dlls)"),
        (#"^Error: .*Cannot find startup archive"#, "Startup archive missing or in a nested folder"),
        (#"^Error: .*Invalid RPF9"#, "Startup archive header is invalid"),
        (#"^Error: .*does not support AVX2"#, "CPU feature check failed (AVX2)"),
        (#"^Error: .*title main thread panicked"#, "The title's main thread panicked"),
    ]

    /// True when any line of `text` (leading whitespace ignored) matches
    /// `pattern`. Anchoring to a whole line is essential: VIctory's own
    /// diagnostics are line-oriented, while a title path or a command-line
    /// argument (for example `--console series-s`) can contain the same
    /// words without being runtime evidence.
    static func hasLine(_ text: String, matching pattern: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// Extracts the exit code from VIctory's `title exited with N` line.
    static func exitedCode(in text: String) -> Int32? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("title exited with ") else { continue }
            let number = trimmed.dropFirst("title exited with ".count).prefix(while: \.isNumber)
            return Int(number).map(Int32.init)
        }
        return nil
    }

    public static func parse(stdoutTail: String) -> Report? {
        guard !stdoutTail.isEmpty else { return nil }

        for (pattern, message) in failureEvidence
        where hasLine(stdoutTail, matching: pattern) {
            return Report(stage: .failed, detail: message, exitCode: exitedCode(in: stdoutTail))
        }

        if let code = exitedCode(in: stdoutTail) {
            return Report(stage: .exited,
                          detail: "VIctory reported: title exited with \(code)",
                          exitCode: code)
        }

        // Progress evidence, in VIctory's own output order — the LAST stage
        // reached wins, so check the latest first. Each pattern is a full,
        // anchored line prefix taken from apps/victory/src/run.rs.
        let bound = hasLine(stdoutTail, matching: #"^bound\s+\S+:\s+\d+\s+hle,\s+\d+\s+host,\s+\d+\s+title,\s+\d+\s+missing"#)
            || hasLine(stdoutTail, matching: #"^console\s+Xbox\s+"#)
            || hasLine(stdoutTail, matching: #"^title\s+[0-9A-Fa-f]+,\s+storage\s+"#)
        if bound {
            return Report(stage: .importsBound, detail: "Console drives mounted, imports bound", exitCode: nil)
        }
        if hasLine(stdoutTail, matching: #"^mapped at\s+0x[0-9a-fA-F]+"#) {
            return Report(stage: .imageMapped, detail: "Title image mapped into the host", exitCode: nil)
        }
        if hasLine(stdoutTail, matching: #"^(build\s+|masked stores\s+)"#) {
            return Report(stage: .executableRecognized,
                          detail: "Executable hashed and prepared (VIctory loader)", exitCode: nil)
        }
        return nil
    }
}
