import Foundation
import Persistence

/// Read-only installation image inventory (plan §11: "ISOs are read-only
/// installation artifacts with path, size, optional checksum and provenance";
/// references are stored in the catalog, never copied into bundles).
public struct ISOCatalog: Sendable {
    public enum Error: Swift.Error, Equatable, Sendable, CustomStringConvertible {
        case missingFile(String)
        case emptyFile(String)
        case unknownISO(UUID)

        public var description: String {
            switch self {
            case .missingFile(let path): "ISO image not found: \(path)"
            case .emptyFile(let path): "ISO image is empty: \(path)"
            case .unknownISO(let id): "ISO is no longer in the catalog: \(id.uuidString)"
            }
        }
    }

    private let store: CatalogStore
    /// Root used to resolve library-relative bundle paths when checking
    /// whether an ISO is still referenced by a VM manifest.
    private let libraryRoot: URL?

    public init(store: CatalogStore, libraryRoot: URL? = nil) {
        self.store = store
        self.libraryRoot = libraryRoot
    }

    /// Registers an existing ISO without copying or modifying it. Re-adding the
    /// same path updates its metadata instead of creating a duplicate entry.
    @discardableResult
    public func addISO(at url: URL, checksum: String? = nil) throws -> ISOCatalogRecord {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw Error.missingFile(url.path)
        }
        let size = try fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber ?? 0
        guard size.int64Value > 0 else {
            throw Error.emptyFile(url.path)
        }
        let existing = try store.isos().first { $0.path == url.path }
        let record = ISOCatalogRecord(
            id: existing?.id ?? UUID(),
            path: url.path,
            name: url.lastPathComponent,
            sizeBytes: size.int64Value,
            checksum: checksum ?? existing?.checksum,
            addedAt: existing?.addedAt ?? Date()
        )
        try store.upsertISO(record)
        return record
    }

    public func isos() throws -> [ISOCatalogRecord] {
        try store.isos()
    }

    public func iso(id: UUID) throws -> ISOCatalogRecord? {
        try store.isos().first { $0.id == id }
    }

    /// Removes the catalog reference. The original file is never deleted.
    public func unregister(id: UUID) throws {
        guard try iso(id: id) != nil else { throw Error.unknownISO(id) }
        try store.removeISO(id: id)
    }

    /// VMs whose manifest still boots from or attaches this ISO (plan §10 Fase 3:
    /// "La retirada de un medio debe respetar referencias de otras VM").
    public func referencedVMIDs(id: UUID) throws -> [UUID] {
        let repository = VMRepository()
        return try store.vms().compactMap { record in
            let root: URL?
            if record.bundlePath.hasPrefix("/") {
                root = URL(fileURLWithPath: record.bundlePath)
            } else {
                root = libraryRoot?.appendingPathComponent(record.bundlePath)
            }
            guard let root, let definition = try? repository.load(bundleRoot: root) else { return nil }
            if case .iso(let bootID) = definition.boot.source, bootID == id { return definition.id }
            if definition.additionalISOs?.contains(id) == true { return definition.id }
            return nil
        }
    }
}
