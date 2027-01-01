import Foundation
import CryptoKit
import Domain
import Persistence
import Activity
import Storage

/// A generation marker for one disk file: size, mtime and a SHA-256 sample of
/// the head and tail (plan §13: "Associate a state artifact with the exact
/// disk generation and configuration revision"). Sampling keeps validation fast
/// on large sparse disks; any head/tail write or resize invalidates it.
public struct DiskFingerprint: Codable, Equatable, Sendable {
    public var sizeBytes: UInt64
    public var modificationTime: Double
    public var sampleHash: String

    private static let sampleWindow = 256 * 1024

    public static func compute(for url: URL) throws -> DiskFingerprint {
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var digest = SHA256()
        digest.update(data: Data(size.bigEndian.description.utf8))
        let headLength = Int(min(UInt64(Self.sampleWindow), size))
        if headLength > 0 {
            digest.update(data: handle.readData(ofLength: headLength))
        }
        let tailStart = size > UInt64(Self.sampleWindow) ? size - UInt64(Self.sampleWindow) : 0
        if tailStart > UInt64(headLength) {
            try handle.seek(toOffset: tailStart)
            digest.update(data: handle.readData(ofLength: Int(size - tailStart)))
        }
        return DiskFingerprint(
            sizeBytes: size,
            modificationTime: mtime,
            sampleHash: digest.finalize().map { String(format: "%02x", $0) }.joined()
        )
    }
}

/// Durable checkpoint descriptor stored beside its state file in the bundle.
public struct CheckpointManifest: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var vmID: UUID
    /// Backend that produced the opaque state file (architecture plan §14).
    /// Optional so checkpoints written before backend IDs keep decoding.
    public var backendID: BackendIdentifier?
    public var configurationRevision: Int
    public var diskGenerations: [UUID: DiskFingerprint]
    /// Bundle-relative path of the saved machine state.
    public var statePath: String
    public var hostDescription: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        vmID: UUID,
        backendID: BackendIdentifier? = nil,
        configurationRevision: Int,
        diskGenerations: [UUID: DiskFingerprint],
        statePath: String,
        hostDescription: String = ProcessInfo.processInfo.operatingSystemVersionString,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.vmID = vmID
        self.backendID = backendID
        self.configurationRevision = configurationRevision
        self.diskGenerations = diskGenerations
        self.statePath = statePath
        self.hostDescription = hostDescription
        self.createdAt = createdAt
    }
}

public enum CheckpointCompatibility: Sendable, Equatable {
    case compatible
    case incompatible([String])
}

public enum CheckpointError: Error, CustomStringConvertible, Equatable, Sendable {
    case vmNotPaused(RuntimeState)
    case incompatible([String])
    case stateFileMissing(URL)
    case corruptManifest(String)

    public var description: String {
        switch self {
        case .vmNotPaused(let state):
            "A session can only be saved while the VM is paused (observed: \(state.rawValue))."
        case .incompatible(let reasons):
            "Saved state is incompatible: \(reasons.joined(separator: "; "))"
        case .stateFileMissing(let url):
            "Saved state file is missing: \(url.lastPathComponent)."
        case .corruptManifest(let detail):
            "Checkpoint manifest is unreadable: \(detail)"
        }
    }
}

/// Creates, validates and restores saved sessions (plan §13, §18 Phase 9).
public struct CheckpointCoordinator: Sendable {
    private static let directoryName = "checkpoints"

    public let repository: VMRepository
    public let catalog: CatalogStore
    public let journal: OperationJournal

    public init(catalog: CatalogStore, journal: OperationJournal? = nil) {
        self.repository = VMRepository()
        self.catalog = catalog
        self.journal = journal ?? OperationJournal(catalog: catalog)
    }

    public func checkpointsDirectory(in layout: BundleLayout) -> URL {
        layout.root.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    public func list(in layout: BundleLayout) -> [CheckpointManifest] {
        let directory = checkpointsDirectory(in: layout)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.compactMap { name in
            guard name.hasSuffix(".json") else { return nil }
            return try? JSONDecoder().decode(
                CheckpointManifest.self,
                from: Data(contentsOf: directory.appendingPathComponent(name))
            )
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Saves a paused VM's state and binds it to the current configuration
    /// revision and disk generations. State is staged before the manifest.
    public func create(
        vmID: UUID,
        bundleRoot: URL,
        runtime: any CheckpointRuntime
    ) async throws -> CheckpointManifest {
        let layout = BundleLayout(root: bundleRoot)
        let definition = try repository.load(bundleRoot: bundleRoot)
        let operation = OperationRecord(vmID: vmID, kind: "checkpoint.create")
        try journal.append(operation)

        do {
            let state = await runtime.currentState()
            guard state == .paused else { throw CheckpointError.vmNotPaused(state) }
            try await runtime.validateSaveRestoreSupport()

            var fingerprints: [UUID: DiskFingerprint] = [:]
            for disk in definition.disks {
                fingerprints[disk.diskID] = try DiskFingerprint.compute(
                    for: layout.diskURL(diskID: disk.diskID)
                )
            }

            let directory = checkpointsDirectory(in: layout)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID()
            let staging = directory.appendingPathComponent(".\(id.uuidString).state.staging-\(UUID().uuidString)")
            let finalState = directory.appendingPathComponent("\(id.uuidString).state")
            let manifest = CheckpointManifest(
                id: id,
                vmID: vmID,
                backendID: definition.effectiveBackendID,
                configurationRevision: definition.revision,
                diskGenerations: fingerprints,
                statePath: "\(Self.directoryName)/\(id.uuidString).state"
            )

            do {
                try await runtime.saveMachineState(to: staging)
                if rename(staging.path, finalState.path) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                let data = try JSONEncoder().encode(manifest)
                try data.write(to: directory.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                try? FileManager.default.removeItem(at: finalState)
                throw error
            }

            try journal.finish(id: operation.id, outcome: .succeeded)
            return manifest
        } catch {
            let category: String
            if case CheckpointError.vmNotPaused = error { category = "invalidState" }
            else { category = "checkpointFailed" }
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: category,
                errorDetail: String(describing: error)
            )
            throw error
        }
    }

    /// Rejects mismatched configuration revisions, disk generations and
    /// missing state files before restoring memory into a VM.
    public func validate(
        _ manifest: CheckpointManifest,
        definition: VMDefinition,
        layout: BundleLayout
    ) -> CheckpointCompatibility {
        var reasons: [String] = []
        if manifest.vmID != definition.id {
            reasons.append("Checkpoint belongs to another VM.")
        }
        if let checkpointBackend = manifest.backendID,
           checkpointBackend != definition.effectiveBackendID {
            reasons.append("Checkpoint was created by backend '\(checkpointBackend.rawValue)', but this VM uses '\(definition.effectiveBackendID.rawValue)'.")
        }
        if manifest.configurationRevision != definition.revision {
            reasons.append("Configuration changed (checkpoint rev \(manifest.configurationRevision), current rev \(definition.revision)).")
        }
        let currentDiskIDs = Set(definition.disks.map(\.diskID))
        if currentDiskIDs != Set(manifest.diskGenerations.keys) {
            reasons.append("Disk attachments changed since the checkpoint was saved.")
        }
        for disk in definition.disks {
            guard let expected = manifest.diskGenerations[disk.diskID] else { continue }
            let url = layout.diskURL(diskID: disk.diskID)
            let actual = try? DiskFingerprint.compute(for: url)
            if actual != expected {
                reasons.append("Disk \(disk.diskID.uuidString.prefix(8)) changed since the checkpoint was saved.")
            }
        }
        let stateURL = layout.resolve(manifest.statePath)
        if !FileManager.default.fileExists(atPath: stateURL.path) {
            reasons.append("Saved state file is missing.")
        }
        return reasons.isEmpty ? .compatible : .incompatible(reasons)
    }

    @discardableResult
    public func restore(
        _ manifest: CheckpointManifest,
        bundleRoot: URL,
        runtime: any CheckpointRuntime
    ) async throws -> VMDefinition {
        let layout = BundleLayout(root: bundleRoot)
        let definition = try repository.load(bundleRoot: bundleRoot)
        let operation = OperationRecord(vmID: definition.id, kind: "checkpoint.restore")
        try journal.append(operation)

        do {
            let compatibility = validate(manifest, definition: definition, layout: layout)
            guard compatibility == .compatible else {
                if case .incompatible(let reasons) = compatibility {
                    throw CheckpointError.incompatible(reasons)
                }
                throw CheckpointError.incompatible(["Unknown incompatibility."])
            }
            let stateURL = layout.resolve(manifest.statePath)
            guard FileManager.default.fileExists(atPath: stateURL.path) else {
                throw CheckpointError.stateFileMissing(stateURL)
            }
            try await runtime.restoreMachineState(from: stateURL)
            try journal.finish(id: operation.id, outcome: .succeeded)
            return definition
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "checkpointRestoreFailed",
                errorDetail: String(describing: error)
            )
            throw error
        }
    }
}
