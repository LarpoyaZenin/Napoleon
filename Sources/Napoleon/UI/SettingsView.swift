import SwiftUI
import AppKit
import NapoleonCore

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @AppStorage(AppState.scanOnLaunchKey) private var scanOnLaunch = true
    @AppStorage(AppState.verboseLoggingKey) private var verboseLogging = false
    @AppStorage(AppState.accentKey) private var accent = "cyan"

    var body: some View {
        Form {
            Section("Game directory") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.gameDirectory.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Change…") { chooseDirectory() }
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.isGameDirectoryValid ? Theme.statusGreen : Theme.statusYellow)
                            .frame(width: 6, height: 6)
                        Text((state.report?.rootValid ?? false)
                             ? "Accessible and readable"
                             : "Not yet validated (run a scan)")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        if state.isScanning {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
            }

            Section("Appearance") {
                Picker("Accent color", selection: $accent) {
                    Text("Cyan").tag("cyan")
                    Text("Indigo").tag("indigo")
                    Text("Violet").tag("violet")
                    Text("Green").tag("green")
                }
                .pickerStyle(.segmented)
            }

            Section("Startup") {
                Toggle("Scan game directory on launch", isOn: $scanOnLaunch)
            }

            Section("Diagnostics") {
                Toggle("Verbose logging", isOn: $verboseLogging)
                Text("All logging goes through OSLog (subsystem: com.sanketh.napoleon). View entries in Console.app or the in-app Diagnostics pane.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }

            Section("About") {
                KeyValueRow(key: "Application", value: "Napoleon")
                KeyValueRow(key: "Version", value: AppInfo.version)
                KeyValueRow(key: "Architecture", value: "arm64 (Apple Silicon native)")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 480)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = state.gameDirectory
        panel.message = "Choose the directory containing your games."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await state.setGameDirectory(url) }
    }
}
