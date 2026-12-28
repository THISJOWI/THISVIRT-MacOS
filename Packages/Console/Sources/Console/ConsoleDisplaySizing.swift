import AppleBackend

/// Re-exported for Console callers (display-sizing policy lives in the backend
/// so explicit framebuffer reconfiguration can use the same bounds).
public typealias ConsoleDisplaySizing = AppleBackend.ConsoleDisplaySizing
