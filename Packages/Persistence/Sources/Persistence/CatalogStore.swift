import Foundation
import Domain

/// A VM row in the searchable catalog (plan §7: "The catalog is a rebuildable
/// index plus activity history").
///
/// The catalog never becomes the source of truth: if it is lost, it can be
/// rebuilt by scanning library bundles with `VMRepository`.
public struct CatalogVMRecord: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var guestKind: GuestKind
    public var guestLabel: String
    public var architecture: Architecture
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var revision: Int
    public var schemaVersion: Int
    /// Bundle location, library-relative when possible (plan §9: "Keep paths
    /// relative where owned").
    public var bundlePath: String
    public var updatedAt: Date
    /// Last state observed before the app quit — NOT current state after a
    /// relaunch (plan §9: avoid treating the last observed state as current).
    public var lastObservedState: String?

    public init(
        id: UUID,
        name: String,
        guestKind: GuestKind,
        guestLabel: String,
        architecture: Architecture,
        cpuCount: Int,
        memoryBytes: UInt64,
        revision: Int,
        schemaVersion: Int,
        bundlePath: String,
        updatedAt: Date = Date(),
        lastObservedState: String? = nil
    ) {
        self.id = id
        self.name = name
        self.guestKind = guestKind
        self.guestLabel = guestLabel
        self.architecture = architecture
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.revision = revision
        self.schemaVersion = schemaVersion
        self.bundlePath = bundlePath
        self.updatedAt = updatedAt
        self.lastObservedState = lastObservedState
    }

    /// Builds an index entry from a loaded manifest (plan §8: the catalog is
    /// derived from manifests, never the other way around).
    public init(definition: VMDefinition, bundlePath: String, updatedAt: Date = Date()) {
        self.init(
            id: definition.id,
            name: definition.name,
            guestKind: definition.guest.kind,
            guestLabel: definition.guest.label,
            architecture: definition.guest.architecture,
            cpuCount: definition.cpuCount,
            memoryBytes: definition.memoryBytes,
            revision: definition.revision,
            schemaVersion: definition.schemaVersion,
            bundlePath: bundlePath,
            updatedAt: updatedAt
        )
    }
}

/// A cataloged read-only installation image (plan §11: ISOs are read-only
/// installation artifacts with path, size, optional checksum and provenance).
public struct ISOCatalogRecord: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var path: String
    public var name: String
    public var sizeBytes: Int64
    public var checksum: String?
    public var addedAt: Date

    public init(id: UUID = UUID(), path: String, name: String, sizeBytes: Int64, checksum: String? = nil, addedAt: Date = Date()) {
        self.id = id
        self.path = path
        self.name = name
        self.sizeBytes = sizeBytes
        self.checksum = checksum
        self.addedAt = addedAt
    }
}

/// SQLite catalog: VM index, ISO inventory and the operation journal table
/// (plan §7, §8 — CatalogStore: "SQLite index, migration").
///
/// Schema changes are explicit, ordered migrations guarded by a
/// `schema_version` row — never `CREATE TABLE IF NOT EXISTS` drift (plan §7).
public final class CatalogStore: @unchecked Sendable {
    public static let databaseFileName = "thisvirt.sqlite"
    public static let currentSchemaVersion = 1

    public let database: SQLDatabase
    public let databaseURL: URL

    private static let schemaMigrations: [(version: Int, script: String)] = [
        (version: 1, script: """
        CREATE TABLE schema_version (
            version INTEGER NOT NULL
        );
        CREATE TABLE vms (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            guest_kind TEXT NOT NULL,
            guest_label TEXT NOT NULL,
            architecture TEXT NOT NULL,
            cpu_count INTEGER NOT NULL,
            memory_bytes INTEGER NOT NULL,
            revision INTEGER NOT NULL,
            schema_version INTEGER NOT NULL,
            bundle_path TEXT NOT NULL,
            updated_at REAL NOT NULL,
            last_observed_state TEXT
        );
        CREATE INDEX vms_name ON vms(name);
        CREATE TABLE isos (
            id TEXT PRIMARY KEY,
            path TEXT NOT NULL,
            name TEXT NOT NULL,
            size_bytes INTEGER NOT NULL,
            checksum TEXT,
            added_at REAL NOT NULL
        );
        CREATE TABLE operations (
            id TEXT PRIMARY KEY,
            vm_id TEXT,
            kind TEXT NOT NULL,
            status TEXT NOT NULL,
            started_at REAL NOT NULL,
            finished_at REAL,
            progress REAL,
            error_category TEXT,
            error_detail TEXT
        );
        CREATE INDEX operations_vm ON operations(vm_id);
        CREATE INDEX operations_started ON operations(started_at);
        """)
    ]

    /// Opens (creating if needed) the catalog inside `directory`.
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(Self.databaseFileName)
        self.databaseURL = url
        self.database = try SQLDatabase(path: url.path)
        try migrateIfNeeded()
    }

    /// Opens an existing catalog; fails if the schema is newer than this build.
    public func schemaVersion() throws -> Int {
        let tableExists = try database.query(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_version'"
        )
        guard !tableExists.isEmpty else { return 0 }
        let value = try database.firstValue("SELECT MAX(version) FROM schema_version")
        return Int(value?.integer ?? 0)
    }

    private func migrateIfNeeded() throws {
        var version = try schemaVersion()
        for migration in Self.schemaMigrations where migration.version > version {
            try database.executeScript(migration.script)
            if version == 0 {
                try database.execute(
                    "INSERT INTO schema_version (version) VALUES (?)",
                    arguments: [.integer(Int64(migration.version))]
                )
            } else {
                try database.execute(
                    "UPDATE schema_version SET version = ?",
                    arguments: [.integer(Int64(migration.version))]
                )
            }
            version = migration.version
        }
        guard version == Self.currentSchemaVersion else {
            throw SQLError.script(
                message: "catalog schema version \(version) does not match expected \(Self.currentSchemaVersion)"
            )
        }
    }

    // MARK: - VMs

    public func upsert(_ record: CatalogVMRecord) throws {
        try database.execute(
            """
            INSERT INTO vms (id, name, guest_kind, guest_label, architecture, cpu_count,
                             memory_bytes, revision, schema_version, bundle_path, updated_at,
                             last_observed_state)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                guest_kind = excluded.guest_kind,
                guest_label = excluded.guest_label,
                architecture = excluded.architecture,
                cpu_count = excluded.cpu_count,
                memory_bytes = excluded.memory_bytes,
                revision = excluded.revision,
                schema_version = excluded.schema_version,
                bundle_path = excluded.bundle_path,
                updated_at = excluded.updated_at,
                last_observed_state = excluded.last_observed_state
            """,
            arguments: [
                .text(record.id.uuidString),
                .text(record.name),
                .text(record.guestKind.rawValue),
                .text(record.guestLabel),
                .text(record.architecture.rawValue),
                .integer(Int64(record.cpuCount)),
                .integer(Int64(record.memoryBytes)),
                .integer(Int64(record.revision)),
                .integer(Int64(record.schemaVersion)),
                .text(record.bundlePath),
                .real(record.updatedAt.timeIntervalSince1970),
                record.lastObservedState.map(SQLValue.text) ?? .null
            ]
        )
    }

    public func vm(id: UUID) throws -> CatalogVMRecord? {
        try database.query("SELECT * FROM vms WHERE id = ?", arguments: [.text(id.uuidString)])
            .first
            .map(Self.record(from:))
    }

    /// Searchable inventory ordered by name (plan §15 — Virtual Machines list).
    public func vms(matching query: String? = nil) throws -> [CatalogVMRecord] {
        let rows: [SQLRow]
        if let query, !query.isEmpty {
            rows = try database.query(
                "SELECT * FROM vms WHERE name LIKE ? OR guest_label LIKE ? ORDER BY name",
                arguments: [.text("%\(query)%"), .text("%\(query)%")]
            )
        } else {
            rows = try database.query("SELECT * FROM vms ORDER BY name")
        }
        return rows.map(Self.record(from:))
    }

    public func removeVM(id: UUID) throws {
        try database.execute("DELETE FROM vms WHERE id = ?", arguments: [.text(id.uuidString)])
    }

    // MARK: - ISO images

    public func upsertISO(_ record: ISOCatalogRecord) throws {
        try database.execute(
            """
            INSERT INTO isos (id, path, name, size_bytes, checksum, added_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                path = excluded.path,
                name = excluded.name,
                size_bytes = excluded.size_bytes,
                checksum = excluded.checksum
            """,
            arguments: [
                .text(record.id.uuidString),
                .text(record.path),
                .text(record.name),
                .integer(record.sizeBytes),
                record.checksum.map(SQLValue.text) ?? .null,
                .real(record.addedAt.timeIntervalSince1970)
            ]
        )
    }

    public func isos() throws -> [ISOCatalogRecord] {
        try database.query("SELECT * FROM isos ORDER BY name").map { row in
            ISOCatalogRecord(
                id: UUID(uuidString: row["id"]?.string ?? "") ?? UUID(),
                path: row["path"]?.string ?? "",
                name: row["name"]?.string ?? "",
                sizeBytes: row["size_bytes"]?.integer ?? 0,
                checksum: row["checksum"]?.string,
                addedAt: Date(timeIntervalSince1970: row["added_at"]?.double ?? 0)
            )
        }
    }

    public func removeISO(id: UUID) throws {
        try database.execute("DELETE FROM isos WHERE id = ?", arguments: [.text(id.uuidString)])
    }

    // MARK: - Row mapping

    private static func record(from row: SQLRow) -> CatalogVMRecord {
        CatalogVMRecord(
            id: UUID(uuidString: row["id"]?.string ?? "") ?? UUID(),
            name: row["name"]?.string ?? "",
            guestKind: GuestKind(rawValue: row["guest_kind"]?.string ?? "") ?? .other,
            guestLabel: row["guest_label"]?.string ?? "",
            architecture: Architecture(rawValue: row["architecture"]?.string ?? "arm64") ?? .arm64,
            cpuCount: Int(row["cpu_count"]?.integer ?? 0),
            memoryBytes: UInt64(row["memory_bytes"]?.integer ?? 0),
            revision: Int(row["revision"]?.integer ?? 0),
            schemaVersion: Int(row["schema_version"]?.integer ?? 0),
            bundlePath: row["bundle_path"]?.string ?? "",
            updatedAt: Date(timeIntervalSince1970: row["updated_at"]?.double ?? 0),
            lastObservedState: row["last_observed_state"]?.string
        )
    }
}
