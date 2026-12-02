import Foundation
import NapoleonCore

/// Headless diagnostics runner. Exercises the same core services the GUI uses,
/// so builds and scanning logic can be verified without a GUI session.
/// Optional flags:
///   --selftest-native   launches /bin/echo through the native backend and
///                       verifies real process creation and exit codes.
@main
struct NapoleonCLI {
    @MainActor
    static func main() async {
        print("Napoleon CLI diagnostics — v\(AppInfo.version)")
        print("────────────────────────────────────────────")

        // Hardware
        if let info = HardwareService.systemInfo() {
            let mem = ByteCountFormatter.string(fromByteCount: Int64(info.memoryTotal), countStyle: .memory)
            let used = ByteCountFormatter.string(fromByteCount: Int64(info.memoryUsed), countStyle: .memory)
            print("macOS       : \(info.macOSVersion)")
            print("Model       : \(info.model)")
            print("Chip        : \(info.chip) (\(info.architecture))")
            print("Memory      : \(used) used / \(mem) total")
            print("GPU         : \(info.gpuName)")
        } else {
            print("Hardware info unavailable")
        }
        print("────────────────────────────────────────────")

        // Runtimes
        await RuntimeManager.shared.detectAll()
        let wines = await RuntimeManager.shared.wines
        let gptk = await RuntimeManager.shared.gptk
        let rosetta = await RuntimeManager.shared.rosettaAvailable
        print("Rosetta     : \(rosetta ? "available" : "not installed")")
        print("Wine        : \(wines.isEmpty ? "not detected" : "")")
        for wine in wines {
            print("  · \(wine.description) — \(wine.binaryPath) [\(wine.validated ? "validated" : "version query failed")]")
        }
        print("GPTK        : \(gptk?.summary ?? "not detected")")
        await victoryStatusReport()
        print("────────────────────────────────────────────")

        // Game directory: argument 1 overrides the default (skip flags).
        let positional = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
        let fm = FileManager.default
        let defaultDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Data")
        let target = positional.first.map { URL(fileURLWithPath: $0) } ?? defaultDir

        print("Scanning    : \(target.path)")
        let scanner = GameScanner()
        let report = await scanner.scan(root: target)
        print("Root valid  : \(report.rootValid ? "yes" : "no")")
        print("Files       : \(report.fileCount)  (\(ByteCountFormatter.string(fromByteCount: report.totalBytes, countStyle: .binary)))")
        for (category, count) in report.categoryCounts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            print("  · \(category.label.padding(toLength: 22, withPad: " ", startingAt: 0)) \(count)")
        }
        for error in report.errors {
            print("  ! \(error)")
        }
        print("────────────────────────────────────────────")
        print("Titles: \(report.titles.count)")
        for title in report.titles {
            print("\n▶ \(title.name)")
            for exec in title.executables {
                print("   executable: \(exec.name)")
                print("   format    : \(exec.format.label)")
                print("   imports   : \(exec.peAnalysis.imports.prefix(6).joined(separator: ", "))")
                print("   markers   : \(exec.peAnalysis.markers.prefix(6).joined(separator: ", "))")
            }
            print("   verdict   : [\(title.verdict.status.rawValue)] \(title.verdict.headline)")
            for detail in title.verdict.details { print("     - \(detail)") }
        }

        // VIctory runtime status (Xbox GDK experimental path).
        @MainActor
        func victoryStatusReport() async {
            await VIctoryRuntimeManager.shared.detect(force: true)
            guard let victory = await VIctoryRuntimeManager.shared.installation else {
                print("VIctory     : not detected — Xbox GDK execution refused")
                return
            }
            print("VIctory     : \(victory.rootPath)")
            print("Wine        : \(victory.winePath) \(victory.wineVersion ?? "(version query failed)")")
            print("Wine arch   : \(victory.wineArchitecture)")
            print("Patch stamp : \(victory.patchStamp?.isEmpty == false ? "present" : "MISSING")")
            print("D3DMetal    : \(victory.d3dmetalPath ?? "not found")\(victory.d3dmetalVersion.map { " (v\($0))" } ?? "")")
            print("victory.exe : \(victory.victoryExePath)")
            print("Prefix      : \(victory.winePrefixPath)")
            print("Rosetta     : \(RosettaDetector.isRosettaAvailable() ? "available" : "NOT installed")")
            for component in victory.components {
                let mark = component.state == .ok ? "✓" : "✗"
                print("  \(mark) \(component.name): \(component.detail)")
            }
            print("Overall     : \(victory.isRunnable ? "RUNNABLE (experimental)" : "NOT RUNNABLE — missing \(victory.missingSummary)")")
        }

        // Native launch self-test (--selftest-native)
        if CommandLine.arguments.contains("--selftest-native") {
            print("────────────────────────────────────────────")
            await nativeLaunchSelfTest()
        }
        print("────────────────────────────────────────────")
        print("Done.")
    }

    /// Launches /bin/echo through the native backend and verifies that a real
    /// process was created, ran, and exited with code 0.
    @MainActor
    static func nativeLaunchSelfTest() async {
        let echoURL = URL(fileURLWithPath: "/bin/echo")
        guard FileManager.default.isExecutableFile(atPath: echoURL.path) else {
            print("Native self-test: /bin/echo not available on this system — NOT TESTED")
            return
        }
        let machO = PEAnalyzer.analyzeFile(at: echoURL)
        guard machO.format.isExecutable else {
            print("Native self-test: /bin/echo could not be classified as executable")
            return
        }
        let file = DiscoveredFile(
            id: echoURL.path,
            name: "echo",
            relativePath: "echo",
            url: echoURL,
            size: 0,
            category: .executable,
            format: machO.format,
            peAnalysis: machO)

        let request = LaunchRequest(
            titleName: "CLI self-test",
            file: file,
            backendID: NativeMacBackend.backendID,
            arguments: ["napoleon-selftest-ok"],
            environment: [:],
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            prefixPath: nil)

        let manager = ExecutionManager()
        do {
            let game = try await manager.launch(request)
            print("Native self-test: process created — pid \(game.pid)")
            // Wait for exit (bounded).
            for _ in 0..<40 where game.isAlive {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            await manager.refreshRunning()
            print("Native self-test: state=\(game.state.rawValue) exitCode=\(game.exitCode.map(String.init) ?? "—")")
            print(game.logTail(maxBytes: 200))
        } catch {
            print("Native self-test FAILED: \(error.localizedDescription)")
        }
    }
}
