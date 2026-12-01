import Foundation
import NapoleonCore

/// Headless diagnostics runner. Exercises the same core services the GUI uses,
/// so builds and scanning logic can be verified without a GUI session.
@main
struct NapoleonCLI {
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

        // Game directory: argument 1 overrides the default.
        let fm = FileManager.default
        let defaultDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Data")
        let target = CommandLine.arguments.count > 1
            ? URL(fileURLWithPath: CommandLine.arguments[1])
            : defaultDir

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
        print("────────────────────────────────────────────")
        print("Done.")
    }
}
