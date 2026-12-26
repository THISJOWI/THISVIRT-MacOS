import CoreGraphics
import Foundation

/// Pure display-sizing policy for console live resize (plan §18 Phase 5:
/// "resize behavior"). `VZGraphicsDisplay.reconfigure(sizeInPixels:)` expects
/// even pixel dimensions within host-supported bounds.
public struct ConsoleDisplaySizing: Sendable, Equatable {
    public static let minimum = CGSize(width: 640, height: 400)
    public static let maximum = CGSize(width: 3840, height: 2160)
    public static let defaultScaleFactor: CGFloat = 2

    private init() {}

    /// Converts a view size in points to an even-pixel framebuffer size,
    /// clamped to supported display bounds.
    public static func pixelSize(
        for viewSize: CGSize,
        scaleFactor: CGFloat = defaultScaleFactor
    ) -> CGSize {
        let scale = min(max(scaleFactor, 1), 3)
        let width = clampEven(viewSize.width * scale, min: minimum.width, max: maximum.width)
        let height = clampEven(viewSize.height * scale, min: minimum.height, max: maximum.height)
        return CGSize(width: width, height: height)
    }

    private static func clampEven(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        let clamped = min(max(value.rounded(), lower), upper)
        let even = (clamped / 2).rounded() * 2
        return min(max(even, lower), upper)
    }
}
