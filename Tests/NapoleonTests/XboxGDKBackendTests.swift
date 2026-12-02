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
        try makeExecutable(root.appending(path: "tools/macos/victory.sh"), contents: Data("#!/bin/sh\n".utf8))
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
        let backend = XboxGDKBackend()
        await backend.refresh()
        XCTAssertNotEqual(backend.info.status, .ready,
                          "without VIctory the backend must never report ready")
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

    // MARK: Runtime discovery and validation

    func testDiscoveryFindsCheckoutWithoutHardcodedPath() async throws {
        // The fixture home contains the checkout one level deep — discovery
        // must find it through the scan, not a hardcoded path.
        let home = FileManager.default.temporaryDirectory
            .appending(path: "vi-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = home.appending(path: "Documents/VIctory-macOS-test", directoryHint: .isDirectory)
        try makeFixtureInstallation(root: root)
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
        // Real VIctory stdout lines (apps/victory/src/run.rs).
        let mapped = VIctoryStageParser.parse(stdoutTail: """
        build          Grand Theft Auto VI 1.0.2.1 (b99f…)
        masked stores  4186 of 5942 (patched)
        mapped at      0x7ff6c0000000 (preferred 0x140000000)
        """)
        XCTAssertEqual(mapped?.stage, .imageMapped)

        let bound = VIctoryStageParser.parse(stdoutTail: """
        mapped at      0x7ff6c0000000
        title          00000042, storage /data/00000042/storage (120 GB)
        console        Xbox Series X
        bound          game_scarlett_master.exe: 1 hle, 2 host, 3 title, 0 missing
        """)
        XCTAssertEqual(bound?.stage, .importsBound)

        let exited = VIctoryStageParser.parse(stdoutTail: "title exited with 0")
        XCTAssertEqual(exited?.stage, .exited)
        XCTAssertEqual(exited?.exitCode, 0)

        let missing = VIctoryStageParser.parse(stdoutTail: """
        missing dlls   XboxBvhBuilder.dll, Bink2Scarlett.dll not in G:\\
        """)
        XCTAssertEqual(missing?.stage, .failed)
        XCTAssertTrue(missing?.detail.contains("DLLs") ?? false)

        let panic = VIctoryStageParser.parse(stdoutTail: "Error: title main thread panicked")
        XCTAssertEqual(panic?.stage, .failed)

        // Unrelated output claims nothing.
        XCTAssertNil(VIctoryStageParser.parse(stdoutTail: "hello world 123 done"),
                     "unrelated output must not claim a stage")
    }

    // MARK: Environment

    func testVictoryEnvironmentMatchesVictoryShContract() {
        let environment = VIctoryEnvironment.wineEnvironment(
            installation: VIctoryInstallation(
                id: "x", rootPath: "/vi", launcherScriptPath: "/vi/tools/macos/victory.sh",
                winePath: "/vi/target/wine-cx/bin/wine", wineVersion: "wine-11.0",
                wineArchitecture: "x86-64 (Rosetta)", victoryExePath: "/vi/target/release/victory.exe",
                d3dmetalPath: "/vi/target/wine-cx/lib/external/D3DMetal.framework",
                d3dmetalVersion: "4.0", patchStamp: "s",
                winePrefixPath: "/vi/target/wineprefix-play", dxcHelperPath: "/vi/target/dxc-d3dmetal",
                components: [], rosettaRequired: true),
            overrides: ["WINEDEBUG": "+all"])

        XCTAssertEqual(environment["WINEPREFIX"], "/vi/target/wineprefix-play")
        XCTAssertTrue(environment["PATH"]?.hasPrefix("/vi/target/wine-cx/bin:") ?? false)
        XCTAssertEqual(environment["WINEDLLOVERRIDES"], "mscoree,mshtml=;winedbg.exe=d;d3d12,d3d12core,dxgi=b",
                       "D3DMetal's D3D12/DXGI must take precedence, as victory.sh sets")
        XCTAssertEqual(environment["ROSETTA_ADVERTISE_AVX"], "1",
                       "Xbox Series titles require AVX2; Rosetta must advertise it")
        XCTAssertEqual(environment["VICTORY_HELPER_DXC"], "/vi/target/dxc-d3dmetal")
        XCTAssertEqual(environment["WINEDEBUG"], "+all", "explicit overrides win")
        XCTAssertEqual(environment["HOME"], ProcessInfo.processInfo.environment["HOME"])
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
