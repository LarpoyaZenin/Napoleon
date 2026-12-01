import Foundation

/// Turns binary-analysis facts into honest compatibility verdicts.
/// Rules:
///  1. File recognition ≠ compatibility. A detected file is only "supported"
///     when a concrete, legitimate execution backend exists for its format.
///  2. Xbox GDK console binaries are never reported as runnable on macOS.
///  3. Every verdict carries the technical reasoning, not just a status.
public enum CompatibilityService {

    private static let nativeBackendID = "native-macho"
    private static let windowsBackendID = "windows-compat-layer"
    private static let xboxBackendID = "xbox-console"

    // MARK: Per-executable verdicts

    public static func verdict(for file: DiscoveredFile) -> CompatibilityVerdict {
        switch file.format {
        case .machOArm64:
            return CompatibilityVerdict(
                status: .supported,
                headline: "Native ARM64 macOS executable",
                details: [
                    "\(file.name) is a Mach-O binary built for Apple Silicon.",
                    "Runs natively on this M1 Pro with no translation layer.",
                ],
                candidateBackendIDs: [nativeBackendID])

        case .machOUniversal:
            return CompatibilityVerdict(
                status: .supported,
                headline: "Universal macOS executable",
                details: [
                    "\(file.name) is a universal Mach-O binary (multiple architectures).",
                    "macOS will select the native ARM64 slice when present; otherwise it falls back to Rosetta 2.",
                ],
                candidateBackendIDs: [nativeBackendID])

        case .machOX86_64:
            return CompatibilityVerdict(
                status: .rosettaRequired,
                headline: "Intel macOS executable — Rosetta 2 required",
                details: [
                    "\(file.name) is an x86-64 Mach-O binary.",
                    "Requires the Rosetta 2 translation layer to run on Apple Silicon.",
                    "Performance under translation may differ from a native ARM64 build.",
                ],
                candidateBackendIDs: [nativeBackendID])

        case .peX64, .peX86, .peArm64:
            return verdictForPE(file)

        case .xboxXVD:
            return CompatibilityVerdict(
                status: .dataOnly,
                headline: "Xbox system image (data only)",
                details: [
                    "\(file.name) is an Xbox virtual disk (.xvd).",
                    "System images are part of the Xbox console OS environment and are cataloged here for reference only.",
                ],
                candidateBackendIDs: [])

        case .unknown:
            return CompatibilityVerdict(
                status: .unknown,
                headline: "Unrecognized executable format",
                details: [
                    "\(file.name) is an executable-class file whose binary format could not be identified.",
                    "No execution backend will be selected until the format is understood.",
                ],
                candidateBackendIDs: [])
        }
    }

    private static func verdictForPE(_ file: DiscoveredFile) -> CompatibilityVerdict {
        let analysis = file.peAnalysis
        let machineText: String
        switch file.format {
        case .peX64: machineText = "64-bit x86-64"
        case .peX86: machineText = "32-bit x86"
        case .peArm64: machineText = "64-bit ARM64"
        default: machineText = "unknown architecture"
        }

        // Xbox console / GDK detection — by import-table evidence and by
        // string markers, both independent signals.
        let importsLower = Set(analysis.imports.map { $0.lowercased() })
        let markerLower = Set(analysis.markers.map { $0.lowercased() })
        let consoleEvidence = importsLower.union(markerLower)
            .intersection(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
            .sorted()

        if !consoleEvidence.isEmpty {
            var details: [String] = [
                "\(file.name) is a \(machineText) Windows PE built with the Microsoft GDK for Xbox Series X|S.",
                "It references Xbox-console-only system libraries: \(consoleEvidence.prefix(4).joined(separator: ", ")).",
                "These libraries exist only inside the Xbox console operating system; the accompanying .xvd images ship with the title for that environment.",
            ]
            if !analysis.imports.isEmpty {
                details.append("Imported system libraries: \(analysis.imports.prefix(8).joined(separator: ", ")).")
            }
            details += [
                "Windows compatibility layers (Wine, CrossOver, Whisky) implement the Windows API, not the Xbox console OS — they cannot execute this binary.",
                "There is no legitimate, documented way to execute an Xbox GDK console title on Apple Silicon macOS.",
                "Napoleon will not attempt to launch this title and will not modify, decrypt, or circumvent any game files.",
            ]
            return CompatibilityVerdict(
                status: .incompatibleConsole,
                headline: "Xbox Series X|S console build — cannot run on macOS",
                details: details,
                candidateBackendIDs: [xboxBackendID])
        }

        // Generic Windows PE.
        return CompatibilityVerdict(
            status: .incompatibleWindows,
            headline: "Windows executable — requires Windows or a compatibility layer",
            details: [
                "\(file.name) is a \(machineText) Windows PE (subsystem \(analysis.subsystem.map(String.init) ?? "unknown")).",
                "Napoleon executes native Mach-O binaries only; it cannot run Windows PEs directly.",
                "Third-party Windows compatibility layers exist for macOS but none is bundled, configured, or verified with this title.",
                "No execution will be attempted until such a backend is explicitly installed and verified by the user.",
            ],
            candidateBackendIDs: [windowsBackendID])
    }

    // MARK: Whole-title verdicts

    /// Combines per-executable verdicts into a title-level verdict.
    /// Native support wins; console incompatibility is surfaced loudest.
    public static func verdict(forExecutables files: [DiscoveredFile]) -> CompatibilityVerdict {
        guard !files.isEmpty else {
            return CompatibilityVerdict(
                status: .dataOnly,
                headline: "No executable found",
                details: ["No executable-class files were detected in this title's directory."],
                candidateBackendIDs: [])
        }

        let perFile = files.map { verdict(for: $0) }

        if let native = perFile.first(where: { $0.status == .supported }) { return native }
        if let rosetta = perFile.first(where: { $0.status == .rosettaRequired }) { return rosetta }
        if let console = perFile.first(where: { $0.status == .incompatibleConsole }) { return console }
        if let windows = perFile.first(where: { $0.status == .incompatibleWindows }) { return windows }
        if let unknown = perFile.first(where: { $0.status == .unknown }) { return unknown }
        return perFile.first ?? CompatibilityVerdict(
            status: .dataOnly, headline: "Data only", details: [], candidateBackendIDs: [])
    }

    public static func isLaunchable(_ verdict: CompatibilityVerdict) -> Bool {
        verdict.status == .supported || verdict.status == .rosettaRequired
    }
}
