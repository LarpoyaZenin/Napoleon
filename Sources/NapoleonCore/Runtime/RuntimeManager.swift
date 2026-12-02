import Foundation
import Darwin

/// Describes one detected Wine installation.
public struct WineInstallation: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case homebrew
        case crossover
        case whisky
        case gamePortingToolkit
        case custom

        public var label: String {
            switch self {
            case .homebrew: return "Wine (Homebrew)"
            case .crossover: return "CrossOver Wine"
            case .whisky: return "Whisky Wine"
            case .gamePortingToolkit: return "Game Porting Toolkit Wine"
            case .custom: return "Wine (custom path)"
            }
        }
    }

    public let id: String
    public let name: String
    public let binaryPath: String
    public let version: String?
    /// Detected CPU architecture of the wine binary itself.
    public let architecture: String
    public let kind: Kind
    /// True after a successful `wine --version` query.
    public let validated: Bool

    public var description: String {
        var text = name
        if let version { text += " \(version)" }
        text += " · \(architecture)"
        return text
    }
}

/// GPTK / D3DMetal component detection result (path-based, honestly reported).
public struct GPTKStatus: Sendable, Equatable {
    public let rootPath: String
    public let wineBinaryPath: String?
    public let wineVersion: String?
    public let d3dmetalDetected: Bool
    public let d3dmetalPaths: [String]

    public var summary: String {
        if wineBinaryPath == nil { return "Game Porting Toolkit not found in known locations." }
        var text = "GPTK Wine \(wineVersion ?? "(version query failed)")"
        text += d3dmetalDetected ? " · D3DMetal components present" : " · D3DMetal components NOT found"
        return text
    }
}

/// Detects and validates execution runtimes on this machine. All detection is
/// filesystem-based plus bounded version queries — nothing is installed here.
public actor RuntimeManager {
    public nonisolated static let shared = RuntimeManager()
    public nonisolated static let gptkPathKey = "napoleon.gptkPath"
    public nonisolated static let winePathKey = "napoleon.winePath"

    public private(set) var wines: [WineInstallation] = []
    public private(set) var gptk: GPTKStatus?
    public private(set) var rosettaAvailable = false
    private var detecting = false
    private var hasDetected = false

    public init() {}

    // MARK: Detection

    /// Full runtime detection. Safe to call repeatedly; concurrent calls
    /// coalesce and repeat calls are skipped until `force: true`.
    public func detectAll(force: Bool = false) async {
        guard force || !hasDetected else { return }
        guard !detecting else { return }
        detecting = true
        defer { detecting = false; hasDetected = true }

        rosettaAvailable = RosettaDetector.isRosettaAvailable()
        wines = await detectWineInstallations()
        gptk = await detectGPTK()
        await LogStore.shared.add(
            level: .info,
            category: "runtime",
            message: "Runtime detection: \(wines.count) Wine installation(s), GPTK \(gptk?.wineBinaryPath != nil ? "found" : "not found"), Rosetta \(rosettaAvailable ? "available" : "unavailable")")
    }

    private func detectWineInstallations() async -> [WineInstallation] {
        var found: [WineInstallation] = []
        let fm = FileManager.default
        var candidates: [(path: String, kind: WineInstallation.Kind, name: String)] = [
            ("/opt/homebrew/bin/wine", .homebrew, "Wine"),
            ("/usr/local/bin/wine", .homebrew, "Wine"),
            ("/opt/homebrew/opt/wine-stable/bin/wine", .homebrew, "Wine Stable"),
            ("/opt/homebrew/opt/wine-crossover/bin/wine", .crossover, "Wine CrossOver"),
            ("/opt/homebrew/opt/wine@devel/bin/wine", .homebrew, "Wine (devel)"),
            ("/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine", .crossover, "CrossOver"),
            ("/Applications/Whisky.app/Contents/Resources/WineBin/wine", .whisky, "Whisky"),
            ("/Applications/Whisky.app/Contents/Resources/Libraries/wine", .whisky, "Whisky"),
            ("/Applications/Wine.app/Contents/MacOS/wine", .homebrew, "Wine.app"),
        ]

        // User-configured custom path takes precedence when it exists.
        if let customPath = UserDefaults.standard.string(forKey: Self.winePathKey),
           !customPath.isEmpty, fm.isExecutableFile(atPath: customPath) {
            candidates.insert((customPath, .custom, "Custom Wine"), at: 0)
        }

        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            // Avoid duplicates when the same binary is reachable via two paths.
            if found.contains(where: { $0.binaryPath == candidate.path }) { continue }
            let binaryURL = URL(fileURLWithPath: candidate.path)
            let version = await queryWineVersion(binaryURL)
            let arch = Self.binaryArchitecture(binaryURL)
            found.append(WineInstallation(
                id: candidate.path,
                name: candidate.name,
                binaryPath: candidate.path,
                version: version,
                architecture: arch,
                kind: candidate.kind,
                validated: version != nil))
        }
        return found
    }

    private func queryWineVersion(_ binary: URL) async -> String? {
        let result = await ShellRunner.run(
            executable: binary,
            arguments: ["--version"],
            timeout: 15)
        guard result.exitCode == 0 else { return nil }
        let text = result.output.split(separator: "\n").first.map(String.init)
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Reads the wine binary's Mach-O header to report its real architecture.
    static func binaryArchitecture(_ url: URL) -> String {
        guard let fh = try? FileHandle(forReadingFrom: url),
              let head = try? fh.read(upToCount: 8) else { return "unknown" }
        defer { try? fh.close() }
        switch PEAnalyzer.machOFormat(head) {
        case .machOArm64: return "ARM64"
        case .machOX86_64: return "x86-64 (Rosetta)"
        case .machOUniversal: return "Universal"
        default: return "unknown"
        }
    }

    // MARK: GPTK / D3DMetal

    private func detectGPTK() async -> GPTKStatus? {
        let fm = FileManager.default
        var roots: [String] = []

        // Homebrew-managed GPTK (Apple's tap installs into the Cellar).
        if let contents = try? fm.contentsOfDirectory(atPath: "/opt/homebrew/Cellar/game-porting-toolkit") {
            for entry in contents.sorted(by: >) {
                roots.append("/opt/homebrew/Cellar/game-porting-toolkit/\(entry)")
            }
        }
        roots.append("/opt/homebrew/opt/game-porting-toolkit")
        roots.append("/usr/local/opt/game-porting-toolkit")
        // User-configured runtime path (Settings → Runtime).
        if let custom = UserDefaults.standard.string(forKey: Self.gptkPathKey),
           !custom.isEmpty, custom != "/" {
            roots.insert(custom, at: 0)
        }

        for root in roots {
            guard fm.fileExists(atPath: root) else { continue }
            // Locate the wine binary inside the GPTK tree.
            let wineCandidates = [
                root + "/bin/wine",
                root + "/bin/wine64",
                root + "/libexec/wine",
            ]
            let winePath = wineCandidates.first { fm.isExecutableFile(atPath: $0) }

            // Look for D3DMetal components within two levels of lib/.
            var d3dmetal: [String] = []
            let libDirs = [root + "/lib", root]
            for libDir in libDirs {
                if let entries = try? fm.contentsOfDirectory(atPath: libDir) {
                    for entry in entries where entry.lowercased().contains("d3dmetal") {
                        d3dmetal.append(libDir + "/" + entry)
                    }
                }
            }

            var version: String?
            if let winePath {
                version = await queryWineVersion(URL(fileURLWithPath: winePath))
            }
            return GPTKStatus(
                rootPath: root,
                wineBinaryPath: winePath,
                wineVersion: version,
                d3dmetalDetected: !d3dmetal.isEmpty,
                d3dmetalPaths: Array(d3dmetal.prefix(6)))
        }
        return GPTKStatus(
            rootPath: roots.first ?? "",
            wineBinaryPath: nil,
            wineVersion: nil,
            d3dmetalDetected: false,
            d3dmetalPaths: [])
    }

    // MARK: Selection

    /// The Wine installation used by default: user's chosen path if valid,
    /// otherwise the first validated installation.
    public func preferredWine() async -> WineInstallation? {
        if let chosen = UserDefaults.standard.string(forKey: Self.winePathKey),
           !chosen.isEmpty,
           let match = wines.first(where: { $0.binaryPath == chosen && $0.validated }) {
            return match
        }
        return wines.first(where: { $0.validated })
    }

    public func wine(byPath path: String) -> WineInstallation? {
        wines.first { $0.binaryPath == path }
    }
}
