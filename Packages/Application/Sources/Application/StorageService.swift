import Foundation
import Domain
import Persistence
import Activity
import Storage
import Installation

/// Application-level storage operations: disk inventory, independent copy,
/// offline growth, export and import (plan §8 Storage; §18 Phase 6).
///
/// Every operation is journaled before mutating files, and no partial
/// destination is ever registered in the catalog (plan §16, OP-01).
public struct StorageService: Sendable {
    public let catalog: CatalogStore
    public let journal: OperationJournal
    public let transfer: BundleTransfer
    public let libraryRoot: URL?

    public init(
        catalog: CatalogStore,
        journal: OperationJournal? = nil,
        transfer: BundleTransfer = BundleTransfer(),
        libraryRoot: URL? = nil
    ) {
        self.catalog = catalog
        self.journal = journal ?? OperationJournal(catalog: catalog)
        self.transfer = transfer
        self.libraryRoot = libraryRoot
    }

    private func resolve(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : libraryRoot!.appendingPathComponent(path)
    }

    /// Copies an owned disk to a new independent RAW file beside the original
    /// and registers it as an unowned disk ready to attach.
    @discardableResult
    public func copyDisk(
        diskID: UUID,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> DiskCatalogRecord {
        guard let source = try catalog.disks().first(where: { $0.id == diskID }) else {
            throw StorageError.stagedArtifactMissing(URL(fileURLWithPath: diskID.uuidString))
        }
        let operation = OperationRecord(kind: "disk.copy")
        try journal.append(operation)
        do {
            let cloned = try CopyJob.copyOrClone(
                from: resolve(source.path),
                to: destination,
                progress: progress,
                isCancelled: isCancelled
            )
            let record = DiskCatalogRecord(
                path: destination.path,
                sizeBytes: source.sizeBytes,
                ownerVMID: nil
            )
            try catalog.upsertDisk(record)
            try journal.finish(
                id: operation.id,
                outcome: .succeeded,
                errorDetail: cloned ? "APFS copy-on-write clone" : "byte-for-byte copy"
            )
            return record
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: (error as? CopyJobError) == .cancelled ? .cancelled : .failed,
                errorCategory: "diskCopyFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Grows a RAW disk offline and updates its cataloged size.
    @discardableResult
    public func growDisk(diskID: UUID, toBytes target: UInt64) throws -> DiskCatalogRecord {
        guard let disk = try catalog.disks().first(where: { $0.id == diskID }) else {
            throw StorageError.stagedArtifactMissing(URL(fileURLWithPath: diskID.uuidString))
        }
        let operation = OperationRecord(kind: "disk.grow")
        try journal.append(operation)
        do {
            let newSize = try DiskGrowth.grow(resolve(disk.path), toBytes: target)
            var updated = disk
            updated.sizeBytes = newSize
            try catalog.upsertDisk(updated)
            try journal.finish(id: operation.id, outcome: .succeeded)
            return updated
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "diskGrowthFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Exports a bundle to a user-chosen location, preserving external
    /// references in `references.json`.
    @discardableResult
    public func exportVM(
        vmID: UUID,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> BundleTransfer.ExportResult {
        guard let record = try catalog.vm(id: vmID) else {
            throw ManifestError.missing(destination)
        }
        let root = resolve(record.bundlePath)
        let definition = try VMRepository().load(bundleRoot: root)
        var isoPath: String?
        if case .iso(let isoID) = definition.boot.source {
            isoPath = try ISOCatalog(store: catalog).iso(id: isoID)?.path
        }
        let operation = OperationRecord(vmID: vmID, kind: "vm.export")
        try journal.append(operation)
        do {
            let result = try transfer.export(
                definition: definition,
                layout: BundleLayout(root: root),
                to: destination,
                isoPath: isoPath,
                progress: progress
            )
            try journal.finish(id: operation.id, outcome: .succeeded)
            return result
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "exportFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Validates and imports a bundle into `libraryRoot`, registering its VM
    /// and disk inventory rows.
    @discardableResult
    public func importVM(
        from source: URL,
        intoLibrary libraryRoot: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> CatalogVMRecord {
        let plan = try transfer.validateImport(at: source)
        let operation = OperationRecord(vmID: plan.definition.id, kind: "vm.import")
        try journal.append(operation)
        do {
            let layout = try transfer.import(plan, intoLibrary: libraryRoot, progress: progress)
            let relativeRoot = relativePath(layout.root.path, under: libraryRoot.path)
            let record = CatalogVMRecord(definition: plan.definition, bundlePath: relativeRoot)
            try catalog.upsert(record)
            for disk in plan.definition.disks {
                let size = try FileManager.default.attributesOfItem(
                    atPath: layout.diskURL(diskID: disk.diskID).path
                )[.size] as? NSNumber ?? 0
                try catalog.upsertDisk(DiskCatalogRecord(
                    id: disk.diskID,
                    path: "\(relativeRoot)/disks/\(disk.diskID.uuidString).raw",
                    sizeBytes: size.uint64Value,
                    ownerVMID: plan.definition.id
                ))
            }
            try journal.finish(id: operation.id, outcome: .succeeded)
            return record
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "importFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    private func relativePath(_ path: String, under root: String) -> String {
        let libraryLayout = BundleLayout(root: URL(fileURLWithPath: root))
        let resolved = libraryLayout.relativePath(of: URL(fileURLWithPath: path))
        return resolved
    }
}
