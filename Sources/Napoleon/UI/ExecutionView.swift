import SwiftUI
import NapoleonCore

/// Live execution monitor: running games with real sampled metrics, plus the
/// most recent launch outcomes.
struct ExecutionView: View {
    @Environment(AppState.self) private var state
    @State private var samplingTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                runningSection
                recentSection
            }
            .padding(28)
        }
        .background(Theme.background)
        .task {
            await state.syncExecution()
            samplingTask?.cancel()
            samplingTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await state.syncExecution()
                }
            }
        }
        .onDisappear {
            samplingTask?.cancel()
            samplingTask = nil
        }
    }

    // MARK: Running

    @ViewBuilder
    private var runningSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "play.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text("Running games")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if state.runningGames.isEmpty {
                    Text("Nothing running")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if state.runningGames.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "zzz")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Theme.textTertiary)
                    Text("No games are currently running.")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                    Text("Launch a compatible title from the Library.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(state.runningGames) { game in
                    RunningGameCard(game: game)
                }
            }
        }
        .card()
    }

    // MARK: Recent outcomes

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text("Recent launch results")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button("Clear") { Task { await state.clearLaunchHistory() } }
                    .controlSize(.small)
                    .disabled(state.launchHistory.isEmpty)
            }
            if state.launchHistory.isEmpty {
                Text("No launches recorded yet.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ForEach(state.launchHistory.prefix(8)) { record in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.timeFormatter.string(from: record.date))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                        Text(record.gameName)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(record.outcomeLabel)
                            .font(.caption)
                            .foregroundStyle(outcomeColor(record))
                        Text(record.backendName)
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
        .card()
    }

    private func outcomeColor(_ record: LaunchRecord) -> Color {
        if record.errorText != nil { return Theme.statusRed }
        switch record.state {
        case RunningGameState.running.rawValue, RunningGameState.launching.rawValue: return Theme.statusGreen
        case RunningGameState.exitedNormally.rawValue: return Theme.statusGreen
        case RunningGameState.terminatedByUser.rawValue, RunningGameState.interrupted.rawValue: return Theme.statusYellow
        case RunningGameState.crashed.rawValue, RunningGameState.failedToStart.rawValue: return Theme.statusRed
        default: return Theme.statusGray
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

// MARK: - Running game card

struct RunningGameCard: View {
    @Environment(AppState.self) private var state
    let game: RunningGame

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(game.isAlive ? Theme.statusGreen : Theme.statusGray)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(game.titleName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text("\(game.backendName) · \(game.runtimeDescription)")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if game.isAlive {
                    Button(role: .destructive) {
                        Task { await state.stop(game) }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .controlSize(.small)
                } else {
                    StatusBadge(text: game.state.label, color: Theme.statusGray)
                }
            }
            Divider().overlay(Theme.border)
            HStack(spacing: 24) {
                metric(label: "PID", value: game.pid > 0 ? "\(game.pid)" : "—")
                metric(label: "Duration", value: String(format: "%.0f s", game.runDuration))
                metric(label: "CPU", value: game.stats != .unavailable ? String(format: "%.1f %%", game.stats.cpuPercent) : "unavailable")
                metric(label: "Memory", value: game.stats != .unavailable ? ByteCountFormatter.string(fromByteCount: Int64(game.stats.memoryBytes), countStyle: .memory) : "unavailable")
                Spacer()
            }
            if let exit = game.exitCode, let reason = game.terminationReason {
                Text("Exit code \(exit) — \(reason)")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(14)
        .card(elevated: true)
    }

    private func metric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
