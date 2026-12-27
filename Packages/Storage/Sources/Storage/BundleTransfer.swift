import Foundation
import Domain
import Persistence

/// Portable export/import of VM bundles (plan §16: "Export/import preserves
/// referenced artifacts"; §11: "Keep paths relative where owned").
///
/// Owned files (manifest, disks, EFI variables, macOS platform artifacts) are
/// copied into a staged bundle. External references (ISO/restore image paths)
/// are described in `references.json` without copying the user's media.
public struct BundleTransfer: Sendable {
    public struct ExternalReference: Codable, Equatable, Sendable {
        public var kind: String
        public var id: String
        public var path: String

        public init(kind: String, id: String, path: String) {
            self.kind = kind
            self.id = id
            self.path = path
        }
    }

    public struct ExportResult: Sendable, Equatable {
        public var bundleURL: URL
        public var externalReferences: [ExternalReference]
    }

    public struct ImportPlan: Sendable {
        public var definition: VMDefinition
        public var source: URL
        public var externalReferences: [ExternalReference]
    }

    public enum TransferError: Error, CustomStringConvertible, Equatable, Sendable {
        case destinationExists(URL)
        case missingOwnedArtifact(String)
        case manifestMismatch(expected: UUID, found: UUID)
        case invalidReference(String)

        public var description: String {
            switch self {
            case .destinationExists(let url): "A bundle already exists at \(url.path)."
            case .missingOwnedArtifact(let name): "Bundle is incomplete: missing '\(name)'."
            case .manifestMismatch(let expected, let found):
                "Manifest ID \(found.uuidString) does not match expected \(expected.uuidString)."
            case .invalidReference(let detail): "Invalid reference: \(detail)"
            }
        }
    }

    private static let referencesFileName = "references.json"
    private let repository = VMRepository()

    public init() {}

    /// Exports `layout` to `destination`, staging all owned files first.
    @discardableResult
    public func export(
        definition: VMDefinition,
        layout: BundleLayout,
        to destination: URL,
        isoPath: String? = nil,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> ExportResult {
        let loaded = try repository.load(bundleRoot: layout.root)
        guard loaded.id == definition.id else {
            throw TransferError.manifestMismatch(expected: definition.id, found: loaded.id)
        }
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw TransferError.destinationExists(destination)
        }
        try isCancelled?()

        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).staging-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            let files = ownedFiles(in: layout, definition: loaded)
            for (index, file) in files.enumerated() {
                try isCancelled?()
                let source = layout.resolve(file)
                guard fileManager.fileExists(atPath: source.path) else {
                    throw TransferError.missingOwnedArtifact(file)
                }
                let target = staging.appendingPathComponent(file)
                try CopyJob.copyOrClone(from: source, to: target)
                progress?(Double(index + 1) / Double(files.count + 1))
            }

            var references: [ExternalReference] = []
            if case .iso(let isoID) = loaded.boot.source, let isoPath {
                references.append(ExternalReference(kind: "iso", id: isoID.uuidString, path: isoPath))
            }
            if case .restoreImage(let path) = loaded.boot.source {
                references.append(ExternalReference(kind: "restoreImage", id: loaded.id.uuidString, path: path))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(references).write(
                to: staging.appendingPathComponent(Self.referencesFileName),
                options: .atomic
            )
            progress?(1.0)
            try isCancelled?()
            if rename(staging.path, destination.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return ExportResult(bundleURL: destination, externalReferences: references)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// Validates a bundle before import: manifest decodes and every owned
    /// artifact referenced by it exists.
    public func validateImport(at source: URL) throws -> ImportPlan {
        let definition = try repository.load(bundleRoot: source)
        let layout = BundleLayout(root: source)
        for file in ownedFiles(in: layout, definition: definition) {
            guard FileManager.default.fileExists(atPath: layout.resolve(file).path) else {
                throw TransferError.missingOwnedArtifact(file)
            }
        }
        let referencesURL = source.appendingPathComponent(Self.referencesFileName)
        var references: [ExternalReference] = []
        if let data = try? Data(contentsOf: referencesURL) {
            references = (try? JSONDecoder().decode([ExternalReference].self, from: data)) ?? []
        }
        return ImportPlan(definition: definition, source: source, externalReferences: references)
    }

    /// Copies a validated bundle into `libraryRoot` under a unique name.
    @discardableResult
    public func `import`(
        _ plan: ImportPlan,
        intoLibrary libraryRoot: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (() throws -> Void)? = nil
    ) throws -> BundleLayout {
        try isCancelled?()
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let base = plan.definition.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let folderName = base.isEmpty ? "Imported VM" : base
        var destination = libraryRoot.appendingPathComponent("\(folderName).thisvirt")
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = libraryRoot.appendingPathComponent("\(folderName)-\(UUID().uuidString.prefix(6)).thisvirt")
        }
        let staging = libraryRoot
            .appendingPathComponent(".import-\(UUID().uuidString).staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            let sourceLayout = BundleLayout(root: plan.source)
            let files = ownedFiles(in: sourceLayout, definition: plan.definition)
            for (index, file) in files.enumerated() {
                try isCancelled?()
                try CopyJob.copyOrClone(
                    from: sourceLayout.resolve(file),
                    to: staging.appendingPathComponent(file)
                )
                progress?(Double(index + 1) / Double(files.count))
            }
            if let data = try? Data(contentsOf: plan.source.appendingPathComponent(Self.referencesFileName)) {
                try data.write(to: staging.appendingPathComponent(Self.referencesFileName), options: .atomic)
            }
            try isCancelled?()
            if rename(staging.path, destination.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return BundleLayout(root: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Owned, bundle-relative files to preserve in export/import.
    public func ownedFiles(in layout: BundleLayout, definition: VMDefinition) -> [String] {
        var files = [BundleLayout.manifestFileName]
        files += definition.disks.map { "\(BundleLayout.disksDirectoryName)/\($0.diskID.uuidString).raw" }
        if definition.boot.efiVariablesPath != nil {
            files.append("\(BundleLayout.efiDirectoryName)/\(BundleLayout.efiVariablesFileName)")
        }
        if definition.guest.kind == .macos {
            files += [
                BundleLayout.hardwareModelFileName,
                BundleLayout.machineIdentifierFileName,
                BundleLayout.auxiliaryStorageFileName
            ]
        }
        // Include saved-session checkpoints in offline copies (plan §13).
        let checkpointDir = layout.root.appendingPathComponent("checkpoints", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: checkpointDir.path) {
            for entry in entries where !entry.hasPrefix(".") {
                files.append("checkpoints/\(entry)")
            }
        }
        return files
    }
}
