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

/// A cataloged disk image. Format, size and ownership live with the disk,
/// while `DiskAttachment` in the manifest only references `id` (plan §9, §11).
/// Versioned creation preset (plan §8: "Templates are versioned creation
/// presets"; §15 Templates).
public struct VMPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var guest: GuestProfile
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var diskSizeBytes: UInt64
    public var notes: String
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        guest: GuestProfile,
        cpuCount: Int,
        memoryBytes: UInt64,
        diskSizeBytes: UInt64,
        notes: String = "",
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.guest = guest
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskSizeBytes = diskSizeBytes
        self.notes = notes
        self.isBuiltIn = isBuiltIn
    }

    public static let builtIns: [VMPreset] = [
        VMPreset(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!,
            name: "Ubuntu Server (ARM64)",
            guest: GuestProfile(kind: .linux, label: "Ubuntu 24.04 LTS (ARM64)"),
            cpuCount: 2, memoryBytes: 4 * 1024 * 1024 * 1024,
            diskSizeBytes: 32 * 1024 * 1024 * 1024,
            notes: "EFI ISO install with NAT and virtio block storage.", isBuiltIn: true
        ),
        VMPreset(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000002")!,
            name: "Fedora Workstation (ARM64)",
            guest: GuestProfile(kind: .linux, label: "Fedora 41 (ARM64)"),
            cpuCount: 4, memoryBytes: 8 * 1024 * 1024 * 1024,
            diskSizeBytes: 64 * 1024 * 1024 * 1024,
            notes: "EFI ISO install with more RAM for desktop workloads.", isBuiltIn: true
        ),
        VMPreset(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000003")!,
            name: "macOS Restore Image",
            guest: GuestProfile(kind: .macos, label: "macOS 26"),
            cpuCount: 4, memoryBytes: 8 * 1024 * 1024 * 1024,
            diskSizeBytes: 128 * 1024 * 1024 * 1024,
            notes: "Requires a host-compatible local IPSW restore image.", isBuiltIn: true
        )
    ]
}

/// A cataloged virtual network (plan §10, §15 Networks).
public struct NetworkCatalogRecord: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var mode: String
    /// Physical interface name when `mode == "bridged"`.
    public var interfaceName: String?
    /// IPv4 subnet in CIDR notation when reported by vmnet.
    public var subnetCIDR: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        mode: String,
        interfaceName: String? = nil,
        subnetCIDR: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.interfaceName = interfaceName
        self.subnetCIDR = subnetCIDR
        self.createdAt = createdAt
    }
}

public struct DiskCatalogRecord: Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Library-relative when owned, absolute for an imported external disk.
    public var path: String
    public var format: String
    public var sizeBytes: UInt64
    public var ownerVMID: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        format: String = "raw",
        sizeBytes: UInt64,
        ownerVMID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.format = format
        self.sizeBytes = sizeBytes
        self.ownerVMID = ownerVMID
        self.createdAt = createdAt
    }
}

/// SQLite catalog: VM index, ISO inventory and the operation journal table
/// (plan §7, §8 — CatalogStore: "SQLite index, migration").
///
/// Schema changes are explicit, ordered migrations guarded by a
/// `schema_version` row — never `CREATE TABLE IF NOT EXISTS` drift (plan §7).
public final class CatalogStore: @unchecked Sendable {
    public static let databaseFileName = "thisvirt.sqlite"
    public static let currentSchemaVersion = 4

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
        """),
        (version: 2, script: """
        CREATE TABLE disks (
            id TEXT PRIMARY KEY,
            path TEXT NOT NULL,
            format TEXT NOT NULL,
            size_bytes INTEGER NOT NULL,
            owner_vm_id TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX disks_owner ON disks(owner_vm_id);
        """),
        (version: 3, script: """
        CREATE TABLE networks (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            mode TEXT NOT NULL,
            interface_name TEXT,
            subnet_cidr TEXT,
            created_at REAL NOT NULL
        );
        """),
        (version: 4, script: """
        CREATE TABLE presets (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            payload BLOB NOT NULL,
            is_built_in INTEGER NOT NULL,
            created_at REAL NOT NULL
        );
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

    // MARK: - Disks

    public func upsertDisk(_ record: DiskCatalogRecord) throws {
        try database.execute(
            """
            INSERT INTO disks (id, path, format, size_bytes, owner_vm_id, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                path = excluded.path,
                format = excluded.format,
                size_bytes = excluded.size_bytes,
                owner_vm_id = excluded.owner_vm_id
            """,
            arguments: [
                .text(record.id.uuidString),
                .text(record.path),
                .text(record.format),
                .integer(Int64(record.sizeBytes)),
                record.ownerVMID.map { .text($0.uuidString) } ?? .null,
                .real(record.createdAt.timeIntervalSince1970)
            ]
        )
    }

    public func disks(ownerVMID: UUID? = nil) throws -> [DiskCatalogRecord] {
        let rows: [SQLRow]
        if let ownerVMID {
            rows = try database.query(
                "SELECT * FROM disks WHERE owner_vm_id = ? ORDER BY path",
                arguments: [.text(ownerVMID.uuidString)]
            )
        } else {
            rows = try database.query("SELECT * FROM disks ORDER BY path")
        }
        return rows.map { row in
            DiskCatalogRecord(
                id: UUID(uuidString: row["id"]?.string ?? "") ?? UUID(),
                path: row["path"]?.string ?? "",
                format: row["format"]?.string ?? "raw",
                sizeBytes: UInt64(row["size_bytes"]?.integer ?? 0),
                ownerVMID: row["owner_vm_id"]?.string.flatMap(UUID.init(uuidString:)),
                createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0)
            )
        }
    }

    public func removeDisk(id: UUID) throws {
        try database.execute("DELETE FROM disks WHERE id = ?", arguments: [.text(id.uuidString)])
    }

    // MARK: - Networks

    public func upsertNetwork(_ record: NetworkCatalogRecord) throws {
        try database.execute(
            """
            INSERT INTO networks (id, name, mode, interface_name, subnet_cidr, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                mode = excluded.mode,
                interface_name = excluded.interface_name,
                subnet_cidr = excluded.subnet_cidr
            """,
            arguments: [
                .text(record.id.uuidString),
                .text(record.name),
                .text(record.mode),
                record.interfaceName.map(SQLValue.text) ?? .null,
                record.subnetCIDR.map(SQLValue.text) ?? .null,
                .real(record.createdAt.timeIntervalSince1970)
            ]
        )
    }

    public func networks() throws -> [NetworkCatalogRecord] {
        try database.query("SELECT * FROM networks ORDER BY name").map { row in
            NetworkCatalogRecord(
                id: UUID(uuidString: row["id"]?.string ?? "") ?? UUID(),
                name: row["name"]?.string ?? "",
                mode: row["mode"]?.string ?? "nat",
                interfaceName: row["interface_name"]?.string,
                subnetCIDR: row["subnet_cidr"]?.string,
                createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0)
            )
        }
    }

    public func removeNetwork(id: UUID) throws {
        try database.execute("DELETE FROM networks WHERE id = ?", arguments: [.text(id.uuidString)])
    }

    // MARK: - Presets

    @discardableResult
    public func upsertPreset(_ preset: VMPreset) throws -> VMPreset {
        let payload = try JSONEncoder().encode(preset)
        try database.execute(
            """
            INSERT INTO presets (id, name, payload, is_built_in, created_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                payload = excluded.payload
            """,
            arguments: [
                .text(preset.id.uuidString),
                .text(preset.name),
                .blob(payload),
                .integer(preset.isBuiltIn ? 1 : 0),
                .real(Date().timeIntervalSince1970)
            ]
        )
        return preset
    }

    public func presets() throws -> [VMPreset] {
        try database.query("SELECT payload FROM presets ORDER BY name").compactMap { row in
            guard let data = row["payload"]?.data else { return nil }
            return try? JSONDecoder().decode(VMPreset.self, from: data)
        }
    }

    public func removePreset(id: UUID) throws {
        try database.execute("DELETE FROM presets WHERE id = ? AND is_built_in = 0", arguments: [.text(id.uuidString)])
    }

    /// Seeds built-in presets once so the Templates screen is useful on first
    /// launch without overwriting user customizations.
    public func seedBuiltInPresetsIfEmpty() throws {
        guard try presets().isEmpty else { return }
        for preset in VMPreset.builtIns {
            try upsertPreset(preset)
        }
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
