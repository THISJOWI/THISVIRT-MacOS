import Foundation
import Domain
import Persistence
import Activity
import Storage
import AppleBackend

/// Commands accepted by the lifecycle layer (plan §12 lifecycle operation
/// contract). `restart` gracefully shuts down and starts again; force stop is
/// always a separate, explicit command.
public enum LifecycleCommand: Sendable, Equatable {
    case start
    case pause
    case resume
    case requestStop(timeout: TimeInterval = 60)
    case forceStop
    case restart(shutdownTimeout: TimeInterval = 60)

    public var journalKind: String {
        switch self {
        case .start: "vm.start"
        case .pause: "vm.pause"
        case .resume: "vm.resume"
        case .requestStop: "vm.requestStop"
        case .forceStop: "vm.forceStop"
        case .restart: "vm.restart"
        }
    }
}

public enum LifecycleError: Error, CustomStringConvertible, Equatable, Sendable {
    case vmNotLoaded(UUID)
    case vmStillRunning(UUID)
    case invalidTransition(command: String, state: RuntimeState)
    case capabilityUnavailable(String)
    case validationFailed([ValidationIssue])
    case shutdownTimeout(TimeInterval)
    case cancelled
    case backend(String)

    public var description: String {
        switch self {
        case .vmNotLoaded(let id): "Virtual machine \(id.uuidString) is not loaded."
        case .vmStillRunning(let id): "Virtual machine \(id.uuidString) is still running."
        case .invalidTransition(let command, let state):
            "Cannot \(command) while the VM is \(state.rawValue)."
        case .capabilityUnavailable(let flag): "Backend does not allow this operation (\(flag))."
        case .validationFailed(let issues):
            issues.map { "\($0.field): \($0.message)" }.joined(separator: "; ")
        case .shutdownTimeout(let seconds):
            "The guest did not shut down within \(Int(seconds)) seconds. The VM may still be running; force stop is available separately."
        case .cancelled: "Lifecycle operation was cancelled."
        case .backend(let detail): detail
        }
    }

    public var errorCategory: String {
        switch self {
        case .vmNotLoaded: "vmNotLoaded"
        case .vmStillRunning: "vmStillRunning"
        case .invalidTransition: "invalidTransition"
        case .capabilityUnavailable: "capabilityUnavailable"
        case .validationFailed: "validationFailed"
        case .shutdownTimeout: "shutdownTimeout"
        case .cancelled: "cancelled"
        case .backend: "backendFailure"
        }
    }
}

/// Observed state and capability flags for one VM (plan §9: desired state is
/// kept separate from observed state).
public struct LifecycleSnapshot: Sendable, Equatable {
    public var vmID: UUID
    public var state: RuntimeState
    public var desiredState: DesiredState
    public var capabilities: RuntimeCapabilities
    public var lastError: String?

    public init(
        vmID: UUID,
        state: RuntimeState,
        desiredState: DesiredState = .stopped,
        capabilities: RuntimeCapabilities = RuntimeCapabilities(),
        lastError: String? = nil
    ) {
        self.vmID = vmID
        self.state = state
        self.desiredState = desiredState
        self.capabilities = capabilities
        self.lastError = lastError
    }
}

/// Builds a backend runtime from a validated VZ configuration. Injected so
/// tests can drive fake state transitions without Virtualization.framework.
public typealias RuntimeFactory = @Sendable (
    VMDefinition,
    ResolvedArtifacts,
    @escaping @Sendable (RuntimeEvent) -> Void
) throws -> any VMRuntime

/// Thread-safe bridge from backend delegate callbacks into a VM's serial
/// runner actor (capability register #2: callbacks arrive on the VZ queue).
public final class LifecycleEventBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (RuntimeEvent) -> Void)?

    public init() {}

    public func setHandler(_ handler: @escaping @Sendable (RuntimeEvent) -> Void) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    public func emit(_ event: RuntimeEvent) {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(event)
    }
}

/// Serializes lifecycle commands per VM, reconciles state from backend flags
/// and delegate callbacks, and journals every outcome (plan §8 Application:
/// "Commands, per-VM serialization, progress and cancellation"; §12).
public actor VMLifecycleCoordinator {
    private let repository: VMRepository
    private let journal: OperationJournal
    private let builder: VZConfigurationBuilder
    private let makeRuntime: RuntimeFactory
    private let onUpdate: @Sendable (LifecycleSnapshot, RuntimeEvent?) -> Void
    private let leaseCoordinator: OfflineLeaseCoordinator
    private var runners: [UUID: VMRunner] = [:]

    public init(
        repository: VMRepository = VMRepository(),
        journal: OperationJournal,
        builder: VZConfigurationBuilder = VZConfigurationBuilder(),
        makeRuntime: @escaping RuntimeFactory,
        onUpdate: @escaping @Sendable (LifecycleSnapshot, RuntimeEvent?) -> Void,
        leaseCoordinator: OfflineLeaseCoordinator
    ) {
        self.repository = repository
        self.journal = journal
        self.builder = builder
        self.makeRuntime = makeRuntime
        self.onUpdate = onUpdate
        self.leaseCoordinator = leaseCoordinator
    }

    /// Validates a manifest against its artifacts and constructs a VM runtime.
    public func load(
        vmID: UUID,
        bundleRoot: URL,
        isoURL: URL?,
        additionalISOURLs: [URL] = [],
        networkAttachments: NetworkAttachmentSet = NetworkAttachmentSet()
    ) async throws -> LifecycleSnapshot {
        let definition = try repository.load(bundleRoot: bundleRoot)
        guard definition.id == vmID else {
            throw LifecycleError.backend("Manifest ID does not match catalog ID.")
        }
        let resolved = resolveVMArtifacts(
            definition: definition,
            layout: BundleLayout(root: bundleRoot),
            isoURL: isoURL,
            additionalISOURLs: additionalISOURLs,
            networkAttachments: networkAttachments
        )
        let issues = builder.validate(definition: definition, artifacts: resolved)
            .filter { $0.severity == .error && $0.field != "backend.entitlement" }
        guard issues.isEmpty else {
            throw LifecycleError.validationFailed(issues)
        }
        // Idempotent load (finding F01): never replace a runner for a VM that is
        // already loaded unless the manifest revision changed. Repeated loads
        // return the same active runtime so the quit guard and controls always
        // observe the real guest handle.
        if let existing = runners[vmID] {
            if existing.manifestRevision != definition.revision {
                // A live update or a staged change may advance the manifest
                // while the guest is running. Keep its process and console
                // attached until it has actually stopped.
                let snapshot = await existing.snapshot()
                guard snapshot.state == .stopped || snapshot.state == .failed else { return snapshot }
                runners.removeValue(forKey: vmID)
            } else {
                return await existing.snapshot()
            }
        }
        let bridge = LifecycleEventBridge()
        let runner = try await VMRunner.make(
            vmID: vmID,
            manifestRevision: definition.revision,
            makeRuntime: { _ in try self.makeRuntime(definition, resolved, bridge.emit) },
            bridge: bridge,
            journal: journal,
            onUpdate: onUpdate
        )
        runners[vmID] = runner
        return await runner.snapshot()
    }

    /// Unloads a stopped VM's runtime. A running VM must be stopped explicitly
    /// first — the coordinator never silently force-stops a guest (plan §19).
    public func unload(vmID: UUID) async throws {
        guard let runner = runners[vmID] else { return }
        let current = await runner.snapshot()
        guard current.state == .stopped || current.state == .failed else {
            throw LifecycleError.vmStillRunning(vmID)
        }
        runners.removeValue(forKey: vmID)
    }

    public func snapshot(vmID: UUID) async -> LifecycleSnapshot? {
        await runners[vmID]?.snapshot()
    }

    public func loadedVMIDs() -> [UUID] {
        Array(runners.keys)
    }

    /// Executes a command on one VM's serial actor: overlapping commands queue
    /// behind it rather than racing on VZ state transitions.
    ///
    /// Commands that mutate guest/disk state are rejected while an offline
    /// storage lease is held, so a competing start cannot race a granted lease
    /// (findings F07, F10).
    public func execute(_ command: LifecycleCommand, vmID: UUID) async throws -> LifecycleSnapshot {
        guard let runner = runners[vmID] else { throw LifecycleError.vmNotLoaded(vmID) }

        switch command {
        case .start, .pause, .resume, .requestStop, .forceStop, .restart:
            guard await leaseCoordinator.willTransition(vmID: vmID) else {
                throw LifecycleError.backend(
                    "Cannot \(command.journalKind) while an offline storage operation is in progress."
                )
            }
            do {
                let result = try await runner.execute(command)
                await leaseCoordinator.didTransition(vmID: vmID)
                return result
            } catch {
                await leaseCoordinator.didTransition(vmID: vmID)
                throw error
            }
        }

    }

    /// Console attachment for a loaded VM, if its backend supports a view.
    public func consoleAttachment(vmID: UUID) async -> (any ConsoleAttachable)? {
        runners[vmID]?.consoleAttachment
    }

    public func windowsConsole(vmID: UUID) async -> WindowsQEMU? {
        await runners[vmID]?.windowsConsole
    }

    /// Live device runtime for a loaded VM, if its backend supports it.
    public func deviceRuntime(vmID: UUID) async -> (any DeviceRuntime)? {
        runners[vmID]?.deviceRuntime
    }

    /// Checkpoint runtime for a loaded VM, if its backend supports it.
    public func checkpointRuntime(vmID: UUID) async -> (any CheckpointRuntime)? {
        runners[vmID]?.checkpointRuntime
    }
}

// MARK: - Per-VM serial runner

private actor VMRunner {
    let vmID: UUID
    private let runtime: any VMRuntime
    let consoleAttachment: (any ConsoleAttachable)?
    var windowsConsole: WindowsQEMU? { runtime as? WindowsQEMU }
    let deviceRuntime: (any DeviceRuntime)?
    let checkpointRuntime: (any CheckpointRuntime)?
    /// Revision of the manifest that built this runtime, used to detect staged
    /// next-boot changes (finding F04).
    let manifestRevision: Int
    private let journal: OperationJournal
    private let onUpdate: @Sendable (LifecycleSnapshot, RuntimeEvent?) -> Void
    private var state: RuntimeState = .stopped
    private var desiredState: DesiredState = .stopped
    private var capabilities: RuntimeCapabilities = RuntimeCapabilities()
    private var lastError: String?

    static func make(
        vmID: UUID,
        manifestRevision: Int,
        makeRuntime: @Sendable (@escaping @Sendable (RuntimeEvent) -> Void) throws -> any VMRuntime,
        bridge: LifecycleEventBridge,
        journal: OperationJournal,
        onUpdate: @escaping @Sendable (LifecycleSnapshot, RuntimeEvent?) -> Void
    ) async throws -> VMRunner {
        let runtime = try makeRuntime { event in bridge.emit(event) }
        let runner = VMRunner(
            vmID: vmID,
            manifestRevision: manifestRevision,
            runtime: runtime,
            consoleAttachment: runtime as? any ConsoleAttachable,
            deviceRuntime: runtime as? any DeviceRuntime,
            checkpointRuntime: runtime as? any CheckpointRuntime,
            journal: journal,
            onUpdate: onUpdate
        )
        await runner.attach(bridge)
        await runner.refreshFromBackend(nil)
        return runner
    }

    private init(
        vmID: UUID,
        manifestRevision: Int,
        runtime: any VMRuntime,
        consoleAttachment: (any ConsoleAttachable)?,
        deviceRuntime: (any DeviceRuntime)?,
        checkpointRuntime: (any CheckpointRuntime)?,
        journal: OperationJournal,
        onUpdate: @escaping @Sendable (LifecycleSnapshot, RuntimeEvent?) -> Void
    ) {
        self.vmID = vmID
        self.manifestRevision = manifestRevision
        self.runtime = runtime
        self.consoleAttachment = consoleAttachment
        self.deviceRuntime = deviceRuntime
        self.checkpointRuntime = checkpointRuntime
        self.journal = journal
        self.onUpdate = onUpdate
    }

    private func attach(_ bridge: LifecycleEventBridge) {
        bridge.setHandler { [weak self] event in
            Task { await self?.handleEvent(event) }
        }
    }

    func snapshot() -> LifecycleSnapshot {
        LifecycleSnapshot(
            vmID: vmID,
            state: state,
            desiredState: desiredState,
            capabilities: capabilities,
            lastError: lastError
        )
    }

    func handleEvent(_ event: RuntimeEvent) async {
        await refreshFromBackend(event)
    }

    private func refreshFromBackend(_ event: RuntimeEvent?) async {
        switch event {
        case .state(let newState, let error):
            state = newState
            lastError = error
        case .attachmentDisconnected(let detail):
            lastError = "Network attachment disconnected: \(detail)"
        case nil:
            state = await runtime.currentState()
        }
        capabilities = await runtime.capabilities()
        let current = snapshot()
        onUpdate(current, event)
    }

    /// Explicit mailbox: Swift actors do not serialize across `await`
    /// suspension points, so commands are drained strictly one at a time.
    private struct PendingCommand {
        let id: UUID
        let command: LifecycleCommand
        let continuation: CheckedContinuation<LifecycleSnapshot, Error>
    }

    private var mailbox: [PendingCommand] = []
    private var isDraining = false
    private var cancelledIDs: Set<UUID> = []
    /// The command currently being drained, so force-stop can interrupt it.
    private var currentCommandId: UUID?

    func execute(_ command: LifecycleCommand) async throws -> LifecycleSnapshot {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Force stop interrupts any in-flight shutdown/restart (finding F03).
                // It jumps the queue and cancels the current requestStop so the
                // user gets a bounded response instead of waiting for the deadline.
                if command == .forceStop {
                    if let current = currentCommandId {
                        cancelledIDs.insert(current)
                    }
                    mailbox.insert(PendingCommand(id: id, command: command, continuation: continuation), at: 0)
                } else {
                    mailbox.append(PendingCommand(id: id, command: command, continuation: continuation))
                }
                if !isDraining {
                    isDraining = true
                    Task { await drain() }
                }
            }
        } onCancel: {
            Task { await self.markCancelled(id) }
        }
    }

    private func markCancelled(_ id: UUID) {
        cancelledIDs.insert(id)
    }

    private func drain() async {
        while true {
            guard let pending = mailbox.first else {
                currentCommandId = nil
                isDraining = false
                return
            }
            mailbox.removeFirst()
            currentCommandId = pending.id
            do {
                let current = try await performJournaled(pending)
                pending.continuation.resume(returning: current)
            } catch {
                pending.continuation.resume(throwing: error)
            }
            currentCommandId = nil
        }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        cancelledIDs.contains(id)
    }

    private func performJournaled(_ pending: PendingCommand) async throws -> LifecycleSnapshot {
        let operation = OperationRecord(vmID: vmID, kind: pending.command.journalKind)
        try journal.append(operation)

        do {
            if isCancelled(pending.id) { throw LifecycleError.cancelled }
            try await perform(pending.command, cancelled: { self.isCancelled(pending.id) })
            try journal.finish(id: operation.id, outcome: .succeeded)
            let current = snapshot()
            onUpdate(current, nil)
            cancelledIDs.remove(pending.id)
            return current
        } catch {
            let issue = error as? LifecycleError ?? .backend(String(describing: error))
            // Reconcile from the backend: a failed operation may have left the
            // VM in a different state (plan §9, §12).
            state = await runtime.currentState()
            capabilities = await runtime.capabilities()
            let wasCancelled = isCancelled(pending.id) || issue == .cancelled || error is CancellationError
            do {
                try journal.finish(
                    id: operation.id,
                    outcome: wasCancelled ? .cancelled : .failed,
                    errorCategory: wasCancelled ? "cancelled" : issue.errorCategory,
                    errorDetail: issue.description
                )
            } catch {
                // Preserve the original lifecycle failure.
            }
            let current = snapshot()
            onUpdate(current, nil)
            cancelledIDs.remove(pending.id)
            if wasCancelled { throw LifecycleError.cancelled }
            throw issue
        }
    }

    // MARK: - Command implementations

    private func perform(_ command: LifecycleCommand, cancelled: @escaping () -> Bool) async throws {
        switch command {
        case .start:
            try await start(cancelled: cancelled)
        case .pause:
            try await pause()
        case .resume:
            try await resume()
        case .requestStop(let timeout):
            try await requestStop(timeout: timeout, cancelled: cancelled)
        case .forceStop:
            try await forceStop()
        case .restart(let shutdownTimeout):
            try await requestStop(timeout: shutdownTimeout, cancelled: cancelled)
            try await start(cancelled: cancelled)
        }
    }

    private func start(cancelled: @escaping () -> Bool) async throws {
        let current = await runtime.currentState()
        guard current == .stopped || current == .failed else {
            throw LifecycleError.invalidTransition(command: "start", state: current)
        }
        let caps = await runtime.capabilities()
        guard caps.canStart else {
            throw LifecycleError.capabilityUnavailable("canStart")
        }
        if cancelled() { throw LifecycleError.cancelled }
        state = .starting
        desiredState = .running
        lastError = nil
        onUpdate(snapshot(), nil)
        do {
            try await runtime.start()
        } catch {
            throw LifecycleError.backend(error.localizedDescription)
        }
        state = await runtime.currentState()
        capabilities = await runtime.capabilities()
        if state != .running {
            throw LifecycleError.backend("Start completed but the VM is \(state.rawValue).")
        }
    }

    private func pause() async throws {
        let current = await runtime.currentState()
        guard current == .running else {
            throw LifecycleError.invalidTransition(command: "pause", state: current)
        }
        let caps = await runtime.capabilities()
        guard caps.canPause else { throw LifecycleError.capabilityUnavailable("canPause") }
        state = .pausing
        desiredState = .paused
        onUpdate(snapshot(), nil)
        do { try await runtime.pause() }
        catch { throw LifecycleError.backend(error.localizedDescription) }
        state = await runtime.currentState()
        capabilities = await runtime.capabilities()
        if state != .paused {
            throw LifecycleError.backend("Pause completed but the VM is \(state.rawValue).")
        }
    }

    private func resume() async throws {
        let current = await runtime.currentState()
        guard current == .paused else {
            throw LifecycleError.invalidTransition(command: "resume", state: current)
        }
        let caps = await runtime.capabilities()
        guard caps.canResume else { throw LifecycleError.capabilityUnavailable("canResume") }
        state = .resuming
        desiredState = .running
        onUpdate(snapshot(), nil)
        do { try await runtime.resume() }
        catch { throw LifecycleError.backend(error.localizedDescription) }
        state = await runtime.currentState()
        capabilities = await runtime.capabilities()
        if state != .running {
            throw LifecycleError.backend("Resume completed but the VM is \(state.rawValue).")
        }
    }

    private func requestStop(timeout: TimeInterval, cancelled: @escaping () -> Bool) async throws {
        let current = await runtime.currentState()
        guard current == .running || current == .paused else {
            throw LifecycleError.invalidTransition(command: "requestStop", state: current)
        }
        let caps = await runtime.capabilities()
        guard caps.canRequestStop else {
            throw LifecycleError.capabilityUnavailable("canRequestStop")
        }
        desiredState = .stopped
        state = .stopping
        onUpdate(snapshot(), nil)
        do { try runtime.requestStop() }
        catch { throw LifecycleError.backend(error.localizedDescription) }

        // A timeout is NEVER reported as a successful stop: reconcile observed
        // state and offer force stop separately (plan §12).
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if cancelled() { throw LifecycleError.cancelled }
            let observed = await runtime.currentState()
            state = observed
            capabilities = await runtime.capabilities()
            onUpdate(snapshot(), nil)
            if observed == .stopped { return }
            if observed == .failed {
                throw LifecycleError.backend("Guest stopped with an error during shutdown.")
            }
            if Date() >= deadline { throw LifecycleError.shutdownTimeout(timeout) }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func forceStop() async throws {
        let current = await runtime.currentState()
        guard current != .stopped else {
            throw LifecycleError.invalidTransition(command: "forceStop", state: current)
        }
        let caps = await runtime.capabilities()
        guard caps.canStop else { throw LifecycleError.capabilityUnavailable("canStop") }
        desiredState = .stopped
        state = .stopping
        onUpdate(snapshot(), nil)
        do { try await runtime.stop() }
        catch { throw LifecycleError.backend(error.localizedDescription) }
        state = await runtime.currentState()
        capabilities = await runtime.capabilities()
        if state != .stopped {
            throw LifecycleError.backend("Force stop completed but the VM is \(state.rawValue).")
        }
    }
}
