import SwiftUI
import NapoleonCore

struct DashboardView: View {
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var scenePhase
    @State private var samplingTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                runningSection
                systemGrid
                librarySummary
                recentLaunchSection
                quickActions
            }
            .padding(28)
        }
        .background(Theme.background)
        .onAppear {
            samplingTask?.cancel()
            samplingTask = state.memorySamplingTask()
        }
        .onDisappear {
            samplingTask?.cancel()
            samplingTask = nil
        }
        .task { await state.syncExecution() }
    }

    // MARK: Hero

    private var hero: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Napoleon")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text("Native game launcher · Apple Silicon")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if state.isScanning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning game directory…")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    StatusBadge(
                        text: state.titles.isEmpty ? "No titles" : "\(state.titles.count) title\(state.titles.count == 1 ? "" : "s")",
                        color: state.titles.isEmpty ? Theme.statusGray : Theme.accent)
                }
                Text("v\(AppInfo.version)")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: System cards

    private var systemGrid: some View {
        let info = state.systemInfo
        let columns = [GridItem(.adaptive(minimum: 240, maximum: 400), spacing: 14)]

        return LazyVGrid(columns: columns, spacing: 14) {
            systemCard(
                title: "Processor",
                value: info?.chip ?? "—",
                detail: info?.architecture ?? "",
                icon: "cpu")
            systemCard(
                title: "Memory",
                value: info.map { ByteCountFormatter.string(fromByteCount: Int64($0.memoryTotal), countStyle: .memory) } ?? "—",
                detail: "Unified memory",
                icon: "memorychip",
                progress: info.map { $0.memoryUsedFraction })
            systemCard(
                title: "Graphics",
                value: info?.gpuName ?? "—",
                detail: "Metal · integrated",
                icon: "sparkles.rectangle.stack")
            systemCard(
                title: "macOS",
                value: info.map { $0.macOSVersion.components(separatedBy: " ").first ?? $0.macOSVersion } ?? "—",
                detail: info?.model ?? "",
                icon: "desktopcomputer")
        }
    }

    private func systemCard(title: String, value: String, detail: String,
                            icon: String, progress: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(value)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
            if let progress {
                ProgressView(value: progress)
                    .tint(progress > 0.85 ? Theme.statusRed : Theme.accent)
            } else {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Library summary

    private var librarySummary: some View {
        let report = state.report
        let dir = state.gameDirectory
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Game directory")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                StatusBadge(
                    text: (report?.rootValid ?? false) ? "Valid" : "Invalid",
                    color: (report?.rootValid ?? false) ? Theme.statusGreen : Theme.statusRed)
            }
            Text(dir.path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
            HStack(spacing: 24) {
                metric("Files", report.map { "\($0.fileCount)" } ?? "—")
                metric("Total size", report.map { ByteCountFormatter.string(fromByteCount: $0.totalBytes, countStyle: .binary) } ?? "—")
                metric("Executables", report.map { "\($0.categoryCounts[.executable] ?? 0)" } ?? "—")
                metric("Archives", report.map { "\($0.categoryCounts[.archive] ?? 0)" } ?? "—")
                Spacer()
            }
            if let errors = report?.errors, !errors.isEmpty {
                Divider().overlay(Theme.border)
                ForEach(errors.prefix(3), id: \.self) { error in
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Theme.statusYellow)
                }
                if report?.rootValid == false,
                   errors.contains(where: { $0.localizedCaseInsensitiveContains("permission") }) {
                    HStack(spacing: 10) {
                        Text("macOS blocked access to this folder. Grant Napoleon access in System Settings, then rescan.")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Link("Open Privacy Settings",
                             destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                            .font(.caption.weight(.medium))
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    // MARK: Running games

    @ViewBuilder
    private var runningSection: some View {
        if !state.runningGames.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "play.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    Text("Running now")
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                ForEach(state.runningGames) { game in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(game.isAlive ? Theme.statusGreen : Theme.statusGray)
                            .frame(width: 7, height: 7)
                        Text(game.titleName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Text(game.backendName)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        if game.stats != .unavailable {
                            Text(String(format: "%.0f%% CPU · %@", game.stats.cpuPercent,
                                        ByteCountFormatter.string(fromByteCount: Int64(game.stats.memoryBytes), countStyle: .memory)))
                                .font(.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Text(String(format: "%.0f s", game.runDuration))
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(12)
                    .card(elevated: true)
                }
            }
        }
    }

    // MARK: Recent launches

    private var recentLaunchSection: some View {
        Group {
            if !state.launchHistory.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.accent)
                        Text("Recent launches")
                            .font(.headline)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                    }
                    ForEach(state.launchHistory.prefix(4)) { record in
                        HStack(spacing: 10) {
                            Text(record.gameName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Text(record.outcomeLabel)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: Quick actions

    private var quickActions: some View {
        HStack(spacing: 12) {
            Button {
                Task { await state.rescan() }
            } label: {
                Label("Rescan directory", systemImage: "arrow.clockwise")
            }
            .disabled(state.isScanning)

            Button {
                NSWorkspace.shared.open(state.gameDirectory)
            } label: {
                Label("Open in Finder", systemImage: "folder")
            }

            Spacer()
        }
        .controlSize(.regular)
    }
}
