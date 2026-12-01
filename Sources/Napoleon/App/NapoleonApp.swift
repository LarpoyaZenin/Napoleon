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
        NapLog.log(.info, "app", "Napoleon \(AppInfo.version) launched")
    }
}
