import CoreGraphics
import AppKit
import Synchronization
import Testing
import Domain
@testable import Console

/// Console focus and resize tests (plan §18 Phase 5 exit: "Keyboard, pointer
/// and resize tests pass").
struct ConsoleHostViewTests {
    @Test("Display sizing produces clamped, even pixel dimensions")
    func displaySizingClampsAndRounds() {
        let small = ConsoleDisplaySizing.pixelSize(for: CGSize(width: 100, height: 80))
        #expect(small == CGSize(width: 640, height: 400))

        let normal = ConsoleDisplaySizing.pixelSize(for: CGSize(width: 700, height: 501), scaleFactor: 2)
        #expect(normal == CGSize(width: 1400, height: 1002))

        let huge = ConsoleDisplaySizing.pixelSize(for: CGSize(width: 9000, height: 9000), scaleFactor: 3)
        #expect(huge == CGSize(width: 3840, height: 2160))
        #expect(huge.width.truncatingRemainder(dividingBy: 2) == 0)
        #expect(huge.height.truncatingRemainder(dividingBy: 2) == 0)
    }

    @Test("Scale factor is bounded to 1...3")
    func scaleFactorIsBounded() {
        #expect(ConsoleDisplaySizing.pixelSize(for: CGSize(width: 800, height: 600), scaleFactor: 0.2)
                == CGSize(width: 800, height: 600))
        #expect(ConsoleDisplaySizing.pixelSize(for: CGSize(width: 800, height: 600), scaleFactor: 99)
                == CGSize(width: 2400, height: 1800))
    }

    @MainActor
    @Test("Windows consoles keep the configured scanout instead of live resizing")
    func windowsDisplayResizePolicy() {
        #expect(ConsolePresentation.supportsAutomaticDisplayResize(for: .linux))
        #expect(!ConsolePresentation.supportsAutomaticDisplayResize(for: .windows))
    }

    @MainActor
    @Test("Presentation defaults let system keys go to the host and track focus")
    func presentationFocusState() {
        let presentation = ConsolePresentation()
        #expect(presentation.capturesSystemKeys == false)
        #expect(presentation.automaticallyReconfiguresDisplay == true)
        #expect(presentation.isFullScreen == false)

        presentation.hasFocus = true
        #expect(presentation.hasFocus)
        presentation.releaseFocus()
        #expect(!presentation.hasFocus)

        presentation.capturesSystemKeys = true
        #expect(presentation.capturesSystemKeys)
    }

    @MainActor
    @Test("ConsoleNSView accepts first responder and reports focus transitions")
    func consoleViewFocusCallback() {
        let events = Mutex<[Bool]>([])
        let view = ConsoleNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        view.onFocusChange = { focused in events.withLock { $0.append(focused) } }

        #expect(view.acceptsFirstResponder)
        #expect(view.becomeFirstResponder())
        #expect(view.resignFirstResponder())
        #expect(events.withLock { $0 } == [true, false])
    }

    @MainActor
    @Test("Held physical keys are released when the console loses focus")
    func heldKeysAreReleasedOnResign() {
        let view = ConsoleNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        guard let down = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: false, keyCode: 0
        ) else { Issue.record("Could not construct keyDown event"); return }

        view.keyDown(with: down)
        #expect(view.pressedKeyCodes.contains(0))

        _ = view.becomeFirstResponder()
        _ = view.resignFirstResponder()
        #expect(view.pressedKeyCodes.isEmpty)
    }

    @MainActor
    @Test("Cmd+Esc releases keyboard capture even when system key capture is on")
    func captureEscapeChordIsReserved() {
        let escaped = Mutex(false)
        let view = ConsoleNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        view.capturesSystemKeys = true
        view.onCaptureEscape = { escaped.withLock { $0 = true } }

        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: ConsoleKeyCode.escape
        ) else { Issue.record("Could not construct escape event"); return }

        #expect(view.performKeyEquivalent(with: event))
        #expect(escaped.withLock { $0 })
    }

    @Test("Modifier map covers both physical sides of all standard modifiers")
    func modifierMapIsComplete() {
        #expect(ConsoleKeyCode.modifierMap.count == 4)
        #expect(ConsoleKeyCode.modifierCodes == [54, 55, 56, 58, 59, 60, 61, 62])
    }

    @MainActor
    @Test("Console zoom is bounded and inverts framebuffer scale")
    func zoomIsBoundedAndInvertsPixels() {
        let zoom = ConsoleZoom()
        #expect(zoom.percentage == 125)
        let base = zoom.pixelSize(for: CGSize(width: 800, height: 600), backingScaleFactor: 2)
        #expect(base == CGSize(width: 1280, height: 960))

        zoom.zoomIn()
        #expect(zoom.percentage == 150)
        let closer = zoom.pixelSize(for: CGSize(width: 800, height: 600), backingScaleFactor: 2)
        #expect(closer.width < base.width)

        for _ in 0..<10 { zoom.zoomIn() }
        #expect(zoom.percentage == 200)
        #expect(!zoom.canZoomIn)

        for _ in 0..<20 { zoom.zoomOut() }
        #expect(zoom.percentage == 50)
        #expect(!zoom.canZoomOut)
        let wider = zoom.pixelSize(for: CGSize(width: 800, height: 600), backingScaleFactor: 2)
        #expect(wider.width > base.width)

        zoom.reset()
        #expect(zoom.percentage == 125)
    }
}
