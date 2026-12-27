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
///
/// Offline operations (grow, export, copy) require an offline lease on the
/// owning VM and refuse to run while a VM is active or transitioning
/// (findings F07, F10).
///
/// `vmIsBusy` is `@Sendable` so `StorageService` stays `Sendable`. The
/// caller passes a closure that reads lifecycle state without capturing
/// `@MainActor` context directly (see Composition.makeVMIsBusy).
public struct StorageService: Sendable {
    public let catalog: CatalogStore
    public let journal: OperationJournal
    public let transfer: BundleTransfer
    public let libraryRoot: URL?
    public let leaseCoordinator: OfflineLeaseCoordinator
    /// Returns true if the VM is running or in a lifecycle transition, in
    /// which case offline storage operations are rejected.
    public let vmIsBusy: @Sendable (UUID) async -> Bool

    public init(
        catalog: CatalogStore,
        journal: OperationJournal? = nil,
        transfer: BundleTransfer = BundleTransfer(),
        libraryRoot: URL? = nil,
        leaseCoordinator: OfflineLeaseCoordinator = OfflineLeaseCoordinator(),
        vmIsBusy: @escaping @Sendable (UUID) async -> Bool = { _ in false }
    ) {
        self.catalog = catalog
        self.journal = journal ?? OperationJournal(catalog: catalog)
        self.transfer = transfer
        self.libraryRoot = libraryRoot
        self.leaseCoordinator = leaseCoordinator
        self.vmIsBusy = vmIsBusy
    }

    private func resolve(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : libraryRoot!.appendingPathComponent(path)
    }

    /// Copies an owned disk to a new independent RAW file beside the original
    /// and registers it as an unowned disk ready to attach.
    ///
    /// Refuses to copy a disk owned by an active or transitioning VM, and
    /// holds an offline lease for the duration of the copy (finding F10).
    @discardableResult
    public func copyDisk(
        diskID: UUID,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) async throws -> DiskCatalogRecord {
        guard let source = try catalog.disks().first(where: { $0.id == diskID }) else {
            throw StorageError.stagedArtifactMissing(URL(fileURLWithPath: diskID.uuidString))
        }
        if let owner = source.ownerVMID, await vmIsBusy(owner) {
            throw OfflineLeaseError.vmTransitioning(owner)
        }
        let operation = OperationRecord(vmID: source.ownerVMID, kind: "disk.copy")
        try journal.append(operation)
        let lease = try await withOfflineLease(for: source.ownerVMID)
        do {
            // The lease already guarantees the VM is offline; the copy itself
            // runs on the async task's thread, off the MainActor caller
            // (finding F22).
            try CopyJob.copyOrClone(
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
                errorDetail: "Independent disk copy"
            )
            await lease?.release()
            return record
        } catch {
            await lease?.release()
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "diskCopyFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Grows a RAW disk offline and updates its cataloged size.
    ///
    /// Refuses to grow a disk owned by an active or transitioning VM, and
    /// holds an offline lease for the duration of the growth (finding F07).
    @discardableResult
    public func growDisk(diskID: UUID, toBytes target: UInt64) async throws -> DiskCatalogRecord {
        guard let disk = try catalog.disks().first(where: { $0.id == diskID }) else {
            throw StorageError.stagedArtifactMissing(URL(fileURLWithPath: diskID.uuidString))
        }
        if let owner = disk.ownerVMID, await vmIsBusy(owner) {
            throw OfflineLeaseError.vmTransitioning(owner)
        }
        let operation = OperationRecord(vmID: disk.ownerVMID, kind: "disk.grow")
        try journal.append(operation)
        let lease = try await withOfflineLease(for: disk.ownerVMID)
        do {
            let newSize = try DiskGrowth.grow(resolve(disk.path), toBytes: target)
            var updated = disk
            updated.sizeBytes = newSize
            try catalog.upsertDisk(updated)
            try journal.finish(id: operation.id, outcome: .succeeded)
            await lease?.release()
            return updated
        } catch {
            await lease?.release()
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "diskGrowthFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Acquires an offline lease for `vmID` when it owns the disk. Unowned
    /// disks (nil owner) need no lease. Returns nil when there is no owner.
    private func withOfflineLease(for vmID: UUID?) async throws -> OfflineLease? {
        guard let vmID else { return nil }
        if await vmIsBusy(vmID) {
            throw OfflineLeaseError.vmTransitioning(vmID)
        }
        guard let lease = await leaseCoordinator.acquire(vmID: vmID) else {
            throw OfflineLeaseError.vmAlreadyLocked(vmID)
        }
        return lease
    }

    /// Exports a bundle to a user-chosen location, preserving external
    /// references in `references.json`.
    ///
    /// Refuses to export a VM that is running or transitioning, and holds an
    /// offline lease for the duration of the export (finding F10).
    @discardableResult
    public func exportVM(
        vmID: UUID,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> BundleTransfer.ExportResult {
        guard let record = try catalog.vm(id: vmID) else {
            throw ManifestError.missing(destination)
        }
        if await vmIsBusy(vmID) {
            throw OfflineLeaseError.vmTransitioning(vmID)
        }
        let root = resolve(record.bundlePath)
        let definition = try VMRepository().load(bundleRoot: root)
        var isoPath: String?
        if case .iso(let isoID) = definition.boot.source {
            isoPath = try ISOCatalog(store: catalog).iso(id: isoID)?.path
        }
        let operation = OperationRecord(vmID: vmID, kind: "vm.export")
        try journal.append(operation)
        guard let lease = await leaseCoordinator.acquire(vmID: vmID) else {
            throw OfflineLeaseError.vmAlreadyLocked(vmID)
        }
        do {
            let result = try transfer.export(
                definition: definition,
                layout: BundleLayout(root: root),
                to: destination,
                isoPath: isoPath,
                progress: progress
            )
            try journal.finish(id: operation.id, outcome: .succeeded)
            await lease.release()
            return result
        } catch {
            await lease.release()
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
    ///
    /// Duplicate VM IDs are rejected by default so an imported copy never
    /// redirects an existing catalog row (finding F08). External ISO/restore
    /// references are resolved against the local catalog before publication
    /// (finding F09).
    @discardableResult
    public func importVM(
        from source: URL,
        intoLibrary libraryRoot: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> CatalogVMRecord {
        let plan = try transfer.validateImport(at: source)

        // Reject duplicate IDs: an imported bundle never replaces an existing VM.
        if try catalog.vm(id: plan.definition.id) != nil {
            throw ImportError.duplicateID(plan.definition.id)
        }

        let operation = OperationRecord(vmID: plan.definition.id, kind: "vm.import")
        try journal.append(operation)
        do {
            let layout = try transfer.import(plan, intoLibrary: libraryRoot, progress: progress)
            let relativeRoot = relativePath(layout.root.path, under: libraryRoot.path)

            // Resolve external ISO/restore references so a relocated bundle can
            // still boot its installation media (finding F09).
            try resolveExternalReferences(plan.externalReferences, libraryRoot: libraryRoot)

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

    /// Registers external ISO/restore references referenced by an imported
    /// bundle. Missing media is reported so the user can relink before boot.
    private func resolveExternalReferences(
        _ references: [BundleTransfer.ExternalReference],
        libraryRoot: URL
    ) throws {
        let isoCatalog = ISOCatalog(store: catalog)
        for ref in references where ref.kind == "iso" {
            let url = URL(fileURLWithPath: ref.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ImportError.missingMedia(ref.id)
            }
            // Re-register the ISO under its original ID so the boot source
            // resolves in the new catalog.
            if let isoID = UUID(uuidString: ref.id),
               try isoCatalog.iso(id: isoID) == nil {
                _ = try isoCatalog.addISO(at: url)
            }
        }
    }

    private func relativePath(_ path: String, under root: String) -> String {
        let libraryLayout = BundleLayout(root: URL(fileURLWithPath: root))
        let resolved = libraryLayout.relativePath(of: URL(fileURLWithPath: path))
        return resolved
    }
}

/// Import-specific failures (findings F08, F09).
public enum ImportError: Error, Equatable, Sendable, CustomStringConvertible {
    case duplicateID(UUID)
    case missingMedia(String)

    public var description: String {
        switch self {
        case .duplicateID(let id):
            "A VM with id \(id.uuidString) already exists in the catalog. Import was rejected to avoid replacing it."
        case .missingMedia(let id):
            "Imported bundle references media \(id) that is not available. Relink the ISO before booting."
        }
    }
}
