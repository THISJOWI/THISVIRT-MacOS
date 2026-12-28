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
/// `VZVirtualMachineView` instances at the same time.
@MainActor
@Observable
final class ConsoleFullScreenController: NSObject {
    private(set) var isOpen = false
    private var window: NSWindow?
    private var presentation: ConsolePresentation?

    func open(attachment: any ConsoleAttachable, title: String, capturesSystemKeys: Bool = true) {
        close()
        // Signal the embedded view to unmount before attaching the new one.
        isOpen = true
        Task { @MainActor in
            // Wait one runloop turn for SwiftUI to dismantle the embedded
            // ConsoleHostView and release its VZVirtualMachineView.
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard self.isOpen else { return }
            self.present(attachment: attachment, title: title, capturesSystemKeys: capturesSystemKeys)
        }
    }

    private func present(attachment: any ConsoleAttachable, title: String, capturesSystemKeys: Bool) {
        let presentation = ConsolePresentation()
        presentation.capturesSystemKeys = capturesSystemKeys
        presentation.automaticallyReconfiguresDisplay = true
        presentation.isFullScreen = true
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
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .fullScreen],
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
        window.toggleFullScreen(nil)
        // Take first responder once the full-screen transition settles.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, self.isOpen, self.window === window,
                  let consoleView = window.contentView?.firstDescendant(of: ConsoleNSView.self)
            else { return }
            window.makeFirstResponder(consoleView)
        }
    }

    func close() {
        isOpen = false
        guard let window else { return }
        self.window = nil
        presentation = nil
        // Do not call toggleFullScreen(nil) followed immediately by orderOut:
        // the full-screen transition is asynchronous and can dismantle the
        // ConsoleHostView while AppKit is still using it. `close()` lets
        // AppKit exit full screen and tear down the view in order.
        window.close()
    }
}

extension ConsoleFullScreenController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            window = nil
            presentation = nil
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
            // must always offer a pointer-accessible way back.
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
        }
    }
}

private extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T { return match }
            if let match = subview.firstDescendant(of: type) { return match }
        }
        return nil
    }
}
