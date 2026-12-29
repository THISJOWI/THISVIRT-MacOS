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

    func openWindows(runtime: WindowsQEMU, vmID: UUID, title: String) {
        close()
        openVMID = vmID
        isOpen = true
        sendGuestChord = { chord in try? runtime.command("sendkey " + chord.qemuKeys) }
        let hosting = NSHostingController(rootView: QEMUConsoleView(runtime: runtime)
            .frame(maxWidth: .infinity, maxHeight: .infinity))
        let window = NSWindow(contentRect: NSScreen.main?.frame ?? .zero,
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = hosting
        window.collectionBehavior = [.fullScreenPrimary, .canJoinAllSpaces]
        window.isReleasedWhenClosed = false
        window.delegate = self
        installToolbar(on: window)
        self.window = window
        window.makeKeyAndOrderFront(nil)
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
        installToolbar(on: window)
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
        self.sendGuestChord = nil
        self.openVMID = nil
        let attachment = self.attachment
        self.attachment = nil
        // Drop the VZ view attachment before AppKit tears down the full-screen
        // window and its hosting views. Do not call toggleFullScreen followed
        // immediately by orderOut: the full-screen transition is asynchronous.
        attachment?.detachConsoleView()
        window.close()
    }
}

extension ConsoleFullScreenController: NSToolbarDelegate {
    fileprivate static let secureAttentionItem = NSToolbarItem.Identifier("secureAttention")
    fileprivate static let sendKeysItem = NSToolbarItem.Identifier("sendKeys")
    fileprivate static let fullScreenItem = NSToolbarItem.Identifier("fullScreen")

    fileprivate func installToolbar(on window: NSWindow) {
        let toolbar = NSToolbar(identifier: "ThisVirtConsoleToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        window.toolbar = toolbar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.secureAttentionItem, Self.sendKeysItem, Self.fullScreenItem, .space, .flexibleSpace]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.secureAttentionItem, Self.sendKeysItem, .flexibleSpace, Self.fullScreenItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.secureAttentionItem:
            item.label = "Ctrl+Alt+Del"
            item.image = NSImage(systemSymbolName: "control", accessibilityDescription: item.label)
            item.target = self
            item.action = #selector(sendSecureAttention)
        case Self.sendKeysItem:
            item.label = "Send Keys"
            let selector = NSPopUpButton(frame: .zero, pullsDown: false)
            selector.addItem(withTitle: "Send Keys")
            for chord in ConsoleKeyChord.allCases { selector.addItem(withTitle: chord.rawValue) }
            selector.selectItem(at: 0)
            selector.target = self
            selector.action = #selector(sendSelectedKey(_:))
            item.view = selector
        case Self.fullScreenItem:
            item.label = "Full Screen"
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: item.label)
            item.target = self
            item.action = #selector(toggleConsoleFullScreen)
        default: return nil
        }
        return item
    }

    @objc private func sendSecureAttention() { sendGuestChord?(.secureAttention) }
    @objc private func sendSelectedKey(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        if ConsoleKeyChord.allCases.indices.contains(index) {
            sendGuestChord?(ConsoleKeyChord.allCases[index])
        }
        sender.selectItem(at: 0)
    }
    @objc private func toggleConsoleFullScreen() { window?.toggleFullScreen(nil) }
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
        VStack(spacing: 0) {
            ConsoleKeyboardToolbar { focusController.send($0) }
            ConsoleHostView(
                attachment: attachment,
                presentation: presentation,
                focusController: focusController,
                zoom: zoom
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
