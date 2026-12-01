import SwiftUI
import NapoleonCore

struct LibraryView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        content
            .background(Theme.background)
            .sheet(item: selectedTitleBinding) { title in
                GameDetailsView(title: title)
                    .frame(minWidth: 720, minHeight: 560)
            }
    }

    private var selectedTitleBinding: Binding<GameTitle?> {
        Binding {
            state.selectedTitleID.flatMap { id in state.titles.first { $0.id == id } }
        } set: { newValue in
            state.selectedTitleID = newValue?.id
        }
    }

    @ViewBuilder
    private var content: some View {
        if state.isScanning && state.titles.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Scanning game directory…")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.titles.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 14)], spacing: 14) {
                    ForEach(state.titles) { title in
                        GameCard(title: title)
                    }
                }
                .padding(28)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("No games discovered")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("Point Napoleon at a directory containing game builds in Settings.")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 10) {
                Button("Rescan") { Task { await state.rescan() } }
                    .disabled(state.isScanning)
                NavigationLinkSettings()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Opens the Settings scene from inside the detail view.
struct NavigationLinkSettings: View {
    var body: some View {
        Button("Open Settings…") {
            if #available(macOS 14.0, *) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } else {
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
        }
    }
}

// MARK: - Game card

struct GameCard: View {
    @Environment(AppState.self) private var state
    let title: GameTitle

    var body: some View {
        Button {
            state.selectedTitleID = title.id
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Header block with monogram
                HStack {
                    Text(String(title.name.prefix(1)).uppercased())
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Image(systemName: statusIcon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.statusColor(title.verdict.status))
                }
                .padding(16)
                .background(Theme.cardElevated)

                VStack(alignment: .leading, spacing: 6) {
                    Text(title.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(title.verdict.headline)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 2)
                    HStack(spacing: 8) {
                        StatusBadge(
                            text: title.verdict.status.label,
                            color: Theme.statusColor(title.verdict.status))
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: title.totalBytes, countStyle: .binary))
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 168)
            .card()
        }
        .buttonStyle(.plain)
        .help(title.verdict.headline)
    }

    private var statusIcon: String {
        switch title.verdict.status {
        case .supported: return "checkmark.seal"
        case .rosettaRequired: return "shippingbox"
        case .incompatibleConsole: return "xmark.octagon"
        case .incompatibleWindows: return "exclamationmark.triangle"
        case .dataOnly, .unknown: return "questionmark.circle"
        }
    }
}
