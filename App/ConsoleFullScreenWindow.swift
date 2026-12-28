import AppKit
import SwiftUI
import AppleBackend
import Console

/// Dedicated full-screen console window: shows only the VM framebuffer with
/// no sidebar, toolbar or detail panes, and takes keyboard focus immediately
/// so typing goes straight to the guest.
///
/// Entered from the "Full Screen" button in VMDetailView. `Cmd+W` or the
/// unobtrusive exit control returns to the main window.
@MainActor
final class ConsoleFullScreenController: NSObject {
    private var window: NSWindow?
    private var presentation: ConsolePresentation?

    func open(attachment: any ConsoleAttachable, title: String, capturesSystemKeys: Bool = true) {
        close()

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
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let consoleView = window.contentView?.firstDescendant(of: ConsoleNSView.self) {
                window.makeFirstResponder(consoleView)
            }
        }
    }

    func close() {
        guard let window else { return }
        self.window = nil
        presentation = nil
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        window.orderOut(nil)
    }
}

extension ConsoleFullScreenController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            window = nil
            presentation = nil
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
