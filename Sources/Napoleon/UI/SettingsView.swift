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

            Section("Runtimes") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Wine binary")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    HStack {
                        Text(UserDefaults.standard.string(forKey: AppState.winePathKey)?.isEmpty == false
                             ? UserDefaults.standard.string(forKey: AppState.winePathKey)!
                             : "Automatic detection")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") {
                            chooseWineExecutable()
                        }
                        Button("Clear") { Task { await state.setWinePath(nil) } }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Game Porting Toolkit root")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    HStack {
                        Text(UserDefaults.standard.string(forKey: AppState.gptkPathKey)?.isEmpty == false
                             ? UserDefaults.standard.string(forKey: AppState.gptkPathKey)!
                             : "Automatic detection")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") {
                            chooseGPTKDirectory()
                        }
                        Button("Clear") { Task { await state.setGPTKPath(nil) } }
                    }
                }
                Text("Napoleon detects runtimes automatically; these overrides take precedence when valid. Napoleon never installs runtimes silently.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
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

    private func chooseWineExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.message = "Choose the wine (or wine64) executable."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await state.setWinePath(url.path) }
    }

    private func chooseGPTKDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.message = "Choose the Game Porting Toolkit root directory."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await state.setGPTKPath(url.path) }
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
