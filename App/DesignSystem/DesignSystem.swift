import SwiftUI
import Domain

/// Shared presentation tokens derived from `THISVIRT-UI-UX-PLAN.md` §8.
/// Colors use semantic system colors where possible so light/dark and
/// accessibility accent settings are respected.
enum DesignTokens {
    static let sidebarWidth: CGFloat = 220
    static let inspectorWidth: CGFloat = 280
    static let contentMargin: CGFloat = 20
    static let rowPadding: CGFloat = 12
    static let sheetPadding: CGFloat = 16
    static let cardMinWidth: CGFloat = 240
    static let cardSpacing: CGFloat = 12
    static let cardRadius: CGFloat = 10
    static let surfaceRadius: CGFloat = 6

    enum Spacing {
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
    }

    /// Indigo brand accent (#5558C9 light, #9295FF dark), used sparingly for
    /// selection and primary emphasis. Never overrides the system accent
    /// for standard controls.
    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x92 / 255, green: 0x95 / 255, blue: 0xFF / 255)
            : Color(red: 0x55 / 255, green: 0x58 / 255, blue: 0xC9 / 255)
    }

    static func stateColor(_ state: RuntimeState?) -> Color {
        guard let state else { return Color.secondary }
        switch state {
        case .running: return Color.green
        case .paused: return Color.orange
        case .failed: return Color.red
        case .stopped: return Color.secondary
        default: return Color.accentColor
        }
    }

    static func stateSymbol(_ state: RuntimeState?) -> String {
        guard let state else { return "questionmark.circle" }
        switch state {
        case .running: return "play.circle.fill"
        case .paused: return "pause.circle.fill"
        case .stopped: return "stop.circle"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    static func stateText(_ state: RuntimeState?) -> String {
        state?.rawValue ?? "State not queried"
    }

    static func memoryText(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 1 ? String(format: "%.0f GB", gb) : "\(bytes / (1024 * 1024)) MB"
    }

    static func diskText(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 1 ? String(format: "%.0f GB", gb) : "\(bytes / (1024 * 1024)) MB"
    }
}

/// Observed runtime state as text + symbol + semantic tint (plan §9 VMStateLabel).
/// A missing snapshot is shown explicitly as "State not queried" rather than
/// being conflated with `stopped`.
struct VMStateLabel: View {
    let state: RuntimeState?
    var compact: Bool = false

    var body: some View {
        Label {
            Text(DesignTokens.stateText(state))
                .lineLimit(1)
        } icon: {
            Image(systemName: DesignTokens.stateSymbol(state))
        }
        .font(compact ? .caption2 : .caption)
        .foregroundStyle(DesignTokens.stateColor(state))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("State: \(DesignTokens.stateText(state))")
    }
}

/// Backward-compatible alias while call sites migrate to `VMStateLabel`.
struct StateBadge: View {
    let state: RuntimeState?
    var body: some View { VMStateLabel(state: state) }
}

/// Name, guest system and hardware symbol (plan §9 VMIdentityView).
struct VMIdentityView: View {
    let name: String
    let guestLabel: String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "desktopcomputer")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(compact ? .subheadline : .headline)
                    .lineLimit(1)
                Text(guestLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(guestLabel)")
    }
}

/// Consistent CPU and memory allocation display (plan §9 VMResourceSummary).
struct VMResourceSummary: View {
    let cpuCount: Int
    let memoryBytes: UInt64
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            Label("\(cpuCount) vCPU", systemImage: "cpu")
            Label(DesignTokens.memoryText(memoryBytes), systemImage: "memorychip")
        }
        .font(compact ? .caption2 : .caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(cpuCount) virtual CPUs, \(DesignTokens.memoryText(memoryBytes)) memory")
    }
}

/// Empty-state surface with a primary and optional secondary action (plan §9).
struct EmptyState: View {
    let title: String
    let message: String
    let systemImage: String
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            HStack(spacing: DesignTokens.Spacing.s8) {
                if let primaryTitle, let primaryAction {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                }
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                }
            }
        }
    }
}

/// Inline recoverable feedback without automatic dismissal (plan §9).
struct InlineFeedback: View {
    enum Level {
        case info, warning, error

        var symbol: String {
            switch self {
            case .info: "info.circle"
            case .warning: "exclamationmark.triangle"
            case .error: "exclamationmark.octagon"
            }
        }

        var color: Color {
            switch self {
            case .info: .secondary
            case .warning: .orange
            case .error: .red
            }
        }
    }

    let level: Level
    let message: String
    var recoveryTitle: String? = nil
    var recoveryAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.s8) {
            Image(systemName: level.symbol)
                .foregroundStyle(level.color)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let recoveryTitle, let recoveryAction {
                Button(recoveryTitle, action: recoveryAction)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
        .padding(DesignTokens.Spacing.s8)
        .background(level.color.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.surfaceRadius))
        .accessibilityElement(children: .contain)
    }
}

/// Consistent section heading and spacing for detail panes and sheets.
struct DetailSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Fixed wizard footer with consistent navigation and progress (plan §9).
struct WizardFooter: View {
    var onCancel: () -> Void
    var onBack: (() -> Void)? = nil
    var primaryTitle: String
    var primaryEnabled: Bool = true
    var isBusy: Bool = false
    var progress: Double? = nil
    var onPrimary: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            if isBusy {
                ProgressView(value: progress)
                    .frame(maxWidth: 180)
                Text("Working…").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .disabled(isBusy)
            if let onBack {
                Button("Back", action: onBack)
                    .disabled(isBusy)
            }
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(.borderedProminent)
                .disabled(!primaryEnabled || isBusy)
                .keyboardShortcut(.defaultAction)
        }
        .padding(DesignTokens.rowPadding)
    }
}
