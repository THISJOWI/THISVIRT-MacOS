import Foundation
import Domain
@preconcurrency import Virtualization

/// Console view attachment seam (plan §8 Console: "Platform view bridge").
/// Keeping it a protocol lets the application and console packages bind a
/// `VZVirtualMachineView` without handling `VZVirtualMachine` directly.
public protocol ConsoleAttachable: AnyObject, Sendable {
    @MainActor
    func configureConsoleView(
        _ view: VZVirtualMachineView,
        capturesSystemKeys: Bool,
        automaticallyReconfiguresDisplay: Bool
    )
    @MainActor
    func releaseConsoleView(_ view: VZVirtualMachineView)
}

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

/// Owns a `VZVirtualMachine` and confines every access to its dedicated serial
/// queue. Queue affinity is enforced by construction — callers outside this
/// type never receive a `VZVirtualMachine` reference (capability register #2:
/// violating queue affinity traps SIGTRAP).
public final class VZMachine: @unchecked Sendable, VMRuntime, ConsoleAttachable {
    let queue: DispatchQueue
    let machine: VZVirtualMachine
    let configuration: VZVirtualMachineConfiguration
    /// Sendable box for the one MainActor view-attachment handoff. Access to
    /// `VZVirtualMachine` itself remains confined to `queue` everywhere else.
    private let viewBox: VZMachineViewBox
    private let delegate: VZMachineDelegate

    public init(configuration: VZVirtualMachineConfiguration, onEvent: @escaping @Sendable (RuntimeEvent) -> Void) {
        let queue = DispatchQueue(label: "dev.thisvirt.vm.\(UUID().uuidString)")
        self.queue = queue
        let machine = VZVirtualMachine(configuration: configuration, queue: queue)
        self.machine = machine
        self.configuration = configuration
        self.viewBox = VZMachineViewBox(machine)
        self.delegate = VZMachineDelegate(sink: EventSink(onEvent))
        queue.sync { machine.delegate = self.delegate }
    }

    /// `VZVirtualMachine` requires all access — including deallocation — on
    /// the queue passed at creation (capability register #2). Without this,
    /// releasing the runner on a Swift concurrency worker thread can cause
    /// `EXC_BAD_ACCESS` inside the framework. Delegate teardown and the final
    /// release of the machine are confined to `queue`.
    deinit {
        let queue = self.queue
        let machine = self.machine
        queue.async {
            machine.delegate = nil
            withExtendedLifetime(machine) {}
        }
    }

    /// Attaches this VM to a `VZVirtualMachineView` on the main thread.
    ///
    /// On macOS 27.0+ the Sendable `VZVirtualMachineViewAdaptor` is used; on
    /// macOS 26.0 the documented `virtualMachine` property is set directly.
    @MainActor
    public func configureConsoleView(
        _ view: VZVirtualMachineView,
        capturesSystemKeys: Bool,
        automaticallyReconfiguresDisplay: Bool
    ) {
        if #available(macOS 27.0, *) {
            view.adaptor = VZVirtualMachineViewAdaptor(virtualMachine: viewBox.machine)
        } else {
            view.virtualMachine = viewBox.machine
        }
        view.capturesSystemKeys = capturesSystemKeys
        view.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
    }

    /// Detaches the view before the VM or window goes away.
    @MainActor
    public func releaseConsoleView(_ view: VZVirtualMachineView) {
        if #available(macOS 27.0, *) { view.adaptor = nil }
        view.virtualMachine = nil
    }

    /// Current framebuffer size in pixels, for resize diagnostics.
    public func graphicsDisplaySize() async -> CGSize? {
        await withCheckedContinuation { continuation in
            queue.async {
                let display = self.machine.graphicsDevices.first?.displays.first
                continuation.resume(returning: display?.sizeInPixels)
            }
        }
    }

    public func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.machine.start { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    public func pause() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.machine.pause { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    public func resume() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.machine.resume { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// `stop(completionHandler:)` reports `Error?` rather than `Result` —
    /// normalized here at the backend boundary (capability register #3).
    public func stop() async throws {
        let error: Error? = await withCheckedContinuation { continuation in
            queue.async {
                self.machine.stop { error in continuation.resume(returning: error) }
            }
        }
        if let error { throw error }
    }

    /// Graceful guest shutdown request (ACPI via `requestStopWithError:`).
    /// Returns immediately; completion is observed via state and delegate
    /// callbacks (plan §12: "Wait for guest stop; allow cancellation of the wait").
    public func requestStop() throws {
        var caught: Error?
        queue.sync {
            do { try self.machine.requestStop() }
            catch { caught = error }
        }
        if let caught { throw caught }
    }

    public func currentState() async -> RuntimeState {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.mapState(self.machine.state))
            }
        }
    }

    public func capabilities() async -> RuntimeCapabilities {
        await withCheckedContinuation { continuation in
            queue.async {
                let machine = self.machine
                continuation.resume(returning: RuntimeCapabilities(
                    canStart: machine.canStart,
                    canStop: machine.canStop,
                    canPause: machine.canPause,
                    canResume: machine.canResume,
                    canRequestStop: machine.canRequestStop
                ))
            }
        }
    }

    /// Runs a macOS restore-image installation on the VM's serial queue,
    /// reporting `NSProgress` fraction and supporting cancellation.
    public func installMacOS(
        restoreImageURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async throws {
        let handle: MacOSInstallationHandle = await withCheckedContinuation { continuation in
            queue.async {
                let installer = VZMacOSInstaller(
                    virtualMachine: self.machine,
                    restoringFromImageAt: restoreImageURL
                )
                continuation.resume(returning: MacOSInstallationHandle(installer: installer))
            }
        }
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                progress?(handle.fractionCompleted)
                if isCancelled?() == true {
                    handle.cancel()
                    return
                }
                if handle.isFinished { return }
            }
        }
        defer { watcher.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                handle.start { error in
                    switch error {
                    case nil: continuation.resume()
                    case let error?: continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private static func mapState(_ state: VZVirtualMachine.State) -> RuntimeState {
        switch state {
        case .stopped: .stopped
        case .starting: .starting
        case .running: .running
        case .pausing: .pausing
        case .paused: .paused
        case .resuming: .resuming
        case .stopping: .stopping
        case .saving: .saving
        case .restoring: .restoring
        case .error: .failed
        @unknown default: .failed
        }
    }
}

/// Queue-confined handle to a `VZMacOSInstaller` and its progress object.
/// `@unchecked Sendable` is justified because `start` is only ever invoked on
/// the VM's serial queue, while `Progress` is safe to observe from any thread.
private final class MacOSInstallationHandle: @unchecked Sendable {
    private let installer: VZMacOSInstaller
    private let progress: Progress

    init(installer: VZMacOSInstaller) {
        self.installer = installer
        self.progress = installer.progress
    }

    var fractionCompleted: Double { progress.fractionCompleted }
    var isFinished: Bool { progress.isCancelled || progress.isFinished }
    func cancel() { progress.cancel() }
    func start(_ completion: @escaping @Sendable (Error?) -> Void) {
        installer.__install(completionHandler: completion)
    }
}

private final class VZMachineViewBox: @unchecked Sendable {
    let machine: VZVirtualMachine
    init(_ machine: VZVirtualMachine) { self.machine = machine }
}

/// Delivers backend delegate events in strict FIFO order on a serial queue,
/// so a delayed `stopped` event can never overwrite a later `running` state
/// (finding F02: event ordering is not explicitly preserved).
private final class EventSink: @unchecked Sendable {
    private let emit: @Sendable (RuntimeEvent) -> Void
    private let queue = DispatchQueue(label: "dev.thisvirt.event-sink")

    init(_ emit: @escaping @Sendable (RuntimeEvent) -> Void) {
        self.emit = emit
    }

    func send(_ event: RuntimeEvent) {
        queue.async { self.emit(event) }
    }
}

private final class VZMachineDelegate: NSObject, VZVirtualMachineDelegate {
    private let sink: EventSink

    init(sink: EventSink) {
        self.sink = sink
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        sink.send(.state(.stopped))
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        sink.send(.state(.failed, error: error.localizedDescription))
    }

    func virtualMachine(
        _ virtualMachine: VZVirtualMachine,
        networkDevice: VZNetworkDevice,
        attachmentWasDisconnectedWithError error: Error
    ) {
        sink.send(.attachmentDisconnected(error.localizedDescription))
    }
}
