import Foundation

/// Discovers and validates VIctory installations — Napoleon's external,
/// experimental Xbox GDK execution provider.
///
/// VIctory is a separate GPL-licensed project (halfwave50/VIctory-macOS).
/// Napoleon never copies, embeds, builds, or installs it: it detects an
/// existing installation, validates its stack, and (when everything checks
/// out) invokes VIctory's own launch pipeline as a subprocess.
///
/// Validation is purely filesystem- and probe-based:
///   1. Repository marker (`.victory-root`) + launcher (`tools/macos/victory.sh`).
///   2. Custom CrossOver Wine (`target/wine-cx/bin/wine`, x86-64 Mach-O) with
///      the patch stamp (`.victory-patches`) — Wine with ntdll/wineserver
///      patches and SDL2, as `build-crossover-wine.sh` produces.
///   3. D3DMetal.framework inside the Wine tree (`lib/external/`), required
///      by victory.sh unconditionally.
///   4. Built `victory.exe` (`target/x86_64-pc-windows-gnullvm/release/`,
///      x86-64 PE) — the loader/HLE host that runs the title.
///   5. Rosetta 2 available (wine and victory.exe are x86-64).
///   6. A Wine prefix (`target/wineprefix-play`); created on first use.
///
/// Nothing here modifies the VIctory installation.
public actor VIctoryRuntimeManager {
    public nonisolated static let shared = VIctoryRuntimeManager()
    public nonisolated static let victoryPathKey = "napoleon.victoryPath"

    public private(set) var installation: VIctoryInstallation?
    public private(set) var hasDetected = false

    /// Injectable hooks for tests (production uses filesystem + ShellRunner).
    nonisolated(unsafe) static var wineVersionHook: (@Sendable (URL) async -> String?)?
    nonisolated(unsafe) static var victoryProbeHook: (@Sendable (URL, [String: String]) async -> (code: Int32, output: String)?)?

    public init() {}

    public func detect(force: Bool = false) async {
        guard force || !hasDetected else { return }
        hasDetected = true
        let found = await Self.discoverInstallation(
            home: FileManager.default.homeDirectoryForCurrentUser,
            configuredPath: UserDefaults.standard.string(forKey: Self.victoryPathKey))
        installation = found
        if let found {
            await LogStore.shared.add(
                level: .info, category: "runtime",
                message: "VIctory detected at \(found.rootPath): \(found.isRunnable ? "runnable" : "missing \(found.missingSummary)")")
        } else {
            await LogStore.shared.add(
                level: .info, category: "runtime",
                message: "VIctory not found — Xbox GDK execution stays refused")
        }
    }

    public func configurePath(_ path: String?) async {
        UserDefaults.standard.set(path, forKey: Self.victoryPathKey)
        await detect(force: true)
    }

    // MARK: Discovery (testable, home-resolved, no hardcoded users)

    /// Candidate roots for VIctory checkouts: the user-configured path first,
    /// then a bounded scan of plausible workspace roots one level deep.
    static func candidateRoots(home: URL, configuredPath: String?) -> [URL] {
        var roots: [URL] = []
        if let configuredPath, !configuredPath.isEmpty {
            roots.append(URL(fileURLWithPath: configuredPath, isDirectory: true))
        }
        // Named VIctory checkouts one level under common workspace folders.
        for base in [home, home.appending(path: "Documents", directoryHint: .isDirectory),
                     home.appending(path: "Developer", directoryHint: .isDirectory),
                     home.appending(path: "Projects", directoryHint: .isDirectory)] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for entry in entries where entry.lastPathComponent.lowercased().contains("victory") {
                roots.append(entry)
            }
        }
        return roots
    }

    /// Finds the first candidate root that really is a VIctory checkout
    /// (marker + launcher script) and validates it fully.
    static func discoverInstallation(
        home: URL,
        configuredPath: String?
    ) async -> VIctoryInstallation? {
        let fm = FileManager.default
        for root in candidateRoots(home: home, configuredPath: configuredPath) {
            guard fm.fileExists(atPath: root.appending(path: ".victory-root").path),
                  fm.isExecutableFile(atPath: root.appending(path: "tools/macos/victory.sh").path) else { continue }
            return await validate(root: root.standardizedFileURL)
        }
        return nil
    }

    // MARK: Validation

    static func validate(root: URL) async -> VIctoryInstallation {
        let fm = FileManager.default
        var components: [VIctoryComponent] = []

        // 1. Launcher script (repository).
        let launcher = root.appending(path: "tools/macos/victory.sh")
        components.append(fm.isExecutableFile(atPath: launcher.path)
            ? .ok("VIctory repository", detail: "checkout with launcher script", path: root.path)
            : .missing("VIctory repository", detail: "tools/macos/victory.sh missing or not executable", path: root.path))

        // 2. Custom CrossOver Wine with the patch stamp.
        let wine = root.appending(path: "target/wine-cx/bin/wine")
        let stampPath = root.appending(path: "target/wine-cx/.victory-patches")
        let stamp = try? String(contentsOf: stampPath, encoding: .utf8)
        let version = await wineVersion(wine)
        if fm.isExecutableFile(atPath: wine.path) {
            let arch = RuntimeManager.binaryArchitecture(wine)
            if let stamp, !stamp.isEmpty, let version {
                components.append(.ok("Patched CrossOver Wine",
                                      detail: "\(arch), \(version), patch stamp present",
                                      path: wine.path))
            } else if let stamp, !stamp.isEmpty {
                components.append(.invalid("Patched CrossOver Wine",
                                           detail: "wine exists but `wine --version` failed — it cannot be trusted as runnable",
                                           path: wine.path))
            } else {
                components.append(.invalid("Patched CrossOver Wine",
                                           detail: "wine exists but the .victory-patches stamp is missing — rebuild with tools/macos/build-crossover-wine.sh",
                                           path: wine.path))
            }
        } else {
            components.append(.missing("Patched CrossOver Wine",
                                       detail: "target/wine-cx/bin/wine not found — build it with tools/macos/build-crossover-wine.sh (or ./setup.sh)",
                                       path: wine.path))
        }

        // 3. D3DMetal.framework inside the Wine tree.
        let d3dmetal = root.appending(path: "target/wine-cx/lib/external/D3DMetal.framework")
        let d3dmetalPath = fm.fileExists(atPath: d3dmetal.path) ? d3dmetal.path : nil
        if let d3dmetalPath {
            let version = d3dmetalVersion(at: URL(fileURLWithPath: d3dmetalPath))
            components.append(.ok("D3DMetal",
                                  detail: version.map { "framework present, version \($0)" } ?? "framework present (version not reported)",
                                  path: d3dmetalPath))
        } else {
            components.append(.missing("D3DMetal",
                                       detail: "target/wine-cx/lib/external/D3DMetal.framework not found — copy Apple's evaluation environment redist/lib over the Wine tree",
                                       path: nil))
        }

        // 4. Built victory.exe (x86-64 PE loader/HLE host).
        let exe = root.appending(path: "target/x86_64-pc-windows-gnullvm/release/victory.exe")
        if fm.fileExists(atPath: exe.path) {
            let analysis = PEAnalyzer.analyzeFile(at: exe)
            if analysis.format == .peX64 {
                components.append(.ok("victory.exe (loader + HLE host)",
                                      detail: "x86-64 Windows PE, VIctory's loader and HLE runtime",
                                      path: exe.path))
            } else {
                components.append(.invalid("victory.exe (loader + HLE host)",
                                           detail: "file exists but is not an x86-64 PE (format: \(analysis.format.label))",
                                           path: exe.path))
            }
        } else {
            components.append(.missing("victory.exe (loader + HLE host)",
                                       detail: "not built — run tools/macos/victory.sh once or ./setup.sh to build it",
                                       path: exe.path))
        }

        // 5. Wine prefix.
        let prefix = root.appending(path: "target/wineprefix-play")
        let prefixReady = fm.fileExists(atPath: prefix.appending(path: "drive_c").path)
        components.append(prefixReady
            ? .ok("Wine prefix", detail: "initialized (drive_c present)", path: prefix.path)
            : .ok("Wine prefix", detail: "not initialized yet — created by the first launch", path: prefix.path))

        // 6. Optional DXC helper (performance only; VIctory falls back to the
        // one-thread argument clamp without it — documented, not fatal).
        let dxc = root.appending(path: "target/dxc-d3dmetal")
        let dxcPath = fm.isExecutableFile(atPath: dxc.path) ? dxc.path : nil

        // 7. Rosetta (wine and victory.exe are x86-64).
        let rosetta = RosettaDetector.isRosettaAvailable()
        components.append(rosetta
            ? .ok("Rosetta 2", detail: "installed — x86-64 components can execute", path: nil)
            : .missing("Rosetta 2", detail: "not installed — required to execute the x86-64 Wine and victory.exe", path: nil))

        return VIctoryInstallation(
            id: root.path,
            rootPath: root.path,
            launcherScriptPath: launcher.path,
            winePath: wine.path,
            wineVersion: version,
            wineArchitecture: fm.isExecutableFile(atPath: wine.path) ? RuntimeManager.binaryArchitecture(wine) : "unknown",
            victoryExePath: exe.path,
            d3dmetalPath: d3dmetalPath,
            d3dmetalVersion: d3dmetalPath.flatMap { Self.d3dmetalVersion(at: URL(fileURLWithPath: $0)) },
            patchStamp: stamp,
            winePrefixPath: prefix.path,
            dxcHelperPath: dxcPath,
            components: components,
            rosettaRequired: true)
    }

    static func wineVersion(_ wine: URL) async -> String? {
        if let hook = wineVersionHook {
            return await hook(wine)
        }
        let result = await ShellRunner.run(executable: wine, arguments: ["--version"], timeout: 15)
        guard result.exitCode == 0 else { return nil }
        return result.output.split(separator: "\n").first.map(String.init)
    }

    /// Reads D3DMetal's bundle version (best effort — informational only).
    static func d3dmetalVersion(at framework: URL) -> String? {
        let plist = framework
            .appending(path: "Versions/A/Resources/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let plistAny = try? PropertyListSerialization.propertyList(from: data, format: nil)
                  as? [String: Any] else { return nil }
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            if let v = plistAny[key] as? String { return v }
        }
        return nil
    }

    /// Runs VIctory's official launcher (`tools/macos/victory.sh`) with the
    /// given arguments and the VIctory repository as working directory — the
    /// same interface VIctory itself uses (verified: `victory.sh run <exe>`
    /// dry-validates a title). Used for title dry-runs (`run <exe>` without
    /// `--execute`) and optional diagnostics such as `--version`. Readiness
    /// does NOT rest on --version: it is decided by the validated filesystem
    /// stack, and a real dry pass is performed before every launch. Output is
    /// captured; the caller parses it.
    public func runLauncher(
        _ arguments: [String],
        timeout: Double = 300
    ) async -> (code: Int32, output: String)? {
        guard let installation else { return nil }
        let environment = VIctoryEnvironment.wineEnvironment(installation: installation)
        let script = URL(fileURLWithPath: installation.launcherScriptPath)
        let root = URL(fileURLWithPath: installation.rootPath, isDirectory: true)
        if let hook = Self.victoryProbeHook {
            return await hook(script, environment)
        }
        let result = await ShellRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: [script.path] + arguments,
            environment: environment,
            workingDirectory: root,
            timeout: timeout)
        return (result.exitCode, result.output)
    }

    /// Former direct-wine probe, kept for compatibility with earlier call
    /// sites: now delegates to the official launcher.
    public func runVictory(
        _ arguments: [String],
        prefixPath: String? = nil,
        timeout: Double = 300
    ) async -> (code: Int32, output: String)? {
        await runLauncher(arguments, timeout: timeout)
    }
}

/// Builds the child-process environment for VIctory's launch pipeline.
/// Napoleon invokes the OFFICIAL launcher (`tools/macos/victory.sh`), which
/// sets its own contract itself (WINEDEBUG=-all, WINEDLLOVERRIDES forcing
/// D3DMetal's D3D12/DXGI, ROSETTA_ADVERTISE_AVX=1, the DXC helper). So this
/// environment provides only:
///   - the user's current environment (inherited, never clobbered),
///   - PATH prepended with VIctory's Wine bin dir,
///   - WINEPREFIX (victory.sh honors a pre-set value; its default matches
///     the validated prefix slot),
///   - any explicit overrides (user VICTORY_* settings pass through last).
/// Values are passed verbatim by Foundation Process — paths with spaces are
/// safe; no shell interpolation ever happens on our side.
public enum VIctoryEnvironment {

    public static func wineEnvironment(
        installation: VIctoryInstallation,
        prefixPath: String? = nil,
        overrides: [String: String] = [:]
    ) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment

        // Prepend VIctory's Wine bin dir so auxiliary tools resolve there.
        let bin = URL(fileURLWithPath: installation.winePath).deletingLastPathComponent().path
        let existing = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = bin + ":" + existing

        environment["WINEPREFIX"] = prefixPath ?? installation.winePrefixPath

        for (key, value) in overrides { environment[key] = value }
        return environment
    }
}
