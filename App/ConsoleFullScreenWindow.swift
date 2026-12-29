import AppKit
import SwiftUI
import Observation
import AppleBackend
import Console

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

    func open(
        attachment: any ConsoleAttachable,
        vmID: UUID,
        title: String,
        zoom: ConsoleZoom,
        capturesSystemKeys: Bool = true,
        automaticallyReconfiguresDisplay: Bool = true
    ) {
        close()
        transitionTask?.cancel()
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
                title: title,
                zoom: zoom,
                capturesSystemKeys: capturesSystemKeys,
                automaticallyReconfiguresDisplay: automaticallyReconfiguresDisplay
            )
        }
    }

    func openWindows(runtime: WindowsQEMU, vmID: UUID, title: String, zoom: ConsoleZoom) {
        close()
        openVMID = vmID
        isOpen = true
        sendGuestChord = { chord in try? runtime.command("sendkey " + chord.qemuKeys) }
        let hosting = NSHostingController(rootView: QEMUConsoleView(runtime: runtime, zoom: zoom)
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
            zoom: zoom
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
    let attachment: any ConsoleAttachable
    let presentation: ConsolePresentation
    let focusController: ConsoleFocusController
    let zoom: ConsoleZoom

    var body: some View {
        ConsoleHostView(
            attachment: attachment,
            presentation: presentation,
            focusController: focusController,
            zoom: zoom
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
