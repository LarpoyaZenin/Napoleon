import SwiftUI
import AppKit
import NapoleonCore

struct DiagnosticsView: View {
    @Environment(AppState.self) private var state

    @State private var exportConfirmation: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                systemSection
                appSection
                backendSection
                launchHistorySection
                logSection
            }
            .padding(28)
        }
        .background(Theme.background)
        .task { await state.refreshLogs() }
        .alert("Diagnostic report saved", isPresented: Binding(
            get: { exportConfirmation != nil },
            set: { if !$0 { exportConfirmation = nil } })) {
            Button("OK", role: .cancel) { exportConfirmation = nil }
        } message: {
            Text(exportConfirmation ?? "")
        }
    }

    // MARK: System

    private var systemSection: some View {
        let info = state.systemInfo
        return section(title: "System", icon: "desktopcomputer") {
            VStack(spacing: 0) {
                KeyValueRow(key: "macOS", value: info?.macOSVersion ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Model", value: info?.model ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Processor", value: "\(info?.chip ?? "—") · \(info?.architecture ?? "")")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "GPU", value: info?.gpuName ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Memory total",
                            value: info.map { ByteCountFormatter.string(fromByteCount: Int64($0.memoryTotal), countStyle: .memory) } ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Memory in use",
                            value: info.map { ByteCountFormatter.string(fromByteCount: Int64($0.memoryUsed), countStyle: .memory) } ?? "—")
            }
            .padding(16)
        }
    }

    // MARK: Application state

    private var appSection: some View {
        let report = state.report
        return section(title: "Napoleon", icon: "app.badge") {
            VStack(spacing: 0) {
                KeyValueRow(key: "Version", value: AppInfo.version)
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Game directory", value: state.gameDirectory.path)
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Directory validation",
                            value: (report?.rootValid ?? false) ? "Passed" : "Failed")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Files discovered", value: report.map { "\($0.fileCount)" } ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Titles", value: "\(state.titles.count)")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Executables detected",
                            value: report.map { "\($0.categoryCounts[.executable] ?? 0)" } ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Last scan",
                            value: report.map { Self.timeFormatter.string(from: $0.scannedAt) } ?? "—")
                Divider().overlay(Theme.border)
                KeyValueRow(key: "Memory (app)",
                            value: appMemory)
            }
            .padding(16)
        }
    }

    private var appMemory: String {
        // Physical footprint of this process, read from task_info.
        var taskInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutableBytes(of: &taskInfo) { buffer -> kern_return_t in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO),
                      buffer.baseAddress?.assumingMemoryBound(to: integer_t.self), &count)
        }
        guard result == KERN_SUCCESS else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(taskInfo.phys_footprint), countStyle: .memory)
    }

    // MARK: Backends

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
            .padding(16)
        }
    }

    // MARK: Launch history

    private var launchHistorySection: some View {
        section(title: "Launch history", icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 10) {
                if state.launchHistory.isEmpty {
                    Text("No launches recorded yet.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                ForEach(state.launchHistory.prefix(20)) { record in
                    VStack(alignment: .leading, spacing: 2) {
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
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Text("\(record.backendName) · \(record.executablePath) · pid \(record.pid) · \(String(format: "%.1f", record.launchDuration)) s")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                            .textSelection(.enabled)
                    }
                }
                HStack(spacing: 10) {
                    Button("Export report…") { Task { await exportReport() } }
                        .disabled(state.launchHistory.isEmpty)
                    Button("Clear history", role: .destructive) { Task { await state.clearLaunchHistory() } }
                        .disabled(state.launchHistory.isEmpty)
                    Spacer()
                }
            }
            .padding(16)
        }
    }

    private func exportReport() async {
        let text = await state.exportHistoryText()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Napoleon-launch-report.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            exportConfirmation = "Report written to \(url.path)"
        } catch {
            exportConfirmation = "Export failed: \(error.localizedDescription)"
        }
    }

    // MARK: Logs

    private var logSection: some View {
        section(title: "Recent activity", icon: "waveform.path.ecg") {
            VStack(alignment: .leading, spacing: 4) {
                if state.recentLogs.isEmpty {
                    Text("No entries yet.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                ForEach(state.recentLogs) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.timeFormatter.string(from: entry.date))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 64, alignment: .leading)
                        Text(entry.level.rawValue.uppercased())
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(color(for: entry.level))
                            .frame(width: 52, alignment: .leading)
                        Text("\(entry.category): \(entry.message)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .info: return Theme.textSecondary
        case .warning: return Theme.statusYellow
        case .error: return Theme.statusRed
        case .debug: return Theme.textTertiary
        }
    }

    // MARK: Shared section wrapper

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

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
