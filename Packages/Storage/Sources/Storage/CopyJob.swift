import Foundation
import Darwin

/// Structured copy/growth failures (plan §11, §16).
public enum CopyJobError: Error, CustomStringConvertible, Equatable, Sendable {
    case insufficientSpace(required: UInt64, available: UInt64)
    case cancelled
    case destinationExists(URL)
    case invalidSize(UInt64)
    case shrinkNotSupported(current: UInt64, requested: UInt64)

    public var description: String {
        switch self {
        case .insufficientSpace(let required, let available):
            "Not enough free space: need \(required / (1024 * 1024)) MB, found \(available / (1024 * 1024)) MB."
        case .cancelled:
            "Copy or growth was cancelled."
        case .destinationExists(let url):
            "Destination already exists: \(url.lastPathComponent)."
        case .invalidSize(let bytes):
            "Size must be a positive multiple of 512 bytes (got \(bytes))."
        case .shrinkNotSupported(let current, let requested):
            "Disks cannot shrink from \(current) bytes to \(requested) bytes."
        }
    }
}

/// Copies disk images using APFS copy-on-write cloning when available and a
/// checked streaming copy otherwise (plan §13: "Use filesystem copy-on-write
/// cloning when available and fall back to a normal copy. A filesystem clone
/// is an independent file, not a linked-clone dependency tree").
///
/// The source is never modified; output is staged and only registered by the
/// caller after the atomic rename succeeds (plan §16, OP-01).
public struct CopyJob: Sendable {
    private static let chunkSize = 1024 * 1024

    /// Returns `true` when a filesystem clone was used, `false` for a byte copy.
    @discardableResult
    public static func copyOrClone(
        from source: URL,
        to destination: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: source.path) else {
            throw StorageError.stagedArtifactMissing(source)
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw CopyJobError.destinationExists(destination)
        }
        try isCancelled?()

        let attributes = try fileManager.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let required = size + ArtifactStore.stagingReserveBytes
        if let available = ArtifactStore().availableCapacity(at: destination.deletingLastPathComponent()),
           available < required {
            throw CopyJobError.insufficientSpace(required: required, available: available)
        }

        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).staging-\(UUID().uuidString)")

        do {
            try isCancelled?()
            let cloned = clonefile(source.path, staging.path, 0) == 0
            if !cloned {
                try streamCopy(from: source, to: staging, size: size, progress: progress, isCancelled: isCancelled)
            }
            progress?(1.0)
            try isCancelled?()
            if rename(staging.path, destination.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return cloned
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private static func streamCopy(
        from source: URL,
        to staging: URL,
        size: UInt64,
        progress: (@Sendable (Double) -> Void)?,
        isCancelled: (() throws -> Void)?
    ) throws {
        let fileManager = FileManager.default
        guard fileManager.createFile(atPath: staging.path, contents: nil) else {
            throw StorageError.artifactAlreadyExists(staging)
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: staging)
        defer { try? writer.close() }

        var copied: UInt64 = 0
        while copied < size {
            try isCancelled?()
            let chunk = reader.readData(ofLength: chunkSize)
            guard !chunk.isEmpty else { break }
            try writer.write(contentsOf: chunk)
            copied += UInt64(chunk.count)
            progress?(size == 0 ? 1.0 : Double(copied) / Double(size))
        }
        try writer.synchronize()
    }
}

/// Offline disk growth. Disk size remains a multiple of 512 bytes and growth
/// is checked against conservative free space before `truncate` (plan §11).
public struct DiskGrowth: Sendable {
    public static func grow(
        _ url: URL,
        toBytes target: UInt64,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> UInt64 {
        guard target > 0, target % ArtifactStore.sectorSize == 0 else {
            throw CopyJobError.invalidSize(target)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let current = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard target >= current else {
            throw CopyJobError.shrinkNotSupported(current: current, requested: target)
        }
        try isCancelled?()
        let delta = target - current
        let required = delta + ArtifactStore.stagingReserveBytes
        if let available = ArtifactStore().availableCapacity(at: url), available < required {
            throw CopyJobError.insufficientSpace(required: required, available: available)
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.truncate(atOffset: target)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        return target
    }
}
