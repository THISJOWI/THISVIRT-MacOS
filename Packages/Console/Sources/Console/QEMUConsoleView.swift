import AppKit
import SwiftUI
import AppleBackend

public enum QEMUGuestKeyboardLayout: String, CaseIterable {
    case us = "US"
    case spanish = "Spanish (Spain)"

    public static let defaultsKey = "qemuGuestKeyboardLayout"
    public static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .us
    }
}

/// The same console surface is used in the detail pane and full-screen window.
public struct QEMUConsoleView: NSViewRepresentable {
    let runtime: WindowsQEMU
    let zoom: ConsoleZoom?
    let upscalesToFit: Bool
    public init(runtime: WindowsQEMU, zoom: ConsoleZoom? = nil, upscalesToFit: Bool = true) {
        self.runtime = runtime
        self.zoom = zoom
        self.upscalesToFit = upscalesToFit
    }
    public func makeNSView(context: Context) -> QEMUFramebufferView {
        let view = QEMUFramebufferView(runtime: runtime)
        view.zoomScale = zoom?.scale ?? 1
        view.upscalesToFit = upscalesToFit
        return view
    }
    public func updateNSView(_ view: QEMUFramebufferView, context: Context) {
        view.zoomScale = zoom?.scale ?? 1
        view.upscalesToFit = upscalesToFit
    }
    public static func dismantleNSView(_ view: QEMUFramebufferView, coordinator: ()) {
        view.stopPolling()
    }
}

public final class QEMUFramebufferView: NSView {
    var upscalesToFit = true {
        didSet { needsDisplay = true }
    }
    var zoomScale: CGFloat = 1 {
        didSet { needsDisplay = true }
    }
    private let runtime: WindowsQEMU
    private var timer: Timer?
    private var framebuffer: NSImage?
    private var lastRequest = Date.distantPast
    private var framePending = false
    private var buttonMask = 0
    private var tracking: NSTrackingArea?
    private var lastFrameDate: Date?

    init(runtime: WindowsQEMU) {
        self.runtime = runtime
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public override var acceptsFirstResponder: Bool { true }
    public override var isFlipped: Bool { true }

    // Cursor rectangles let AppKit restore the host cursor automatically when
    // the pointer leaves the console or the window resigns key status.
    private static let invisibleCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
        return NSCursor(image: image, hotSpot: .zero)
    }()

    public override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: Self.invisibleCursor)
    }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopPolling()
        releaseAllKeys()
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        runtime.requestFrame()
    }
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    func stopPolling() { timer?.invalidate(); timer = nil }
    private func tick() {
        // QEMU writes a binary PPM. Ignore incomplete writes and retain the last frame.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: runtime.frameURL.path),
           let date = attributes[.modificationDate] as? Date, date != lastFrameDate,
           let data = try? Data(contentsOf: runtime.frameURL), let image = Self.decodePPM(data) {
            framePending = false
            lastFrameDate = date
            framebuffer = image
            needsDisplay = true
        }
        let elapsed = Date().timeIntervalSince(lastRequest)
        // A frame may arrive before the next capture is due. Remember that
        // it completed across timer ticks to avoid a one-second stall.
        // Screen dumps also run on QEMU's main loop, so bound their cost.
        if (!framePending && elapsed >= 1.0 / 20.0) || elapsed > 1.0 {
            framePending = true
            runtime.requestFrame()
            lastRequest = Date()
        }
    }
    private static func decodePPM(_ data: Data) -> NSImage? {
        // Only the header needs parsing. Avoid expanding the entire framebuffer
        // into a Swift array for every capture.
        let header = Array(data.prefix(64))
        var index = 0
        func token() -> String? {
            while index < header.count && header[index] <= 32 { index += 1 }
            let start = index
            while index < header.count && header[index] > 32 { index += 1 }
            guard index > start else { return nil }
            return String(bytes: header[start..<index], encoding: .ascii)
        }
        guard token() == "P6", let w = token().flatMap(Int.init),
              let h = token().flatMap(Int.init), token() == "255",
              w > 0, h > 0, w <= 4096, h <= 4096, index < header.count else { return nil }
        index += 1
        let count = w * h * 3
        guard data.count >= index + count else { return nil }
        // Core Graphics does not support every 24-bit RGB bitmap layout.
        // Expand PPM pixels to a supported 32-bit RGBA image.
        var pixels = Data(count: w * h * 4)
        pixels.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                let dst = destination.bindMemory(to: UInt8.self)
                let src = source.bindMemory(to: UInt8.self)
                for pixel in 0..<(w * h) {
                    let input = index + pixel * 3
                    let output = pixel * 4
                    dst[output] = src[input]
                    dst[output + 1] = src[input + 1]
                    dst[output + 2] = src[input + 2]
                    dst[output + 3] = 255
                }
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8,
                  bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false,
                  intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: w, height: h))
    }
    private var imageRect: NSRect {
        guard let frame = framebuffer, frame.size.width > 0, frame.size.height > 0 else { return bounds }
        let fit = min(bounds.width / frame.size.width, bounds.height / frame.size.height)
        let scale = (upscalesToFit ? fit : min(1, fit)) * zoomScale
        let size = NSSize(width: frame.size.width * scale, height: frame.size.height * scale)
        return NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
    public override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        framebuffer?.draw(in: imageRect, from: .zero, operation: .copy, fraction: 1,
                    respectFlipped: true, hints: nil)
    }
    private func move(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let r = imageRect
        guard r.width > 0, r.height > 0 else { return }
        let x = Int(max(0, min(32767, (p.x - r.minX) / r.width * 32767)))
        let y = Int(max(0, min(32767, (p.y - r.minY) / r.height * 32767)))
        runtime.movePointer(x: x, y: y)
    }
    public override func mouseMoved(with event: NSEvent) { move(event) }
    public override func mouseDragged(with event: NSEvent) { move(event) }
    public override func rightMouseDragged(with event: NSEvent) { move(event) }
    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self); move(event); buttonMask |= 1
        runtime.pointerButton("left", down: true)
    }
    public override func mouseUp(with event: NSEvent) {
        buttonMask &= ~1; runtime.pointerButton("left", down: false)
    }
    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self); move(event); buttonMask |= 4
        runtime.pointerButton("right", down: true)
    }
    public override func rightMouseUp(with event: NSEvent) {
        buttonMask &= ~4; runtime.pointerButton("right", down: false)
    }
    public override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        let button = event.scrollingDeltaY > 0 ? "wheel-up" : "wheel-down"
        runtime.pointerButton(button, down: true)
        runtime.pointerButton(button, down: false)
    }

    public override func resignFirstResponder() -> Bool {
        releaseAllKeys()
        if buttonMask & 1 != 0 { runtime.pointerButton("left", down: false) }
        if buttonMask & 4 != 0 { runtime.pointerButton("right", down: false) }
        buttonMask = 0
        return super.resignFirstResponder()
    }

    // QEMU receives physical key transitions. The guest layout determines
    // which character each key produces, including dead keys and AltGr.
    private static let keyCodes: [UInt16: String] = [
        0:"a",1:"s",2:"d",3:"f",4:"h",5:"g",6:"z",7:"x",8:"c",9:"v",
        10:"less",11:"b",12:"q",13:"w",14:"e",15:"r",16:"y",17:"t",18:"1",19:"2",
        20:"3",21:"4",22:"6",23:"5",24:"equal",25:"9",26:"7",27:"minus",
        28:"8",29:"0",30:"bracket_right",31:"o",32:"u",33:"bracket_left",
        34:"i",35:"p",36:"ret",37:"l",38:"j",39:"apostrophe",40:"k",
        41:"semicolon",42:"backslash",43:"comma",44:"dot",45:"n",46:"m",
        47:"slash",48:"tab",49:"spc",50:"grave_accent",51:"backspace",53:"esc",
        54:"meta_r",55:"meta_l",56:"shift",58:"alt",59:"ctrl",60:"shift_r",
        61:"alt_r",62:"ctrl_r",
        115:"home",116:"pgup",117:"delete",119:"end",121:"pgdn",
        123:"left",124:"right",125:"down",126:"up",
        122:"f1",120:"f2",99:"f3",118:"f4",96:"f5",97:"f6",98:"f7",
        100:"f8",101:"f9",109:"f10",103:"f11",111:"f12"
    ]
    private var pressedKeys: [UInt16: String] = [:]

    private func press(_ code: UInt16) {
        guard pressedKeys[code] == nil, let key = Self.keyCodes[code] else { return }
        pressedKeys[code] = key
        runtime.keyboardKey(key, down: true)
    }

    private func typeCharacter(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.control, .command]).isEmpty,
              let text = event.characters, text.count == 1, let character = text.first,
              let stroke = QEMUKeyboardTranslation.stroke(for: character, layout: .current)
        else { return false }
        let code = event.keyCode
        guard pressedKeys[code] == nil else { return true }
        let modifiers = pressedKeys.values.filter { ["shift", "shift_r", "alt", "alt_r"].contains($0) }
        for key in modifiers { runtime.keyboardKey(key, down: false) }
        let shift = character.isLetter && event.modifierFlags.contains(.capsLock) ? !stroke.shift : stroke.shift
        if shift { runtime.keyboardKey("shift", down: true) }
        if stroke.altGr { runtime.keyboardKey("alt_r", down: true) }
        runtime.keyboardKey(stroke.key, down: true)
        if stroke.altGr { runtime.keyboardKey("alt_r", down: false) }
        if shift { runtime.keyboardKey("shift", down: false) }
        for key in modifiers { runtime.keyboardKey(key, down: true) }
        pressedKeys[code] = stroke.key
        return true
    }

    private func release(_ code: UInt16) {
        guard let key = pressedKeys.removeValue(forKey: code) else { return }
        runtime.keyboardKey(key, down: false)
    }

    private func releaseAllKeys() {
        for code in pressedKeys.keys.sorted(by: { $0 < 54 && $1 >= 54 }) {
            release(code)
        }
    }

    public override func keyDown(with event: NSEvent) {
        if !typeCharacter(event) { press(event.keyCode) }
    }

    public override func keyUp(with event: NSEvent) {
        release(event.keyCode)
    }

    public override func flagsChanged(with event: NSEvent) {
        if event.keyCode == 57 {
            runtime.keyboardKey("caps_lock", down: true)
            runtime.keyboardKey("caps_lock", down: false)
        } else if pressedKeys[event.keyCode] != nil {
            release(event.keyCode)
        } else {
            press(event.keyCode)
        }
    }
}
