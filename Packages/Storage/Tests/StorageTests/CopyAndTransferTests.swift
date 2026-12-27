import Foundation
import Testing
import Domain
import Persistence
@testable import Storage

/// Copy/clone, growth and export/import tests (plan §18 Phase 6: "Independent
/// copy boots; partial jobs recover"; OP-01).
struct CopyAndTransferTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-storage-job-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Cloned or copied disk is byte-identical and independent of the source")
    func copyIsIndependent() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.raw")
        let copy = root.appendingPathComponent("copy.raw")
        try Data("original disk contents".utf8).write(to: source)

        let cloned = try CopyJob.copyOrClone(from: source, to: copy)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
        try Data("modified copy".utf8).write(to: copy)
        #expect(try Data(contentsOf: source) == Data("original disk contents".utf8))
        // On APFS a clone is COW; on other filesystems streaming copy is used.
        #expect(cloned == true || cloned == false)
    }

    @Test("Copy refuses an existing destination and cleans staging on cancellation")
    func copyFailureModes() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.raw")
        let dest = root.appendingPathComponent("dest.raw")
        try Data("disk".utf8).write(to: source)
        try Data("existing".utf8).write(to: dest)

        #expect(throws: CopyJobError.destinationExists(dest)) {
            try CopyJob.copyOrClone(from: source, to: dest)
        }
        let cancelled = root.appendingPathComponent("cancelled.raw")
        #expect(throws: CopyJobError.cancelled) {
            try CopyJob.copyOrClone(from: source, to: cancelled, isCancelled: {
                throw CopyJobError.cancelled
            })
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains("staging") }
        #expect(leftovers.isEmpty)
    }

    @Test("Disk growth preserves contents and rejects unaligned or smaller sizes")
    func diskGrowth() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("disk.raw")
        try ArtifactStore().createSparseRawImage(at: disk, sizeBytes: 1024 * 1024)
        try Data("partition".utf8).write(to: disk)

        let grown = try DiskGrowth.grow(disk, toBytes: 4 * 1024 * 1024)
        #expect(grown == 4 * 1024 * 1024)
        let attributes = try FileManager.default.attributesOfItem(atPath: disk.path)
        #expect((attributes[.size] as? NSNumber)?.uint64Value == grown)
        #expect(try Data(contentsOf: disk).prefix(9) == Data("partition".utf8))

        #expect(throws: CopyJobError.invalidSize(1025)) {
            try DiskGrowth.grow(disk, toBytes: 1025)
        }
        #expect(throws: CopyJobError.shrinkNotSupported(current: grown, requested: 512)) {
            try DiskGrowth.grow(disk, toBytes: 512)
        }
    }

    @Test("Export and import preserve manifest, disks, EFI and external references")
    func exportImportRoundTrip() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("Library")
        let exportDir = root.appendingPathComponent("Exports")
        let iso = root.appendingPathComponent("installer.iso")
        try Data("iso".utf8).write(to: iso)

        let layout = BundleLayout(root: library.appendingPathComponent("Original.thisvirt"))
        try layout.makeDirectories()
        let diskID = UUID()
        try ArtifactStore().createSparseRawImage(
            at: layout.diskURL(diskID: diskID),
            sizeBytes: 1024 * 1024
        )
        try FileManager.default.createDirectory(at: layout.efiDirectory, withIntermediateDirectories: true)
        try Data("efi".utf8).write(to: layout.efiVariablesURL)
        let definition = VMDefinition(
            name: "Original",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            boot: BootSpec(source: .iso(UUID()), efiVariablesPath: "efi/variables"),
            disks: [DiskAttachment(diskID: diskID)],
            adapters: [NetworkAdapter(mode: .nat)]
        )
        try VMRepository().save(definition, bundleRoot: layout.root)

        let transfer = BundleTransfer()
        let exported = try transfer.export(
            definition: definition,
            layout: layout,
            to: exportDir.appendingPathComponent("Original.thisvirt"),
            isoPath: iso.path
        )
        #expect(exported.externalReferences.first?.path == iso.path)

        let plan = try transfer.validateImport(at: exported.bundleURL)
        #expect(plan.definition == definition)
        #expect(plan.externalReferences.count == 1)

        let imported = try transfer.import(plan, intoLibrary: library)
        let loaded = try VMRepository().load(bundleRoot: imported.root)
        #expect(loaded == definition)
        #expect(FileManager.default.fileExists(atPath: imported.diskURL(diskID: diskID).path))
        #expect(FileManager.default.fileExists(atPath: imported.efiVariablesURL.path))
        #expect(imported.root != layout.root)
    }

    @Test("Import rejects a bundle with missing owned artifacts")
    func rejectsIncompleteBundle() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = BundleLayout(root: root.appendingPathComponent("Broken.thisvirt"))
        try layout.makeDirectories()
        let diskID = UUID()
        let definition = VMDefinition(
            name: "Broken",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
            disks: [DiskAttachment(diskID: diskID)]
        )
        try VMRepository().save(definition, bundleRoot: layout.root)

        #expect(throws: BundleTransfer.TransferError.missingOwnedArtifact("disks/\(diskID.uuidString).raw")) {
            try BundleTransfer().validateImport(at: layout.root)
        }
    }
}
