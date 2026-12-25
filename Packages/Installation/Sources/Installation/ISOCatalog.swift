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

    public init(store: CatalogStore) {
        self.store = store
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
}
