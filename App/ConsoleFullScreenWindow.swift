import AppKit
import SwiftUI
import Observation
import AppleBackend
import Console

/// Dedicated full-screen console window: shows only the VM framebuffer with
/// no sidebar, toolbar or detail panes, and takes keyboard focus immediately
/// so typing goes straight to the guest.
///
/// Entered from the "Full Screen" button in VMDetailView. The exit control or
/// `Cmd+Esc` returns to the main window.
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
    private var window: NSWindow?
    private var presentation: ConsolePresentation?
    private var attachment: (any ConsoleAttachable)?
    private var transitionTask: Task<Void, Never>?

    func open(attachment: any ConsoleAttachable, title: String, capturesSystemKeys: Bool = true) {
        close()
        transitionTask?.cancel()
        self.attachment = attachment
        // Signal the embedded view to unmount before attaching the new one.
        isOpen = true
        transitionTask = Task { @MainActor in
            // Deterministic handoff: detach any embedded VZVirtualMachineView
            // now instead of hoping SwiftUI dismantles it within a fixed delay.
            attachment.detachConsoleView()
            guard self.isOpen, self.attachment === attachment else { return }
            self.present(attachment: attachment, title: title, capturesSystemKeys: capturesSystemKeys)
        }
    }

    private func present(attachment: any ConsoleAttachable, title: String, capturesSystemKeys: Bool) {
        let presentation = ConsolePresentation()
        presentation.capturesSystemKeys = capturesSystemKeys
        presentation.automaticallyReconfiguresDisplay = true
        // AppKit sets the real full-screen state via didEnterFullScreenNotification.
        // Leaving isFullScreen false here avoids a second toggleFullScreen call
        // from ConsoleHostView.updateNSView during the asynchronous transition.
        presentation.grabFocusOnAttach = true
        self.presentation = presentation

        let focusController = ConsoleFocusController()
        let view = ConsoleFullScreenView(
            attachment: attachment,
            presentation: presentation,
            focusController: focusController,
            onExit: { [weak self] in self?.close() }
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

    func close() {
        isOpen = false
        transitionTask?.cancel()
        transitionTask = nil
        guard let window else { return }
        self.window = nil
        self.presentation = nil
        let attachment = self.attachment
        self.attachment = nil
        // Drop the VZ view attachment before AppKit tears down the full-screen
        // window and its hosting views. Do not call toggleFullScreen followed
        // immediately by orderOut: the full-screen transition is asynchronous.
        attachment?.detachConsoleView()
        window.close()
    }
}

extension ConsoleFullScreenController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            window = nil
            presentation = nil
            attachment = nil
            isOpen = false
        }
    }
}

private struct ConsoleFullScreenView: View {
    let attachment: any ConsoleAttachable
    let presentation: ConsolePresentation
    let focusController: ConsoleFocusController
    let onExit: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ConsoleHostView(
                attachment: attachment,
                presentation: presentation,
                focusController: focusController
            )
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Keep the exit control visible: with `capturesSystemKeys` enabled,
            // keyboard shortcuts go to the guest, so the full-screen window
            // must always offer a pointer-accessible way back. Cmd+Esc also
            // releases capture and closes this window.
            Button {
                presentation.releaseFocus()
                focusController.releaseFocus()
                onExit()
            } label: {
                Label("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.borderless)
            .padding(16)
            .accessibilityLabel("Exit full screen console")
            .help("Exit full screen (Cmd+Esc)")
        }
    }
}
