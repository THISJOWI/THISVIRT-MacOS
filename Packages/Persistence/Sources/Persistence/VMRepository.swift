import Foundation
import Domain

/// Reads and writes VM bundle manifests (plan §8 — Persistence: "Manifest
/// reads, atomic writes").
///
/// A bundle is a directory containing `manifest.json` plus platform artifacts
/// (disk images, EFI variable store). The manifest is the source of truth; the
/// SQLite catalog is a rebuildable index (plan §7).
public struct VMRepository: Sendable {
    public static let manifestFileName = "manifest.json"

    private let migrator: ManifestMigrator

    public init(migrator: ManifestMigrator = ManifestMigrator()) {
        self.migrator = migrator
    }

    public func manifestURL(bundleRoot: URL) -> URL {
        bundleRoot.appendingPathComponent(Self.manifestFileName)
    }

    /// Loads and migrates a manifest. Missing, unreadable, corrupt and
    /// future-versioned manifests each produce a distinct error so the UI can
    /// offer the right recovery path (plan §15).
    public func load(bundleRoot: URL) throws -> VMDefinition {
        let url = manifestURL(bundleRoot: bundleRoot)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ManifestError.missing(url)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ManifestError.unreadable(url, underlying: error.localizedDescription)
        }

        let migrated = try migrator.migrateToCurrent(data)
        do {
            return try JSONDecoder().decode(VMDefinition.self, from: migrated)
        } catch {
            throw ManifestError.corrupt(String(describing: error))
        }
    }

    /// Writes the manifest atomically: stage next to the destination, flush to
    /// disk, then rename over the previous manifest. A crash or full disk can
    /// therefore never leave a half-written manifest in place (plan §4
    /// "persist changes atomically", §16 "stage output, validate, then commit").
    public func save(_ definition: VMDefinition, bundleRoot: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(definition)

        let url = manifestURL(bundleRoot: bundleRoot)
        try writeAtomically(data, to: url)
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(".\(url.lastPathComponent).staging-\(UUID().uuidString)")

        do {
            guard fileManager.createFile(atPath: staging.path, contents: nil) else {
                throw ManifestError.unwritable(url, message: "could not create staging file")
            }
            let handle = try FileHandle(forWritingTo: staging)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                try? fileManager.removeItem(at: staging)
                throw ManifestError.unwritable(url, message: error.localizedDescription)
            }
        } catch let error as ManifestError {
            throw error
        } catch {
            try? fileManager.removeItem(at: staging)
            throw ManifestError.unwritable(url, message: error.localizedDescription)
        }

        // POSIX rename is atomic within a filesystem and replaces the target.
        if rename(staging.path, url.path) != 0 {
            let message = String(cString: strerror(errno))
            try? fileManager.removeItem(at: staging)
            throw ManifestError.unwritable(url, message: message)
        }
    }
}
