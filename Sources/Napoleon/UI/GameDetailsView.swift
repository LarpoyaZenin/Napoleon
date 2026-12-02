import SwiftUI
import AppKit
import NapoleonCore

/// Full compatibility + launch view for a selected title. Every control here
/// is wired to real execution state — Play launches, Stop terminates, and the
/// launch log shows the actual runtime output.
struct GameDetailsView: View {
    @Environment(AppState.self) private var state
    let title: GameTitle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                verdictCard
                launchCard
                executableCard
                backendCard
                Spacer(minLength: 8)
            }
            .padding(28)
        }
        .background(Theme.background)
        .navigationTitle(title.name)
        .task { await state.syncExecution() }
        .onAppear {
            if selectedBackendID == nil {
                selectedBackendID = readyBackends.first?.id
            }
        }
        .onChange(of: readyBackends.map(\.id)) { _, ids in
            if let selectedBackendID, ids.contains(selectedBackendID) { return }
            selectedBackendID = ids.first
        }
    }

    private var executable: DiscoveredFile? {
        title.executables.first
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.name)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text(title.directory.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(ByteCountFormatter.string(fromByteCount: title.totalBytes, countStyle: .binary))
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text("\(title.fileCount) executable\(title.fileCount == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Verdict

    private var verdictCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Compatibility verdict")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                StatusBadge(
                    text: title.verdict.status.label,
                    color: Theme.statusColor(title.verdict.status))
            }
            Text(title.verdict.headline)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(title.verdict.details, id: \.self) { detail in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(Theme.accent.opacity(0.7))
                            .frame(width: 4, height: 4)
                            .padding(.top, 5)
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Launch

    private var readyBackends: [BackendInfo] {
        state.backends.filter { info in
            title.verdict.candidateBackendIDs.contains(info.id) && info.status == .ready
        }
    }

    @State private var selectedBackendID: String?

    /// Never hand SwiftUI a selection without a matching tag. The backend list
    /// is populated asynchronously after the first body evaluation, so a raw
    /// optional here logs an invalid-configuration fault and renders an empty
    /// picker until something happens to update it.
    private var backendSelection: Binding<String> {
        Binding(
            get: {
                if let selectedBackendID,
                   readyBackends.contains(where: { $0.id == selectedBackendID }) {
                    return selectedBackendID
                }
                return readyBackends.first?.id ?? ""
            },
            set: { selectedBackendID = $0 })
    }

    private var launchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Launch")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)

            if readyBackends.isEmpty {
                Label("No ready backend for this title. Check the Runtime Manager.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Theme.statusYellow)
            } else {
                HStack(spacing: 10) {
                    Picker("Backend", selection: backendSelection) {
                        ForEach(readyBackends) { backend in
                            Text(backend.name).tag(backend.id)
                        }
                    }
                    .frame(maxWidth: 320)
                    Spacer()
                }
            }

            if let exec = executable {
                HStack(spacing: 10) {
                    TextField("Launch arguments", text: Binding(
                        get: { UserDefaults.standard.string(forKey: AppState.launchArgumentsKey(for: exec.url.path)) ?? "" },
                        set: { AppState.setStoredArguments($0, for: exec.url.path) }))
                        .textFieldStyle(.roundedBorder)
                    Text("(space-separated)")
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                }
                KeyValueRow(key: "Executable", value: exec.url.path)
                KeyValueRow(key: "Working directory", value: exec.url.deletingLastPathComponent().path)
            }

            Divider().overlay(Theme.border)
            controlsRow
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder
    private var controlsRow: some View {
        let launchable = !readyBackends.isEmpty
        let runningInstance = state.runningGames.first { $0.executableURL == executable?.url }
        HStack(spacing: 12) {
            Button {
                Task { await launch() }
            } label: {
                Label("Play", systemImage: "play.fill")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(launchable ? Theme.accent : Theme.statusGray)
            .disabled(!launchable)
            .help(launchable ? "Launch \(title.name)" : "No ready backend — see Runtime Manager")

            if let running = runningInstance, running.isAlive {
                Button(role: .destructive) {
                    Task { await state.stop(running) }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
            }

            Button("Open game folder") {
                NSWorkspace.shared.open(title.directory)
            }

            Spacer()

            if let message = state.lastLaunchMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
        }
    }

    private func launch() async {
        guard let exec = executable else { return }
        let args = AppState.storedArguments(for: exec.url.path)
        do {
            try await state.launch(title, backendID: selectedBackendID, arguments: args)
        } catch {
            // Message already surfaced in lastLaunchMessage / logs.
        }
    }

    // MARK: Executables

    private var executableCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Detected executables")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            ForEach(title.executables) { exec in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: exec.url.pathExtension.lowercased() == "app" ? "app.badge" : "app")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.accent)
                        Text(exec.name)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: exec.size, countStyle: .binary))
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    KeyValueRow(key: "Format", value: exec.format.label)
                    if !exec.peAnalysis.imports.isEmpty {
                        KeyValueRow(key: "Imports",
                                    value: exec.peAnalysis.imports.prefix(5).joined(separator: ", "))
                    }
                    if !exec.peAnalysis.markers.isEmpty {
                        KeyValueRow(key: "Console markers",
                                    value: exec.peAnalysis.markers.prefix(5).joined(separator: ", "))
                    }
                    if let subsystem = exec.peAnalysis.subsystem {
                        KeyValueRow(key: "PE subsystem", value: "\(subsystem)")
                    }
                }
                .padding(14)
                .card(elevated: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Backends

    private var backendCard: some View {
        let relevant = state.backends.filter { title.verdict.candidateBackendIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Execution backends for this title")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            if relevant.isEmpty {
                Text("No backend applies to this title's format.")
                    .font(.callout)
                    .foregroundStyle(Theme.textTertiary)
            }
            ForEach(relevant) { backend in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(backend.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        StatusBadge(
                            text: backend.status.label,
                            color: backend.status == .ready ? Theme.statusGreen :
                                    (backend.status == .unavailable ? Theme.statusRed : Theme.statusGray))
                    }
                    Text(backend.note)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .card(elevated: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
