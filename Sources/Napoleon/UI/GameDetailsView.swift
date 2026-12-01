import SwiftUI
import NapoleonCore

/// Full compatibility report for a selected title.
struct GameDetailsView: View {
    @Environment(AppState.self) private var state
    let title: GameTitle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                verdictCard
                executableCard
                backendCard
                Spacer(minLength: 8)
            }
            .padding(28)
        }
        .background(Theme.background)
        .navigationTitle(title.name)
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

    // MARK: Executables

    private var executableCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Detected executables")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            ForEach(title.executables) { exec in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "app")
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
            Text("Execution backends")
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

            launchControls
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder
    private var launchControls: some View {
        let launchable = CompatibilityService.isLaunchable(title.verdict)
        Divider().overlay(Theme.border)
        HStack(spacing: 12) {
            Button {
                Task { await state.launch(title) }
            } label: {
                Label("Launch", systemImage: "play.fill")
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(launchable ? Theme.accent : Theme.statusGray)
            .disabled(!launchable)

            if !launchable {
                Text("Launching is disabled: no legitimate execution path exists for this title on macOS.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = state.lastLaunchMessage {
                Spacer()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}
