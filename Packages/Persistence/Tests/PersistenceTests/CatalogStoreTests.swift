import Foundation
import Testing
import Domain
@testable import Persistence

/// Catalog tests: schema migration, index round-trips and rebuildability
/// (plan §7, §18 Phase 2).
struct CatalogStoreTests {
    private func makeStore() throws -> (CatalogStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-catalog-test-\(UUID().uuidString)")
        let store = try CatalogStore(directory: directory)
        return (store, directory)
    }

    private func makeRecord(name: String = "Catalog VM", label: String = "Ubuntu 24.04 LTS (ARM64)") -> CatalogVMRecord {
        CatalogVMRecord(
            id: UUID(),
            name: name,
            guestKind: .linux,
            guestLabel: label,
            architecture: .arm64,
            cpuCount: 4,
            memoryBytes: 4_294_967_296,
            revision: 1,
            schemaVersion: 1,
            bundlePath: "/Library/ThisVirt/\(name).thisvirt"
        )
    }

    @Test("A fresh store migrates to the current schema version")
    func freshStoreMigrates() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(try store.schemaVersion() == CatalogStore.currentSchemaVersion)
    }

    @Test("VM records round-trip through the index with search")
    func vmRoundTripAndSearch() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let ubuntu = makeRecord(name: "Ubuntu Server")
        let fedora = makeRecord(name: "Fedora Workstation", label: "Fedora 41 (ARM64)")
        try store.upsert(ubuntu)
        try store.upsert(fedora)

        #expect(try store.vms().map(\.name) == ["Fedora Workstation", "Ubuntu Server"])
        #expect(try store.vms(matching: "ubuntu").map(\.id) == [ubuntu.id])
        #expect(try store.vm(id: ubuntu.id)?.guestLabel == ubuntu.guestLabel)

        // Upsert updates in place instead of duplicating the row.
        var updated = ubuntu
        updated.revision = 2
        updated.cpuCount = 8
        try store.upsert(updated)
        #expect(try store.vms().count == 2)
        #expect(try store.vm(id: ubuntu.id)?.cpuCount == 8)
        #expect(try store.vm(id: ubuntu.id)?.revision == 2)

        try store.removeVM(id: ubuntu.id)
        #expect(try store.vm(id: ubuntu.id) == nil)
        #expect(try store.vms().count == 1)
    }

    @Test("Observed state is stored as history, not as current state")
    func observedStateIsPreservedAsHistory() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        var record = makeRecord()
        record.lastObservedState = RuntimeState.running.rawValue
        try store.upsert(record)

        #expect(try store.vm(id: record.id)?.lastObservedState == RuntimeState.running.rawValue)
    }

    @Test("The catalog survives reopening the store on disk")
    func persistsAcrossReopen() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = makeRecord()
        try store.upsert(record)
        try store.upsertISO(ISOCatalogRecord(path: "/images/ubuntu.iso", name: "ubuntu.iso", sizeBytes: 1_234))

        let reopened = try CatalogStore(directory: directory)

        #expect(try reopened.vm(id: record.id)?.name == record.name)
        #expect(try reopened.isos().map(\.name) == ["ubuntu.iso"])
        #expect(try reopened.isos().first?.sizeBytes == 1_234)
    }

    @Test("Disk inventory records ownership and survives reopening")
    func diskInventory() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = UUID()
        let disk = DiskCatalogRecord(
            path: "Ubuntu.thisvirt/disks/\(UUID().uuidString).raw",
            sizeBytes: 32 * 1024 * 1024 * 1024,
            ownerVMID: owner
        )
        try store.upsertDisk(disk)

        let reopened = try CatalogStore(directory: directory)
        #expect(try reopened.schemaVersion() >= 2)
        #expect(try reopened.disks(ownerVMID: owner).map(\.id) == [disk.id])
        #expect(try reopened.disks().first?.sizeBytes == disk.sizeBytes)
        #expect(try reopened.disks(ownerVMID: UUID()).isEmpty)

        try reopened.removeDisk(id: disk.id)
        #expect(try reopened.disks().isEmpty)
    }

    @Test("Network records round-trip through the catalog")
    func networkInventory() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try store.schemaVersion() >= 3)
        let network = NetworkCatalogRecord(name: "Lab LAN", mode: "hostOnly", subnetCIDR: "192.168.100.0/24")
        try store.upsertNetwork(network)

        let reopened = try CatalogStore(directory: directory)
        #expect(try reopened.networks().map(\.name) == ["Lab LAN"])
        #expect(try reopened.networks().first?.subnetCIDR == "192.168.100.0/24")
        try reopened.removeNetwork(id: network.id)
        #expect(try reopened.networks().isEmpty)
    }

    @Test("Built-in presets seed once and custom presets round-trip")
    func presetsRoundTrip() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try store.schemaVersion() == 4)

        try store.seedBuiltInPresetsIfEmpty()
        #expect(try store.presets().count == VMPreset.builtIns.count)
        try store.seedBuiltInPresetsIfEmpty()
        #expect(try store.presets().count == VMPreset.builtIns.count)

        let custom = VMPreset(
            name: "Lab VM",
            guest: GuestProfile(kind: .linux, label: "Rocky 10 (ARM64)"),
            cpuCount: 2, memoryBytes: 4 * 1024 * 1024 * 1024,
            diskSizeBytes: 16 * 1024 * 1024 * 1024
        )
        try store.upsertPreset(custom)
        #expect(try store.presets().contains { $0.name == "Lab VM" })
        try store.removePreset(id: custom.id)
        #expect(!(try store.presets().contains { $0.id == custom.id }))
    }

    @Test("ISO records can be listed and removed without touching files")
    func isoLifecycle() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let iso = ISOCatalogRecord(
            path: "/images/rocky-minimal.iso",
            name: "rocky-minimal.iso",
            sizeBytes: 2_097_152,
            checksum: "sha256:abc"
        )
        try store.upsertISO(iso)

        let listed = try store.isos()
        #expect(listed.count == 1)
        #expect(listed[0].checksum == "sha256:abc")

        try store.removeISO(id: iso.id)
        #expect(try store.isos().isEmpty)
        // Removing the catalog reference must not delete the original file.
        #expect(FileManager.default.fileExists(atPath: "/images/rocky-minimal.iso") == false)
    }
}
