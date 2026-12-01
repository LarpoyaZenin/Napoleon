import Foundation
import NapoleonCore

/// Lightweight test harness — XCTest is unavailable with Command Line Tools
/// (it ships with full Xcode only). Same coverage, zero dependencies.
/// Run with: swift run NapoleonTests
@main
struct CoreTests {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func main() async {
        print("Napoleon core test suite")
        print("────────────────────────────")

        await run("PE64 header parse", testParseMinimalPE64Header)
        await run("Rejects non-PE data", testRejectsNonPEData)
        run("Machine format mapping", testMachineFormatMapping)
        run("Detects Mach-O ARM64", testDetectsMachOArm64)
        run("Detects Mach-O x86-64", testDetectsMachOX86_64)
        run("Detects universal binary", testDetectsUniversalBinary)
        run("Random bytes are not Mach-O", testRandomBytesAreNotMachO)
        run("Native ARM64 is supported", testNativeARM64IsSupported)
        run("Intel requires Rosetta", testIntelRequiresRosetta)
        run("Xbox console PE is refused", testXboxConsolePEIsRefused)
        run("Plain Windows PE is not console", testPlainWindowsPEIsNotConsole)
        run("XVD is data only", testXVDisDataOnly)
        run("Title verdict prefers native", testTitleVerdictPrefersNativeSupport)
        run("Empty executable list is data only", testEmptyExecutableListIsDataOnly)
        await run("Scanner classifies directory", testScannerClassifiesDirectory)
        await run("Scanner reports invalid root", testScannerReportsInvalidRoot)

        print("────────────────────────────")
        if failures == 0 {
            print("✓ All \(passed) tests passed")
        } else {
            print("✗ \(failures) failure(s) out of \(passed + failures)")
            exit(1)
        }
    }

    // MARK: Harness

    static func run(_ name: String, _ test: () throws -> Void) {
        do {
            try test()
            passed += 1
            print("  ✓ \(name)")
        } catch {
            failures += 1
            print("  ✗ \(name) — \(error)")
        }
    }

    static func run(_ name: String, _ test: () -> Void) {
        run(name, { try test() })
    }

    static func run(_ name: String, _ test: () async throws -> Void) async {
        do {
            try await test()
            passed += 1
            print("  ✓ \(name)")
        } catch {
            failures += 1
            print("  ✗ \(name) — \(error)")
        }
    }

    static func run(_ name: String, _ test: () async -> Void) async {
        await run(name, { try await test() })
    }

    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message) }
    }

    struct TestFailure: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }

    // MARK: PE header parsing

    static func testParseMinimalPE64Header() throws {
        let data = makePE64Data(subsystem: 2, importRVA: 0, importSize: 0, sections: [])
        let header = PEAnalyzer.parsePE(data)
        try check(header != nil, "A minimal PE64 image should parse")
        try check(header?.machine == 0x8664, "machine should be x64")
        try check(header?.magic == 0x20B, "magic should be PE32+")
        try check(header?.subsystem == 2, "subsystem should be 2 (GUI)")
    }

    static func testRejectsNonPEData() throws {
        try check(PEAnalyzer.parsePE(Data([0x00, 0x01, 0x02, 0x03])) == nil, "garbage must not parse as PE")
        let mzGarbage = Data([0x4D, 0x5A] + Array(repeating: 0, count: 100))
        try check(PEAnalyzer.parsePE(mzGarbage) == nil, "MZ prefix without valid PE header must not parse")
    }

    static func testMachineFormatMapping() throws {
        try check(PEAnalyzer.format(forMachine: 0x8664) == .peX64, "0x8664 → x64")
        try check(PEAnalyzer.format(forMachine: 0x014C) == .peX86, "0x014C → x86")
        try check(PEAnalyzer.format(forMachine: 0xAA64) == .peArm64, "0xAA64 → ARM64")
        try check(PEAnalyzer.format(forMachine: 0x9999) == .unknown, "unknown machine")
    }

    // MARK: Mach-O detection

    static func testDetectsMachOArm64() throws {
        let data = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        try check(PEAnalyzer.machOFormat(data) == .machOArm64, "MH_MAGIC_64 with ARM64 cputype")
    }

    static func testDetectsMachOX86_64() throws {
        let data = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01])
        try check(PEAnalyzer.machOFormat(data) == .machOX86_64, "MH_MAGIC_64 with x86_64 cputype")
    }

    static func testDetectsUniversalBinary() throws {
        let data = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x00])
        try check(PEAnalyzer.machOFormat(data) == .machOUniversal, "FAT magic")
    }

    static func testRandomBytesAreNotMachO() throws {
        try check(PEAnalyzer.machOFormat(Data(repeating: 0xAB, count: 16)) == nil, "0xAB fill is not Mach-O")
    }

    // MARK: Compatibility verdicts

    static func makeFile(format: ExecutableFormat, analysis: PEAnalysis) -> DiscoveredFile {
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

    static func testNativeARM64IsSupported() throws {
        let file = makeFile(format: .machOArm64, analysis: PEAnalysis(format: .machOArm64, subsystem: nil, imports: [], markers: []))
        let verdict = CompatibilityService.verdict(for: file)
        try check(verdict.status == .supported, "native ARM64 must be supported")
        try check(CompatibilityService.isLaunchable(verdict), "supported verdicts are launchable")
    }

    static func testIntelRequiresRosetta() throws {
        let file = makeFile(format: .machOX86_64, analysis: PEAnalysis(format: .machOX86_64, subsystem: nil, imports: [], markers: []))
        let verdict = CompatibilityService.verdict(for: file)
        try check(verdict.status == .rosettaRequired, "Intel Mach-O needs Rosetta")
        try check(CompatibilityService.isLaunchable(verdict), "Rosetta verdicts are launchable")
    }

    static func testXboxConsolePEIsRefused() throws {
        let analysis = PEAnalysis(
            format: .peX64,
            subsystem: 2,
            imports: ["d3d12_xs.dll", "libHttpClient.GDK.dll", "KERNEL32.dll"],
            markers: ["XGameRuntimeInitialize"])
        let file = makeFile(format: .peX64, analysis: analysis)
        let verdict = CompatibilityService.verdict(for: file)
        try check(verdict.status == .incompatibleConsole, "GDK console PE must be refused")
        try check(!CompatibilityService.isLaunchable(verdict), "console verdicts are not launchable")
        try check(verdict.headline.contains("Xbox"), "headline should mention Xbox")
        try check(verdict.details.contains { $0.contains("console") }, "verdict must explain the console reasoning")
    }

    static func testPlainWindowsPEIsNotConsole() throws {
        let analysis = PEAnalysis(format: .peX64, subsystem: 2, imports: ["KERNEL32.dll", "USER32.dll", "d3d11.dll"], markers: [])
        let file = makeFile(format: .peX64, analysis: analysis)
        let verdict = CompatibilityService.verdict(for: file)
        try check(verdict.status == .incompatibleWindows, "plain Windows PE is Windows-incompatible, not console")
        try check(!CompatibilityService.isLaunchable(verdict), "not launchable")
    }

    static func testXVDisDataOnly() throws {
        let file = DiscoveredFile(
            id: "/x/game.xvd", name: "game.xvd", relativePath: "game.xvd",
            url: URL(fileURLWithPath: "/x/game.xvd"), size: 1000,
            category: .consoleImage, format: .xboxXVD, peAnalysis: .none)
        let verdict = CompatibilityService.verdict(for: file)
        try check(verdict.status == .dataOnly, ".xvd is data only")
        try check(!CompatibilityService.isLaunchable(verdict), "not launchable")
    }

    static func testTitleVerdictPrefersNativeSupport() throws {
        let native = makeFile(format: .machOArm64, analysis: PEAnalysis(format: .machOArm64, subsystem: nil, imports: [], markers: []))
        let console = makeFile(format: .peX64, analysis: PEAnalysis(format: .peX64, subsystem: 2, imports: ["d3d12_xs.dll"], markers: []))
        let verdict = CompatibilityService.verdict(forExecutables: [console, native])
        try check(verdict.status == .supported, "native support must win in mixed titles")
    }

    static func testEmptyExecutableListIsDataOnly() throws {
        let verdict = CompatibilityService.verdict(forExecutables: [])
        try check(verdict.status == .dataOnly, "no executables → data only")
        try check(!CompatibilityService.isLaunchable(verdict), "not launchable")
    }

    // MARK: Scanner integration (uses a fixture directory built at runtime)

    static func testScannerClassifiesDirectory() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("napoleon-test-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // Mach-O ARM64 fake binary (valid magic only).
        let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]) + Data(repeating: 0, count: 64)
        try machO.write(to: root.appendingPathComponent("native_game"))

        // Xbox GDK PE fake (parseable header + console marker string).
        let pe = makePE64Data(subsystem: 2, importRVA: 0, importSize: 0, sections: [])
            + Data("d3d12_xs.dll\0XGameRuntimeInitialize\0".utf8)
        try pe.write(to: root.appendingPathComponent("console_game.exe"))

        // Regular asset.
        try Data(repeating: 0x11, count: 128).write(to: root.appendingPathComponent("textures.rpf"))

        let scanner = GameScanner()
        let report = await scanner.scan(root: root)
        try fm.removeItem(at: root)

        try check(report.rootValid, "fixture root must be valid")
        try check(report.titles.count == 1, "one title expected, got \(report.titles.count)")
        let title = try XCT(report.titles.first)
        try check(title.executables.count == 2, "two executables expected, got \(title.executables.count)")

        let nativeExec = title.executables.first { $0.format == .machOArm64 }
        try check(nativeExec != nil, "extension-less Mach-O must be recognized as executable")

        let peExec = title.executables.first { $0.format == .peX64 }
        try check(peExec != nil, "PE must be recognized")
        try check(peExec?.peAnalysis.markers.contains("d3d12_xs.dll") == true,
                  "console marker must be found in the PE body")
        try check(title.verdict.status == .supported, "native support must win for the mixed title")
        try check((report.categoryCounts[.archive] ?? 0) == 1, ".rpf must be classified as archive")
    }

    static func testScannerReportsInvalidRoot() async throws {
        let scanner = GameScanner()
        let report = await scanner.scan(root: URL(fileURLWithPath: "/nonexistent-napoleon-\(UUID().uuidString)"))
        try check(!report.rootValid, "invalid root must be reported")
        try check(!report.errors.isEmpty, "invalid root must carry an error message")
    }

    static func XCT<T>(_ value: T?) throws -> T {
        guard let value else { throw TestFailure("unexpected nil") }
        return value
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
        // Data directories (PE32+): import dir (index 1) at 0x98 + 112 + 8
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
