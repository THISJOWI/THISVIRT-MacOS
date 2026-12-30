import SwiftUI

/// Appearance preference persisted with AppStorage (plan §6.5, Fase 7).
/// Defaults to the system appearance; affects defaults globally, never a VM.
enum AppearancePreference: String, CaseIterable, Identifiable {
    static let storageKey = "dev.thisvirt.appearance"

    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Global application settings with real content only (plan §6.5, Fase 7).
/// Library location is informational: changing it requires an unspecified
/// migration flow and is intentionally not offered here.
struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(AppearancePreference.storageKey) private var appearance = AppearancePreference.system
    @State private var category: Category = .general

    private enum Category: String, CaseIterable, Identifiable {
        case general = "General"
        case appearance = "Appearance"
        case about = "About"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintbrush"
            case .about: "info.circle"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Category.allCases, id: \.self, selection: $category) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 160, ideal: 190)
        } detail: {
            Form {
                switch category {
                case .general: generalPane
                case .appearance: appearancePane
                case .about: aboutPane
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 640, height: 440)
    }

    private var generalPane: some View {
        Section("Library") {
            LabeledContent("Location", value: environment.libraryRoot.path)
                .textSelection(.enabled)
            LabeledContent("Host", value: environment.hostSummary)
                .textSelection(.enabled)
            LabeledContent("Virtual Machines", value: "\(environment.vms.count)")
        }
    }

    private var appearancePane: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearance) {
                ForEach(AppearancePreference.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .accessibilityLabel("Application appearance")
            Text("Follows the system by default. Applies to all THISVIRT windows.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var aboutPane: some View {
        Section("About ThisVirt") {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
            LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
            LabeledContent("Minimum host", value: "macOS 26.0 (Apple Silicon)")
        }
    }
}
