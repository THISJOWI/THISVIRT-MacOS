import SwiftUI
import AppKit
import Observation
import Virtualization
import AppleBackend

/// Console presentation state (plan §18 Phase 5: focus, full screen, system
/// key capture and resize).
@MainActor
@Observable
public final class ConsolePresentation {
    /// Forward system hot keys (e.g. Cmd+Tab) to the guest instead of the host.
    public var capturesSystemKeys = false
    /// Reconfigure the guest display live as the host view resizes.
    public var automaticallyReconfiguresDisplay = true
    public var isFullScreen = false
    public var hasFocus = false
    /// When true, the console view becomes first responder as soon as it is
    /// attached (used by the dedicated full-screen console window).
    public var grabFocusOnAttach = false
    public var displaySizeInPixels: CGSize?

    public init() {}

    public func releaseFocus() {
        hasFocus = false
    }
}

/// Lets UI controls explicitly leave console focus (keyboard-only escape).
@MainActor
@Observable
public final class ConsoleFocusController {
    public private(set) var focusRequest: UUID?
    public private(set) var releaseRequest: UUID?

    public init() {}

    public func focus() {
        focusRequest = UUID()
    }

    public func releaseFocus() {
        releaseRequest = UUID()
    }
}

/// `VZVirtualMachineView` subclass that reports first-responder changes so
/// keyboard-only users can see and leave console focus.
///
/// Clicking the view explicitly takes first responder: inside a SwiftUI
/// `ScrollView` the enclosing scroll view can otherwise keep keyboard focus
/// and swallow keystrokes before they reach the guest.
public final class ConsoleNSView: VZVirtualMachineView {
    public var onFocusChange: (@Sendable (Bool) -> Void)?

    public override var acceptsFirstResponder: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    public override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onFocusChange?(true) }
        return result
    }

    public override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onFocusChange?(false) }
        return result
    }
}

/// SwiftUI bridge embedding Apple's console view (plan §8 Console: "Embed VZ
/// view, focus, resize and full-screen presentation"; §18 Phase 5).
public struct ConsoleHostView: NSViewRepresentable {
    public let attachment: any ConsoleAttachable
    public let presentation: ConsolePresentation
    public let focusController: ConsoleFocusController?
    public var onFocusChange: (@Sendable (Bool) -> Void)?

    public init(
        attachment: any ConsoleAttachable,
        presentation: ConsolePresentation,
        focusController: ConsoleFocusController? = nil,
        onFocusChange: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.attachment = attachment
        self.presentation = presentation
        self.focusController = focusController
        self.onFocusChange = onFocusChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(attachment: attachment, presentation: presentation)
    }

    public func makeNSView(context: Context) -> ConsoleNSView {
        let view = ConsoleNSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        view.autoresizingMask = [.width, .height]
        context.coordinator.attach(view, onFocusChange: onFocusChange)
        return view
    }

    public func updateNSView(_ nsView: ConsoleNSView, context: Context) {
        context.coordinator.update(
            nsView,
            capturesSystemKeys: presentation.capturesSystemKeys,
            automaticallyReconfiguresDisplay: presentation.automaticallyReconfiguresDisplay,
            isFullScreen: presentation.isFullScreen,
            focusRequest: focusController?.focusRequest,
            releaseRequest: focusController?.releaseRequest,
            onFocusChange: onFocusChange
        )
    }

    public static func dismantleNSView(_ nsView: ConsoleNSView, coordinator: Coordinator) {
        coordinator.detach(nsView)
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let attachment: any ConsoleAttachable
        private let presentation: ConsolePresentation
        private weak var view: ConsoleNSView?
        private var observers: [NSObjectProtocol] = []
        private var lastFullScreenRequested = false
        private var handledFocusRequest: UUID?
        private var handledReleaseRequest: UUID?

        init(attachment: any ConsoleAttachable, presentation: ConsolePresentation) {
            self.attachment = attachment
            self.presentation = presentation
        }

        func attach(
            _ view: ConsoleNSView,
            onFocusChange: (@Sendable (Bool) -> Void)?
        ) {
            self.view = view
            view.onFocusChange = { [weak presentation] focused in
                onFocusChange?(focused)
                Task { @MainActor in presentation?.hasFocus = focused }
            }
            attachment.configureConsoleView(
                view,
                capturesSystemKeys: presentation.capturesSystemKeys,
                automaticallyReconfiguresDisplay: presentation.automaticallyReconfiguresDisplay
            )
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: NSWindow.didEnterFullScreenNotification,
                    object: nil,
                    queue: .main
                ) { [weak presentation] _ in
                    Task { @MainActor in presentation?.isFullScreen = true }
                },
                center.addObserver(
                    forName: NSWindow.didExitFullScreenNotification,
                    object: nil,
                    queue: .main
                ) { [weak presentation] _ in
                    Task { @MainActor in presentation?.isFullScreen = false }
                }
            ]
            if presentation.grabFocusOnAttach {
                Task { @MainActor [weak view] in
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard let view, view.window != nil else { return }
                    view.window?.makeFirstResponder(view)
                }
            }
        }

        func update(
            _ view: ConsoleNSView,
            capturesSystemKeys: Bool,
            automaticallyReconfiguresDisplay: Bool,
            isFullScreen: Bool,
            focusRequest: UUID?,
            releaseRequest: UUID?,
            onFocusChange: (@Sendable (Bool) -> Void)?
        ) {
            view.onFocusChange = { [weak presentation] focused in
                onFocusChange?(focused)
                Task { @MainActor in presentation?.hasFocus = focused }
            }
            view.capturesSystemKeys = capturesSystemKeys
            view.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay

            if isFullScreen != lastFullScreenRequested {
                lastFullScreenRequested = isFullScreen
                if view.window?.styleMask.contains(.fullScreen) != isFullScreen {
                    view.window?.toggleFullScreen(nil)
                }
            }
            if let focusRequest, focusRequest != handledFocusRequest {
                handledFocusRequest = focusRequest
                view.window?.makeFirstResponder(view)
            }
            if let releaseRequest, releaseRequest != handledReleaseRequest {
                handledReleaseRequest = releaseRequest
                releaseFocus()
            }
        }

        func releaseFocus() {
            view?.window?.makeFirstResponder(nil)
        }

        func detach(_ view: ConsoleNSView) {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            attachment.releaseConsoleView(view)
            self.view = nil
        }

    }
}
