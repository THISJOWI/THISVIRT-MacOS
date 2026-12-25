import SwiftUI

/// Application entry point.
///
/// Phase 1 (Foundation) provides the native shell only: windows, navigation
/// and dependency assembly. Feature screens land with their phases
/// (creation wizard in Phase 3, lifecycle in Phase 4, console in Phase 5, ...).
@main
struct ThisVirtApp: App {
    @State private var environment = AppEnvironment.make()

    var body: some Scene {
        WindowGroup("THISVIRT") {
            ContentView()
                .environment(environment)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Virtual Machine…") {
                    environment.showCreationWizard = true
                }
                .keyboardShortcut("n")
            }
        }

        Settings {
            SettingsView()
                .environment(environment)
        }
    }
}
