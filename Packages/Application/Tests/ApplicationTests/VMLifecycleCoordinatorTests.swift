import Foundation
import Synchronization
import Testing
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
@testable import Application

/// Registry factory that injects the fake runtime without Virtualization.framework.
private final class FakeBackendFactory: BackendFactory, @unchecked Sendable {
    let id = BackendIdentifier.vz
    private let onMake: @Sendable (@escaping @Sendable (RuntimeEvent) -> Void) -> any VMRuntime

    init(onMake: @escaping @Sendable (@escaping @Sendable (RuntimeEvent) -> Void) -> any VMRuntime) {
        self.onMake = onMake
    }

    func capabilities(for definition: VMDefinition) -> [CapabilityReport] { [] }
    func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] { [] }
    func makeRuntime(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        onEvent: @escaping @Sendable (RuntimeEvent) -> Void
    ) throws -> any VMRuntime {
        onMake(onEvent)
    }
}

/// Controllable backend for lifecycle tests (plan §8: "Fake backend state
/// transitions"; §18 Phase 4: "Repeated lifecycle tests and failure recovery").
private final class FakeRuntime: VMRuntime, @unchecked Sendable {
    private struct State {
        var state: RuntimeState = .stopped
        var caps = RuntimeCapabilities(
            canStart: true, canStop: true, canPause: true, canResume: true, canRequestStop: true
        )
        var calls: [String] = []
        var inFlight = 0
        var maxInFlight = 0
        var stopDelay: TimeInterval = 0
        var failsStart = false
    }

    private let state: Mutex<State> = Mutex(State())
    private let onEvent: @Sendable (RuntimeEvent) -> Void

    init(onEvent: @escaping @Sendable (RuntimeEvent) -> Void) {
        self.onEvent = onEvent
    }

    var callLog: [String] { state.withLock { $0.calls } }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func configure(stopDelay: TimeInterval = 0, failsStart: Bool = false) {
        state.withLock {
            $0.stopDelay = stopDelay
            $0.failsStart = failsStart
        }
    }

    private func begin(_ call: String) {
        state.withLock {
            $0.calls.append(call)
            $0.inFlight += 1
            $0.maxInFlight = max($0.maxInFlight, $0.inFlight)
        }
    }

    private func end() {
        state.withLock { $0.inFlight -= 1 }
    }

    private func setState(_ next: RuntimeState, emit: Bool = true) {
        state.withLock {
            $0.state = next
            $0.caps = RuntimeCapabilities(
                canStart: next == .stopped || next == .failed,
                canStop: next != .stopped,
                canPause: next == .running,
                canResume: next == .paused,
                canRequestStop: next == .running || next == .paused
            )
        }
        if emit { onEvent(.state(next)) }
    }

    func emitUnexpectedFailure(_ detail: String) {
        setState(.failed, emit: false)
        onEvent(.state(.failed, error: detail))
    }

    func start() async throws {
        begin("start")
        defer { end() }
        try await Task.sleep(nanoseconds: 20_000_000)
        if state.withLock({ $0.failsStart }) {
            setState(.failed)
            throw NSError(domain: "Fake", code: 1, userInfo: [NSLocalizedDescriptionKey: "start refused"])
        }
        setState(.running)
    }

    func pause() async throws {
        begin("pause")
        defer { end() }
        try await Task.sleep(nanoseconds: 20_000_000)
        setState(.paused)
    }

    func resume() async throws {
        begin("resume")
        defer { end() }
        try await Task.sleep(nanoseconds: 20_000_000)
        setState(.running)
    }

    func requestStop() throws {
        begin("requestStop")
        defer { end() }
        setState(.stopping)
        let delay = state.withLock { $0.stopDelay }
        if delay > 0 {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                self.setState(.stopped)
            }
        } else {
            setState(.stopped)
        }
    }

    func stop() async throws {
        begin("stop")
        defer { end() }
        try await Task.sleep(nanoseconds: 20_000_000)
        setState(.stopped)
    }

    func currentState() async -> RuntimeState {
        state.withLock { $0.state }
    }

    func capabilities() async -> RuntimeCapabilities {
        state.withLock { $0.caps }
    }
}

private final class UpdateLog: @unchecked Sendable {
    private struct Log {
        var snapshots: [LifecycleSnapshot] = []
        var events: [RuntimeEvent] = []
    }
    private let log: Mutex<Log> = Mutex(Log())

    func append(_ snapshot: LifecycleSnapshot) {
        log.withLock { $0.snapshots.append(snapshot) }
    }

    func append(_ event: RuntimeEvent) {
        log.withLock { $0.events.append(event) }
    }

    func allEvents() -> [RuntimeEvent] {
        log.withLock { $0.events }
    }
}

/// Lifecycle tests (plan §18 Phase 4 exit: "Repeated lifecycle tests and
/// failure recovery"; §12 lifecycle operation contract).
struct VMLifecycleCoordinatorTests {
    private struct Context {
        let root: URL
        let catalog: CatalogStore
        let journal: OperationJournal
        let vmID = UUID()
        let fake: FakeRuntime
        let coordinator: VMLifecycleCoordinator
        let updates: UpdateLog
        let layout: BundleLayout

        init(stopDelay: TimeInterval = 0, failsStart: Bool = false) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-lifecycle-test-\(UUID().uuidString)")
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            journal = OperationJournal(catalog: catalog)
            let updates = UpdateLog()
            self.updates = updates

            let library = root.appendingPathComponent("Library")
            let bundle = library.appendingPathComponent("Test.thisvirt")
            layout = BundleLayout(root: bundle)
            try layout.makeDirectories()
            let diskID = UUID()
            try ArtifactStore().createSparseRawImage(
                at: layout.diskURL(diskID: diskID),
                sizeBytes: 4 * 1024 * 1024
            )
            try VZEFIVariableStoreFactory().createEFIVariableStore(at: layout.efiVariablesURL)
            let definition = VMDefinition(
                id: vmID,
                name: "Test",
                guest: GuestProfile(kind: .linux, label: "Linux"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
                disks: [DiskAttachment(diskID: diskID)],
                adapters: [NetworkAdapter(mode: .nat)]
            )
            try VMRepository().save(definition, bundleRoot: layout.root)

            let eventSink = Mutex<(@Sendable (RuntimeEvent) -> Void)?>(nil)
            let fake = FakeRuntime { event in
                eventSink.withLock { $0?(event) }
            }
            fake.configure(stopDelay: stopDelay, failsStart: failsStart)
            self.fake = fake

            let leaseCoordinator = OfflineLeaseCoordinator()
            let registry = BackendRegistry()
            try registry.register(FakeBackendFactory { onEvent in
                eventSink.withLock { $0 = onEvent }
                return fake
            })
            let coordinator = VMLifecycleCoordinator(
                journal: journal,
                registry: registry,
                onUpdate: { snapshot, event in
                    Task {
                        await updates.append(snapshot)
                        if let event { await updates.append(event) }
                    }
                },
                leaseCoordinator: leaseCoordinator
            )
            self.coordinator = coordinator
            _ = try await coordinator.load(vmID: vmID, bundleRoot: layout.root, isoURL: nil)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("Repeated start, pause, resume, shut down and force stop stay consistent")
    func repeatedLifecycle() async throws {
        let context = try await Context()
        defer { context.cleanup() }

        let start = try await context.coordinator.execute(.start, vmID: context.vmID)
        #expect(start.state == .running)
        #expect(start.desiredState == .running)

        let pause = try await context.coordinator.execute(.pause, vmID: context.vmID)
        #expect(pause.state == .paused)
        #expect(pause.desiredState == .paused)

        let resume = try await context.coordinator.execute(.resume, vmID: context.vmID)
        #expect(resume.state == .running)

        let shutdown = try await context.coordinator.execute(.requestStop(timeout: 2), vmID: context.vmID)
        #expect(shutdown.state == .stopped)
        #expect(shutdown.desiredState == .stopped)

        _ = try await context.coordinator.execute(.start, vmID: context.vmID)
        let forced = try await context.coordinator.execute(.forceStop, vmID: context.vmID)
        #expect(forced.state == .stopped)

        #expect(context.fake.callLog == ["start", "pause", "resume", "requestStop", "start", "stop"])
        let entries = try context.journal.records(vmID: context.vmID, limit: 20)
        #expect(entries.count == 6)
        #expect(entries.allSatisfy { $0.status == .succeeded })
        #expect(Set(entries.map(\.kind)) == Set([
            "vm.start", "vm.pause", "vm.resume", "vm.requestStop", "vm.forceStop"
        ]))
    }

    @Test("A manifest bound to an unregistered backend fails explicitly on load")
    func unregisteredBackendFailsLoad() async throws {
        let context = try await Context()
        defer { context.cleanup() }

        var definition = try VMRepository().load(bundleRoot: context.layout.root)
        definition.backendID = .thisVirtVMM
        try VMRepository().save(definition, bundleRoot: context.layout.root)

        do {
            _ = try await context.coordinator.load(
                vmID: context.vmID,
                bundleRoot: context.layout.root,
                isoURL: nil
            )
            Issue.record("Expected unknown backend rejection")
        } catch BackendRegistryError.unknownIdentifier(let id) {
            #expect(id == .thisVirtVMM)
        }
    }

    @Test("Commands for one VM are serialized and never overlap on the backend")
    func commandsAreSerialized() async throws {
        let context = try await Context()
        defer { context.cleanup() }

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    _ = try? await context.coordinator.execute(.start, vmID: context.vmID)
                }
            }
        }

        #expect(context.fake.callLog.filter { $0 == "start" }.count == 1)
        #expect(context.fake.maxInFlight <= 1)
        let starts = try context.journal.records(vmID: context.vmID, limit: 20)
            .filter { $0.kind == "vm.start" }
        #expect(starts.filter { $0.status == .succeeded }.count == 1)
        #expect(starts.filter { $0.status == .failed }.count == 4)
        #expect(starts.filter { $0.status == .failed }.allSatisfy {
            $0.errorCategory == "invalidTransition"
        })
    }

    @Test("A graceful shutdown timeout keeps the observed running state")
    func shutdownTimeoutDoesNotAssumeStopped() async throws {
        let context = try await Context(stopDelay: 30)
        defer { context.cleanup() }
        _ = try await context.coordinator.execute(.start, vmID: context.vmID)

        do {
            _ = try await context.coordinator.execute(.requestStop(timeout: 0.4), vmID: context.vmID)
            Issue.record("Expected a shutdown timeout")
        } catch LifecycleError.shutdownTimeout {
            // expected
        }

        let observed = await context.coordinator.snapshot(vmID: context.vmID)
        // Reconciled from the backend: stopping, not falsely marked stopped.
        #expect(observed?.state == .stopping)
        let failure = try #require(try context.journal.records(vmID: context.vmID)
            .first { $0.kind == "vm.requestStop" })
        #expect(failure.status == .failed)
        #expect(failure.errorCategory == "shutdownTimeout")

        let stopped = try await context.coordinator.execute(.forceStop, vmID: context.vmID)
        #expect(stopped.state == .stopped)
        try await context.coordinator.unload(vmID: context.vmID)
        #expect(await context.coordinator.loadedVMIDs().isEmpty)
    }

    @Test("Cancelling the shutdown wait records a cancelled outcome")
    func cancelledShutdownWait() async throws {
        let context = try await Context(stopDelay: 30)
        defer { context.cleanup() }
        _ = try await context.coordinator.execute(.start, vmID: context.vmID)

        let task = Task {
            try await context.coordinator.execute(.requestStop(timeout: 30), vmID: context.vmID)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch LifecycleError.cancelled {
            // expected
        }
        let record = try #require(try context.journal.records(vmID: context.vmID)
            .first { $0.kind == "vm.requestStop" })
        #expect(record.status == .cancelled)
        #expect(record.errorCategory == "cancelled")
    }

    @Test("Failed starts and invalid transitions are journaled with structured categories")
    func failureRecovery() async throws {
        let context = try await Context(failsStart: true)
        defer { context.cleanup() }

        do {
            _ = try await context.coordinator.execute(.start, vmID: context.vmID)
            Issue.record("Expected start failure")
        } catch LifecycleError.backend {
            // expected
        }
        let startFailure = try #require(try context.journal.records(vmID: context.vmID)
            .first { $0.kind == "vm.start" })
        #expect(startFailure.status == .failed)
        #expect(startFailure.errorCategory == "backendFailure")

        do {
            _ = try await context.coordinator.execute(.pause, vmID: context.vmID)
            Issue.record("Expected invalid transition")
        } catch LifecycleError.invalidTransition(let command, let state) {
            #expect(command == "pause")
            #expect(state == .failed)
        }
        let transition = try #require(try context.journal.records(vmID: context.vmID)
            .first { $0.kind == "vm.pause" })
        #expect(transition.errorCategory == "invalidTransition")
    }

    @Test("Restart gracefully shuts down then starts in one operation")
    func restartsViaShutdown() async throws {
        let context = try await Context()
        defer { context.cleanup() }
        _ = try await context.coordinator.execute(.start, vmID: context.vmID)

        let restarted = try await context.coordinator.execute(.restart(shutdownTimeout: 2), vmID: context.vmID)
        #expect(restarted.state == .running)
        #expect(context.fake.callLog == ["start", "requestStop", "start"])
        #expect(try context.journal.records(vmID: context.vmID).first?.kind == "vm.restart")
    }

    @Test("Unexpected delegate failures update the observed snapshot")
    func unexpectedGuestStop() async throws {
        let context = try await Context()
        defer { context.cleanup() }
        _ = try await context.coordinator.execute(.start, vmID: context.vmID)

        context.fake.emitUnexpectedFailure("guest kernel panic")
        try await Task.sleep(nanoseconds: 100_000_000)

        let observed = await context.coordinator.snapshot(vmID: context.vmID)
        #expect(observed?.state == .failed)
        #expect(observed?.lastError == "guest kernel panic")
        let events = context.updates.allEvents()
        #expect(events.contains {
            if case .state(.failed, let error) = $0 { return error == "guest kernel panic" }
            return false
        })
    }
}
