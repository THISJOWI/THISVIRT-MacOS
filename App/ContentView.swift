import SwiftUI

/// Main window: `NavigationSplitView` with the screen inventory from plan §15.
///
/// Phase 1 ships the navigation skeleton with placeholder detail panes so the
/// shell, keyboard navigation and window restoration can be smoke-tested.
/// Each pane is replaced by its feature phase.
struct ContentView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var section: Section? = .virtualMachines

    enum Section: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case virtualMachines = "Virtual Machines"
        case networks = "Networks"
        case storage = "Storage"
        case isoImages = "ISO Images"
        case templates = "Templates"
        case activity = "Activity"
        case settings = "Settings"

        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .overview: "square.grid.2x2"
            case .virtualMachines: "desktopcomputer"
            case .networks: "network"
            case .storage: "internaldrive"
            case .isoImages: "opticaldisc"
            case .templates: "square.stack"
            case .activity: "list.bullet.rectangle"
            case .settings: "gearshape"
            }
        }
    }

    var body: some View {
        // Note (Phase 1 API inventory): current SwiftUI SDKs no longer expose
        // `NavigationSplitView(selection:)`; selection lives on the sidebar List.
        NavigationSplitView {
            List(Section.allCases, id: \.self, selection: $section) { section in
                Label(section.rawValue, systemImage: section.systemImage)
                    .tag(section)
            }
            .navigationTitle("THISVIRT")
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            detail(for: section)
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: Bindable(environment).showCreationWizard) {
            CreationWizardView()
                .environment(environment)
        }
        .alert("Setup Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            if let error = environment.setupError {
                errorMessage = error
            }
        }
    }

    @State private var errorMessage: String?

    @ViewBuilder
    private func detail(for section: Section?) -> some View {
        switch section {
        case .virtualMachines:
            VirtualMachinesView()
        case .isoImages:
            ISOImagesView()
        case .storage:
            StorageView()
        case .networks:
            NetworksView()
        case .overview, .templates, .activity, .settings:
            ContentUnavailableView(
                section?.rawValue ?? "Select a section",
                systemImage: section?.systemImage ?? "square.grid.2x2",
                description: Text("Implemented by the feature phases of the THISVIRT master plan.")
            )
        case nil:
            ContentUnavailableView("Select a section", systemImage: "sidebar.left")
        }
    }
}

/// Settings scene placeholder (plan §15 — Settings: general, library location,
/// appearance, resource defaults and diagnostics; managed migration in Phase 10+).
struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Form {
            Section("General") {
                Text("Library location, appearance and resource defaults arrive with Phase 10.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 240)
    }
}

#Preview {
    ContentView()
        .environment(AppEnvironment.make())
}
