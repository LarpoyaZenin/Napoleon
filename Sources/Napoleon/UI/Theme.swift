import SwiftUI
import NapoleonCore

/// Napoleon design system. Dark, restrained, precise.
enum Theme {
    // Accent is user-selectable in Settings; defaults to a desaturated cyan.
    static let accentKey = "napoleon.accent"
    static var accent: Color {
        switch UserDefaults.standard.string(forKey: accentKey) ?? "cyan" {
        case "indigo": return Color(red: 0.55, green: 0.57, blue: 0.96)
        case "violet": return Color(red: 0.72, green: 0.55, blue: 0.96)
        case "green": return Color(red: 0.42, green: 0.80, blue: 0.62)
        default: return Color(red: 0.42, green: 0.76, blue: 0.87)
        }
    }

    static let background = Color(red: 0.043, green: 0.047, blue: 0.062)
    static let card = Color(red: 0.078, green: 0.086, blue: 0.110)
    static let cardElevated = Color(red: 0.102, green: 0.110, blue: 0.140)
    static let border = Color.white.opacity(0.07)
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.55)
    static let textTertiary = Color.white.opacity(0.35)

    static let statusGreen = Color(red: 0.42, green: 0.80, blue: 0.55)
    static let statusYellow = Color(red: 0.86, green: 0.75, blue: 0.35)
    static let statusRed = Color(red: 0.90, green: 0.45, blue: 0.42)
    static let statusGray = Color.white.opacity(0.35)

    static func statusColor(_ status: CompatibilityStatus) -> Color {
        switch status {
        case .supported: return statusGreen
        case .rosettaRequired: return statusYellow
        case .incompatibleConsole: return statusRed
        case .incompatibleWindows: return statusYellow
        case .dataOnly: return statusGray
        case .unknown: return statusGray
        }
    }
}

// MARK: Card modifier

struct CardStyle: ViewModifier {
    var elevated = false

    func body(content: Content) -> some View {
        content
            .background(elevated ? Theme.cardElevated : Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }
}

extension View {
    func card(elevated: Bool = false) -> some View {
        modifier(CardStyle(elevated: elevated))
    }
}

// MARK: Small reusable atoms

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

struct KeyValueRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .font(.system(size: 12, design: .default))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.vertical, 3)
    }
}

extension Color {
    static let napoleonAccent = Theme.accent
}
