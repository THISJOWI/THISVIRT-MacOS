import Foundation

/// Minimal monitor-command seam for console backends that are driven by text
/// commands (the legacy QEMU Windows path). Application exposes this opaque
/// capability; the App composition binds the concrete legacy runtime.
public protocol GuestConsoleCommanding: AnyObject, Sendable {
    func command(_ command: String) throws
}
