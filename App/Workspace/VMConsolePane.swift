import SwiftUI
import Domain
import Persistence
import AppleBackend
import Console
import Application

/// Guest framebuffer surface and console presentation controls (plan §6.3,
/// §12: single console owner per VM). Detaches while the dedicated full-screen
/// window is active so `VZVirtualMachine` is never bound to two views.
struct VMConsolePane: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord
    @Binding var showConsole: Bool
    @State private var windowsConsole: WindowsQEMU?
    @State private var consoleAttachment: (any ConsoleAttachable)?
    @State private var presentation = ConsolePresentation()
    @State private var loadError: String?

    private var focusController: ConsoleFocusController { environment.consoleFocus }
    private var state: RuntimeState { environment.lifecycleStore.snapshots[record.id]?.state ?? .stopped }
    private var hasConsole: Bool { windowsConsole != nil || consoleAttachment != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
            if hasConsole {
                if showConsole, environment.consoleFullScreen.openVMID != record.id, let windowsConsole {
                    QEMUConsoleView(runtime: windowsConsole, zoom: environment.consoleZoom)
                        .frame(minHeight: 320, maxHeight: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if showConsole, environment.consoleFullScreen.openVMID != record.id, let attachment = consoleAttachment {
                    consolePane(attachment)
                }
                consoleControls
            } else if let loadError {
                InlineFeedback(level: .error, message: loadError, recoveryTitle: "Retry") {
                    Task { await load() }
                }
            } else {
                ContentUnavailableView {
                    Label("Console Unavailable", systemImage: "display")
                } description: {
                    Text("Start the virtual machine to connect its display.")
                } actions: {
                    Button("Start Up") {
                        Task { await environment.send(.start, vmID: record.id) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(environment.lifecycleStore.snapshots[record.id]?.capabilities.canStart != true && state != .stopped)
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .onChange(of: state) { _, newState in
            if newState == .running && !hasConsole {
                Task { await load() }
            }
        }
        .onChange(of: showConsole) { _, shown in
            if shown { focusController.focus() }
        }
        .task(id: record.id) {
            presentation.automaticallyReconfiguresDisplay =
                ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind)
            await load()
        }
    }

    private func load() async {
        loadError = nil
        await environment.loadVM(vmID: record.id)
        guard !Task.isCancelled else { return }
        consoleAttachment = await environment.lifecycle?.consoleAttachment(vmID: record.id) as? any ConsoleAttachable
        windowsConsole = await environment.lifecycle?.consoleCommands(vmID: record.id) as? WindowsQEMU
        if consoleAttachment == nil && windowsConsole == nil {
            loadError = environment.lifecycleMessage
        }
    }

    private var consoleControls: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Toggle("Show Console", isOn: $showConsole)
                .onChange(of: showConsole) { _, shown in
                    if shown { focusController.focus() }
                }
            if consoleAttachment != nil {
                Toggle("Capture System Keys", isOn: $presentation.capturesSystemKeys)
                Toggle("Auto-Resize Display", isOn: $presentation.automaticallyReconfiguresDisplay)
                    .disabled(!ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind))
                    .help(!ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind)
                          ? "Live display resizing is disabled for experimental Windows guests."
                          : "Resize the guest display to match the console window.")
            }
            Button("Full Screen") {
                Task { await environment.openConsoleFullScreen(vmID: record.id) }
            }
            .disabled(state != .running && state != .paused)
            if consoleAttachment != nil {
                Button(presentation.hasFocus ? "Release Focus" : "Focus Console") {
                    if presentation.hasFocus {
                        focusController.releaseFocus()
                    } else {
                        focusController.focus()
                    }
                }
            }
            Spacer()
            Menu("Tools") {
                ForEach(ConsoleKeyChord.allCases, id: \.self) { chord in
                    Button(chord.rawValue) { sendKeys(chord) }
                }
                Divider()
                Button("Ctrl+Alt+Del") { sendKeys(.secureAttention) }
            }
            .disabled(state != .running)
        }
        .font(.subheadline)
        .accessibilityLabel("Console presentation controls")
    }

    private func sendKeys(_ chord: ConsoleKeyChord) {
        if let windowsConsole {
            try? windowsConsole.command("sendkey " + chord.qemuKeys)
        } else {
            focusController.send(chord)
        }
    }

    @ViewBuilder
    private func consolePane(_ attachment: any ConsoleAttachable) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
            ConsoleHostView(
                attachment: attachment,
                presentation: presentation,
                focusController: focusController,
                zoom: environment.consoleZoom,
                onCaptureEscape: { Task { @MainActor in focusController.releaseFocus() } }
            )
            .frame(minHeight: 320)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(.secondary.opacity(0.35), lineWidth: 1)
            )
            Text(presentation.hasFocus
                 ? "Console has keyboard focus — click Release Focus or press Cmd+Esc to return input to the host."
                 : "Click the console or press Focus Console to send keyboard input to the guest.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
