import SwiftUI
import AppKit
import NapoleonCore

/// Runtime management: detection, validation, prefix administration.
/// All statuses come from real detection — nothing here is assumed.
struct RuntimeManagerView: View {
    @Environment(AppState.self) private var state
    @State private var prefixes: [URL] = []
    @State private var prefixError: String?
    @State private var confirmDeletePrefix: URL?
    @State private var newPrefixName = ""
    @State private var isBusy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                backendSection
                wineSection
                gptkSection
                rosettaSection
                prefixSection
            }
            .padding(28)
        }
        .background(Theme.background)
        .task { await refreshAll() }
        .confirmationDialog(
            "Delete prefix \"\(confirmDeletePrefix?.lastPathComponent ?? "")\"?",
            isPresented: Binding(get: { confirmDeletePrefix != nil }, set: { if !$0 { confirmDeletePrefix = nil } }),
            titleVisibility: .visible) {
            Button("Delete prefix", role: .destructive) {
                guard let url = confirmDeletePrefix else { return }
                confirmDeletePrefix = nil
                Task { await deletePrefix(url) }
            }
            Button("Cancel", role: .cancel) { confirmDeletePrefix = nil }
        } message: {
            Text("This permanently removes the prefix directory \(confirmDeletePrefix?.path ?? ""). Games and their files outside the prefix are not touched.")
        }
    }

    private func refreshAll() async {
        isBusy = true
        defer { isBusy = false }
        await state.refreshRuntimes()
        prefixes = await state.listPrefixes()
    }

    private func deletePrefix(_ url: URL) async {
        do {
            try await state.deletePrefix(at: url)
            prefixError = nil
        } catch {
            prefixError = error.localizedDescription
        }
        prefixes = await state.listPrefixes()
        await state.refreshLogs()
    }

    private func createPrefix() async {
        do {
            let name = newPrefixName.isEmpty ? "Game" : newPrefixName
            let target = state.prefixRoot.appending(path: name, directoryHint: .isDirectory)
            try await state.createPrefix(at: target)
            prefixError = nil
        } catch {
            prefixError = error.localizedDescription
        }
        newPrefixName = ""
        prefixes = await state.listPrefixes()
        await state.refreshLogs()
    }

    // MARK: Sections

    private var backendSection: some View {
        section(title: "Execution backends", icon: "shippingbox") {
            VStack(spacing: 10) {
                ForEach(state.backends) { backend in
                    VStack(alignment: .leading, spacing: 5) {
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
        }
    }

    private var wineSection: some View {
        section(title: "Wine installations", icon: "wineglass") {
            VStack(alignment: .leading, spacing: 10) {
                if state.wineInstallations.isEmpty {
                    Text("No Wine installation detected. Napoleon never installs runtimes silently — install Wine yourself (for example `brew install --cask wine-stable`) or point Settings at an existing binary, then use Refresh.")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(state.wineInstallations) { wine in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(wine.description)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            StatusBadge(
                                text: wine.validated ? "Validated" : "Version query failed",
                                color: wine.validated ? Theme.statusGreen : Theme.statusYellow)
                        }
                        Text(wine.binaryPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .card(elevated: true)
                }
                actionsRow {
                    Button("Refresh runtimes") { Task { await refreshAll() } }
                        .disabled(isBusy)
                    if isBusy { ProgressView().controlSize(.small) }
                }
            }
        }
    }

    private var gptkSection: some View {
        section(title: "Game Porting Toolkit / D3DMetal", icon: "cpu") {
            VStack(alignment: .leading, spacing: 10) {
                if let gptk = state.gptkStatus {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(gptk.summary)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            StatusBadge(
                                text: gptk.wineBinaryPath != nil ? "Detected" : "Not found",
                                color: gptk.wineBinaryPath != nil ? Theme.statusGreen : Theme.statusGray)
                        }
                        if gptk.wineBinaryPath != nil {
                            Text(gptk.rootPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.textTertiary)
                                .textSelection(.enabled)
                            if !gptk.d3dmetalPaths.isEmpty {
                                Text("D3DMetal: \(gptk.d3dmetalPaths.prefix(3).joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                    }
                    .padding(12)
                    .card(elevated: true)
                } else {
                    Text("GPTK has not been detected. It is distributed by Apple through developer downloads and is not installed automatically by Napoleon.")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                }
                actionsRow {
                    Button("Set custom GPTK path…") {
                        Task {
                            let path = await Self.chooseFilePanel(title: "Choose GPTK root directory")
                            if let path { await state.setGPTKPath(path) }
                            prefixes = await state.listPrefixes()
                        }
                    }
                    if let gptkPath = UserDefaults.standard.string(forKey: AppState.gptkPathKey), !gptkPath.isEmpty {
                        Button("Clear custom path") { Task { await state.setGPTKPath(nil) } }
                    }
                }
            }
        }
    }

    private var rosettaSection: some View {
        section(title: "Rosetta 2", icon: "arrow.triangle.swap") {
            HStack {
                Text(state.rosettaAvailable
                     ? "Rosetta 2 is installed. Intel-only Mach-O binaries can run through translation."
                     : "Rosetta 2 is not installed. Intel-only macOS binaries cannot launch until Rosetta is installed (Software Update).")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                StatusBadge(
                    text: state.rosettaAvailable ? "Available" : "Not installed",
                    color: state.rosettaAvailable ? Theme.statusGreen : Theme.statusGray)
            }
            .padding(12)
        }
    }

    private var prefixSection: some View {
        section(title: "Wine prefixes", icon: "archivebox") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Managed under \(state.prefixRoot.path)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .textSelection(.enabled)

                if prefixes.isEmpty {
                    Text("No prefixes yet. Launching a Windows PC game creates an isolated prefix automatically, or create one manually below.")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(prefixes, id: \.path) { prefix in
                    HStack(spacing: 10) {
                        Image(systemName: "archivebox")
                            .foregroundStyle(Theme.accent)
                            .font(.system(size: 12))
                        Text(prefix.lastPathComponent)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Button("Open") {
                            NSWorkspace.shared.open(prefix)
                        }
                        .controlSize(.small)
                        Button(role: .destructive) {
                            confirmDeletePrefix = prefix
                        } label: {
                            Text("Delete")
                        }
                        .controlSize(.small)
                    }
                    .padding(12)
                    .card(elevated: true)
                }

                HStack(spacing: 10) {
                    TextField("Prefix name", text: $newPrefixName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Button("Create prefix") { Task { await createPrefix() } }
                        .disabled(isBusy || state.wineInstallations.first(where: { $0.validated }) == nil)
                    Spacer()
                }

                if let prefixError {
                    Label(prefixError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Theme.statusRed)
                }
            }
        }
    }

    private func actionsRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) { content(); Spacer() }
    }

    private func section<Content: View>(title: String, icon: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
            }
            content()
                .card()
        }
    }

    private static func chooseFilePanel(title: String) async -> String? {
        await MainActor.run {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = false
            panel.message = title
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            return url.path
        }
    }
}
