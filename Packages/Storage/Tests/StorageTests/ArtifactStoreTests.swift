import Foundation
import Testing
@testable import Storage

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func append(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
    var all: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private struct FakeEFIStoreFactory: EFIVariableStoreCreating {
    var shouldFail = false

    func createEFIVariableStore(at url: URL) throws {
        if shouldFail {
            throw NSError(domain: "FakeEFI", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "simulated EFI failure"
            ])
        }
        try Data("efi-variables".utf8).write(to: url)
    }
}

/// Storage tests (plan §18 Phase 3: "failed creation cleans staging"; OP-01).
struct ArtifactStoreTests {
    private func makeLayout() throws -> (BundleLayout, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-storage-test-\(UUID().uuidString)")
        return (BundleLayout(root: root), root)
    }

    private let megabyte: UInt64 = 1024 * 1024

    @Test("Sparse RAW disk and EFI variable store commit with relative paths")
    func createsArtifacts() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArtifactStore(efiFactory: FakeEFIStoreFactory())
        let diskID = UUID()
        let reports = ProgressBox()

        let created = try store.createArtifacts(
            in: layout,
            diskIDs: [diskID],
            diskSizeBytes: 8 * megabyte,
            needsEFI: true,
            progress: { reports.append($0) }
        )

        #expect(created.diskPaths == ["disks/\(diskID.uuidString).raw"])
        #expect(created.efiVariablesPath == "efi/variables")
        #expect(reports.all == [0.5, 1.0])
        let attributes = try FileManager.default.attributesOfItem(atPath: layout.diskURL(diskID: diskID).path)
        #expect((attributes[.size] as? NSNumber)?.uint64Value == 8 * megabyte)
        #expect(FileManager.default.fileExists(atPath: layout.efiVariablesURL.path))
        #expect(try layout.cleanStaging() == Void())
        #expect(!FileManager.default.fileExists(atPath: layout.stagingDirectory.path))
    }

    @Test("Relative paths resolve inside the bundle and absolute paths stay outside")
    func relativePathResolution() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let disk = layout.diskURL(diskID: UUID())
        #expect(layout.relativePath(of: disk).hasPrefix("disks/"))
        #expect(layout.resolve(layout.relativePath(of: disk)) == disk)
        let external = URL(fileURLWithPath: "/tmp/other.raw")
        #expect(layout.relativePath(of: external) == "/tmp/other.raw")
        #expect(layout.resolve("/tmp/other.raw") == external)

        // /var and /private/var alias the same files on macOS; both must stay
        // bundle-relative so manifests remain portable.
        let aliasedDiskID = UUID()
        let tempFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-alias-\(UUID().uuidString)")
        let privateRoot = URL(fileURLWithPath: "/private" + tempFolder.path)
            .appendingPathComponent("MyVM.thisvirt")
        let varDisk = URL(fileURLWithPath: tempFolder.path.replacingOccurrences(of: "/private", with: ""))
            .appendingPathComponent("MyVM.thisvirt/disks/\(aliasedDiskID.uuidString).raw")
        let aliasedLayout = BundleLayout(root: privateRoot)
        try FileManager.default.createDirectory(
            at: aliasedLayout.disksDirectory,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: varDisk.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tempFolder) }
        #expect(aliasedLayout.relativePath(of: varDisk) == "disks/\(aliasedDiskID.uuidString).raw")
    }

    @Test("A failed EFI creation removes staging but leaves committed disks intact")
    func failedEFICleansStagingOnly() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArtifactStore(efiFactory: FakeEFIStoreFactory(shouldFail: true))
        let diskID = UUID()

        #expect(throws: NSError.self) {
            try store.createArtifacts(
                in: layout,
                diskIDs: [diskID],
                diskSizeBytes: megabyte,
                needsEFI: true
            )
        }

        #expect(FileManager.default.fileExists(atPath: layout.diskURL(diskID: diskID).path))
        #expect(!FileManager.default.fileExists(atPath: layout.efiVariablesURL.path))
        let stagingChildren = try FileManager.default.contentsOfDirectory(atPath: layout.stagingDirectory.path)
        #expect(stagingChildren.isEmpty)
    }

    @Test("Cancellation cleans staging before committing any artifact")
    func cancelledCreationCleansStaging() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArtifactStore(efiFactory: FakeEFIStoreFactory())

        #expect(throws: StorageError.cancelled) {
            try store.createArtifacts(
                in: layout,
                diskIDs: [UUID()],
                diskSizeBytes: megabyte,
                needsEFI: true,
                isCancelled: { throw StorageError.cancelled }
            )
        }

        let stagingChildren = try FileManager.default.contentsOfDirectory(atPath: layout.stagingDirectory.path)
        #expect(stagingChildren.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.disksDirectory.path).isEmpty)
    }

    @Test("Disk size must be a positive multiple of 512")
    func rejectsUnalignedDiskSize() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArtifactStore()

        #expect(throws: StorageError.invalidDiskSize(513)) {
            try store.createArtifacts(in: layout, diskIDs: [UUID()], diskSizeBytes: 513, needsEFI: false)
        }
        #expect(throws: StorageError.invalidDiskSize(0)) {
            try store.createSparseRawImage(at: layout.diskURL(diskID: UUID()), sizeBytes: 0)
        }
    }

    @Test("Cleaning outside the staging directory is refused")
    func refusesStagingEscape() throws {
        let (layout, root) = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: StorageError.stagingEscape(layout.disksDirectory)) {
            try layout.cleanStaging(layout.disksDirectory)
        }
    }
}
