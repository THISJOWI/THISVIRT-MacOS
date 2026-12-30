import SwiftUI

/// Main window: task-grouped `NavigationSplitView` with typed destinations
/// (plan §5, Fase 1–2). Workspace windows are separate and identified by VM ID.
struct ContentView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openWindow) private var openWindow
    @State private var navigation = AppNavigationState()
    @AppStorage(AppearancePreference.storageKey) private var appearance = AppearancePreference.system
    @State private var errorMessage: String?

    var body: some View {
        NavigationSplitView {
            AppSidebar(section: $navigation.section)
        } detail: {
            detail(for: navigation.section)
        }
        .frame(minWidth: 900, minHeight: 560)
        .preferredColorScheme(appearance.colorScheme)
        .sheet(isPresented: Bindable(environment).showCreationWizard) {
            CreationWizardView()
                .environment(environment)
        }
        .alert("Setup Error", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: environment.navigateToSection, initial: true) { _, value in
            guard let value else { return }
            navigation.applyLegacySection(value)
            environment.navigateToSection = nil
        }
        .onChange(of: environment.workspaceRequestID) { _, id in
            guard let id else { return }
            openWindow(value: VMWorkspaceID(vmID: id))
            environment.workspaceRequestID = nil
        }
        .task {
            if let error = environment.setupError {
                errorMessage = error
            }
        }
    }

    @ViewBuilder
    private func detail(for section: AppNavigationSection?) -> some View {
        switch section {
        case .virtualMachines:
            VirtualMachinesView()
        case .overview:
            OverviewView()
        case .templates:
            TemplatesView()
        case .storage:
            StorageView()
        case .isoImages:
            ISOImagesView()
        case .networks:
            NetworksView()
        case .activity:
            ActivityView()
        case nil:
            ContentUnavailableView("Select a section", systemImage: "sidebar.left")
        }
    }
}

#Preview {
    ContentView()
        .environment(AppEnvironment.make())
}
