import CoreGraphics
import Foundation
import Observation

/// Host-side display zoom for the VM console. Zoom is implemented by changing
/// the guest framebuffer resolution through the serialized
/// `ConsoleAttachable.setConsoleDisplaySize` pipeline: zooming in reduces the
/// framebuffer pixels so guest content appears larger, zooming out increases
/// them so more of the guest desktop fits in the view. Pointer coordinates
/// stay 1:1 with `VZVirtualMachineView` (no blurry layer scaling).
@MainActor
@Observable
public final class ConsoleZoom {
    public static let minimum: CGFloat = 0.5
    public static let maximum: CGFloat = 2.0
    public static let step: CGFloat = 0.25
    /// Initial zoom applied from the first console attachment, so the guest
    /// display starts enlarged without requiring the user to touch the menu.
    public static let defaultScale: CGFloat = 1.25

    public private(set) var scale: CGFloat
    private let initialScale: CGFloat

    public init(initialScale: CGFloat = defaultScale) {
        self.initialScale = min(max(initialScale, Self.minimum), Self.maximum)
        self.scale = self.initialScale
    }

    public var percentage: Int { Int((scale * 100).rounded()) }

    public var canZoomIn: Bool { scale < Self.maximum }
    public var canZoomOut: Bool { scale > Self.minimum }

    public func zoomIn() {
        scale = min(scale + Self.step, Self.maximum)
    }

    public func zoomOut() {
        scale = max(scale - Self.step, Self.minimum)
    }

    public func reset() {
        scale = initialScale
    }

    /// Computes the guest framebuffer size for a console view.
    /// `zoom > 1` shows fewer, larger guest pixels; `zoom < 1` shows more.
    public func pixelSize(
        for viewSize: CGSize,
        backingScaleFactor: CGFloat
    ) -> CGSize {
        let effectiveScale = backingScaleFactor / scale
        return ConsoleDisplaySizing.pixelSize(
            for: viewSize,
            scaleFactor: effectiveScale
        )
    }
}
