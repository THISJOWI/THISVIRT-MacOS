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
                // Phase 3 wires the creation wizard here (VM-01).
                Button("New Virtual Machine…") {}
                    .disabled(true)
                    .keyboardShortcut("n")
            }
        }

        Settings {
            SettingsView()
                .environment(environment)
        }
    }
}
