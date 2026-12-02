import XCTest
import Foundation
@testable import NapoleonCore

/// Tests for Whisky runtime detection, the centralized Wine environment
/// builder, Rosetta handling, and prefix initialization guards.
/// Real-machine integration tests skip when no Whisky runtime exists.
final class WhiskyRuntimeTests: XCTestCase {

    private let x86_64Header = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01,
                                     0x03, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00])
    private var hooks: [String] = []

    override func tearDown() {
        RuntimeManager.versionQueryHook = nil
        WinePrefixManager.bootRunnerHook = nil
        super.tearDown()
    }

    /// Builds a fake Whisky-like runtime tree under a temp home:
    /// <home>/Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine
    /// with bin/, lib/, share/, bin/wine64 and bin/wineserver.
    private func makeFakeRuntime(home: URL, withWineserver: Bool = true) throws -> URL {
        let runtime = home.appending(path: "Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runtime.appending(path: "bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runtime.appending(path: "lib"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runtime.appending(path: "share"), withIntermediateDirectories: true)
        let wine64 = runtime.appending(path: "bin/wine64")
        try x86_64Header.write(to: wine64)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine64.path)
        if withWineserver {
            let server = runtime.appending(path: "bin/wineserver")
            try x86_64Header.write(to: server)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        }
        return runtime
    }

    // MARK: Candidate discovery

    func testWhiskyRuntimeCandidateUsesApplicationSupport() throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let candidates = RuntimeManager.wineCandidates(home: home, customPath: nil)
        let expected = home.appending(path: "Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine/bin/wine64").path
        let match = candidates.first { $0.path == expected }
        XCTAssertNotNil(match, "Whisky runtime under Application Support must be a candidate")
        XCTAssertEqual(match?.kind, .whiskyRuntime)
        // No real files exist in the temp home → candidates are still listed
        // (existence filtering happens in detection, not candidate building).
    }

    func testCustomPathTakesPrecedence() throws {
        let candidates = RuntimeManager.wineCandidates(
            home: URL(fileURLWithPath: "/Users/test"),
            customPath: "/opt/my-wine/bin/wine")
        XCTAssertEqual(candidates.first?.kind, .custom)
        XCTAssertEqual(candidates.first?.path, "/opt/my-wine/bin/wine")
    }

    // MARK: Runtime layout detection

    func testRuntimeLayoutDetectedForFakeWhiskyTree() throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let runtime = try makeFakeRuntime(home: home)

        let layout = RuntimeManager.detectRuntimeLayout(for: runtime.appending(path: "bin/wine64"))
        XCTAssertNotNil(layout)
        XCTAssertEqual(layout?.rootPath, runtime.path)
        XCTAssertTrue(layout?.isComplete ?? false)

        // A plain binary without a bin/ parent has no runtime layout.
        let orphan = home.appending(path: "lonely-wine")
        try x86_64Header.write(to: orphan)
        XCTAssertNil(RuntimeManager.detectRuntimeLayout(for: orphan))
    }

    func testIncompleteLayoutIsReportedHonest() throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let runtime = try makeFakeRuntime(home: home, withWineserver: false)

        let layout = RuntimeManager.detectRuntimeLayout(for: runtime.appending(path: "bin/wine64"))
        XCTAssertFalse(layout?.isComplete ?? true)
        XCTAssertTrue(layout?.missingDescription.contains("wineserver") ?? false)
    }

    // MARK: Full detection with stubbed validation

    func testWhiskyRuntimeDetectedAndValidatedAtCustomHome() async throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try makeFakeRuntime(home: home)

        RuntimeManager.versionQueryHook = { _ in "wine-7.7" }
        let installations = await RuntimeManager.detectWineInstallations(
            home: home, customPath: nil,
            versionQuery: RuntimeManager.currentVersionQuery)

        guard let whisky = installations.first(where: { $0.kind == .whiskyRuntime }) else {
            return XCTFail("Whisky runtime should be detected in the fake home")
        }
        XCTAssertEqual(whisky.version, "wine-7.7")
        XCTAssertTrue(whisky.validated, "stubbed successful version query must validate")
        XCTAssertTrue(whisky.rosettaRequired, "x86-64 wine on Apple Silicon requires Rosetta")
        XCTAssertTrue(whisky.isRunnable, "validated + Rosetta installed + complete layout = runnable")
        XCTAssertTrue(whisky.validationSummary.contains("Validated"))
    }

    func testDeduplicationOfSameBinary() async throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let runtime = try makeFakeRuntime(home: home)
        // Symlink: wine and wine64 point to the same file → one installation.
        try FileManager.default.createSymbolicLink(
            at: runtime.appending(path: "bin/wine"),
            withDestinationURL: runtime.appending(path: "bin/wine64"))

        RuntimeManager.versionQueryHook = { _ in "wine-7.7" }
        let installations = await RuntimeManager.detectWineInstallations(
            home: home, customPath: nil,
            versionQuery: RuntimeManager.currentVersionQuery)
        XCTAssertEqual(installations.filter { $0.kind == .whiskyRuntime }.count, 1,
                       "wine and wine64 of the same runtime must deduplicate")
    }

    func testFailedVersionQueryProducesDiagnostic() async throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try makeFakeRuntime(home: home)

        RuntimeManager.versionQueryHook = { (_: URL) -> String? in nil }
        let installations = await RuntimeManager.detectWineInstallations(
            home: home, customPath: nil,
            versionQuery: RuntimeManager.currentVersionQuery)

        guard let whisky = installations.first(where: { $0.kind == .whiskyRuntime }) else {
            return XCTFail("runtime binary exists and must still be listed")
        }
        XCTAssertFalse(whisky.validated)
        XCTAssertNotNil(whisky.validationNote, "a failed validation must carry an honest diagnostic")
        XCTAssertFalse(whisky.isRunnable)
        XCTAssertTrue(whisky.validationSummary.contains("Validation failed"))
    }

    // MARK: Environment builder

    func testWineEnvironmentSetsPrefixAndPrependsPath() throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "napoleon-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let runtime = try makeFakeRuntime(home: home)
        let layout = RuntimeManager.detectRuntimeLayout(for: runtime.appending(path: "bin/wine64"))
        let installation = WineInstallation(
            id: "test", name: "Whisky runtime", binaryPath: runtime.appending(path: "bin/wine64").path,
            version: "wine-7.7", architecture: "x86-64 (Rosetta)", kind: .whiskyRuntime,
            validated: true, rosettaRequired: true, runtimeLayout: layout, validationNote: nil)

        let env = RuntimeEnvironment.wineEnvironment(
            installation: installation, prefixPath: "/prefixes/GTA",
            overrides: ["WINEDEBUG": "+all"])

        XCTAssertEqual(env["WINEPREFIX"], "/prefixes/GTA")
        XCTAssertTrue(env["PATH"]?.hasPrefix("\(runtime.path)/bin:") ?? false,
                      "runtime bin dir must be prepended to PATH")
        XCTAssertEqual(env["WINEDEBUG"], "+all", "operation overrides must win")
        // Base environment is inherited, not replaced.
        XCTAssertEqual(env["HOME"], ProcessInfo.processInfo.environment["HOME"])
    }

    func testWineEnvironmentPreservesUserDYLDSettings() {
        // DYLD_LIBRARY_PATH is never overwritten by Napoleon: Wine 7.7 loads
        // its own libraries internally (verified on this machine), and a
        // user-set DYLD value belongs to the user.
        let env = RuntimeEnvironment.wineEnvironment(
            installation: nil, prefixPath: "/p", overrides: ["DYLD_LIBRARY_PATH": "/user/lib"])
        XCTAssertEqual(env["DYLD_LIBRARY_PATH"], "/user/lib")
    }

    func testRosettaRequirementFollowsArchitecture() {
        XCTAssertFalse(RuntimeEnvironment.requiresRosetta(nil))
        let x86 = WineInstallation(
            id: "x", name: "W", binaryPath: "/w", version: nil, architecture: "x86-64 (Rosetta)",
            kind: .whiskyRuntime, validated: true, rosettaRequired: true,
            runtimeLayout: nil, validationNote: nil)
        XCTAssertTrue(RuntimeEnvironment.requiresRosetta(x86))
        let arm = WineInstallation(
            id: "a", name: "W", binaryPath: "/w", version: nil, architecture: "ARM64",
            kind: .homebrew, validated: true, rosettaRequired: false,
            runtimeLayout: nil, validationNote: nil)
        XCTAssertFalse(RuntimeEnvironment.requiresRosetta(arm))
    }

    // MARK: Prefix initialization guards

    func testDuplicateConcurrentInitializationRejected() async throws {
        let manager = WinePrefixManager()
        let root = manager.prefixRoot
        let name = "concurrency-probe-\(UUID().uuidString.prefix(6))"
        let target = root.appending(path: name, directoryHint: .isDirectory)
        defer { Task { try? await manager.deletePrefix(at: target, confirmed: true) } }

        WinePrefixManager.bootRunnerHook = { _, _ in
            // Simulate a long wineboot so the second call lands while the
            // first is still in flight.
            try? await Task.sleep(nanoseconds: 500_000_000)
            return ShellResult(exitCode: 0, stdout: "", stderr: "")
        }

        // Create the marker directories the hook's success path pretends to
        // produce — the guard under test is the in-flight check, not wineboot.
        async let first: Void? = try? manager.createPrefix(
            at: target, using: URL(fileURLWithPath: "/bin/echo"))
        // Wait until the first call registered itself as in-flight.
        try await Task.sleep(nanoseconds: 150_000_000)
        do {
            try await manager.createPrefix(at: target, using: URL(fileURLWithPath: "/bin/echo"))
            XCTFail("second concurrent initialization must be rejected")
        } catch let error as LaunchError {
            guard case .prefixInvalid(let message) = error,
                  message.contains("already in progress") else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        _ = await first
    }

    func testInitializationFailureDoesNotLeaveInFlightState() async throws {
        let manager = WinePrefixManager()
        let root = manager.prefixRoot
        let name = "failure-probe-\(UUID().uuidString.prefix(6))"
        let target = root.appending(path: name, directoryHint: .isDirectory)
        defer { Task { try? await manager.deletePrefix(at: target, confirmed: true) } }

        WinePrefixManager.bootRunnerHook = { _, _ in
            ShellResult(exitCode: 1, stdout: "", stderr: "boot failed (stub)")
        }
        do {
            try await manager.createPrefix(at: target, using: URL(fileURLWithPath: "/bin/echo"))
            XCTFail("stub failure must surface as an error")
        } catch {
            // Expected: prefix not fully initialized.
        }
        // The in-flight flag must be cleared — a retry attempt must reach the
        // guard-free path again (it fails at the same stub, not "in progress").
        do {
            try await manager.createPrefix(at: target, using: URL(fileURLWithPath: "/bin/echo"))
            XCTFail("retry must fail while the stub still fails")
        } catch let error as LaunchError {
            guard case .prefixInvalid(let message) = error,
                  !message.contains("already in progress") else {
                return XCTFail("in-flight flag leaked after failure: \(error)")
            }
        }
    }

    // MARK: Real-machine integration (Whisky present on this machine)

    private func realWhiskyRuntime() -> URL? {
        let path = NSHomeDirectory() + "/Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine/bin/wine64"
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Real detection against this machine's actual Whisky runtime.
    func testRealWhiskyRuntimeDetection() async throws {
        try XCTSkipUnless(realWhiskyRuntime() != nil, "Whisky runtime not installed")
        await RuntimeManager.shared.detectAll(force: true)
        let wines = await RuntimeManager.shared.wines
        let whisky = wines.first { $0.kind == .whiskyRuntime }
        XCTAssertNotNil(whisky, "installed Whisky runtime must be detected")
        XCTAssertEqual(whisky?.version, "wine-7.7")
        XCTAssertTrue(whisky?.validated ?? false)
        XCTAssertTrue(whisky?.runtimeLayout?.isComplete ?? false)
        XCTAssertTrue(whisky?.rosettaRequired ?? false)
        XCTAssertTrue(whisky?.isRunnable ?? false, "Whisky runtime must be runnable with Rosetta installed")
        let preferred = await RuntimeManager.shared.preferredWine()
        XCTAssertEqual(preferred?.kind, .whiskyRuntime)
    }

    /// Real prefix creation + a real Wine process launch through the same
    /// environment builder used by the execution engine.
    func testRealWhiskyPrefixAndEchoLaunch() async throws {
        guard let runtime = realWhiskyRuntime() else {
            throw XCTSkip("Whisky runtime not installed")
        }
        let manager = WinePrefixManager.shared
        let prefix = manager.prefixRoot
            .appending(path: "integration-probe", directoryHint: .isDirectory)
        defer { Task { try? await manager.deletePrefix(at: prefix, confirmed: true) } }

        try await manager.createPrefix(at: prefix, using: runtime)
        let initialized = await manager.isFullyInitialized(prefix)
        XCTAssertTrue(initialized, "wineboot must leave a fully initialized prefix (drive_c + registries)")

        let environment = RuntimeEnvironment.wineEnvironment(
            installation: nil, wineBinaryPath: runtime.path,
            prefixPath: prefix.path)
        let result = await ShellRunner.run(
            executable: runtime,
            arguments: ["cmd", "/c", "echo winetest-ok"],
            environment: environment,
            timeout: 120)
        XCTAssertEqual(result.exitCode, 0, "cmd /c echo must exit 0 under Rosetta")
        XCTAssertTrue(result.output.contains("winetest-ok"),
                      "echo output must be captured, got: \(result.output)")
        try await manager.deletePrefix(at: prefix, confirmed: true)
    }
}
