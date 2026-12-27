import Foundation
import Testing
import Domain
import Persistence
import Activity
import Storage
@testable import Application

/// Storage workflow tests (plan §18 Phase 6: "Independent copy boots; partial
/// jobs recover"; §12: "Export/import preserves referenced artifacts").
struct StorageServiceTests {
    private struct Context {
        let root: URL
        let library: URL
        let catalog: CatalogStore
        let service: StorageService
        let vmID = UUID()
        let diskID = UUID()
        let layout: BundleLayout

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-storage-service-\(UUID().uuidString)")
            library = root.appendingPathComponent("Library")
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            service = StorageService(catalog: catalog, libraryRoot: library)

            layout = BundleLayout(root: library.appendingPathComponent("Test.thisvirt"))
            try layout.makeDirectories()
            try ArtifactStore().createSparseRawImage(
                at: layout.diskURL(diskID: diskID),
                sizeBytes: 1024 * 1024
            )
            try FileManager.default.createDirectory(at: layout.efiDirectory, withIntermediateDirectories: true)
            try Data("efi".utf8).write(to: layout.efiVariablesURL)
            let definition = VMDefinition(
                id: vmID,
                name: "Test",
                guest: GuestProfile(kind: .linux, label: "Linux"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
                disks: [DiskAttachment(diskID: diskID)]
            )
            try VMRepository().save(definition, bundleRoot: layout.root)
            try catalog.upsert(CatalogVMRecord(definition: definition, bundlePath: "Test.thisvirt"))
            try catalog.upsertDisk(DiskCatalogRecord(
                id: diskID,
                path: "Test.thisvirt/disks/\(diskID.uuidString).raw",
                sizeBytes: 1024 * 1024,
                ownerVMID: vmID
            ))
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("Copying a disk creates an independent registered artifact")
    func copyDisk() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let destination = context.library.appendingPathComponent("Independent.raw")

        let copy = try await context.service.copyDisk(diskID: context.diskID, to: destination)
        #expect(copy.id != context.diskID)
        #expect(copy.ownerVMID == nil)
        #expect(copy.sizeBytes == 1024 * 1024)
        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(try context.service.journal.records().first?.kind == "disk.copy")
        #expect(try context.service.journal.records().first?.status == .succeeded)

        try Data("changed".utf8).write(to: destination)
        let originalSize = try FileManager.default.attributesOfItem(
            atPath: context.layout.diskURL(diskID: context.diskID).path
        )[.size] as? NSNumber
        #expect(originalSize?.uint64Value == 1024 * 1024)
    }

    @Test("Growing a disk updates catalog size and journals the operation")
    func growDisk() async throws {
        let context = try Context()
        defer { context.cleanup() }

        let grown = try await context.service.growDisk(diskID: context.diskID, toBytes: 4 * 1024 * 1024)
        #expect(grown.sizeBytes == 4 * 1024 * 1024)
        #expect(try context.catalog.disks().first?.sizeBytes == 4 * 1024 * 1024)
        #expect(try context.service.journal.records().first?.errorCategory == nil)

        do {
            try await context.service.growDisk(diskID: context.diskID, toBytes: 512)
            Issue.record("Expected shrink to fail")
        } catch CopyJobError.shrinkNotSupported {
            // expected
        } catch {
            Issue.record("Wrong error: \(error)")
        }
        #expect(try context.service.journal.records(status: .failed).count == 1)
    }

    @Test("Export then import registers a portable bundle with its disk")
    func exportImport() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let exported = try await context.service.exportVM(
            vmID: context.vmID,
            to: context.root.appendingPathComponent("Export/Test.thisvirt")
        )
        #expect(FileManager.default.fileExists(atPath: exported.bundleURL.path))

        let secondLibrary = context.root.appendingPathComponent("SecondLibrary")
        let secondCatalog = try CatalogStore(directory: secondLibrary.appendingPathComponent("Catalog"))
        let importer = StorageService(catalog: secondCatalog, libraryRoot: secondLibrary)
        let imported = try importer.importVM(from: exported.bundleURL, intoLibrary: secondLibrary)
        #expect(imported.id == context.vmID)
        #expect(try secondCatalog.disks().count == 1)
        #expect(try importer.journal.records().first?.kind == "vm.import")
        #expect(try context.service.journal.records().first?.kind == "vm.export")
    }
}
