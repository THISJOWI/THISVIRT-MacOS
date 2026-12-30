import SwiftUI
import Observation

/// Typed navigation destinations grouped by task (plan §5, Fase 2).
enum AppNavigationSection: String, CaseIterable, Identifiable, Hashable {
    case virtualMachines = "Virtual Machines"
    case overview = "Overview"
    case templates = "Templates"
    case storage = "Storage"
    case isoImages = "ISO Images"
    case networks = "Networks"
    case activity = "Activity"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .virtualMachines: "desktopcomputer"
        case .overview: "square.grid.2x2"
        case .templates: "rectangle.stack"
        case .storage: "internaldrive"
        case .isoImages: "opticaldisc"
        case .networks: "network"
        case .activity: "list.bullet.rectangle"
        }
    }

    var group: Group {
        switch self {
        case .virtualMachines, .overview, .templates: .library
        case .storage, .isoImages, .networks: .resources
        case .activity: .operations
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case library = "Library"
        case resources = "Resources"
        case operations = "Operations"
        var id: String { rawValue }
    }

    /// Compatibility bridge for the string-based `navigateToSection` command.
    init?(legacyValue: String) {
        self.init(rawValue: legacyValue)
    }
}

/// MainActor-observed navigation state. Selection is by UUID so filtering or
/// removal never leaves a stale index behind (plan §12, §14).
@MainActor
@Observable
final class AppNavigationState {
    var section: AppNavigationSection? = .virtualMachines
    var selectedVMID: UUID?

    func applyLegacySection(_ value: String?) {
        guard let value, let target = AppNavigationSection(legacyValue: value) else { return }
        section = target
    }
}

/// Task-grouped sidebar with native material and a stable 220 pt ideal column
/// (plan §5). Works with all destinations reachable from menus and keyboard.
struct AppSidebar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var section: AppNavigationSection?

    var body: some View {
        List {
            ForEach(AppNavigationSection.Group.allCases) { group in
                Section(group.rawValue) {
                    ForEach(AppNavigationSection.allCases.filter { $0.group == group }) { item in
                        Button {
                            section = item
                        } label: {
                            Label(item.rawValue, systemImage: item.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            section == item
                                ? DesignTokens.accent(for: colorScheme).opacity(0.18)
                                : Color.clear
                        )
                        .accessibilityAddTraits(section == item ? .isSelected : [])
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onMoveCommand { direction in
            let items = AppNavigationSection.allCases
            guard let index = items.firstIndex(where: { $0 == section }) else { return }
            let next: Int
            switch direction {
            case .up: next = index - 1
            case .down: next = index + 1
            default: return
            }
            if items.indices.contains(next) { section = items[next] }
        }
        .tint(DesignTokens.accent(for: colorScheme))
        .navigationTitle("THISVIRT")
        .navigationSplitViewColumnWidth(
            min: 200,
            ideal: DesignTokens.sidebarWidth,
            max: 240
        )
        .accessibilityLabel("Navigation")
    }
}
