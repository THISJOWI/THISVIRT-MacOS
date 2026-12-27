import CoreGraphics
import AppKit
import Synchronization
import Testing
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
}
