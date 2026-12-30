import AppKit
import SwiftUI
import Observation
import AppleBackend
import Application
import Console
import Application

/// Dedicated full-screen console window: shows only the VM framebuffer with
/// no sidebar, toolbar or detail panes, and takes keyboard focus immediately
/// so typing goes straight to the guest.
///
/// Entered from the "Full Screen" button in VMDetailView. Close it with macOS's
/// native traffic-light close button (or Cmd+W); `Cmd+Esc` releases keyboard
/// capture back to the host while leaving the window open.
///
/// `isOpen` lets `VMDetailView` unmount its embedded console while this window
/// is active: a `VZVirtualMachine` must never be attached to two
/// `VZVirtualMachineView` instances at the same time. Handoff is synchronized
/// through `attachment.detachConsoleView()` rather than a fixed sleep, and
/// AppKit is the single owner of the full-screen transition.
@MainActor
@Observable
final class ConsoleFullScreenController: NSObject {
    private(set) var isOpen = false
    private(set) var openVMID: UUID?
    private var window: NSWindow?
    private var presentation: ConsolePresentation?
    private var attachment: (any ConsoleAttachable)?
    private var transitionTask: Task<Void, Never>?
    private var sendGuestChord: ((ConsoleKeyChord) -> Void)?
    private weak var environment: AppEnvironment?
    /// Contextual floating bar visibility (plan §7). Shown on entry, when the
    /// pointer reaches the top 4 pt edge, or via the Show Console Tools command.
    private(set) var isBarVisible = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func revealBar() {
        isBarVisible = true
        scheduleBarHide()
    }

    func keepBarVisible() {
        hideTask?.cancel()
        hideTask = nil
        isBarVisible = true
    }

    func scheduleBarHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            isBarVisible = false
        }
    }

    func open(
        attachment: any ConsoleAttachable,
        vmID: UUID,
        title: String,
        zoom: ConsoleZoom,
        environment: AppEnvironment,
        capturesSystemKeys: Bool = true,
        automaticallyReconfiguresDisplay: Bool = true
    ) {
        close()
        transitionTask?.cancel()
        self.environment = environment
        self.attachment = attachment
        self.openVMID = vmID
        // Signal the embedded view to unmount before attaching the new one.
        isOpen = true
        transitionTask = Task { @MainActor in
            // Deterministic handoff: detach any embedded VZVirtualMachineView
            // now instead of hoping SwiftUI dismantles it within a fixed delay.
            attachment.detachConsoleView()
            guard self.isOpen, self.attachment === attachment else { return }
            self.present(
                attachment: attachment,
                vmID: vmID,
                title: title,
                zoom: zoom,
                capturesSystemKeys: capturesSystemKeys,
                automaticallyReconfiguresDisplay: automaticallyReconfiguresDisplay
            )
        }
    }

    func openWindows(runtime: WindowsQEMU, vmID: UUID, title: String, zoom: ConsoleZoom, environment: AppEnvironment) {
        close()
        self.environment = environment
        openVMID = vmID
        isOpen = true
        sendGuestChord = { chord in try? runtime.command("sendkey " + chord.qemuKeys) }
        let hosting = NSHostingController(rootView: QEMUConsoleView(runtime: runtime, zoom: zoom, upscalesToFit: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity))
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = hosting
        hosting.view.autoresizingMask = [.width, .height]
        window.setContentSize(frame.size)
        window.collectionBehavior = [.fullScreenPrimary, .canJoinAllSpaces]
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(hosting.view)
        window.toggleFullScreen(nil)
    }

    private func present(
        attachment: any ConsoleAttachable,
        vmID: UUID,
        title: String,
        zoom: ConsoleZoom,
        capturesSystemKeys: Bool,
        automaticallyReconfiguresDisplay: Bool
    ) {
        let presentation = ConsolePresentation()
        presentation.capturesSystemKeys = capturesSystemKeys
        presentation.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
        // AppKit sets the real full-screen state via didEnterFullScreenNotification.
        // Leaving isFullScreen false here avoids a second toggleFullScreen call
        // from ConsoleHostView.updateNSView during the asynchronous transition.
        presentation.grabFocusOnAttach = true
        self.presentation = presentation

        let focusController = ConsoleFocusController()
        sendGuestChord = { focusController.send($0) }
        let view = ConsoleFullScreenView(
            attachment: attachment,
            presentation: presentation,
            focusController: focusController,
            zoom: zoom,
            controller: self,
            environment: environment,
            vmID: vmID,
            title: title
        )
        let hosting = NSHostingController(rootView: view)

        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Do NOT include .fullScreen in styleMask: AppKit sets that bit only
        // after a successful transition. Creating the window with it makes
        // toggleFullScreen(nil) take the *exit* path and trap with
        // NSInternalInconsistencyException ("Must have content controller")
        // in _NSExitFullScreenTransitionController.
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = hosting
        window.collectionBehavior = [.fullScreenPrimary, .canJoinAllSpaces]
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window

        window.makeKeyAndOrderFront(nil)
        revealBar()
        // Exactly one transition request; ConsoleHostView never calls this.
        window.toggleFullScreen(nil)
        // First-responder capture is driven by didBecomeKey /
        // didEnterFullScreenNotification in ConsoleHostView.Coordinator.
    }

    func send(_ chord: ConsoleKeyChord) {
        sendGuestChord?(chord)
    }

    func close() {
        isOpen = false
        hideTask?.cancel()
        hideTask = nil
        isBarVisible = false
        transitionTask?.cancel()
        transitionTask = nil
        let window = self.window
        self.window = nil
        self.presentation = nil
        self.sendGuestChord = nil
        self.openVMID = nil
        let attachment = self.attachment
        self.attachment = nil
        // Drop the VZ view attachment before AppKit tears down the full-screen
        // window and its hosting views. Do not call toggleFullScreen followed
        // immediately by orderOut: the full-screen transition is asynchronous.
        attachment?.detachConsoleView()
        window?.close()
    }
}

extension ConsoleFullScreenController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // Also runs when the user clicks macOS's native red close button.
        // Detach the VM view before AppKit tears down the full-screen window.
        if notification.object as? NSWindow === window {
            hideTask?.cancel()
            hideTask = nil
            isBarVisible = false
            attachment?.detachConsoleView()
            window = nil
            presentation = nil
            sendGuestChord = nil
            attachment = nil
            openVMID = nil
            isOpen = false
        }
    }
}

private struct ConsoleFullScreenView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let attachment: any ConsoleAttachable
    let presentation: ConsolePresentation
    let focusController: ConsoleFocusController
    let zoom: ConsoleZoom
    let controller: ConsoleFullScreenController
    let environment: AppEnvironment?
    let vmID: UUID
    let title: String

    var body: some View {
        ZStack(alignment: .top) {
            ConsoleHostView(
                attachment: attachment,
                presentation: presentation,
                focusController: focusController,
                zoom: zoom
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Pointer reaching the top edge reveals the contextual bar
            // (plan §7) without placing controls over the guest content.
            Color.clear
                .frame(height: 8)
                .contentShape(Rectangle())
                .onHover { entering in
                    if entering { controller.keepBarVisible() }
                }
                .zIndex(1)

            if controller.isBarVisible {
                ConsoleFullScreenBar(
                    controller: controller,
                    environment: environment,
                    focusController: focusController,
                    vmID: vmID,
                    title: title
                )
                .padding(.top, 12)
                .onHover { entering in
                    if entering { controller.keepBarVisible() } else { controller.scheduleBarHide() }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controller.isBarVisible)
    }
}

/// Top-center floating bar with exit, power and tools (plan §7). Visible on
/// entry, top-edge hover or the "Show Console Tools" command; hides after 2 s.
private struct ConsoleFullScreenBar: View {
    let controller: ConsoleFullScreenController
    let environment: AppEnvironment?
    let focusController: ConsoleFocusController
    let vmID: UUID
    let title: String

    private var snapshot: LifecycleSnapshot? {
        environment?.lifecycleStore.snapshots[vmID]
    }

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text("Cmd+Esc releases keyboard focus")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            VMStateLabel(state: snapshot?.state, compact: true)
            Spacer()
            Menu {
                Button("Release Focus") { focusController.releaseFocus() }
                Divider()
                ForEach(ConsoleKeyChord.allCases, id: \.self) { chord in
                    Button(chord.rawValue) { controller.send(chord) }
                }
                Divider()
                Button("Zoom In") { environment?.activeConsoleZoom.zoomIn() }
                    .disabled(!(environment?.activeConsoleZoom.canZoomIn ?? false))
                Button("Zoom Out") { environment?.activeConsoleZoom.zoomOut() }
                    .disabled(!(environment?.activeConsoleZoom.canZoomOut ?? false))
                Button("Actual Size") { environment?.activeConsoleZoom.reset() }
            } label: {
                Label("Tools", systemImage: "slider.horizontal.3")
            }
            Menu {
                Button("Pause") { environment?.sendToSelectedVM(.pause) }
                    .disabled(snapshot?.capabilities.canPause != true)
                Button("Resume") { environment?.sendToSelectedVM(.resume) }
                    .disabled(snapshot?.capabilities.canResume != true)
                Divider()
                Button("Shut Down") { environment?.sendToSelectedVM(.requestStop(timeout: 30)) }
                    .disabled(snapshot?.capabilities.canRequestStop != true)
                Button("Force Shut Down", role: .destructive) {
                    environment?.sendToSelectedVM(.forceStop)
                }
                .disabled(snapshot?.capabilities.canStop != true)
            } label: {
                Label("Power", systemImage: "power")
            }
            Button("Exit Full Screen") { controller.close() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, DesignTokens.Spacing.s16)
        .padding(.vertical, DesignTokens.Spacing.s8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius))
        .shadow(radius: 4)
        .frame(maxWidth: 760)
        .accessibilityLabel("Console tools")
    }
}
