import Foundation
import Domain
import os
@preconcurrency import Virtualization

/// Console view attachment seam (plan §8 Console: "Platform view bridge").
/// Keeping it a protocol lets the application and console packages bind a
/// `VZVirtualMachineView` without handling `VZVirtualMachine` directly.
public protocol ConsoleAttachable: AnyObject, Sendable {
    /// Attaches the view to this VM. `automaticallyReconfiguresDisplay` requests
    /// the app's serialized resize policy (`setConsoleDisplaySize`); the native
    /// `VZVirtualMachineView.automaticallyReconfiguresDisplay` property is NOT
    /// used because its asynchronous display callback survives view handoffs
    /// and crashes (EXC_BAD_ACCESS in the callback adapter) when views are
    /// detached/recreated during full-screen transitions on macOS 27.3.
    @MainActor
    func configureConsoleView(
        _ view: VZVirtualMachineView,
        capturesSystemKeys: Bool,
        automaticallyReconfiguresDisplay: Bool
    )
    @MainActor
    func releaseConsoleView(_ view: VZVirtualMachineView)
    /// Detaches whichever view is currently attached, if any. Lets a console
    /// handoff (embedded pane → dedicated full-screen window and back) be
    /// deterministic instead of depending on SwiftUI teardown timing.
    @MainActor
    func detachConsoleView()
    /// Reconfigures the primary graphics display in pixels on the VM's queue.
    @MainActor
    func setConsoleDisplaySize(_ sizeInPixels: CGSize)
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
    /// Single cached adaptor and single active view. `VZVirtualMachineView`
    /// documents that `automaticallyReconfiguresDisplay` can only be enabled on
    /// one view targeting a `VZGraphicsDisplay` at a time; two concurrent views
    /// (e.g. during a full-screen handoff) fight over display ownership and
    /// leave the framebuffer black.
    private let attachmentState = ConsoleAttachmentState()
    private let cachedAdaptor: Any?
    private let delegate: VZMachineDelegate

    public init(configuration: VZVirtualMachineConfiguration, onEvent: @escaping @Sendable (RuntimeEvent) -> Void) {
        let queue = DispatchQueue(label: "dev.thisvirt.vm.\(UUID().uuidString)")
        self.queue = queue
        let machine = VZVirtualMachine(configuration: configuration, queue: queue)
        self.machine = machine
        self.configuration = configuration
        self.viewBox = VZMachineViewBox(machine)
        // Construct the adaptor on the VM queue so even its creation respects
        // queue affinity. Reusing one adaptor avoids accumulating independent
        // display sinks across repeated full-screen transitions.
        var adaptor: Any?
        if #available(macOS 27.0, *) {
            adaptor = queue.sync { VZVirtualMachineViewAdaptor(virtualMachine: machine) }
        }
        self.cachedAdaptor = adaptor
        self.delegate = VZMachineDelegate(sink: EventSink(onEvent))
        queue.sync { machine.delegate = self.delegate }
    }

    /// `VZVirtualMachine` requires all access — including deallocation — on
    /// the queue passed at creation (capability register #2). Without this,
    /// releasing the runner on a Swift concurrency worker thread can cause
    /// `EXC_BAD_ACCESS` inside the framework. Delegate teardown and the final
    /// release of the machine (and of the adaptor that references it) are
    /// confined to `queue`: the MainActor step detaches any still-attached view
    /// while both closures keep a strong reference, then hands final release
    /// back to the VM queue.
    deinit {
        let queue = self.queue
        let lifetime = VZMachineLifetimeBox(machine: machine, adaptor: cachedAdaptor)
        let state = self.attachmentState
        queue.async {
            lifetime.machine.delegate = nil
            Task { @MainActor in
                state.detachCurrentView()
                queue.async {
                    withExtendedLifetime(lifetime) {}
                }
            }
            withExtendedLifetime(lifetime) {}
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
        // Detach any previous view before attaching a new one. Setting
        // `automaticallyReconfiguresDisplay` on two views for the same display
        // silently disables it on one of them and can black out the framebuffer.
        if let existing = attachmentState.currentView(), existing !== view {
            detach(existing)
        }
        if #available(macOS 27.0, *) {
            if let adaptor = cachedAdaptor as? VZVirtualMachineViewAdaptor {
                view.adaptor = adaptor
            }
        } else {
            view.virtualMachine = viewBox.machine
        }
        view.capturesSystemKeys = capturesSystemKeys
        // Never enable VZ's native automaticallyReconfiguresDisplay: see
        // protocol documentation. Explicit reconfigure is driven by
        // setConsoleDisplaySize on the VM queue instead.
        _ = automaticallyReconfiguresDisplay
        attachmentState.setView(view)
    }

    /// Detaches the view before the VM or window goes away. Ignores stale
    /// detaches from a view that has already been superseded by a newer view.
    @MainActor
    public func releaseConsoleView(_ view: VZVirtualMachineView) {
        guard attachmentState.currentView() == nil || attachmentState.currentView() === view else { return }
        detach(view)
    }

    @MainActor
    public func detachConsoleView() {
        attachmentState.detachCurrentView()
    }

    @MainActor
    public func setConsoleDisplaySize(_ sizeInPixels: CGSize) {
        let displaySize = ConsoleDisplaySizing.clampedPixelSize(sizeInPixels)
        queue.async {
            guard let display = self.machine.graphicsDevices.first?.displays.first,
                  display.sizeInPixels != displaySize
            else { return }
            do {
                try display.reconfigure(sizeInPixels: displaySize)
            } catch {
                // Reconfiguration is best-effort: the guest may reject a mode
                // while switching displays. The previous framebuffer stays up.
                os_log(.default, "ThisVirt: display reconfigure to %{public}@ failed: %{public}@",
                       "\(Int(displaySize.width))x\(Int(displaySize.height))", error.localizedDescription)
            }
        }
    }

    @MainActor
    private func detach(_ view: VZVirtualMachineView) {
        if let current = attachmentState.takeView(), current !== view {
            attachmentState.setView(current)
            return
        }
        // Clear system-key capture *before* dropping the VM/adaptor:
        // a view that is still in the window must not keep capturing keys
        // during a transition.
        view.capturesSystemKeys = false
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

/// Holds the last references to the VM and its view adaptor so their final
/// release always happens on the VM's serial queue, even after a MainActor
/// view detaches.
private final class VZMachineLifetimeBox: @unchecked Sendable {
    let machine: VZVirtualMachine
    let adaptor: Any?
    init(machine: VZVirtualMachine, adaptor: Any?) {
        self.machine = machine
        self.adaptor = adaptor
    }
}

/// Lock-protected single-attachment slot. Owns the one active console view so
/// a handoff can never leave two `VZVirtualMachineView`s bound to the same
/// `VZGraphicsDisplay`, and so deinit can detach the view on the main thread
/// while keeping `VZVirtualMachine` alive on its serial queue.
private final class ConsoleAttachmentState: @unchecked Sendable {
    private let lock = NSLock()
    private var view: VZVirtualMachineView?

    func currentView() -> VZVirtualMachineView? {
        lock.lock()
        defer { lock.unlock() }
        return view
    }

    func setView(_ view: VZVirtualMachineView?) {
        lock.lock()
        self.view = view
        lock.unlock()
    }

    func takeView() -> VZVirtualMachineView? {
        lock.lock()
        defer { lock.unlock() }
        let current = view
        view = nil
        return current
    }

    @MainActor
    func detachCurrentView() {
        guard let view = takeView() else { return }
        view.capturesSystemKeys = false
        if #available(macOS 27.0, *) { view.adaptor = nil }
        view.virtualMachine = nil
    }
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
