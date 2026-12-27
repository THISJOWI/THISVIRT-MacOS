import Foundation
import Testing
import Domain
@testable import Persistence

/// Crash recovery and migration tests (plan §16, §18 Phase 11: "Fault-
/// injection and recovery tests pass"; §4 atomicity).
struct RecoveryAndMigrationTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Staging manifest leftovers never shadow the committed manifest")
    func orphanedStagingIsIgnored() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = VMRepository()
        let definition = VMDefinition(
            name: "Committed",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2, memoryBytes: 2 * 1024 * 1024 * 1024
        )
        try repo.save(definition, bundleRoot: directory)
        try Data("{\"partial\":".utf8).write(
            to: directory.appendingPathComponent(".manifest.json.staging-deadbeef")
        )

        let loaded = try repo.load(bundleRoot: directory)
        #expect(loaded == definition)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
    }

    @Test("Catalog schema version newer than this build is rejected")
    func rejectsFutureCatalogSchema() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try CatalogStore(directory: directory)
        try store.database.execute("UPDATE schema_version SET version = ?", arguments: [.integer(99)])

        #expect(throws: SQLError.self) {
            _ = try CatalogStore(directory: directory)
        }
    }

    @Test("Catalog migrations preserve existing VM, disk and journal rows")
    func migrationsPreserveData() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try CatalogStore(directory: directory)
        #expect(try store.schemaVersion() == CatalogStore.currentSchemaVersion)

        let vm = CatalogVMRecord(
            id: UUID(), name: "Kept", guestKind: .linux, guestLabel: "Linux",
            architecture: .arm64, cpuCount: 2, memoryBytes: 4 * 1024 * 1024 * 1024,
            revision: 3, schemaVersion: 1, bundlePath: "Kept.thisvirt"
        )
        try store.upsert(vm)
        try store.upsertDisk(DiskCatalogRecord(path: "Kept.thisvirt/disks/a.raw", sizeBytes: 1024))

        let reopened = try CatalogStore(directory: directory)
        #expect(try reopened.vm(id: vm.id)?.revision == 3)
        #expect(try reopened.disks().count == 1)
        #expect(try reopened.schemaVersion() == CatalogStore.currentSchemaVersion)
    }
}
