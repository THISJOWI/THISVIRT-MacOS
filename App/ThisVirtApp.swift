import SwiftUI

/// Application entry point.
///
/// Phase 3 wires the creation wizard and Phase 4 connects lifecycle controls
/// and the quit guard; later phases add console, storage and networking.
@main
struct ThisVirtApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment = AppEnvironment.make()
    @State private var terminationController = AppTerminationController()

    var body: some Scene {
        WindowGroup("THISVIRT") {
            ContentView()
                .environment(environment)
                .task {
                    terminationController.environment = environment
                    appDelegate.controller = terminationController
                }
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
