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
                Button("Import Virtual Machine Bundle…") {
                    environment.importBundleFromPanel()
                }
                Button("Add ISO Image…") {
                    environment.addISOFromPanel()
                }
            }
            CommandMenu("Navigate") {
                Button("Overview") { environment.navigateToSection = "Overview" }
                    .keyboardShortcut("1")
                Button("Virtual Machines") { environment.navigateToSection = "Virtual Machines" }
                    .keyboardShortcut("2")
                Button("Activity") { environment.navigateToSection = "Activity" }
                    .keyboardShortcut("3")
            }
            CommandMenu("Console") {
                // Menu items remain available in full screen, where the main
                // window toolbar is hidden.
                Button("Zoom In") { environment.consoleZoom.zoomIn() }
                    .keyboardShortcut("+", modifiers: [.command])
                    .disabled(!environment.consoleZoom.canZoomIn)
                Button("Zoom Out") { environment.consoleZoom.zoomOut() }
                    .keyboardShortcut("-", modifiers: [.command])
                    .disabled(!environment.consoleZoom.canZoomOut)
                Button("Reset Zoom") { environment.consoleZoom.reset() }
                    .keyboardShortcut("0", modifiers: [.command])

                Divider()

                // Cmd+Esc is handled by ConsoleNSView.performKeyEquivalent so it
                // releases guest key capture before the menu can consume it.
                Button("Exit Full Screen Console") {
                    environment.consoleFullScreen.close()
                }
                .help("You can also press Cmd+Esc in the console to release keyboard capture.")
            }
        }

        Settings {
            SettingsView()
                .environment(environment)
        }
    }
}
