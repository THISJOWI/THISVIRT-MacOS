import CoreGraphics
import Foundation

/// Pure display-sizing policy for console live resize and full-screen
/// transitions (plan §18 Phase 5: "resize behavior").
/// `VZGraphicsDisplay.reconfigure(sizeInPixels:)` expects even pixel dimensions
/// within host-supported bounds. Keeping the policy in the backend lets the VM
/// queue validate explicit reconfigurations without depending on the UI layer.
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
        return clampedPixelSize(CGSize(
            width: viewSize.width * scale,
            height: viewSize.height * scale
        ))
    }

    /// Clamps an already-computed pixel size to even, host-supported dimensions.
    public static func clampedPixelSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: clampEven(size.width, min: minimum.width, max: maximum.width),
            height: clampEven(size.height, min: minimum.height, max: maximum.height)
        )
    }

    private static func clampEven(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        let clamped = min(max(value.rounded(), lower), upper)
        let even = (clamped / 2).rounded() * 2
        return min(max(even, lower), upper)
    }
}
