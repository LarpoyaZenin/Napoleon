import SwiftUI
import NapoleonCore

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case dashboard, library, execution, runtimes, diagnostics

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .library: return "Library"
        case .execution: return "Execution"
        case .runtimes: return "Runtime Manager"
        case .diagnostics: return "Diagnostics"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots"
        case .library: return "square.grid.2x2"
        case .execution: return "play.circle"
        case .runtimes: return "wrench.and.screwdriver"
        case .diagnostics: return "waveform.path.ecg"
        }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var state
    @State private var selection: SidebarItem = .dashboard

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    ForEach(SidebarItem.allCases) { item in
                        Label(item.label, systemImage: item.icon)
                            .foregroundStyle(Theme.textPrimary)
                            .tag(item)
                    }
                }
                Section("Library") {
                    if state.titles.isEmpty {
                        Text(state.isScanning ? "Scanning…" : "No titles")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    } else {
                        ForEach(state.titles) { title in
                            Button {
                                state.selectedTitleID = title.id
                                selection = .library
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(Theme.statusColor(title.verdict.status))
                                        .frame(width: 6, height: 6)
                                    Text(title.name)
                                        .font(.callout)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(220)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(state.isGameDirectoryValid ? Theme.statusGreen : Theme.statusRed)
                        .frame(width: 7, height: 7)
                    Text(state.isGameDirectoryValid ? "Game directory valid" : "Game directory invalid")
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
            }
        } detail: {
            detailView
                .navigationTitle(navigationTitle)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await state.rescan() }
                        } label: {
                            Label("Rescan", systemImage: "arrow.clockwise")
                        }
                        .disabled(state.isScanning)
                        .help("Rescan the game directory")
                    }
                }
        }
        .background(Theme.background)
        .task { await state.bootstrap() }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .dashboard: DashboardView()
        case .library: LibraryView()
        case .execution: ExecutionView()
        case .runtimes: RuntimeManagerView()
        case .diagnostics: DiagnosticsView()
        }
    }

    private var navigationTitle: String {
        switch selection {
        case .dashboard: return "Dashboard"
        case .library: return "Game Library"
        case .execution: return "Execution"
        case .runtimes: return "Runtime Manager"
        case .diagnostics: return "Diagnostics"
        }
    }
}
