import Foundation
import Testing
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
@testable import Application

private final class FakeCheckpointRuntime: CheckpointRuntime, @unchecked Sendable {
    var state: RuntimeState = .paused
    var restoredURL: URL?
    var validateCalls = 0

    func validateSaveRestoreSupport() async throws {
        validateCalls += 1
    }

    func currentState() async -> RuntimeState { state }

    func saveMachineState(to url: URL) async throws {
        try Data("saved-machine-state".utf8).write(to: url)
    }

    func restoreMachineState(from url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CheckpointError.stateFileMissing(url)
        }
        restoredURL = url
    }
}

/// Checkpoint tests (plan §18 Phase 9: "Matching restore works and mismatch
/// is rejected"; §13 disk generation binding).
struct CheckpointCoordinatorTests {
    private struct Context {
        let root: URL
        let bundle: URL
        let catalog: CatalogStore
        let coordinator: CheckpointCoordinator
        let definition: VMDefinition
        let diskID = UUID()

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-checkpoint-test-\(UUID().uuidString)")
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            coordinator = CheckpointCoordinator(catalog: catalog)
            bundle = root.appendingPathComponent("Test.thisvirt")
            let layout = BundleLayout(root: bundle)
            try layout.makeDirectories()
            try ArtifactStore().createSparseRawImage(
                at: layout.diskURL(diskID: diskID),
                sizeBytes: 1024 * 1024
            )
            definition = VMDefinition(
                name: "Test",
                guest: GuestProfile(kind: .linux, label: "Linux"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .disk),
                disks: [DiskAttachment(diskID: diskID)]
            )
            try VMRepository().save(definition, bundleRoot: bundle)
            try catalog.upsert(CatalogVMRecord(definition: definition, bundlePath: "Test.thisvirt"))
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("A matching checkpoint saves and restores with disk generation bound")
    func matchingRestore() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()

        let manifest = try await context.coordinator.create(
            vmID: context.definition.id,
            bundleRoot: context.bundle,
            runtime: runtime
        )
        #expect(manifest.configurationRevision == context.definition.revision)
        #expect(manifest.backendID == .vz)
        #expect(manifest.diskGenerations[context.diskID] != nil)
        let stateURL = BundleLayout(root: context.bundle).resolve(manifest.statePath)
        #expect(try Data(contentsOf: stateURL) == Data("saved-machine-state".utf8))
        #expect(context.coordinator.list(in: BundleLayout(root: context.bundle)) == [manifest])

        _ = try await context.coordinator.restore(
            manifest,
            bundleRoot: context.bundle,
            runtime: runtime
        )
        #expect(runtime.restoredURL == stateURL)
        #expect(try context.coordinator.journal.records().map(\.kind).sorted()
                == ["checkpoint.create", "checkpoint.restore"])
    }

    @Test("Changed disk content rejects restore instead of corrupting the guest")
    func diskMismatchRejected() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()
        let manifest = try await context.coordinator.create(
            vmID: context.definition.id,
            bundleRoot: context.bundle,
            runtime: runtime
        )

        let disk = BundleLayout(root: context.bundle).diskURL(diskID: context.diskID)
        try Data("guest wrote data".utf8).write(to: disk)

        let compatibility = context.coordinator.validate(
            manifest,
            definition: context.definition,
            layout: BundleLayout(root: context.bundle)
        )
        #expect(compatibility == .incompatible([
            "Disk \(context.diskID.uuidString.prefix(8)) changed since the checkpoint was saved."
        ]))

        do {
            _ = try await context.coordinator.restore(manifest, bundleRoot: context.bundle, runtime: runtime)
            Issue.record("Expected incompatible checkpoint rejection")
        } catch CheckpointError.incompatible(let reasons) {
            #expect(reasons.count == 1)
        }
        #expect(runtime.restoredURL == nil)
        #expect(try context.coordinator.journal.records(status: .failed).first?.errorCategory == "checkpointRestoreFailed")
    }

    @Test("Configuration revision change rejects restore")
    func revisionMismatchRejected() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()
        let manifest = try await context.coordinator.create(
            vmID: context.definition.id,
            bundleRoot: context.bundle,
            runtime: runtime
        )
        var changed = context.definition
        changed.revision += 1
        try VMRepository().save(changed, bundleRoot: context.bundle)

        let compatibility = context.coordinator.validate(
            manifest,
            definition: changed,
            layout: BundleLayout(root: context.bundle)
        )
        if case .incompatible(let reasons) = compatibility {
            #expect(reasons.contains { $0.contains("Configuration changed") })
        } else {
            Issue.record("Expected configuration mismatch")
        }
    }

    @Test("Changing the bound backend rejects restore of opaque state")
    func backendMismatchRejected() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()
        let manifest = try await context.coordinator.create(
            vmID: context.definition.id,
            bundleRoot: context.bundle,
            runtime: runtime
        )
        var rebound = context.definition
        rebound.backendID = .thisVirtVMM
        try VMRepository().save(rebound, bundleRoot: context.bundle)

        let compatibility = context.coordinator.validate(
            manifest,
            definition: rebound,
            layout: BundleLayout(root: context.bundle)
        )
        if case .incompatible(let reasons) = compatibility {
            #expect(reasons.contains { $0.contains("backend") })
        } else {
            Issue.record("Expected backend mismatch")
        }
    }

    @Test("Saving while running is refused without writing a state artifact")
    func refusesRunningVM() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()
        runtime.state = .running

        do {
            _ = try await context.coordinator.create(
                vmID: context.definition.id,
                bundleRoot: context.bundle,
                runtime: runtime
            )
            Issue.record("Expected vmNotPaused")
        } catch CheckpointError.vmNotPaused(.running) {
            // expected
        }
        #expect(try context.coordinator.journal.records(status: .failed).first?.errorCategory == "invalidState")
        #expect(context.coordinator.list(in: BundleLayout(root: context.bundle)).isEmpty)
    }

    @Test("Offline bundle export preserves saved checkpoints")
    func offlineCopyIncludesCheckpoint() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let runtime = FakeCheckpointRuntime()
        let manifest = try await context.coordinator.create(
            vmID: context.definition.id,
            bundleRoot: context.bundle,
            runtime: runtime
        )
        let exported = try BundleTransfer().export(
            definition: context.definition,
            layout: BundleLayout(root: context.bundle),
            to: context.root.appendingPathComponent("Offline/Test.thisvirt")
        )
        let exportedManifest = try VMRepository().load(bundleRoot: exported.bundleURL)
        #expect(exportedManifest == context.definition)
        let copiedState = BundleLayout(root: exported.bundleURL).resolve(manifest.statePath)
        #expect(FileManager.default.fileExists(atPath: copiedState.path))
    }
}
