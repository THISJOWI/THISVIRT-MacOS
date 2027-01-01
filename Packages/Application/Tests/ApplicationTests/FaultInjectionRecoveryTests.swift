import Foundation
import Synchronization
import Testing
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
@testable import Application

/// Fault-injection and crash-recovery tests (plan §16, §18 Phase 11).
struct FaultInjectionRecoveryTests {
    private final class FailingEFI: EFIVariableStoreCreating, @unchecked Sendable {
        let failAtAttempt: Int
        private let attempts = Mutex<Int>(0)

        init(failAtAttempt: Int) { self.failAtAttempt = failAtAttempt }

        func createEFIVariableStore(at url: URL) throws {
            let current = attempts.withLock { $0 + 1 }
            if current == failAtAttempt {
                throw NSError(domain: "FaultInjection", code: 42, userInfo: [
                    NSLocalizedDescriptionKey: "simulated power loss during EFI creation"
                ])
            }
            try Data("efi".utf8).write(to: url)
        }
    }

    private func makeContext(efiFactory: any EFIVariableStoreCreating) throws -> (URL, URL, CatalogStore, VMCreationCoordinator) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-fault-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Library")
        let catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
        let coordinator = VMCreationCoordinator(
            catalog: catalog,
            artifacts: ArtifactStore(efiFactory: efiFactory),
            registry: try TestBackendSupport.makeRegistry(),
            libraryRoot: library
        )
        return (root, library, catalog, coordinator)
    }

    private func request(library: URL, catalog: CatalogStore, name: String = "Fault VM") throws -> CreationRequest {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let iso = library.appendingPathComponent("install.iso")
        try Data("iso".utf8).write(to: iso)
        let record = try ISOCatalog(store: catalog).addISO(at: iso)
        return CreationRequest(
            name: name,
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            bootSource: .iso(record.id),
            isoURL: iso,
            diskSizeBytes: 1024 * 1024,
            libraryRoot: library
        )
    }

    @Test("Injected artifact failure leaves no partial VM and no staging")
    func faultsAtArtifactStage() async throws {
        let (root, library, catalog, coordinator) = try makeContext(efiFactory: FailingEFI(failAtAttempt: 1))
        defer { try? FileManager.default.removeItem(at: root) }
        let req = try request(library: library, catalog: catalog, name: "Fault VM")

        do {
            _ = try await coordinator.create(req)
            Issue.record("Expected injected failure")
        } catch {
            // expected
        }

        let bundle = library.appendingPathComponent("Fault VM.thisvirt")
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
        #expect(try catalog.vms().isEmpty)
        #expect(try catalog.disks().isEmpty)
        let failed = try #require(try coordinator.journal.records(status: .failed).first)
        #expect(failed.kind == "vm.create")
        #expect(failed.errorDetail?.contains("simulated power loss") == true)
    }

    @Test("Reopening the catalog after a crash identifies interrupted operations for replay")
    func interruptedOperationReplayAfterRestart() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try CatalogStore(directory: root)
        let journal = OperationJournal(catalog: catalog)
        let orphaned = OperationRecord(kind: "disk.copy")
        let completed = OperationRecord(kind: "vm.start")
        try journal.append(orphaned)
        try journal.append(completed)
        try journal.finish(id: completed.id, outcome: .succeeded)

        // Simulate relaunch: a fresh CatalogStore and journal over the same DB.
        let reopened = try CatalogStore(directory: root)
        let replay = try OperationJournal(catalog: reopened).interruptedOperations()
        #expect(replay.map(\.id) == [orphaned.id])

        try OperationJournal(catalog: reopened).finish(
            id: orphaned.id,
            outcome: .cancelled,
            errorCategory: "hostRestart"
        )
        #expect(try OperationJournal(catalog: reopened).interruptedOperations().isEmpty)
    }
}
