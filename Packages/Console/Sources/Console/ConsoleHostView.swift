import SwiftUI
import AppKit
import Observation
import Virtualization
import Domain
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
    /// Reflects the full-screen state of the window hosting this console view.
    /// Observation only: AppKit owns full-screen transitions. Writing this
    /// property previously made `updateNSView` call `toggleFullScreen` in
    /// response to *other* windows' full-screen notifications, causing
    /// nested/oscillating transitions and black frames.
    public private(set) var isFullScreen = false
    public var hasFocus = false
    /// When true, the console view becomes first responder as soon as it is
    /// attached (used by the dedicated full-screen console window).
    public var grabFocusOnAttach = false
    public var displaySizeInPixels: CGSize?

    public init() {}

    /// Windows ARM64 remains experimental and may not handle live virtio display
    /// mode changes during boot. Keep its configured scanout size until support
    /// is verified on a real guest.
    public static func supportsAutomaticDisplayResize(for guestKind: GuestKind) -> Bool {
        guestKind != .windows
    }

    public func releaseFocus() {
        hasFocus = false
    }

    fileprivate func setFullScreen(_ value: Bool) {
        isFullScreen = value
    }
}

public enum ConsoleKeyChord: String, CaseIterable, Sendable {
    case secureAttention = "Ctrl+Alt+Del"
    case taskManager = "Ctrl+Shift+Esc"
    case switchWindow = "Alt+Tab"
    case escape = "Esc"

    public var qemuKeys: String {
        switch self {
        case .secureAttention: "ctrl-alt-delete"
        case .taskManager: "ctrl-shift-esc"
        case .switchWindow: "alt-tab"
        case .escape: "esc"
        }
    }

    var physicalKeys: ([UInt16], UInt16) {
        switch self {
        case .secureAttention: ([59, 58], 117)
        case .taskManager: ([59, 56], 53)
        case .switchWindow: ([58], 48)
        case .escape: ([], 53)
        }
    }
}

/// Lets UI controls explicitly leave console focus (keyboard-only escape).
@MainActor
@Observable
public final class ConsoleFocusController {
    public private(set) var focusRequest: UUID?
    public private(set) var releaseRequest: UUID?
    public private(set) var chordRequest: (id: UUID, chord: ConsoleKeyChord)?

    public func send(_ chord: ConsoleKeyChord) {
        chordRequest = (UUID(), chord)
    }

    public init() {}

    public func focus() {
        focusRequest = UUID()
    }

    public func releaseFocus() {
        releaseRequest = UUID()
    }
}

/// Physical (HID / virtual key code) constants. VZVirtualMachineView translates
/// `NSEvent.keyCode` into USB HID key usages, so key translation is independent
/// of the host keyboard layout: the guest chooses its own layout. Never derive
/// guest keys from `NSEvent.characters`.
public enum ConsoleKeyCode {
    public static let escape: UInt16 = 53

    public static let leftShift: UInt16 = 56
    public static let rightShift: UInt16 = 60
    public static let leftControl: UInt16 = 59
    public static let rightControl: UInt16 = 62
    public static let leftOption: UInt16 = 58
    public static let rightOption: UInt16 = 61
    public static let leftCommand: UInt16 = 55
    public static let rightCommand: UInt16 = 54

    /// (Modifier flag, left physical key code, right physical key code)
    public static let modifierMap: [(NSEvent.ModifierFlags, UInt16, UInt16)] = [
        (.command, leftCommand, rightCommand),
        (.shift, leftShift, rightShift),
        (.control, leftControl, rightControl),
        (.option, leftOption, rightOption)
    ]

    public static let modifierCodes: Set<UInt16> = Set(modifierMap.flatMap { [$0.1, $0.2] })
}

/// `VZVirtualMachineView` subclass that tracks physical key state, reports
/// first-responder changes, and offers a reliable host escape chord.
///
/// Clicking the view explicitly takes first responder: inside a SwiftUI
/// `ScrollView` the enclosing scroll view can otherwise keep keyboard focus
/// and swallow keystrokes before they reach the guest.
public final class ConsoleNSView: VZVirtualMachineView {
    public var onFocusChange: (@Sendable (Bool) -> Void)?
    public var onCaptureEscape: (@Sendable () -> Void)?
    var onMoveToWindow: (@Sendable () -> Void)?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?()
    }

    /// Physical key codes currently held down by the guest.
    var pressedKeyCodes: Set<UInt16> = []
    var lastModifierFlags: NSEvent.ModifierFlags = []

    /// Number of physical keys currently tracked as held (diagnostics).
    public var heldKeyCount: Int { pressedKeyCodes.count }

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
        releasePressedKeys()
        if result { onFocusChange?(false) }
        return result
    }

    public override func keyDown(with event: NSEvent) {
        pressedKeyCodes.insert(UInt16(event.keyCode))
        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        pressedKeyCodes.remove(UInt16(event.keyCode))
        super.keyUp(with: event)
    }

    public override func flagsChanged(with event: NSEvent) {
        updatePressedModifiers(from: event)
        super.flagsChanged(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Reserved escape chord (Cmd+Esc). AppKit dispatches local key
        // equivalents to the view before menu commands, so this works even
        // while capturesSystemKeys is enabled.
        if event.modifierFlags.contains(.command),
           !event.modifierFlags.contains(.control),
           !event.modifierFlags.contains(.option),
           UInt16(event.keyCode) == ConsoleKeyCode.escape {
            releasePressedKeys()
            onCaptureEscape?()
            return true
        }
        guard capturesSystemKeys,
              window?.isKeyWindow == true,
              window?.firstResponder === self
        else { return false }
        return super.performKeyEquivalent(with: event)
    }

    public func sendChord(_ chord: ConsoleKeyChord) {
        guard let window else { return }
        releasePressedKeys()
        let (modifiers, key) = chord.physicalKeys
        var flags: NSEvent.ModifierFlags = []
        func event(_ type: NSEvent.EventType, _ code: UInt16) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                             timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil,
                             characters: "", charactersIgnoringModifiers: "",
                             isARepeat: false, keyCode: code)
        }
        func flag(_ code: UInt16) -> NSEvent.ModifierFlags {
            switch code {
            case 59: .control
            case 58: .option
            case 56: .shift
            default: []
            }
        }
        for code in modifiers {
            flags.insert(flag(code))
            if let e = event(.flagsChanged, code) { super.flagsChanged(with: e) }
        }
        if let e = event(.keyDown, key) { super.keyDown(with: e) }
        if let e = event(.keyUp, key) { super.keyUp(with: e) }
        for code in modifiers.reversed() {
            flags.remove(flag(code))
            if let e = event(.flagsChanged, code) { super.flagsChanged(with: e) }
        }
    }

    /// Sends key-up for every key still held by the guest and clears modifier
    /// state. Called on focus loss, window deactivation, capture release and
    /// before detaching the view so keys never get stuck in the guest.
    public func releasePressedKeys() {
        guard let window else {
            pressedKeyCodes.removeAll()
            lastModifierFlags = []
            return
        }
        // Release every modifier the guest still believes is down. VZ's HID
        // translation reads `keyCode` from flagsChanged to know which physical
        // modifier key was released, so synthesize one event per held modifier.
        var remainingFlags = lastModifierFlags
        for (flag, left, right) in ConsoleKeyCode.modifierMap where remainingFlags.contains(flag) {
            let code = pressedKeyCodes.contains(right) ? right : left
            remainingFlags.remove(flag)
            if let event = NSEvent.keyEvent(
                with: .flagsChanged,
                location: .zero,
                modifierFlags: remainingFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: code
            ) {
                super.flagsChanged(with: event)
            }
        }
        for code in pressedKeyCodes where !ConsoleKeyCode.modifierCodes.contains(code) {
            if let event = NSEvent.keyEvent(
                with: .keyUp,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: code
            ) {
                super.keyUp(with: event)
            }
        }
        pressedKeyCodes.removeAll()
        lastModifierFlags = []
    }

    private func updatePressedModifiers(from event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let code = UInt16(event.keyCode)
        for (flag, left, right) in ConsoleKeyCode.modifierMap {
            guard flags.contains(flag) != lastModifierFlags.contains(flag) else { continue }
            let matchesEvent = code == left || code == right
            let target = matchesEvent ? code : left
            if flags.contains(flag) {
                pressedKeyCodes.insert(target)
            } else {
                pressedKeyCodes.remove(target)
                if matchesEvent { pressedKeyCodes.remove(left); pressedKeyCodes.remove(right) }
            }
        }
        lastModifierFlags = flags
    }
}

/// SwiftUI bridge embedding Apple's console view (plan §8 Console: "Embed VZ
/// view, focus, resize and full-screen presentation"; §18 Phase 5).
public struct ConsoleHostView: NSViewRepresentable {
    public let attachment: any ConsoleAttachable
    public let presentation: ConsolePresentation
    public let focusController: ConsoleFocusController?
    public let zoom: ConsoleZoom?
    public var onFocusChange: (@Sendable (Bool) -> Void)?
    public var onCaptureEscape: (@Sendable () -> Void)?

    public init(
        attachment: any ConsoleAttachable,
        presentation: ConsolePresentation,
        focusController: ConsoleFocusController? = nil,
        zoom: ConsoleZoom? = nil,
        onFocusChange: (@Sendable (Bool) -> Void)? = nil,
        onCaptureEscape: (@Sendable () -> Void)? = nil
    ) {
        self.attachment = attachment
        self.presentation = presentation
        self.focusController = focusController
        self.zoom = zoom
        self.onFocusChange = onFocusChange
        self.onCaptureEscape = onCaptureEscape
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(attachment: attachment, presentation: presentation, zoom: zoom)
    }

    public func makeNSView(context: Context) -> ConsoleNSView {
        let view = ConsoleNSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        view.autoresizingMask = [.width, .height]
        context.coordinator.attach(
            view,
            onFocusChange: onFocusChange,
            onCaptureEscape: onCaptureEscape
        )
        return view
    }

    public func updateNSView(_ nsView: ConsoleNSView, context: Context) {
        // Read zoom.scale here so SwiftUI calls updateNSView on zoom changes.
        let zoomScale = zoom?.scale
        context.coordinator.update(
            nsView,
            capturesSystemKeys: presentation.capturesSystemKeys,
            automaticallyReconfiguresDisplay: presentation.automaticallyReconfiguresDisplay,
            zoomScale: zoomScale,
            focusRequest: focusController?.focusRequest,
            releaseRequest: focusController?.releaseRequest,
            chordRequest: focusController?.chordRequest,
            onFocusChange: onFocusChange,
            onCaptureEscape: onCaptureEscape
        )
    }

    public static func dismantleNSView(_ nsView: ConsoleNSView, coordinator: Coordinator) {
        coordinator.detach(nsView)
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let attachment: any ConsoleAttachable
        private let presentation: ConsolePresentation
        private let zoom: ConsoleZoom?
        private weak var view: ConsoleNSView?
        private var observers: [NSObjectProtocol] = []
        private var handledFocusRequest: UUID?
        private var handledReleaseRequest: UUID?
        private var handledChordRequest: UUID?
        private var desiredCapturesSystemKeys = false
        private var desiredAutoResize = true
        private var isFullScreenTransitioning = false
        private var wantsFocus = false
        private var onFocusChange: (@Sendable (Bool) -> Void)?
        private var onCaptureEscape: (@Sendable () -> Void)?
        private var resizeTask: Task<Void, Never>?

        init(
            attachment: any ConsoleAttachable,
            presentation: ConsolePresentation,
            zoom: ConsoleZoom?
        ) {
            self.attachment = attachment
            self.presentation = presentation
            self.zoom = zoom
        }

        func attach(
            _ view: ConsoleNSView,
            onFocusChange: (@Sendable (Bool) -> Void)?,
            onCaptureEscape: (@Sendable () -> Void)?
        ) {
            self.view = view
            self.onFocusChange = onFocusChange
            self.onCaptureEscape = onCaptureEscape
            self.desiredCapturesSystemKeys = presentation.capturesSystemKeys
            self.desiredAutoResize = presentation.automaticallyReconfiguresDisplay
            self.wantsFocus = presentation.grabFocusOnAttach

            view.onFocusChange = { [weak presentation] focused in
                onFocusChange?(focused)
                Task { @MainActor in presentation?.hasFocus = focused }
            }
            view.onCaptureEscape = { [weak self] in
                Task { @MainActor in self?.releaseConsoleCapture() }
            }
            view.onMoveToWindow = { [weak self] in
                Task { @MainActor in self?.syncDisplaySize() }
            }
            attachment.configureConsoleView(
                view,
                capturesSystemKeys: presentation.capturesSystemKeys,
                automaticallyReconfiguresDisplay: presentation.automaticallyReconfiguresDisplay
            )

            let center = NotificationCenter.default
            // Notification is not Sendable and NSWindow properties are
            // MainActor-isolated, so extract a Sendable ObjectIdentifier for
            // the posting window before dispatching back to MainActor.
            let windowID: @Sendable (Notification) -> ObjectIdentifier? = { note in
                guard let window = note.object as? NSWindow else { return nil }
                return ObjectIdentifier(window)
            }
            observers = [
                center.addObserver(
                    forName: NSWindow.willEnterFullScreenNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.beginFullScreenTransition()
                    }
                },
                center.addObserver(
                    forName: NSWindow.didEnterFullScreenNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.endFullScreenTransition(entering: true)
                    }
                },
                center.addObserver(
                    forName: NSWindow.willExitFullScreenNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.beginFullScreenTransition()
                    }
                },
                center.addObserver(
                    forName: NSWindow.didExitFullScreenNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.endFullScreenTransition(entering: false)
                    }
                },
                center.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.handleWindowResignedKey()
                    }
                },
                center.addObserver(
                    forName: NSWindow.didBecomeKeyNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.tryGrabFocusIfNeeded()
                    }
                },
                center.addObserver(
                    forName: NSApplication.didResignActiveNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.handleWindowResignedKey() }
                },
                center.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: view, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.scheduleResizeSync() }
                },
                center.addObserver(
                    forName: NSWindow.didChangeBackingPropertiesNotification,
                    object: nil, queue: .main
                ) { [weak self] note in
                    let id = windowID(note)
                    Task { @MainActor in
                        guard self?.isOwnWindow(id) == true else { return }
                        self?.scheduleResizeSync()
                    }
                }
            ]
            if presentation.grabFocusOnAttach {
                tryGrabFocusIfNeeded()
            }
            syncDisplaySize()
        }

        func update(
            _ view: ConsoleNSView,
            capturesSystemKeys: Bool,
            automaticallyReconfiguresDisplay: Bool,
            zoomScale: CGFloat?,
            focusRequest: UUID?,
            releaseRequest: UUID?,
            chordRequest: (id: UUID, chord: ConsoleKeyChord)?,
            onFocusChange: (@Sendable (Bool) -> Void)?,
            onCaptureEscape: (@Sendable () -> Void)?
        ) {
            self.onFocusChange = onFocusChange
            self.onCaptureEscape = onCaptureEscape
            self.desiredCapturesSystemKeys = capturesSystemKeys
            self.desiredAutoResize = automaticallyReconfiguresDisplay

            view.onFocusChange = { [weak presentation] focused in
                onFocusChange?(focused)
                Task { @MainActor in presentation?.hasFocus = focused }
            }
            view.onCaptureEscape = { [weak self] in
                Task { @MainActor in self?.releaseConsoleCapture() }
            }
            view.capturesSystemKeys = capturesSystemKeys
            // Display sizing is driven exclusively by our coalesced,
            // queue-serialized setConsoleDisplaySize policy (not VZ's native
            // automaticallyReconfiguresDisplay callback).
            _ = zoomScale
            syncDisplaySize()

            if let chordRequest, chordRequest.id != handledChordRequest {
                handledChordRequest = chordRequest.id
                view.sendChord(chordRequest.chord)
            }

            // Full-screen state is driven exclusively by AppKit notifications
            // for this view's window. Never call toggleFullScreen from here.
            if let focusRequest, focusRequest != handledFocusRequest {
                handledFocusRequest = focusRequest
                wantsFocus = true
                tryGrabFocusIfNeeded()
            }
            if let releaseRequest, releaseRequest != handledReleaseRequest {
                handledReleaseRequest = releaseRequest
                releaseConsoleCapture()
            }
        }

        func releaseFocus() {
            releaseConsoleCapture()
        }

        func detach(_ view: ConsoleNSView) {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            resizeTask?.cancel()
            resizeTask = nil
            // Send pending key-ups to the guest *before* detaching the VM.
            view.releasePressedKeys()
            view.onMoveToWindow = nil
            attachment.releaseConsoleView(view)
            self.view = nil
        }

        // MARK: - Full-screen transitions

        private func isOwnWindow(_ id: ObjectIdentifier?) -> Bool {
            guard let id, let window = view?.window else { return false }
            return ObjectIdentifier(window) == id
        }

        private func beginFullScreenTransition() {
            isFullScreenTransitioning = true
            wantsFocus = wantsFocus || (view?.window?.firstResponder === view)
            // Keys held while AppKit recreates the window layer would never
            // produce a keyUp in the guest.
            view?.releasePressedKeys()
        }

        private func endFullScreenTransition(entering: Bool) {
            presentation.setFullScreen(entering)
            isFullScreenTransitioning = false
            view?.capturesSystemKeys = desiredCapturesSystemKeys
            syncDisplaySize()
            // Re-establish capture after the window has settled in its new
            // screen/collection behavior; makeFirstResponder during the
            // transition itself can be discarded by AppKit.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 80_000_000)
                self?.tryGrabFocusIfNeeded()
            }
        }

        // MARK: - Focus and keyboard capture

        private func tryGrabFocusIfNeeded() {
            guard wantsFocus, !isFullScreenTransitioning,
                  let view, let window = view.window, window.isKeyWindow
            else { return }
            window.makeFirstResponder(view)
            wantsFocus = false
        }

        private func handleWindowResignedKey() {
            view?.releasePressedKeys()
            if presentation.hasFocus { presentation.releaseFocus() }
        }

        private func releaseConsoleCapture() {
            view?.releasePressedKeys()
            view?.window?.makeFirstResponder(nil)
            wantsFocus = false
            presentation.releaseFocus()
            onCaptureEscape?()
        }

        // MARK: - Display sizing

        private func scheduleResizeSync() {
            resizeTask?.cancel()
            resizeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let self, !self.isFullScreenTransitioning else { return }
                self.syncDisplaySize()
            }
        }

        private func syncDisplaySize() {
            guard let view, let window = view.window,
                  view.bounds.width > 0, view.bounds.height > 0,
                  desiredAutoResize
            else { return }
            let scale = window.backingScaleFactor
            let pixels = zoom.map {
                $0.pixelSize(for: view.bounds.size, backingScaleFactor: scale)
            } ?? ConsoleDisplaySizing.pixelSize(for: view.bounds.size, scaleFactor: scale)
            presentation.displaySizeInPixels = pixels
            attachment.setConsoleDisplaySize(pixels)
        }
    }
}
