import Foundation

/// Turns binary-analysis facts into honest compatibility verdicts.
/// Rules:
///  1. File recognition ≠ compatibility. A detected file is only "supported"
///     when a concrete, legitimate execution backend exists for its format.
///  2. Xbox GDK console binaries are never reported as runnable on macOS.
///  3. Standard Windows PC executables are classified as Wine/GPTK candidates
///     — clearly distinct from console builds.
///  4. Every verdict carries the technical reasoning, not just a status.
public enum CompatibilityService {

    private static let nativeBackendID = NativeMacBackend.backendID
    private static let wineBackendID = WineBackend.backendID
    private static let gptkBackendID = GamePortingToolkitBackend.backendID
    private static let victoryBackendID = XboxGDKBackend.backendID

    // MARK: Per-executable verdicts

    public static func verdict(for file: DiscoveredFile) -> CompatibilityVerdict {
        switch file.format {
        case .machOArm64:
            return CompatibilityVerdict(
                status: .supportedNative,
                headline: "Native ARM64 macOS executable",
                details: [
                    "\(file.name) is a Mach-O binary built for Apple Silicon.",
                    "Runs natively on this M1 Pro with no translation layer.",
                ],
                candidateBackendIDs: [nativeBackendID])

        case .machOUniversal:
            return CompatibilityVerdict(
                status: .supportedNative,
                headline: "Universal macOS executable",
                details: [
                    "\(file.name) is a universal Mach-O binary (multiple architectures).",
                    "macOS selects the native ARM64 slice when present; otherwise it falls back to Rosetta 2.",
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
        // string markers, two independent signals.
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
                "This is not an ordinary Windows PC executable: standard Wine and Windows compatibility layers implement the Windows API, not the Xbox console OS — sending it to an ordinary Wine runtime would crash or mislead.",
                "Experimental path: the external VIctory project (halfwave50/VIctory-macOS, GPL-3.0) implements an Xbox console compatibility layer — a custom loader and HLE modules under a patched CrossOver Wine with D3DMetal. Napoleon can execute this title through VIctory only when that stack is installed, detected, and fully validated on this machine; until then the title stays refused.",
                "Napoleon will not modify, decrypt, or circumvent any game files.",
            ]
            if !analysis.imports.isEmpty {
                details.append("Imported system libraries: \(analysis.imports.prefix(8).joined(separator: ", ")).")
            }
            return CompatibilityVerdict(
                status: .windowsGDKConsole,
                headline: "Xbox Series X|S console build — experimental VIctory path only",
                details: details,
                candidateBackendIDs: [victoryBackendID])
        }

        // Plain Windows PC executable → genuine Wine/GPTK candidate.
        var details: [String] = [
            "\(file.name) is a \(machineText) Windows PE (subsystem \(analysis.subsystem.map(String.init) ?? "unknown")).",
            "No Xbox GDK console indicators were found — this classifies as a standard Windows PC executable.",
            "Wine-compatible execution requires an installed, validated Wine or Game Porting Toolkit runtime; see the Runtime Manager for the current status.",
            "Graphics translation (D3DMetal) applies only to a verified GPTK runtime; without it, Wine falls back to its built-in graphics path.",
        ]
        if !analysis.imports.isEmpty {
            details.append("Imported system libraries: \(analysis.imports.prefix(8).joined(separator: ", ")).")
        }
        if file.format == .peArm64 {
            details.append("ARM64 Windows binaries have limited Wine support; launching may fail at runtime.")
        }
        return CompatibilityVerdict(
            status: .windowsPCGame,
            headline: "Windows PC game — Wine or Game Porting Toolkit required",
            details: details,
            candidateBackendIDs: [wineBackendID, gptkBackendID])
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

        if let native = perFile.first(where: { $0.status == .supportedNative }) { return native }
        if let rosetta = perFile.first(where: { $0.status == .rosettaRequired }) { return rosetta }
        if let console = perFile.first(where: { $0.status == .windowsGDKConsole }) { return console }
        if let windows = perFile.first(where: { $0.status == .windowsPCGame }) { return windows }
        if let unknown = perFile.first(where: { $0.status == .unknown }) { return unknown }
        return perFile.first ?? CompatibilityVerdict(
            status: .dataOnly, headline: "Data only", details: [], candidateBackendIDs: [])
    }

    /// Whether any backend can run this title, given the current backend set.
    /// Called with live backend states — never a static assumption.
    @MainActor
    public static func isLaunchable(_ verdict: CompatibilityVerdict,
                                    backends: [any LaunchBackend]) -> Bool {
        guard !verdict.candidateBackendIDs.isEmpty else { return false }
        return verdict.candidateBackendIDs.contains { candidateID in
            backends.contains { backend in
                backend.info.id == candidateID && backend.info.status == .ready
            }
        }
    }

    /// Formats a title's executables that a given backend can run.
    @MainActor
    public static func launchableExecutables(_ files: [DiscoveredFile],
                                             backend: any LaunchBackend) -> [DiscoveredFile] {
        files.filter { backend.canLaunch($0) }
    }
}
