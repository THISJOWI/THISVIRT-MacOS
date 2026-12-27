import Foundation

/// Creates the platform-owned EFI variable store on behalf of `ArtifactStore`.
///
/// Declared here so `Storage` has no dependency on Virtualization.framework;
/// `AppleBackend` supplies the `VZEFIVariableStore` implementation (plan §8).
public protocol EFIVariableStoreCreating: Sendable {
    func createEFIVariableStore(at url: URL) throws
}

/// Structured storage failures (plan §9: "a structured error category").
public enum StorageError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidDiskSize(UInt64)
    case insufficientSpace(required: UInt64, available: UInt64)
    case stagingEscape(URL)
    case artifactAlreadyExists(URL)
    case efiFactoryUnavailable
    case stagedArtifactMissing(URL)
    case cancelled

    public var description: String {
        switch self {
        case .invalidDiskSize(let bytes):
            "Disk size must be a positive multiple of 512 bytes (got \(bytes))."
        case .insufficientSpace(let required, let available):
            "Not enough free space: need \(required / (1024 * 1024)) MB, found \(available / (1024 * 1024)) MB."
        case .stagingEscape(let url):
            "Refusing to clean '\(url.path)' because it is outside the bundle staging directory."
        case .artifactAlreadyExists(let url):
            "Artifact already exists: \(url.lastPathComponent)."
        case .efiFactoryUnavailable:
            "No EFI variable store factory is configured for this environment."
        case .stagedArtifactMissing(let url):
            "The EFI factory did not create '\(url.lastPathComponent)'."
        case .cancelled:
            "Creation was cancelled."
        }
    }
}

/// Result of a staged artifact creation: relative paths to place in the
/// manifest once the operation commits.
public struct CreatedArtifacts: Equatable, Sendable {
    public var diskPaths: [String]
    public var efiVariablesPath: String?

    public init(diskPaths: [String], efiVariablesPath: String?) {
        self.diskPaths = diskPaths
        self.efiVariablesPath = efiVariablesPath
    }
}

/// Creates disk images and EFI variable stores in staging first, then commits
/// them into the bundle with atomic renames (plan §16: "stage output, validate,
/// then commit"; OP-01: identify and clean temporary outputs without deleting
/// originals).
public struct ArtifactStore: Sendable {
    /// `VZDiskImageStorageDeviceAttachment` accepts only RAW images whose size
    /// is a multiple of 512 bytes (capability register #25).
    public static let sectorSize: UInt64 = 512
    /// Conservative headroom for EFI variables, partition tables and metadata.
    public static let stagingReserveBytes: UInt64 = 64 * 1024 * 1024

    private let efiFactory: (any EFIVariableStoreCreating)?

    public init(efiFactory: (any EFIVariableStoreCreating)? = nil) {
        self.efiFactory = efiFactory
    }

    /// Creates every artifact for a new VM bundle. On any failure or
    /// cancellation, removes only the operation's staging directory.
    ///
    /// - Parameters:
    ///   - layout: Target bundle layout; its directories are created if needed.
    ///   - diskIDs: IDs of the disks configured in the manifest, in order.
    ///   - diskSizeBytes: Size of each created disk, in bytes.
    ///   - needsEFI: Whether to initialize an EFI variable store.
    ///   - progress: Called with a value in 0...1 as artifacts are committed.
    ///   - isCancelled: Checked between steps; throwing `.cancelled` cleans staging.
    public func createArtifacts(
        in layout: BundleLayout,
        diskIDs: [UUID],
        diskSizeBytes: UInt64,
        needsEFI: Bool,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> CreatedArtifacts {
        guard diskSizeBytes > 0, diskSizeBytes % Self.sectorSize == 0 else {
            throw StorageError.invalidDiskSize(diskSizeBytes)
        }
        if needsEFI && efiFactory == nil {
            throw StorageError.efiFactoryUnavailable
        }

        try layout.makeDirectories()
        let fileManager = FileManager.default
        let staging = layout.stagingDirectory
            .appendingPathComponent("create-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            try isCancelled?()
            let required = UInt64(diskIDs.count) * diskSizeBytes + Self.stagingReserveBytes
            if let available = availableCapacity(at: layout.root), available < required {
                throw StorageError.insufficientSpace(required: required, available: available)
            }

            let totalSteps = Double(diskIDs.count + (needsEFI ? 1 : 0))
            var completed = 0.0
            var diskPaths: [String] = []

            for diskID in diskIDs {
                try isCancelled?()
                let staged = staging.appendingPathComponent("\(diskID.uuidString).raw")
                try createSparseRawImage(at: staged, sizeBytes: diskSizeBytes)
                let finalURL = layout.diskURL(diskID: diskID)
                guard !fileManager.fileExists(atPath: finalURL.path) else {
                    throw StorageError.artifactAlreadyExists(finalURL)
                }
                try commit(staged, to: finalURL)
                diskPaths.append(layout.relativePath(of: finalURL))
                completed += 1
                progress?(completed / totalSteps)
            }

            var efiPath: String?
            if needsEFI {
                try isCancelled?()
                let stagedEFI = staging.appendingPathComponent("efi-variables")
                try efiFactory?.createEFIVariableStore(at: stagedEFI)
                guard fileManager.fileExists(atPath: stagedEFI.path) else {
                    throw StorageError.stagedArtifactMissing(stagedEFI)
                }
                guard !fileManager.fileExists(atPath: layout.efiVariablesURL.path) else {
                    throw StorageError.artifactAlreadyExists(layout.efiVariablesURL)
                }
                try commit(stagedEFI, to: layout.efiVariablesURL)
                efiPath = layout.relativePath(of: layout.efiVariablesURL)
                completed += 1
                progress?(completed / totalSteps)
            }

            try layout.cleanStaging(staging)
            return CreatedArtifacts(diskPaths: diskPaths, efiVariablesPath: efiPath)
        } catch {
            try? layout.cleanStaging(staging)
            throw error
        }
    }

    /// Creates a sparse RAW image of exactly `sizeBytes`, flushed to disk.
    public func createSparseRawImage(at url: URL, sizeBytes: UInt64) throws {
        guard sizeBytes > 0, sizeBytes % Self.sectorSize == 0 else {
            throw StorageError.invalidDiskSize(sizeBytes)
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard fileManager.createFile(atPath: url.path, contents: nil) else {
            throw StorageError.artifactAlreadyExists(url)
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.truncate(atOffset: sizeBytes)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: url)
            throw error
        }
    }

    /// Conservative available capacity of the volume containing `url`.
    public func availableCapacity(at url: URL) -> UInt64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
        ])
        // Some volumes and restricted processes report zero for important usage
        // even when the ordinary capacity is available.
        if let capacity = values?.volumeAvailableCapacityForImportantUsage, capacity > 0 {
            return UInt64(capacity)
        }
        return values?.volumeAvailableCapacity.flatMap { $0 >= 0 ? UInt64($0) : nil }
    }

    /// POSIX rename within the same filesystem (atomic for committed artifacts).
    private func commit(_ source: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if rename(source.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
