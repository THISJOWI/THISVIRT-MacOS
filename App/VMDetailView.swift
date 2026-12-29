import SwiftUI
import AppKit
import Domain
import Persistence
import Activity
import AppleBackend
import Console
import Application

/// Lifecycle controls and operation history for one VM (plan §12 lifecycle
/// contract; §15 VM detail).
struct VMDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var windowsConsole: WindowsQEMU?
    @State private var consoleAttachment: (any ConsoleAttachable)?
    @State private var consolePresentation = ConsolePresentation()
    let focusController: ConsoleFocusController
    @Binding var showConsole: Bool
    @State private var deleteConfirmation = false
    @State private var clipboardSharing = false
    let record: CatalogVMRecord

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[record.id]
    }

    private var state: RuntimeState { snapshot?.state ?? .stopped }
    private var caps: RuntimeCapabilities { snapshot?.capabilities ?? RuntimeCapabilities() }
    private var operations: [OperationRecord] { environment.operations(for: record.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                // Only one VZVirtualMachineView may be attached to a VZMachine
                // at a time; unmount the embedded console while the dedicated
                // full-screen window is active.
                if showConsole, !environment.consoleFullScreen.isOpen, let windowsConsole {
                    VStack(alignment: .leading, spacing: 0) {
                        QEMUConsoleView(runtime: windowsConsole, zoom: environment.consoleZoom)
                            .frame(minHeight: 420)
                            .background(Color.black)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if showConsole, !environment.consoleFullScreen.isOpen, let attachment = consoleAttachment {
                    consolePane(attachment)
                }
                if let message = environment.lifecycleMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if let error = environment.lifecycleStore.lastError {
                    Label(error, systemImage: "exclamationmark.octagon")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                summary
                clipboardSection
                CheckpointPanel(record: record, state: state)
                Divider()
                history
            }
            .padding(20)
        }
        .onChange(of: showConsole) { _, shown in
            if shown { focusController.focus() }
        }
        .onChange(of: environment.clipboardSharingByVM[record.id] ?? false) { _, persisted in
            clipboardSharing = persisted
        }
        .task(id: record.id) {
            // Windows ARM64 graphics are still experimental. Keep the initial
            // Virtio scanout mode instead of resizing it as the console attaches;
            // Windows' display driver may not handle a live mode switch at boot.
            consolePresentation.automaticallyReconfiguresDisplay = ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind)
            clipboardSharing = environment.clipboardSharingByVM[record.id] ?? false
            await environment.loadVM(vmID: record.id)
            consoleAttachment = await environment.lifecycle?.consoleAttachment(vmID: record.id)
            windowsConsole = await environment.lifecycle?.windowsConsole(vmID: record.id)
        }
        .alert("Delete \(record.name)?", isPresented: $deleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            if isOwnedBundle {
                Button("Delete Bundle & Disks", role: .destructive) {
                    Task { await performDelete(deleteFiles: true) }
                }
            }
            Button("Remove from Library", role: .destructive) {
                Task { await performDelete(deleteFiles: false) }
            }
        } message: {
            Text(isOwnedBundle
                 ? "“Remove from Library” keeps the bundle and disk files on disk. “Delete Bundle & Disks” permanently erases them."
                 : "This bundle is outside the ThisVirt library; only its catalog entry will be removed.")
        }
    }

    private var isOwnedBundle: Bool {
        environment.bundleRoot(for: record).path.hasPrefix(environment.libraryRoot.path + "/")
    }

    private func performDelete(deleteFiles: Bool) async {
        do {
            try await environment.deleteVM(record: record, deleteFiles: deleteFiles)
        } catch {
            environment.lifecycleMessage = String(describing: error)
        }
    }

    private func chooseExportDestination() {
        let panel = NSOpenPanel()
        panel.title = "Export Virtual Machine"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await environment.exportVM(
                vmID: record.id,
                to: url.appendingPathComponent("\(record.name).thisvirt")
            )
        }
    }

    private var consoleControls: some View {
        HStack(spacing: 8) {
            Toggle("Show Console", isOn: $showConsole)
                .disabled(consoleAttachment == nil && windowsConsole == nil)
                .onChange(of: showConsole) { _, shown in
                    if shown { focusController.focus() }
                }
            if windowsConsole != nil {
                Button("Full Screen") {
                    Task { await environment.openConsoleFullScreen(vmID: record.id) }
                }
            }
            if consoleAttachment != nil {
                Toggle("Capture System Keys", isOn: $consolePresentation.capturesSystemKeys)
                Toggle("Auto-Resize Display", isOn: $consolePresentation.automaticallyReconfiguresDisplay)
                    .disabled(!ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind))
                    .help(!ConsolePresentation.supportsAutomaticDisplayResize(for: record.guestKind)
                          ? "Live display resizing is disabled for experimental Windows guests."
                          : "Resize the guest display to match the console window.")
                Button("Full Screen") {
                    Task { await environment.openConsoleFullScreen(vmID: record.id) }
                }
                Button(consolePresentation.hasFocus ? "Release Focus" : "Focus Console") {
                    if consolePresentation.hasFocus {
                        focusController.releaseFocus()
                    } else {
                        focusController.focus()
                    }
                }
            }
        }
        .font(.subheadline)
        .accessibilityLabel("Console presentation controls")
    }

    @ViewBuilder
    private func consolePane(_ attachment: any ConsoleAttachable) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ConsoleHostView(
                attachment: attachment,
                presentation: consolePresentation,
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
            Text(consolePresentation.hasFocus
                 ? "Console has keyboard focus — click Release Focus or press Cmd+Esc to return input to the host."
                 : "Click the console or press Focus Console to send keyboard input to the guest.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(record.name).font(.title2).fontWeight(.semibold)
                Text(record.guestLabel).foregroundStyle(.secondary)
            }
            Spacer()
            StateBadge(state: snapshot?.state)
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 8) {
            Button("Start") { Task { await environment.send(.start, vmID: record.id) } }
                .disabled(!(state == .stopped || state == .failed) || !caps.canStart)

            if state == .running {
                Button("Pause") { Task { await environment.send(.pause, vmID: record.id) } }
                    .disabled(!caps.canPause)
            }
            if state == .paused {
                Button("Resume") { Task { await environment.send(.resume, vmID: record.id) } }
                    .disabled(!caps.canResume)
            }

            Button("Shut Down") {
                Task { await environment.send(.requestStop(timeout: 30), vmID: record.id) }
            }
            .disabled(state != .running && state != .paused)

            Button("Force Stop") { Task { await environment.send(.forceStop, vmID: record.id) } }
                .disabled(state == .stopped || !caps.canStop)

            Button("Restart") {
                Task { await environment.send(.restart(shutdownTimeout: 30), vmID: record.id) }
            }
            .disabled(state != .running && state != .paused)

            Spacer()
            Button("Settings…") { environment.showConsoleDevices(vmID: record.id) }
            Button("Export…") { chooseExportDestination() }
            Button("Delete…", role: .destructive) { deleteConfirmation = true }
                .disabled(state != .stopped && state != .failed)
                .help(state == .stopped || state == .failed
                      ? "Delete this virtual machine"
                      : "Stop the virtual machine before deleting it.")
        }
        .accessibilityLabel("Virtual machine lifecycle controls")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Guest", value: record.guestLabel)
            LabeledContent("CPU", value: "\(record.cpuCount)")
            LabeledContent("Memory", value: "\(record.memoryBytes / (1024 * 1024 * 1024)) GB")
            LabeledContent("Manifest revision", value: "\(record.revision)")
            LabeledContent("Observed state", value: state.rawValue)
            if let desired = snapshot?.desiredState {
                LabeledContent("Requested state", value: desired.rawValue)
            }
            LabeledContent("Bundle", value: environment.bundleRoot(for: record).path)
        }
        .font(.subheadline)
        .textSelection(.enabled)
    }

    private var persistedClipboardSharing: Bool {
        environment.clipboardSharingByVM[record.id] ?? false
    }

    @ViewBuilder
    private var clipboardSection: some View {
        if record.guestKind == .linux {
            VStack(alignment: .leading, spacing: 16) {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Clipboard Sharing").font(.headline)
                    Toggle("Share clipboard with Linux guest (SPICE)", isOn: $clipboardSharing)
                    HStack(spacing: 8) {
                        Label(clipboardStatus, systemImage: clipboardSharing != persistedClipboardSharing
                              ? "arrow.clockwise" : (persistedClipboardSharing ? "checkmark.circle" : "minus.circle"))
                            .font(.caption)
                            .foregroundStyle(clipboardSharing != persistedClipboardSharing ? .orange : .secondary)
                        Spacer()
                        if clipboardSharing != persistedClipboardSharing {
                            Button("Apply") {
                                if !environment.setClipboardSharing(vmID: record.id, enabled: clipboardSharing) {
                                    clipboardSharing = persistedClipboardSharing
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    Text("Install and run spice-vdagent in a Linux desktop session (X11 first; Wayland depends on the compositor). The host cannot verify the guest agent, and clipboard contents are never stored. Stop and start the VM to apply changes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Divider()
            }
        }
    }

    private var clipboardStatus: String {
        if clipboardSharing != persistedClipboardSharing {
            return "Restart required to apply"
        }
        return persistedClipboardSharing ? "Configured; guest agent not verified" : "Disabled"
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Operations").font(.headline)
            if operations.isEmpty {
                Text("No lifecycle operations recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(operations) { op in
                    HStack {
                        Image(systemName: op.status == .succeeded
                              ? "checkmark.circle.fill"
                              : op.status == .cancelled ? "minus.circle" : "xmark.circle.fill")
                            .foregroundStyle(op.status == .succeeded ? .green : .orange)
                        VStack(alignment: .leading) {
                            Text(op.kind)
                            if let detail = op.errorDetail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(op.startedAt, style: .time)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
    }
}
