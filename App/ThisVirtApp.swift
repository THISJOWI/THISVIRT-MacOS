import SwiftUI
import Console
import Application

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
            ConsoleCommands(environment: environment)
            CommandMenu("Navigate") {
                Button("Overview") { environment.navigateToSection = "Overview" }
                    .keyboardShortcut("1")
                Button("Virtual Machines") { environment.navigateToSection = "Virtual Machines" }
                    .keyboardShortcut("2")
                Button("Activity") { environment.navigateToSection = "Activity" }
                    .keyboardShortcut("3")
            }

        }

        Settings {
            SettingsView()
                .environment(environment)
        }
    }
}

private struct ConsoleCommands: Commands {
    let environment: AppEnvironment
    @AppStorage(QEMUGuestKeyboardLayout.defaultsKey) private var keyboardLayout = QEMUGuestKeyboardLayout.us

    private var snapshot: LifecycleSnapshot? {
        environment.consoleTargetID.flatMap { environment.lifecycleStore.snapshots[$0] }
    }

    var body: some Commands {
        CommandMenu("Virtual Machine") {
            Button("Start Up") { environment.sendToSelectedVM(.start) }
                .disabled(snapshot?.capabilities.canStart != true)
            if snapshot?.state == .paused {
                Button("Resume") { environment.sendToSelectedVM(.resume) }
                    .disabled(snapshot?.capabilities.canResume != true)
            } else {
                Button("Pause") { environment.sendToSelectedVM(.pause) }
                    .disabled(snapshot?.capabilities.canPause != true)
            }
            Button("Shut Down") { environment.sendToSelectedVM(.requestStop(timeout: 30)) }
                .disabled(snapshot?.capabilities.canRequestStop != true)
            Button("Restart") { environment.sendToSelectedVM(.restart(shutdownTimeout: 30)) }
                .disabled(snapshot?.state != .running && snapshot?.state != .paused)
            Menu("Power") {
                Button("Force Shut Down", role: .destructive) {
                    environment.sendToSelectedVM(.forceStop)
                }
                .disabled(snapshot?.capabilities.canStop != true)
            }
            Divider()
            Menu("Send Key") {
                ForEach(ConsoleKeyChord.allCases, id: \.self) { chord in
                    Button(chord.rawValue) { environment.sendConsoleKey(chord) }
                }
            }
            .disabled(snapshot?.state != .running)
            Menu("QEMU Keyboard Layout") {
                Picker("Windows layout", selection: $keyboardLayout) {
                    ForEach(QEMUGuestKeyboardLayout.allCases, id: \.self) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }
            }
            Divider()
            Button("Settings…") { environment.showConsoleDevices() }
                .disabled(environment.consoleTargetID == nil)
        }

        CommandGroup(after: .toolbar) {
            Divider()
            Button("Zoom In") { environment.consoleZoom.zoomIn() }
                .keyboardShortcut("+", modifiers: [.command])
                .disabled(!environment.consoleZoom.canZoomIn)
            Button("Zoom Out") { environment.consoleZoom.zoomOut() }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(!environment.consoleZoom.canZoomOut)
            Button("Actual Size") { environment.consoleZoom.reset() }
                .keyboardShortcut("0", modifiers: [.command])
            Button("Enter Console Full Screen") {
                if let id = environment.consoleTargetID {
                    Task { await environment.openConsoleFullScreen(vmID: id) }
                }
            }
            .disabled(snapshot?.state != .running || environment.consoleFullScreen.isOpen)
            Button("Exit Console Full Screen") { environment.consoleFullScreen.close() }
                .disabled(!environment.consoleFullScreen.isOpen)
        }
    }
}
