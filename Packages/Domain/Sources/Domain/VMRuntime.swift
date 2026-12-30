import Foundation

/// Capability flags observed from the backend for one VM (plan §12 lifecycle
/// contract: "Use the VM's capability flags and delegate callbacks to reconcile
/// state").
public struct RuntimeCapabilities: Sendable, Equatable {
    public var canStart: Bool
    public var canStop: Bool
    public var canPause: Bool
    public var canResume: Bool
    public var canRequestStop: Bool

    public init(
        canStart: Bool = false,
        canStop: Bool = false,
        canPause: Bool = false,
        canResume: Bool = false,
        canRequestStop: Bool = false
    ) {
        self.canStart = canStart
        self.canStop = canStop
        self.canPause = canPause
        self.canResume = canResume
        self.canRequestStop = canRequestStop
    }
}

/// Backend-independent runtime interface (plan §7, §8: "small backend
/// interface ... for testing and isolation of Apple API usage").
public protocol VMRuntime: Sendable {
    func start() async throws
    func pause() async throws
    func resume() async throws
    func stop() async throws
    func requestStop() throws
    func currentState() async -> RuntimeState
    func capabilities() async -> RuntimeCapabilities
}

/// Events emitted by the backend to the application layer.
public enum RuntimeEvent: Sendable {
    case state(RuntimeState, error: String? = nil)
    case attachmentDisconnected(String)
}

