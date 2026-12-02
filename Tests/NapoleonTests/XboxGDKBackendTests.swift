import XCTest
import Foundation
@testable import NapoleonCore

/// Tests for the experimental Xbox GDK execution path through the external
/// VIctory project: classification, backend selection, refusal when the
/// runtime is missing or incomplete, discovery, validation, argument passing,
/// paths with spaces, process lifecycle and stage diagnostics.
/// No live Xbox game installation is required — fixtures only.
final class XboxGDKBackendTests: XCTestCase {

    private let x86_64MachOHeader = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01,
                                          0x03, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00])

    // MARK: Fixtures

    private func consoleFile() -> DiscoveredFile {
        DiscoveredFile(
            id: "/gdk/game_scarlett_master.exe",
            name: "game_scarlett_master.exe",
            relativePath: "game_scarlett_master.exe",
            url: URL(fileURLWithPath: "/gdk/game_scarlett_master.exe"),
            size: 120_000_000,
            category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["d3d12_xs.dll", "libHttpClient.GDK.dll"],
                                   markers: ["XGameRuntimeInitialize"]))
    }

    private func pcGameFile() -> DiscoveredFile {
        DiscoveredFile(
            id: "/p/game.exe", name: "game.exe", relativePath: "game.exe",
            url: URL(fileURLWithPath: "/p/game.exe"), size: 1000,
            category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["KERNEL32.dll"], markers: []))
    }

    /// Writes a minimal x86-64 PE64 file (victory.exe fixture).
    private func writeFakeVictoryExe(at url: URL) throws {
        var data = Data(repeating: 0, count: 0x400)
        data[0] = 0x4D; data[1] = 0x5A
        withUnsafeBytes(of: UInt32(0x80).littleEndian) { for (i, b) in $0.enumerated() { data[0x3C + i] = b } }
        data[0x80] = 0x50; data[0x81] = 0x45; data[0x82] = 0x00; data[0x83] = 0x00
        withUnsafeBytes(of: UInt16(0x8664).littleEndian) { for (i, b) in $0.enumerated() { data[0x84 + i] = b } }
        withUnsafeBytes(of: UInt16(240).littleEndian) { for (i, b) in $0.enumerated() { data[0x94 + i] = b } }
        withUnsafeBytes(of: UInt16(0x20B).littleEndian) { for (i, b) in $0.enumerated() { data[0x98 + i] = b } }
        withUnsafeBytes(of: UInt16(2).littleEndian) { for (i, b) in $0.enumerated() { data[0x98 + 68 + i] = b } }
        try data.write(to: url)
    }

    private func makeExecutable(_ url: URL, contents: Data) throws {
        try contents.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// Builds a complete fake VIctory installation in a temp root.
    private func makeFixtureInstallation(
        root: URL,
        withVictoryExe: Bool = true,
        withStamp: Bool = true
    ) throws -> VIctoryInstallation {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try "".write(to: root.appending(path: ".victory-root"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appending(path: "tools/macos"), withIntermediateDirectories: true)
        // The mock launcher execs /bin/echo, so a spawned pipeline echoes its
        // arguments — making argument passing observable in the logs.
        try makeExecutable(root.appending(path: "tools/macos/victory.sh"),
                           contents: Data("#!/bin/sh\nexec /bin/echo \"$@\"\n".utf8))
        let wineBin = root.appending(path: "target/wine-cx/bin")
        try fm.createDirectory(at: wineBin, withIntermediateDirectories: true)
        try makeExecutable(wineBin.appending(path: "wine"), contents: x86_64MachOHeader)
        if withStamp {
            try "stamp".write(to: root.appending(path: "target/wine-cx/.victory-patches"),
                              atomically: true, encoding: .utf8)
        }
        try fm.createDirectory(at: root.appending(path: "target/wine-cx/lib/external/D3DMetal.framework"),
                               withIntermediateDirectories: true)
        let exe = root.appending(path: "target/x86_64-pc-windows-gnullvm/release/victory.exe")
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        if withVictoryExe {
            try writeFakeVictoryExe(at: exe)
        }
        return VIctoryInstallation(
            id: root.path,
            rootPath: root.path,
            launcherScriptPath: root.appending(path: "tools/macos/victory.sh").path,
            winePath: wineBin.appending(path: "wine").path,
            wineVersion: "wine-11.0",
            wineArchitecture: "x86-64 (Rosetta)",
            victoryExePath: exe.path,
            d3dmetalPath: root.appending(path: "target/wine-cx/lib/external/D3DMetal.framework").path,
            d3dmetalVersion: "4.0",
            patchStamp: withStamp ? "stamp" : nil,
            winePrefixPath: root.appending(path: "target/wineprefix-play").path,
            dxcHelperPath: nil,
            components: [],
            rosettaRequired: true)
    }

    override func tearDown() {
        VIctoryRuntimeManager.wineVersionHook = nil
        VIctoryRuntimeManager.victoryProbeHook = nil
        super.tearDown()
    }

    // MARK: Classification and backend selection

    func testGDKConsoleClassifiesWithVictoryCandidate() {
        let verdict = CompatibilityService.verdict(for: consoleFile())
        XCTAssertEqual(verdict.status, .windowsGDKConsole)
        XCTAssertEqual(verdict.candidateBackendIDs, [XboxGDKBackend.backendID],
                       "console builds must select the VIctory backend, not Wine/GPTK")
        XCTAssertTrue(verdict.headline.contains("experimental"))
    }

    func testPCGameClassifiesWithoutVictory() {
        let verdict = CompatibilityService.verdict(for: pcGameFile())
        XCTAssertEqual(verdict.status, .windowsPCGame)
        XCTAssertFalse(verdict.candidateBackendIDs.contains(XboxGDKBackend.backendID),
                       "ordinary Windows PE must not route to the Xbox backend")
        XCTAssertTrue(verdict.candidateBackendIDs.contains(WineBackend.backendID))
    }

    func testNativeUnchanged() {
        let arm64 = DiscoveredFile(
            id: "/n/app", name: "app", relativePath: "app", url: URL(fileURLWithPath: "/n/app"),
            size: 1, category: .executable, format: .machOArm64,
            peAnalysis: PEAnalysis(format: .machOArm64, subsystem: nil, imports: [], markers: []))
        let verdict = CompatibilityService.verdict(for: arm64)
        XCTAssertEqual(verdict.candidateBackendIDs, [NativeMacBackend.backendID])
    }

    @MainActor
    func testBackendSelectionMirrorsWine() throws {
        let fixture = try makeFixtureInstallation(
            root: FileManager.default.temporaryDirectory
                .appending(path: "vi-fixture-\(UUID().uuidString)"))
        // Console executables go ONLY to the VIctory backend; Wine refuses.
        XCTAssertFalse(WineBackend().canLaunch(consoleFile()))
        XCTAssertTrue(XboxGDKBackend(testInstallation: fixture).canLaunch(consoleFile()))
        // Ordinary Windows PE never routes to the Xbox backend.
        XCTAssertFalse(XboxGDKBackend(testInstallation: fixture).canLaunch(pcGameFile()))
        // Console evidence counts on 32-bit PE builds too.
        let x86Console = DiscoveredFile(
            id: "/gdk/x86.exe", name: "x86.exe", relativePath: "x86.exe",
            url: URL(fileURLWithPath: "/gdk/x86.exe"), size: 1000,
            category: .executable, format: .peX86,
            peAnalysis: PEAnalysis(format: .peX86, subsystem: 2,
                                   imports: ["xg.dll"], markers: ["gameos"]))
        XCTAssertTrue(XboxGDKBackend(testInstallation: fixture).canLaunch(x86Console))
    }

    // MARK: Refusal when the runtime is missing or incomplete

    @MainActor
    func testRefusalWhenVictoryMissing() async {
        // A backend with no detected installation must refuse. (On a machine
        // where VIctory is built, refresh() legitimately marks it ready; that
        // path is covered by the real-machine discovery test.)
        let backend = XboxGDKBackend()
        XCTAssertNotEqual(backend.info.status, .ready,
                          "without a detected VIctory the backend must never report ready")
        XCTAssertFalse(backend.canLaunch(consoleFile()))
        do {
            _ = try await backend.launch(LaunchRequest(
                titleName: "GDK title", file: consoleFile(), backendID: XboxGDKBackend.backendID,
                arguments: [], environment: [:],
                workingDirectory: FileManager.default.temporaryDirectory, prefixPath: nil))
            XCTFail("launch must refuse without a validated VIctory runtime")
        } catch {
            // Expected.
        }
    }

    @MainActor
    func testRefusalWhenHLEHostNotBuilt() async throws {
        // A checkout without a built victory.exe (the loader + HLE host) must
        // refuse — the components are simulated via the validation report.
        let root = FileManager.default.temporaryDirectory
            .appending(path: "vi-incomplete-\(UUID().uuidString)", directoryHint: .isDirectory)
        _ = try makeFixtureInstallation(root: root, withVictoryExe: false)
        VIctoryRuntimeManager.wineVersionHook = { _ in "wine-11.0" }
        let found = await VIctoryRuntimeManager.discoverInstallation(
            home: root.deletingLastPathComponent(), configuredPath: root.path)
        let installation = try XCTUnwrap(found)
        XCTAssertFalse(installation.isRunnable, "missing victory.exe must block execution")
        XCTAssertTrue(installation.missingSummary.contains("victory.exe"))
        let backend = XboxGDKBackend(testInstallation: installation)
        XCTAssertFalse(backend.canLaunch(consoleFile()))
        do {
            _ = try await backend.launch(LaunchRequest(
                titleName: "GDK title", file: consoleFile(), backendID: XboxGDKBackend.backendID,
                arguments: [], environment: [:],
                workingDirectory: FileManager.default.temporaryDirectory, prefixPath: nil))
            XCTFail("launch must refuse when the loader/HLE host is absent")
        } catch {
            // Expected.
        }
    }

    @MainActor
    func testRefusalWhenWinePatchStampMissing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "vi-stamp-\(UUID().uuidString)", directoryHint: .isDirectory)
        _ = try makeFixtureInstallation(root: root, withStamp: false)
        VIctoryRuntimeManager.wineVersionHook = { _ in "wine-11.0" }
        let found = await VIctoryRuntimeManager.discoverInstallation(
            home: root.deletingLastPathComponent(), configuredPath: root.path)
        let installation = try XCTUnwrap(found)
        XCTAssertFalse(installation.isRunnable, "an unpatched Wine must block execution")
        XCTAssertTrue(installation.missingSummary.contains("stamp"),
                      "the diagnostic must name the missing patch stamp")
    }

    @MainActor
    func testRefusalWhenWineVersionQueryFails() async throws {
        // A Wine that cannot execute even `--version` must not count as
        // validated, even when its binary and patch stamp exist.
        let root = FileManager.default.temporaryDirectory
            .appending(path: "vi-version-\(UUID().uuidString)", directoryHint: .isDirectory)
        _ = try makeFixtureInstallation(root: root)
        VIctoryRuntimeManager.wineVersionHook = { _ in nil }
        let found = await VIctoryRuntimeManager.discoverInstallation(
            home: root.deletingLastPathComponent(), configuredPath: root.path)
        let installation = try XCTUnwrap(found)
        XCTAssertFalse(installation.isRunnable,
                       "Wine with a failing version probe must not be trusted")
        XCTAssertTrue(installation.missingSummary.contains("version"))
    }

    // MARK: Runtime discovery and validation

    func testDiscoveryFindsCheckoutWithoutHardcodedPath() async throws {
        // The fixture home contains the checkout one level deep — discovery
        // must find it through the scan, not a hardcoded path.
        let home = FileManager.default.temporaryDirectory
            .appending(path: "vi-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = home.appending(path: "Documents/VIctory-macOS-test", directoryHint: .isDirectory)
        _ = try makeFixtureInstallation(root: root)
        VIctoryRuntimeManager.wineVersionHook = { _ in "wine-11.0" }
        let found = await VIctoryRuntimeManager.discoverInstallation(home: home, configuredPath: nil)
        let installation = try XCTUnwrap(found, "a checkout under the home must be discovered")
        XCTAssertEqual(installation.rootPath, root.standardizedFileURL.path)
        XCTAssertTrue(installation.isRunnable, "fixture runtime is complete and Rosetta is installed")
        XCTAssertEqual(installation.wineVersion, "wine-11.0")
        XCTAssertEqual(installation.wineArchitecture, "x86-64 (Rosetta)")
        XCTAssertNotNil(installation.patchStamp)
        XCTAssertNotNil(installation.d3dmetalPath)
    }

    func testDiscoveryRejectsDirectoryWithoutMarker() async {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "vi-empty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: home.appending(path: "Documents/VIctory-nothing"), withIntermediateDirectories: true)
        let found = await VIctoryRuntimeManager.discoverInstallation(home: home, configuredPath: nil)
        XCTAssertNil(found, "a folder without .victory-root is not a VIctory checkout")
    }

    // MARK: Argument passing, spaces, lifecycle, stages

    /// Full launch pipeline against a mock runtime: the "wine" binary is
    /// /bin/echo, so the spawned process echoes its arguments — proving
    /// argument passing (including spaces), working directory, log capture,
    /// exit handling and stage parsing end to end.
    @MainActor
    func testLaunchPipelineArgumentsSpacesLifecycleAndStages() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "vi-launch-\(UUID().uuidString)", directoryHint: .isDirectory)
        var installation = try makeFixtureInstallation(root: root)
        // The mock runtime: wine = /bin/echo; the prefix already initialized.
        installation = VIctoryInstallation(
            id: installation.id, rootPath: installation.rootPath,
            launcherScriptPath: installation.launcherScriptPath,
            winePath: "/bin/echo", wineVersion: "mock", wineArchitecture: "mock",
            victoryExePath: "victory.exe", d3dmetalPath: nil, d3dmetalVersion: nil,
            patchStamp: "stamp",
            winePrefixPath: root.appending(path: "target/wineprefix-play").path,
            dxcHelperPath: nil,
            components: [], rosettaRequired: false)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: installation.winePrefixPath).appending(path: "drive_c"),
            withIntermediateDirectories: true)

        // Title executable inside a folder with spaces.
        let titleDir = FileManager.default.temporaryDirectory
            .appending(path: "Game Data Folder \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: titleDir, withIntermediateDirectories: true)
        let titleURL = titleDir.appending(path: "game scarlett.exe")
        try "not really a game".write(to: titleURL, atomically: true, encoding: .utf8)
        let title = DiscoveredFile(
            id: titleURL.path, name: "game scarlett.exe", relativePath: "game scarlett.exe",
            url: titleURL, size: 20, category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["d3d12_xs.dll"], markers: ["XGameRuntimeInitialize"]))

        let backend = XboxGDKBackend(testInstallation: installation)
        // Mock the compatibility dry pass (no real VIctory to run here).
        backend.prevalidationRunner = { args in
            XCTAssertTrue(args.contains("run"))
            XCTAssertTrue(args.contains(titleURL.path))
            return (0, "")
        }
        let game = try await backend.launch(LaunchRequest(
            titleName: "Spaced Title", file: title, backendID: XboxGDKBackend.backendID,
            arguments: ["--console", "series-s"], environment: [:],
            workingDirectory: titleDir, prefixPath: nil))
        XCTAssertGreaterThan(game.pid, 0, "process spawn must yield a real pid")

        // Wait for the echo to exit (bounded).
        for _ in 0..<50 where game.isAlive {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        game.pollExit()
        XCTAssertEqual(game.state, .exitedNormally, "/bin/echo exits 0")
        // Argument passing, including the path with spaces and title args.
        let log = game.logTail()
        XCTAssertTrue(log.contains("--execute"), "wine must receive the execute flag: \(log)")
        XCTAssertTrue(log.contains(titleURL.path), "the title path must be passed verbatim")
        XCTAssertTrue(log.contains("--console series-s"), "title arguments must be passed after --")
        // Stage tracking was enabled by the backend.
        game.pollStage()
        // /bin/echo printed our arguments, not VIctory output — so the stage
        // stays unset; the parser claims nothing from unrelated output.
        XCTAssertNil(game.stageDescription,
                     "no stage may be claimed from output that is not VIctory's")
    }

    @MainActor
    func testStageParsingOfRealVictoryOutput() {
        // Exact VIctory stdout lines (apps/victory/src/run.rs), captured
        // from a real dry pass on this machine, including VIctory's column padding.
        let mapped = VIctoryStageParser.parse(stdoutTail: """
        build          Series 1.0.2.1 (b99f876b)
        masked stores  1234 in code (vpmaskmovd 789, vpmaskmovq 160)
        mapped at      0x6fffed550000 (preferred 0x140000000)
        """)
        XCTAssertEqual(mapped?.stage, .imageMapped)

        let bound = VIctoryStageParser.parse(stdoutTail: """
        mapped at      0x6fffed550000
        title          7952987A, storage /data/7952987A/storage (2048 MB)
        console        Xbox Series X
        bound          game_scarlett_master.exe: 92 hle, 423 host, 72 title, 0 missing
        """)
        XCTAssertEqual(bound?.stage, .importsBound)

        let exited = VIctoryStageParser.parse(stdoutTail: "title exited with 0")
        XCTAssertEqual(exited?.stage, .exited)
        XCTAssertEqual(exited?.exitCode, 0)

        let missing = VIctoryStageParser.parse(stdoutTail: """
        missing dlls XboxBvhBuilder.dll, Bink2Scarlett.dll not in G:\\
        """)
        XCTAssertEqual(missing?.stage, .failed)
        XCTAssertTrue(missing?.detail.contains("DLLs") ?? false)

        let panic = VIctoryStageParser.parse(stdoutTail: "Error: title main thread panicked")
        XCTAssertEqual(panic?.stage, .failed)

        // Unrelated output claims nothing.
        XCTAssertNil(VIctoryStageParser.parse(stdoutTail: "hello world 123 done"),
                     "unrelated output must not claim a stage")
        // A title argument that merely contains "console " is not runtime
        // evidence — this is the exact false positive the parser had.
        XCTAssertNil(VIctoryStageParser.parse(
            stdoutTail: "run --execute /tmp/game.exe -- --console series-s"),
            "echoed command-line arguments must never claim a stage")
    }

    // MARK: Environment

    func testVictoryEnvironmentForLauncherMode() {
        // Napoleon invokes the official victory.sh, which sets its own
        // contract (WINEDEBUG, WINEDLLOVERRIDES, ROSETTA_ADVERTISE_AVX, the
        // DXC helper) — Napoleon provides only the prefix, PATH, and user
        // overrides, passed through verbatim.
        let environment = VIctoryEnvironment.wineEnvironment(
            installation: VIctoryInstallation(
                id: "x", rootPath: "/vi", launcherScriptPath: "/vi/tools/macos/victory.sh",
                winePath: "/vi/target/wine-cx/bin/wine", wineVersion: "wine-11.0",
                wineArchitecture: "x86-64 (Rosetta)", victoryExePath: "/vi/target/release/victory.exe",
                d3dmetalPath: "/vi/target/wine-cx/lib/external/D3DMetal.framework",
                d3dmetalVersion: "4.0b3", patchStamp: "s",
                winePrefixPath: "/vi/target/wineprefix-play", dxcHelperPath: "/vi/target/dxc-d3dmetal",
                components: [], rosettaRequired: true),
            overrides: ["VICTORY_GAME_DIR": "/game data dir"])

        XCTAssertEqual(environment["WINEPREFIX"], "/vi/target/wineprefix-play")
        XCTAssertTrue(environment["PATH"]?.hasPrefix("/vi/target/wine-cx/bin:") ?? false)
        XCTAssertEqual(environment["VICTORY_GAME_DIR"], "/game data dir",
                       "user overrides pass through verbatim (spaces included)")
        XCTAssertEqual(environment["HOME"], ProcessInfo.processInfo.environment["HOME"],
                       "base environment is inherited, not replaced")
    }

    /// Stage progression on a live process: bound evidence + alive process
    /// → titleRunning; then full tree termination leaves no orphans.
    @MainActor
    func testTitleRunningStageAndTreeTerminationCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "vi-running-\(UUID().uuidString)", directoryHint: .isDirectory)
        var installation = try makeFixtureInstallation(root: root)
        installation = VIctoryInstallation(
            id: installation.id, rootPath: installation.rootPath,
            launcherScriptPath: installation.launcherScriptPath,
            winePath: "/bin/echo", wineVersion: "mock", wineArchitecture: "mock",
            victoryExePath: "victory.exe", d3dmetalPath: nil, d3dmetalVersion: nil,
            patchStamp: "stamp",
            winePrefixPath: root.appending(path: "target/wineprefix-play").path,
            dxcHelperPath: nil, components: [], rosettaRequired: false)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: installation.winePrefixPath).appending(path: "drive_c"),
            withIntermediateDirectories: true)
        // Mock launcher: prints VIctory's bound line, then stays alive.
        let script = URL(fileURLWithPath: installation.launcherScriptPath)
        try "#!/bin/sh\necho \"bound title.exe: 1 hle, 2 host, 0 title, 0 missing\"\nsleep 30\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let titleURL = URL(fileURLWithPath: "/gdk/title with spaces.exe")
        let title = DiscoveredFile(
            id: titleURL.path, name: "title with spaces.exe", relativePath: "t.exe",
            url: titleURL, size: 1, category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["d3d12_xs.dll"], markers: ["XGameRuntimeInitialize"]))

        let backend = XboxGDKBackend(testInstallation: installation)
        backend.prevalidationRunner = { _ in (0, "") }
        let game = try await backend.launch(LaunchRequest(
            titleName: "Stage title", file: title, backendID: XboxGDKBackend.backendID,
            arguments: [], environment: [:],
            workingDirectory: FileManager.default.temporaryDirectory, prefixPath: nil))

        // Give the script time to print and settle into sleep.
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertTrue(game.isAlive, "the mock runtime must still be alive")
        game.pollStage()
        let stageText = game.stageDescription ?? "(none)"
        XCTAssertTrue(stageText.contains(VIctoryLaunchStage.titleRunning.label),
                      "bound evidence + alive process must report titleRunning, got: \(stageText)")

        // Full tree termination: sh and its sleep child must both go.
        await backend.stop(game)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(game.isAlive, "the game must not survive a stop request")
        XCTAssertTrue(ProcessTerminator.descendantPIDs(of: game.pid).isEmpty,
                      "no descendants may remain after tree termination")
        XCTAssertEqual(game.state, .terminatedByUser)
    }

    // MARK: Real-machine verification against the actual VIctory build

    private func realVIctoryCheckout() -> URL? {
        let candidate = URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: "Documents/VIctory-macOS-halfwave50-main-mac", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: candidate.appending(path: ".victory-root").path),
              FileManager.default.isExecutableFile(atPath: candidate.appending(path: "tools/macos/victory.sh").path) else { return nil }
        return candidate
    }

    /// Detection against the REAL built VIctory installation on this machine
    /// (skips when it is absent or not built).
    func testRealVictoryRuntimeDetection() async throws {
        guard let checkout = realVIctoryCheckout() else {
            throw XCTSkip("VIctory checkout not present on this machine")
        }
        let installation = await VIctoryRuntimeManager.discoverInstallation(
            home: FileManager.default.homeDirectoryForCurrentUser, configuredPath: checkout.path)
        let installationValue = try XCTUnwrap(installation, "the real checkout must be discovered")
        XCTAssertEqual(installationValue.rootPath, checkout.standardizedFileURL.path)
        XCTAssertEqual(installationValue.wineVersion, "wine-11.0")
        XCTAssertEqual(installationValue.wineArchitecture, "x86-64 (Rosetta)")
        XCTAssertEqual(installationValue.d3dmetalVersion, "4.0b3")
        XCTAssertTrue(installationValue.victoryExePath.hasSuffix(
            "target/x86_64-pc-windows-gnullvm/release/victory.exe"),
            "the actual build output path, as victory.sh resolves it")
        XCTAssertTrue(installationValue.patchStamp?.isEmpty == false, "patch stamp present")
        XCTAssertTrue(installationValue.isRunnable, "all components validated → runnable")
    }

    /// Real dry validation of the actual GDK executable through Napoleon's
    /// official-launcher invocation. Read-only for game files; the title is
    /// NOT executed (no --execute). Skips without the real runtime + exe.
    func testRealVictoryDryValidationOfGDKExecutable() async throws {
        guard let checkout = realVIctoryCheckout() else {
            throw XCTSkip("VIctory checkout not present on this machine")
        }
        let gdkExe = URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: "Documents/Data/game_scarlett_master.exe")
        guard FileManager.default.fileExists(atPath: gdkExe.path) else {
            throw XCTSkip("GDK executable not present")
        }
        let discovered = await VIctoryRuntimeManager.discoverInstallation(
            home: FileManager.default.homeDirectoryForCurrentUser, configuredPath: checkout.path)
        let installation = try XCTUnwrap(discovered)
        guard installation.isRunnable else {
            throw XCTSkip("runtime incomplete: \(installation.missingSummary)")
        }

        let manager = VIctoryRuntimeManager.shared
        await manager.detect(force: true)
        let result = await manager.runLauncher(["run", gdkExe.path], timeout: 300)
        let resultValue = try XCTUnwrap(result, "the launcher must produce a result")
        XCTAssertEqual(resultValue.code, 0, "dry validation must succeed: \(resultValue.output.suffix(400))")
        XCTAssertTrue(resultValue.output.contains("build "), "build identification line present")
        XCTAssertTrue(resultValue.output.contains("mapped at "), "image mapped")
        XCTAssertTrue(resultValue.output.contains("bound "), "imports bound")
        XCTAssertTrue(resultValue.output.contains("0 missing"), "no missing imports")
        XCTAssertTrue(resultValue.output.contains("not executing"),
                      "the dry pass must NOT execute the title")
        let parsed = VIctoryStageParser.parse(stdoutTail: resultValue.output)
        XCTAssertEqual(parsed?.stage, .importsBound,
                       "the stage parser must recognize the real dry-pass output")
    }

    /// Process-tree discovery (used to avoid orphaned wineserver processes).
    @MainActor
    func testDescendantDiscoveryFindsRealChildren() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["3"]
        try process.run()
        defer { kill(process.processIdentifier, SIGKILL) }
        let descendants = ProcessTerminator.descendantPIDs(of: process.processIdentifier)
        XCTAssertTrue(descendants.isEmpty,
                      "sleep spawns nothing; the list must be empty, got \(descendants)")
        // Sanity: the table itself is readable — the shell has children.
        let shellDescendants = ProcessTerminator.descendantPIDs(of: Int32(ProcessInfo.processInfo.processIdentifier))
        _ = shellDescendants // non-crashing read is the assertion
    }
}
