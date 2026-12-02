import XCTest
@testable import NapoleonCore

// MARK: - PE / Mach-O analysis

final class PEAnalyzerTests: XCTestCase {

    func testParseMinimalPE64Header() {
        let data = Self.makePE64Data(subsystem: 2, importRVA: 0, importSize: 0, sections: [])
        let header = PEAnalyzer.parsePE(data)
        XCTAssertNotNil(header, "A minimal PE64 image should parse")
        XCTAssertEqual(header?.machine, 0x8664)
        XCTAssertEqual(header?.magic, 0x20B)
        XCTAssertEqual(header?.subsystem, 2)
    }

    func testRejectsNonPEData() {
        XCTAssertNil(PEAnalyzer.parsePE(Data([0x00, 0x01, 0x02, 0x03])))
        let mzGarbage = Data([0x4D, 0x5A] + Array(repeating: 0, count: 100))
        XCTAssertNil(PEAnalyzer.parsePE(mzGarbage))
    }

    func testMachineFormatMapping() {
        XCTAssertEqual(PEAnalyzer.format(forMachine: 0x8664), .peX64)
        XCTAssertEqual(PEAnalyzer.format(forMachine: 0x014C), .peX86)
        XCTAssertEqual(PEAnalyzer.format(forMachine: 0xAA64), .peArm64)
        XCTAssertEqual(PEAnalyzer.format(forMachine: 0x9999), .unknown)
    }

    func testDetectsMachOArm64() {
        let data = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        XCTAssertEqual(PEAnalyzer.machOFormat(data), .machOArm64)
    }

    func testDetectsMachOX86_64() {
        let data = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01])
        XCTAssertEqual(PEAnalyzer.machOFormat(data), .machOX86_64)
    }

    func testDetectsUniversalBinary() {
        let data = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(PEAnalyzer.machOFormat(data), .machOUniversal)
    }

    func testRandomBytesAreNotMachO() {
        XCTAssertNil(PEAnalyzer.machOFormat(Data(repeating: 0xAB, count: 16)))
    }

    func testConsoleMarkerListIncludesXboxIndicators() {
        XCTAssertTrue(PEAnalyzer.consoleMarkers.contains("d3d12_xs.dll"))
        XCTAssertTrue(PEAnalyzer.consoleMarkers.contains("D3D12XboxCreateDevice"))
        XCTAssertTrue(PEAnalyzer.consoleMarkers.contains("XGameRuntimeInitialize"))
    }

    // MARK: Fixture builder (minimal valid PE32+ image in memory)

    static func makePE64Data(subsystem: UInt16, importRVA: UInt32, importSize: UInt32,
                             sections: [PEHeaderInfo.Section]) -> Data {
        var data = Data(repeating: 0, count: 0x400)
        data[0] = 0x4D; data[1] = 0x5A // "MZ"
        withUnsafeBytes(of: UInt32(0x80).littleEndian) { for (i, b) in $0.enumerated() { data[0x3C + i] = b } }
        data[0x80] = 0x50; data[0x81] = 0x45; data[0x82] = 0x00; data[0x83] = 0x00
        withUnsafeBytes(of: UInt16(0x8664).littleEndian) { for (i, b) in $0.enumerated() { data[0x84 + i] = b } }
        withUnsafeBytes(of: UInt16(1).littleEndian) { for (i, b) in $0.enumerated() { data[0x86 + i] = b } }
        withUnsafeBytes(of: UInt16(240).littleEndian) { for (i, b) in $0.enumerated() { data[0x94 + i] = b } }
        withUnsafeBytes(of: UInt16(0x20B).littleEndian) { for (i, b) in $0.enumerated() { data[0x98 + i] = b } }
        withUnsafeBytes(of: subsystem.littleEndian) { for (i, b) in $0.enumerated() { data[0x98 + 68 + i] = b } }
        withUnsafeBytes(of: importRVA.littleEndian) { for (i, b) in $0.enumerated() { data[0x110 + i] = b } }
        withUnsafeBytes(of: importSize.littleEndian) { for (i, b) in $0.enumerated() { data[0x114 + i] = b } }
        var offset = 0x188
        for section in sections {
            withUnsafeBytes(of: section.virtualSize.littleEndian) { for (i, b) in $0.enumerated() { data[offset + 8 + i] = b } }
            withUnsafeBytes(of: section.virtualAddress.littleEndian) { for (i, b) in $0.enumerated() { data[offset + 12 + i] = b } }
            withUnsafeBytes(of: section.rawSize.littleEndian) { for (i, b) in $0.enumerated() { data[offset + 16 + i] = b } }
            withUnsafeBytes(of: section.rawPointer.littleEndian) { for (i, b) in $0.enumerated() { data[offset + 20 + i] = b } }
            offset += 40
        }
        return data
    }
}

// MARK: - Compatibility classification

final class CompatibilityServiceTests: XCTestCase {

    private func makeFile(format: ExecutableFormat, analysis: PEAnalysis) -> DiscoveredFile {
        DiscoveredFile(
            id: "/test/\(format.rawValue)",
            name: "test.bin",
            relativePath: "test.bin",
            url: URL(fileURLWithPath: "/test/test.bin"),
            size: 1024,
            category: .executable,
            format: format,
            peAnalysis: analysis)
    }

    func testNativeARM64IsSupported() {
        let file = makeFile(format: .machOArm64, analysis: PEAnalysis(format: .machOArm64, subsystem: nil, imports: [], markers: []))
        let verdict = CompatibilityService.verdict(for: file)
        XCTAssertEqual(verdict.status, .supportedNative)
        XCTAssertEqual(verdict.candidateBackendIDs, [NativeMacBackend.backendID])
    }

    func testIntelRequiresRosetta() {
        let file = makeFile(format: .machOX86_64, analysis: PEAnalysis(format: .machOX86_64, subsystem: nil, imports: [], markers: []))
        let verdict = CompatibilityService.verdict(for: file)
        XCTAssertEqual(verdict.status, .rosettaRequired)
    }

    @MainActor
    func testXboxConsolePEIsRefused() {
        let analysis = PEAnalysis(
            format: .peX64,
            subsystem: 2,
            imports: ["d3d12_xs.dll", "libHttpClient.GDK.dll", "KERNEL32.dll"],
            markers: ["XGameRuntimeInitialize"])
        let file = makeFile(format: .peX64, analysis: analysis)
        let verdict = CompatibilityService.verdict(for: file)
        XCTAssertEqual(verdict.status, .windowsGDKConsole)
        XCTAssertTrue(verdict.headline.contains("Xbox"))
        XCTAssertTrue(verdict.details.contains { $0.contains("console") })
        // The only candidate is the experimental VIctory backend — never the
        // ordinary Wine/GPTK backends. Launchability still requires a ready,
        // fully validated VIctory runtime (isLaunchable checks .ready).
        XCTAssertEqual(verdict.candidateBackendIDs, [XboxGDKBackend.backendID])
        XCTAssertFalse(CompatibilityService.isLaunchable(verdict, backends: []))
    }

    func testPlainWindowsPEClassifiesAsPCGame() {
        let analysis = PEAnalysis(format: .peX64, subsystem: 2, imports: ["KERNEL32.dll", "USER32.dll", "d3d11.dll"], markers: [])
        let file = makeFile(format: .peX64, analysis: analysis)
        let verdict = CompatibilityService.verdict(for: file)
        XCTAssertEqual(verdict.status, .windowsPCGame)
        // Wine and GPTK are the legitimate candidate backends.
        XCTAssertTrue(verdict.candidateBackendIDs.contains(WineBackend.backendID))
        XCTAssertTrue(verdict.candidateBackendIDs.contains(GamePortingToolkitBackend.backendID))
        XCTAssertFalse(verdict.candidateBackendIDs.contains(NativeMacBackend.backendID))
    }

    func testXVDisDataOnly() {
        let file = DiscoveredFile(
            id: "/x/game.xvd", name: "game.xvd", relativePath: "game.xvd",
            url: URL(fileURLWithPath: "/x/game.xvd"), size: 1000,
            category: .consoleImage, format: .xboxXVD, peAnalysis: .none)
        let verdict = CompatibilityService.verdict(for: file)
        XCTAssertEqual(verdict.status, .dataOnly)
        XCTAssertTrue(verdict.candidateBackendIDs.isEmpty)
    }

    func testTitleVerdictPrefersNativeSupport() {
        let native = makeFile(format: .machOArm64, analysis: PEAnalysis(format: .machOArm64, subsystem: nil, imports: [], markers: []))
        let console = makeFile(format: .peX64, analysis: PEAnalysis(format: .peX64, subsystem: 2, imports: ["d3d12_xs.dll"], markers: []))
        let verdict = CompatibilityService.verdict(forExecutables: [console, native])
        XCTAssertEqual(verdict.status, .supportedNative)
    }

    func testEmptyExecutableListIsDataOnly() {
        let verdict = CompatibilityService.verdict(forExecutables: [])
        XCTAssertEqual(verdict.status, .dataOnly)
    }

    @MainActor
    func testLaunchabilityRequiresReadyBackend() {
        // A windowsPCGame verdict is launchable only when a Wine-family backend
        // is actually ready — never by assumption.
        let analysis = PEAnalysis(format: .peX64, subsystem: 2, imports: ["KERNEL32.dll"], markers: [])
        let file = makeFile(format: .peX64, analysis: analysis)
        let verdict = CompatibilityService.verdict(for: file)

        let unavailable = WineBackend()
        XCTAssertEqual(unavailable.info.status, .unavailable)
        XCTAssertFalse(CompatibilityService.isLaunchable(verdict, backends: [unavailable]))
    }
}

// MARK: - Scanner

final class GameScannerTests: XCTestCase {

    func testScannerClassifiesDirectory() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-test-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Mach-O ARM64 fake binary (valid magic only).
        let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]) + Data(repeating: 0, count: 64)
        try machO.write(to: root.appendingPathComponent("native_game"))

        // Xbox GDK PE fake (parseable header + console marker string).
        let pe = PEAnalyzerTests.makePE64Data(subsystem: 2, importRVA: 0, importSize: 0, sections: [])
            + Data("d3d12_xs.dll\0XGameRuntimeInitialize\0".utf8)
        try pe.write(to: root.appendingPathComponent("console_game.exe"))

        // Regular asset.
        try Data(repeating: 0x11, count: 128).write(to: root.appendingPathComponent("textures.rpf"))

        let scanner = GameScanner()
        let report = await scanner.scan(root: root)
        XCTAssertTrue(report.rootValid)
        XCTAssertEqual(report.titles.count, 1)
        let title = try XCTUnwrap(report.titles.first)
        XCTAssertEqual(title.executables.count, 2)

        let nativeExec = title.executables.first { $0.format == .machOArm64 }
        XCTAssertNotNil(nativeExec, "extension-less Mach-O must be recognized as executable")

        let peExec = title.executables.first { $0.format == .peX64 }
        XCTAssertNotNil(peExec)
        XCTAssertTrue(peExec?.peAnalysis.markers.contains("d3d12_xs.dll") == true,
                      "console marker must be found in the PE body")
        XCTAssertEqual(title.verdict.status, .supportedNative, "native support must win for the mixed title")
        XCTAssertEqual(report.categoryCounts[.archive], 1, ".rpf must be classified as archive")
    }

    func testScannerDiscoversAppBundle() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-bundle-\(UUID().uuidString)")
        let fm = FileManager.default
        let bundle = root.appendingPathComponent("Probe.app")
        try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Real minimal Info.plist + ARM64 binary with valid magic.
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>probe</string></dict></plist>
        """
        try plist.data(using: .utf8)!.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]) + Data(repeating: 0, count: 64)
        try machO.write(to: bundle.appendingPathComponent("Contents/MacOS/probe"))

        let scanner = GameScanner()
        let report = await scanner.scan(root: root)
        XCTAssertEqual(report.titles.count, 1, "one title expected from a bundle")
        let title = try XCTUnwrap(report.titles.first)
        XCTAssertEqual(title.executables.first?.format, .machOArm64, "bundle inner binary architecture must be detected")
    }

    func testScannerReportsInvalidRoot() async {
        let scanner = GameScanner()
        let report = await scanner.scan(root: URL(fileURLWithPath: "/nonexistent-napoleon-\(UUID().uuidString)"))
        XCTAssertFalse(report.rootValid)
        XCTAssertFalse(report.errors.isEmpty)
    }
}

// MARK: - Native execution (real process launches)

@MainActor
final class NativeExecutionTests: XCTestCase {

    private func makeRequest(executable: URL, arguments: [String] = []) -> LaunchRequest {
        let analysis = PEAnalyzer.analyzeFile(at: executable)
        let file = DiscoveredFile(
            id: executable.path,
            name: executable.lastPathComponent,
            relativePath: executable.lastPathComponent,
            url: executable,
            size: 0,
            category: .executable,
            format: analysis.format,
            peAnalysis: analysis)
        return LaunchRequest(
            titleName: executable.lastPathComponent,
            file: file,
            backendID: NativeMacBackend.backendID,
            arguments: arguments,
            environment: [:],
            workingDirectory: executable.deletingLastPathComponent(),
            prefixPath: nil)
    }

    func testNativeLaunchAndExitCollection() async throws {
        // /bin/echo is a harmless, legally distributable system executable.
        let echoURL = URL(fileURLWithPath: "/bin/echo")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: echoURL.path),
                          "/bin/echo not available on this machine")

        let backend = NativeMacBackend()
        let request = makeRequest(executable: echoURL, arguments: ["napoleon-test-ok"])
        let game = try await backend.launch(request)

        // Process creation must be verified, not assumed.
        XCTAssertGreaterThan(game.pid, 0)
        XCTAssertEqual(game.state, .running)

        // Wait (bounded) for exit, polling the handle each tick.
        for _ in 0..<100 where game.isAlive {
            game.pollExit()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        game.pollExit()
        XCTAssertFalse(game.isAlive, "echo must have exited")
        XCTAssertEqual(game.exitCode, 0)
        XCTAssertEqual(game.state, .exitedNormally)
        XCTAssertTrue(game.logTail().contains("napoleon-test-ok"),
                      "captured stdout must contain echo's argument")
    }

    func testNativeLaunchMissingExecutableFails() async {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-missing-\(UUID().uuidString)")
        let backend = NativeMacBackend()
        do {
            _ = try await backend.launch(makeRequest(executable: missing))
            XCTFail("Launching a missing executable must throw")
        } catch {
            // Expected: honest failure, no fake success.
        }
    }

    func testNativeStopTerminatesProcess() async throws {
        // /bin/sleep is a harmless system executable.
        let sleepURL = URL(fileURLWithPath: "/bin/sleep")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sleepURL.path),
                          "/bin/sleep not available on this machine")

        let backend = NativeMacBackend()
        let game = try await backend.launch(makeRequest(executable: sleepURL, arguments: ["30"]))
        XCTAssertGreaterThan(game.pid, 0)
        XCTAssertTrue(game.isAlive)

        await backend.stop(game)
        for _ in 0..<60 where game.isAlive {
            game.pollExit()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        game.pollExit()
        XCTAssertFalse(game.isAlive, "the process Napoleon created must be stopped")
        XCTAssertEqual(game.state, .terminatedByUser)
    }

    func testProcessMonitorSamplesRealMetrics() async throws {
        let sleepURL = URL(fileURLWithPath: "/bin/sleep")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sleepURL.path),
                          "/bin/sleep not available on this machine")

        let backend = NativeMacBackend()
        let game = try await backend.launch(makeRequest(executable: sleepURL, arguments: ["2"]))

        // First sample (baseline), then a second sample after an interval.
        _ = await ProcessMonitor.shared.sample(pid: game.pid)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let stats = await ProcessMonitor.shared.sample(pid: game.pid)
        XCTAssertNotNil(stats, "a live process we own must be samplable")
        XCTAssertGreaterThan(stats?.cpuSeconds ?? -1, 0)
        XCTAssertGreaterThan(stats?.memoryBytes ?? 0, 0)

        await backend.stop(game)
        await ProcessMonitor.shared.forget(pid: game.pid)
    }
}

// MARK: - Execution manager

@MainActor
final class ExecutionManagerTests: XCTestCase {

    func testDuplicateLaunchPrevention() async throws {
        let sleepURL = URL(fileURLWithPath: "/bin/sleep")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sleepURL.path),
                          "/bin/sleep not available on this machine")

        let historyDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-execution-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: historyDir) }
        let manager = ExecutionManager(historyDirectory: historyDir)
        let analysis = PEAnalyzer.analyzeFile(at: sleepURL)
        let file = DiscoveredFile(
            id: sleepURL.path, name: "sleep", relativePath: "sleep",
            url: sleepURL, size: 0, category: .executable,
            format: analysis.format, peAnalysis: analysis)
        let request = LaunchRequest(
            titleName: "Duplicate test", file: file,
            backendID: NativeMacBackend.backendID,
            arguments: ["1"], environment: [:],
            workingDirectory: sleepURL.deletingLastPathComponent(), prefixPath: nil)

        let first = try await manager.launch(request)

        do {
            _ = try await manager.launch(request)
            XCTFail("Duplicate launch must be refused")
        } catch let error as LaunchError {
            guard case .alreadyRunning = error else {
                XCTFail("Expected alreadyRunning, got \(error)")
                await manager.stop(first)
                await manager.shutdownMonitor()
                return
            }
        }

        // Clean shutdown so no task outlives the test scope.
        await manager.stop(first)
        await manager.refreshRunning()
        XCTAssertTrue(manager.running.isEmpty)
        await manager.shutdownMonitor()

        // The outcome must land on the same record that was persisted at
        // launch. A mismatched session ID silently left rows "Running".
        let persisted = await LaunchHistoryStore(directory: historyDir).all()
        XCTAssertEqual(persisted.first?.id, first.id)
        XCTAssertEqual(persisted.first?.state, RunningGameState.terminatedByUser.rawValue)
    }

    func testLaunchRefusesIncompatibleFile() async {
        // A fake file whose analysis says "unknown" — no backend can launch it.
        let fake = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("napoleon-garbage-\(UUID().uuidString)")
        try? Data(repeating: 0xAB, count: 64).write(to: fake)
        defer { try? FileManager.default.removeItem(at: fake) }

        let file = DiscoveredFile(
            id: fake.path, name: "garbage", relativePath: "garbage",
            url: fake, size: 64, category: .executable,
            format: .unknown, peAnalysis: .none)
        let request = LaunchRequest(
            titleName: "Garbage", file: file,
            backendID: NativeMacBackend.backendID,
            arguments: [], environment: [:],
            workingDirectory: fake.deletingLastPathComponent(), prefixPath: nil)

        let manager = ExecutionManager()
        do {
            _ = try await manager.launch(request)
            XCTFail("Unsupported formats must be refused")
        } catch {
            // Expected — honest refusal.
        }
    }

    func testBackendSelectionHonorsFormat() {
        let manager = ExecutionManager()
        let native = DiscoveredFile(
            id: "/n", name: "n", relativePath: "n",
            url: URL(fileURLWithPath: "/bin/echo"), size: 0,
            category: .executable, format: .machOArm64, peAnalysis: .none)
        let available = manager.availableBackends(for: native)
        XCTAssertEqual(available.first?.info.id, NativeMacBackend.backendID,
                       "native binaries must map to the native backend")
    }
}

// MARK: - Wine / runtime detection (honest, environment-dependent)

final class WineRuntimeTests: XCTestCase {

    func testWineDetectionCompletes() async {
        // The result is environment-dependent: we assert the detection *runs*
        // and reports coherently — NOT that Wine is installed.
        await RuntimeManager.shared.detectAll()
        let wines = await RuntimeManager.shared.wines
        for wine in wines {
            XCTAssertFalse(wine.binaryPath.isEmpty)
            // Every reported installation was found on disk.
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: wine.binaryPath),
                          "reported wine binary must exist on disk")
        }
    }

    @MainActor
    func testWineBackendRefusesConsoleExecutables() {
        let consoleFile = DiscoveredFile(
            id: "/gdk/game.exe", name: "game_scarlett_master.exe", relativePath: "game.exe",
            url: URL(fileURLWithPath: "/gdk/game.exe"), size: 120_000_000,
            category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["d3d12_xs.dll", "libHttpClient.GDK.dll"],
                                   markers: ["XGameRuntimeInitialize"]))
        let backend = WineBackend()
        XCTAssertFalse(backend.canLaunch(consoleFile),
                       "Wine backend must refuse Xbox GDK console executables even if Wine is installed")
    }

    @MainActor
    func testWineBackendUnavailableWithoutWine() {
        let backend = WineBackend()
        // Without an installed/validated runtime the backend must not claim ready.
        XCTAssertNotEqual(backend.info.status, .ready)
        XCTAssertFalse(backend.canLaunch(DiscoveredFile(
            id: "/p/game.exe", name: "game.exe", relativePath: "game.exe",
            url: URL(fileURLWithPath: "/p/game.exe"), size: 1000,
            category: .executable, format: .peX64,
            peAnalysis: PEAnalysis(format: .peX64, subsystem: 2,
                                   imports: ["KERNEL32.dll"], markers: []))))
    }

    func testPrefixManagerRefusesOutsideRoot() async {
        let manager = WinePrefixManager.shared
        let outside = URL(fileURLWithPath: "/tmp/napoleon-outside-prefix-\(UUID().uuidString)")
        do {
            try await manager.deletePrefix(at: outside, confirmed: true)
            XCTFail("Deleting a prefix outside the managed root must throw")
        } catch {
            // Expected.
        }
        if let wine = await RuntimeManager.shared.preferredWine() {
            // Only test creation refusal path if a wine exists (creation itself
            // would take minutes; we only verify the guard).
            do {
                try await manager.createPrefix(at: outside, using: URL(fileURLWithPath: wine.binaryPath))
                XCTFail("Creating a prefix outside the managed root must throw")
            } catch {
                // Expected.
            }
        }
    }

    func testPrefixValidationAndListing() async {
        let manager = WinePrefixManager.shared
        let root = manager.prefixRoot
        // A directory without drive_c is not a valid prefix.
        let invalidPrefix = root.appendingPathComponent("does-not-exist-\(UUID().uuidString)")
        let valid = await manager.isValidPrefix(invalidPrefix)
        XCTAssertFalse(valid)
        // Listing must not crash on a missing root.
        _ = await manager.listPrefixes()
    }
}

// MARK: - Launch history

final class LaunchHistoryTests: XCTestCase {

    func testRecordRoundTrip() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LaunchHistoryStore(directory: dir)
        let record = LaunchRecord(
            date: Date(),
            gameName: "Test Game",
            executablePath: "/test/game",
            backendID: NativeMacBackend.backendID,
            backendName: "Native macOS",
            runtimeDescription: "macOS native",
            arguments: ["--test"],
            workingDirectory: "/test",
            pid: 1234,
            launchDuration: 3.2,
            exitCode: nil,
            terminationReason: nil,
            errorText: nil,
            state: RunningGameState.running.rawValue)
        await store.add(record)

        let all = await store.all()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.gameName, "Test Game")
        XCTAssertEqual(all.first?.pid, 1234)

        await store.finish(sessionID: record.id, exitCode: 0,
                           terminationReason: "Exited normally",
                           state: RunningGameState.exitedNormally.rawValue,
                           duration: 42.0)
        let updated = await store.all()
        XCTAssertEqual(updated.first?.exitCode, 0)
        XCTAssertEqual(updated.first?.state, RunningGameState.exitedNormally.rawValue)
        XCTAssertEqual(updated.first?.launchDuration ?? 0, 42.0, accuracy: 0.1)

        // Persistence across instances.
        let reloaded = LaunchHistoryStore(directory: dir)
        let persisted = await reloaded.all()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.exitCode, 0)
    }

    func testInterruptedLaunchesAreReconciled() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LaunchHistoryStore(directory: dir)
        let stale = LaunchRecord(
            date: Date(), gameName: "Stale", executablePath: "/stale",
            backendID: NativeMacBackend.backendID, backendName: "Native macOS",
            runtimeDescription: "macOS native", arguments: [], workingDirectory: "/stale",
            pid: Int32.max, launchDuration: 1, exitCode: nil, terminationReason: nil,
            errorText: nil, state: RunningGameState.running.rawValue)
        let finished = LaunchRecord(
            date: Date(), gameName: "Finished", executablePath: "/done",
            backendID: NativeMacBackend.backendID, backendName: "Native macOS",
            runtimeDescription: "macOS native", arguments: [], workingDirectory: "/done",
            pid: 2, launchDuration: 1, exitCode: 0, terminationReason: "Exited",
            errorText: nil, state: RunningGameState.exitedNormally.rawValue)
        await store.add(stale)
        await store.add(finished)

        await store.reconcileInterruptedLaunches()
        let records = await store.all()
        let reconciled = records.first { $0.gameName == "Stale" }
        XCTAssertEqual(reconciled?.state, RunningGameState.interrupted.rawValue)
        XCTAssertNotNil(reconciled?.terminationReason)
        XCTAssertEqual(records.first { $0.gameName == "Finished" }?.state,
                       RunningGameState.exitedNormally.rawValue)

        // The repair must be persisted, not just held in memory.
        let reloaded = LaunchHistoryStore(directory: dir)
        let persisted = await reloaded.all()
        XCTAssertEqual(persisted.first { $0.gameName == "Stale" }?.state,
                       RunningGameState.interrupted.rawValue)
    }

    func testExportTextProducesReport() async {
        let store = LaunchHistoryStore(directory: URL(fileURLWithPath: NSTemporaryDirectory()))
        await store.add(LaunchRecord(
            date: Date(), gameName: "Export test", executablePath: "/x",
            backendID: NativeMacBackend.backendID, backendName: "Native macOS",
            runtimeDescription: "macOS native", arguments: [], workingDirectory: "/x",
            pid: 1, launchDuration: 1, exitCode: 0, terminationReason: "Exited",
            errorText: nil, state: RunningGameState.exitedNormally.rawValue))
        let text = await store.exportText()
        XCTAssertTrue(text.contains("Export test"))
        XCTAssertTrue(text.contains("Native macOS"))
    }
}
