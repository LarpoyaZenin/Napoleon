import SwiftUI
import NapoleonCore

@main
struct NapoleonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .frame(minWidth: 980, minHeight: 620)
        }
        .defaultSize(width: 1200, height: 760)
        .windowResizability(.contentMinSize)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(appState)
                .frame(width: 520)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Design direction: sophisticated dark interface.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        installExceptionLogger()
        NapLog.log(.info, "app", "Napoleon \(AppInfo.version) launched")

        // A WindowGroup normally orders its window in for us. If presentation
        // is delayed by the first scene pass we still bring the app forward, so
        // an invisible window can never look like a silent launch failure.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep the process alive if a window is closed: launch failures must
        // remain diagnosable in the app rather than turning into a surprise exit.
        false
    }

    private func installExceptionLogger() {
        NSSetUncaughtExceptionHandler { exception in
            let reason = exception.reason ?? "(no reason)"
            let trace = exception.callStackSymbols.joined(separator: "\n")
            let line = "\(Date()) Napoleon uncaught exception: \(exception.name.rawValue): \(reason)\n\(trace)\n"
            NSLog("%@", line)
            let logs = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Logs/Napoleon", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            if let data = line.data(using: .utf8) {
                let file = logs.appending(path: "app-crash.log")
                if !FileManager.default.fileExists(atPath: file.path) {
                    FileManager.default.createFile(atPath: file.path, contents: data)
                } else if let handle = try? FileHandle(forWritingTo: file) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                }
            }
        }
    }
}
