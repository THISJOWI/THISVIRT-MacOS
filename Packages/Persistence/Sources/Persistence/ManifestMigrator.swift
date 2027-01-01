import Foundation
import Domain

/// Manifest schema migrations (plan §7: "Use explicit schema migrations and a
/// manifest revision check"; §8: "Version exported manifests and test
/// migrations with fixtures").
///
/// The manifest is the source of truth for VM configuration, so migrations
/// operate on the decoded JSON structure before it becomes a `VMDefinition`.
/// Unknown/newer schema versions are rejected with a clear error instead of
/// being silently downgraded (plan §9).
public enum ManifestError: Error, CustomStringConvertible, Sendable {
    /// No manifest exists in the bundle.
    case missing(URL)
    /// The manifest exists but cannot be read.
    case unreadable(URL, underlying: String)
    /// The manifest was written by a newer build than this one.
    case unsupportedSchemaVersion(found: Int, supported: Int)
    /// The manifest is structurally invalid.
    case corrupt(String)
    /// The manifest directory rejected the atomic write.
    case unwritable(URL, message: String)

    public var description: String {
        switch self {
        case .missing(let url):
            "No manifest found at \(url.path)."
        case .unreadable(let url, let underlying):
            "Manifest at \(url.path) could not be read: \(underlying)."
        case .unsupportedSchemaVersion(let found, let supported):
            "Manifest schema version \(found) is newer than the supported version \(supported). Update THISVIRT to open this VM."
        case .corrupt(let detail):
            "Manifest is not valid: \(detail)."
        case .unwritable(let url, let message):
            "Manifest at \(url.path) could not be written: \(message)."
        }
    }
}

public struct ManifestMigrator: Sendable {
    /// One structural migration step. Pure JSON: no filesystem or catalog access.
    public struct Migration: Sendable {
        public let from: Int
        public let to: Int
        public let apply: @Sendable (inout [String: Any]) throws -> Void

        public init(from: Int, to: Int, apply: @escaping @Sendable (inout [String: Any]) throws -> Void) {
            self.from = from
            self.to = to
            self.apply = apply
        }
    }

    public static let currentVersion = VMDefinition.currentSchemaVersion

    /// Version 0 is the unversioned pre-release draft: no `schemaVersion`, no
    /// `revision`, and no adapters/shares collections yet.
    public static let legacyDraftToVersion1 = Migration(from: 0, to: 1) { manifest in
        manifest["schemaVersion"] = 1
        if manifest["revision"] == nil {
            manifest["revision"] = 1
        }
        if manifest["adapters"] == nil {
            manifest["adapters"] = [Any]()
        }
        if manifest["shares"] == nil {
            manifest["shares"] = [Any]()
        }
    }

    /// Version 1 adapters had no explicit NIC model. Pin them to VirtIO so the
    /// migration never changes the PCI hardware seen by an installed guest
    /// (plan §8 "La migración de VM existentes debe preservar VirtIO").
    public static let version1ToVersion2 = Migration(from: 1, to: 2) { manifest in
        manifest["schemaVersion"] = 2
        guard var adapters = manifest["adapters"] as? [[String: Any]] else { return }
        for index in adapters.indices {
            if adapters[index]["model"] == nil {
                adapters[index]["model"] = NICModel.virtio.rawValue
            }
            if adapters[index]["selectionPolicy"] == nil {
                adapters[index]["selectionPolicy"] = NICSelectionPolicy.manual.rawValue
            }
        }
        manifest["adapters"] = adapters
    }

    /// Version 2 manifests used the guest kind to select the runtime. Pin the
    /// explicit backend identifier so an installed VM keeps its engine even if
    /// the guest profile or default backend changes later (architecture plan
    /// §14 "Evolution").
    public static let version2ToVersion3 = Migration(from: 2, to: 3) { manifest in
        manifest["schemaVersion"] = 3
        if manifest["backendID"] == nil {
            let guest = manifest["guest"] as? [String: Any]
            let kind = guest?["kind"] as? String ?? ""
            manifest["backendID"] = (kind == GuestKind.windows.rawValue
                ? BackendIdentifier.qemuLegacy
                : BackendIdentifier.vz).rawValue
        }
    }

    public static let standard: [Migration] = [
        legacyDraftToVersion1, version1ToVersion2, version2ToVersion3
    ]

    public var migrations: [Migration]

    public init(migrations: [Migration] = ManifestMigrator.standard) {
        self.migrations = migrations
    }

    /// Returns manifest data migrated to `currentVersion`.
    public func migrateToCurrent(_ data: Data) throws -> Data {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ManifestError.corrupt(error.localizedDescription)
        }
        guard var manifest = parsed as? [String: Any] else {
            throw ManifestError.corrupt("top-level JSON value must be an object")
        }

        var version = manifest["schemaVersion"] as? Int ?? 0
        if version > Self.currentVersion {
            throw ManifestError.unsupportedSchemaVersion(found: version, supported: Self.currentVersion)
        }

        while version < Self.currentVersion {
            guard let migration = migrations.first(where: { $0.from == version }) else {
                throw ManifestError.corrupt("no migration registered from schema version \(version)")
            }
            try migration.apply(&manifest)
            version = migration.to
            manifest["schemaVersion"] = version
        }

        return try JSONSerialization.data(withJSONObject: manifest)
    }
}
