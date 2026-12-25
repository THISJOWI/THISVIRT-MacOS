import Foundation
import Darwin

/// Owned file layout inside a `.thisvirt` VM bundle (plan §9, §11, §16).
///
/// All paths in a manifest are bundle-relative so a bundle remains portable.
/// Only files inside `root` are owned by this VM; ISO images and other external
/// references stay where the user placed them.
public struct BundleLayout: Sendable, Equatable {
    public static let manifestFileName = "manifest.json"
    public static let stagingDirectoryName = "staging"
    public static let disksDirectoryName = "disks"
    public static let efiDirectoryName = "efi"
    public static let efiVariablesFileName = "variables"
    public static let auxiliaryStorageFileName = "auxiliary-storage"
    public static let machineIdentifierFileName = "machine-identifier.bin"
    public static let hardwareModelFileName = "hardware-model.bin"

    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    public var manifestURL: URL {
        root.appendingPathComponent(Self.manifestFileName)
    }

    public var stagingDirectory: URL {
        root.appendingPathComponent(Self.stagingDirectoryName)
    }

    public var disksDirectory: URL {
        root.appendingPathComponent(Self.disksDirectoryName)
    }

    public var efiDirectory: URL {
        root.appendingPathComponent(Self.efiDirectoryName)
    }

    public var efiVariablesURL: URL {
        efiDirectory.appendingPathComponent(Self.efiVariablesFileName)
    }

    public var auxiliaryStorageURL: URL {
        root.appendingPathComponent(Self.auxiliaryStorageFileName)
    }

    public var machineIdentifierURL: URL {
        root.appendingPathComponent(Self.machineIdentifierFileName)
    }

    public var hardwareModelURL: URL {
        root.appendingPathComponent(Self.hardwareModelFileName)
    }

    public func diskURL(diskID: UUID) -> URL {
        disksDirectory.appendingPathComponent("\(diskID.uuidString).raw")
    }

    /// Returns a manifest-safe relative path for an owned artifact.
    ///
    /// Compares both lexical and symlink-resolved forms because macOS exposes
    /// `/var` and `/private/var` for the same files; a naive string prefix can
    /// otherwise leak an absolute path into the manifest (plan §9).
    public func relativePath(of url: URL) -> String {
        let candidates = [url.path, url.standardizedFileURL.path, Self.realPath(url.path)]
        let rootPaths = [root.path, root.standardizedFileURL.path, Self.realPath(root.path)]
        for candidate in candidates {
            for rootPath in rootPaths {
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                if candidate.hasPrefix(prefix) {
                    return String(candidate.dropFirst(prefix.count))
                }
            }
        }
        return url.path
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Resolves a manifest path: relative paths live inside the bundle,
    /// absolute paths are returned unchanged.
    public func resolve(_ path: String) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return root.appendingPathComponent(path)
    }

    /// Creates the directory structure needed by a new bundle.
    public func makeDirectories() throws {
        let fileManager = FileManager.default
        for directory in [root, disksDirectory, efiDirectory, stagingDirectory] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Removes only the staging subtree owned by creation jobs (plan §3:
    /// "failed creation cleans staging"). Never touches originals or the
    /// committed manifest.
    public func cleanStaging(_ staging: URL? = nil) throws {
        let target = staging ?? stagingDirectory
        guard target.path.hasPrefix(stagingDirectory.path) else {
            throw StorageError.stagingEscape(target)
        }
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }
}
