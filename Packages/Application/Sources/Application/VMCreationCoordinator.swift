import Foundation
import Domain
import Persistence
import Activity
import Storage
import Installation

/// User-provided parameters for creating a new VM bundle (plan §3 VM-01,
/// §15 creation wizard).
public struct CreationRequest: Sendable, Equatable {
    public var name: String
    public var notes: String
    public var guest: GuestProfile
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var bootSource: BootSource
    /// External ISO path when `bootSource == .iso(id)`.
    public var isoURL: URL?
    /// Local restore image path when `bootSource == .restoreImage(path)`.
    public var restoreImageURL: URL?
    public var diskSizeBytes: UInt64
    public var diskCount: Int
    public var adapters: [NetworkAdapter]
    public var shares: [DirectoryShare]
    public var libraryRoot: URL
    /// When true and a local ARM64 driver medium is available, a Windows VM
    /// automatically gets the medium attached as read-only USB storage.
    public var attachDriverMedia: Bool

    public init(
        name: String,
        notes: String = "",
        guest: GuestProfile,
        cpuCount: Int,
        memoryBytes: UInt64,
        bootSource: BootSource,
        isoURL: URL? = nil,
        restoreImageURL: URL? = nil,
        diskSizeBytes: UInt64,
        diskCount: Int = 1,
        adapters: [NetworkAdapter] = [NetworkAdapter(mode: .nat)],
        shares: [DirectoryShare] = [],
        libraryRoot: URL,
        attachDriverMedia: Bool = true
    ) {
        self.name = name
        self.notes = notes
        self.guest = guest
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.bootSource = bootSource
        self.isoURL = isoURL
        self.restoreImageURL = restoreImageURL
        self.diskSizeBytes = diskSizeBytes
        self.diskCount = diskCount
        self.adapters = adapters
        self.shares = shares
        self.libraryRoot = libraryRoot
        self.attachDriverMedia = attachDriverMedia
    }
}

/// A committed VM: manifest written, artifacts owned, catalog and journal updated.
public struct CreatedVM: Sendable {
    public var definition: VMDefinition
    public var layout: BundleLayout
    public var operationID: UUID
}

public enum CreationError: Error, CustomStringConvertible, Equatable, Sendable {
    case validationFailed([ValidationIssue])
    case bundleAlreadyExists(URL)
    case cancelled

    public var description: String {
        switch self {
        case .validationFailed(let issues):
            issues.map { "\($0.field): \($0.message)" }.joined(separator: "; ")
        case .bundleAlreadyExists(let url):
            "A VM bundle already exists at \(url.path)."
        case .cancelled:
            "VM creation was cancelled."
        }
    }
}

/// Creates and commits VM bundles with staged artifacts, durable journaling,
/// validation and cleanup on failure (plan §16: "journal file operations before
/// changing catalog references"; §18 Phase 3: "failed creation cleans staging").
public final class VMCreationCoordinator: Sendable {
    public let repository: VMRepository
    public let catalog: CatalogStore
    public let journal: OperationJournal
    public let artifacts: ArtifactStore
    /// Backend registry used to validate a draft against its bound engine.
    public let registry: BackendRegistry
    public let installation: MacOSInstallationCoordinator
    public let isoCatalog: ISOCatalog
    public let compatibilityManager: HardwareCompatibilityManager
    public let driverManager: VirtIODriverManager?
    /// Root of the VM library, used to resolve bundle-relative catalog paths.
    public let libraryRoot: URL?

    public init(
        repository: VMRepository = VMRepository(),
        catalog: CatalogStore,
        journal: OperationJournal? = nil,
        artifacts: ArtifactStore? = nil,
        registry: BackendRegistry = BackendRegistry(),
        installation: MacOSInstallationCoordinator = MacOSInstallationCoordinator(),
        libraryRoot: URL? = nil,
        driverManager: VirtIODriverManager? = nil,
        compatibilityManager: HardwareCompatibilityManager = HardwareCompatibilityManager()
    ) {
        self.repository = repository
        self.catalog = catalog
        self.journal = journal ?? OperationJournal(catalog: catalog)
        self.artifacts = artifacts ?? ArtifactStore()
        self.registry = registry
        self.installation = installation
        self.libraryRoot = libraryRoot
        self.isoCatalog = ISOCatalog(store: catalog, libraryRoot: libraryRoot)
        self.driverManager = driverManager
        self.compatibilityManager = compatibilityManager
    }

    /// Preflight validation for the creation wizard's review step.
    public func validate(
        request: CreationRequest,
        networkAttachments: BackendAttachmentSet = BackendAttachmentSet()
    ) async -> [ValidationIssue] {
        var issues = draftDefinition(from: request).validationIssues()
        if request.diskCount < 1 {
            issues.append(ValidationIssue(field: "diskCount", message: "At least one disk is required."))
        }
        if request.diskSizeBytes < ArtifactStore.sectorSize ||
            request.diskSizeBytes % ArtifactStore.sectorSize != 0 {
            issues.append(ValidationIssue(
                field: "diskSizeBytes",
                message: "Disk size must be a positive multiple of 512 bytes."
            ))
        }
        if case .iso = request.bootSource {
            if let url = request.isoURL {
                if !FileManager.default.fileExists(atPath: url.path) {
                    issues.append(ValidationIssue(field: "boot.source", message: "Selected ISO is missing."))
                }
            } else {
                issues.append(ValidationIssue(field: "boot.source", message: "Select an installation ISO."))
            }
        }
        if case .restoreImage(let path) = request.bootSource {
            if !FileManager.default.fileExists(atPath: path) {
                issues.append(ValidationIssue(field: "boot.source", message: "Restore image not found at \(path)."))
            } else if request.guest.kind == .macos {
                do {
                    let info = try await installation.inspectRestoreImage(at: URL(fileURLWithPath: path))
                    if let minimum = info.minimumCPUCount, request.cpuCount < minimum {
                        issues.append(ValidationIssue(
                            field: "cpuCount",
                            message: "This restore image requires at least \(minimum) CPUs."
                        ))
                    }
                    if let minimum = info.minimumMemoryBytes, request.memoryBytes < minimum {
                        issues.append(ValidationIssue(
                            field: "memoryBytes",
                            message: "This restore image requires at least \(minimum / (1024 * 1024)) MB of memory."
                        ))
                    }
                } catch {
                    issues.append(ValidationIssue(field: "boot.source", message: error.localizedDescription))
                }
            }
        }
        let root = bundleRoot(for: request)
        if FileManager.default.fileExists(atPath: root.path) {
            issues.append(ValidationIssue(field: "name", message: "A VM bundle with this name already exists."))
        }
        if request.guest.kind == .windows, let driverManager {
            let readiness = driverManager.readiness(
                for: draftDefinition(from: request),
                architecture: request.guest.architecture
            )
            if !readiness.missingFamilies.isEmpty {
                issues.append(ValidationIssue(
                    field: "additionalISOs",
                    message: "No ARM64 driver medium is available yet for: " +
                        readiness.missingFamilies.map(\.displayName).joined(separator: ", ") +
                        ". Add a local virtio-win ISO before installing Windows.",
                    severity: .warning
                ))
            }
        }
        do {
            _ = try registry.factory(for: draftDefinition(from: request))
        } catch {
            issues.append(ValidationIssue(
                field: "backendID",
                message: String(describing: error)
            ))
        }
        return issues
    }

    /// Creates a new bundle: journal → stage artifacts → validate → manifest →
    /// catalog → journal success. Any failure removes only the newly created
    /// bundle and records the outcome in the journal.
    public func create(
        _ request: CreationRequest,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil,
        networkAttachments: BackendAttachmentSet = BackendAttachmentSet()
    ) async throws -> CreatedVM {
        let preflight = await validate(request: request, networkAttachments: networkAttachments)
        let errors = preflight.filter { $0.severity == .error }
        guard errors.isEmpty else { throw CreationError.validationFailed(errors) }

        let definition = draftDefinition(from: request)
        let root = bundleRoot(for: request)
        guard !FileManager.default.fileExists(atPath: root.path) else {
            throw CreationError.bundleAlreadyExists(root)
        }
        let layout = BundleLayout(root: root)
        let operation = OperationRecord(vmID: definition.id, kind: "vm.create", progress: 0)
        // Journal before touching the filesystem (plan §16).
        try journal.append(operation)
        progress?(0)

        let checkCancellation: () throws -> Void = {
            if isCancelled?() == true { throw StorageError.cancelled }
        }

        // `published` becomes true only after manifest + catalog rows commit
        // atomically. A failure before publication removes the staged bundle;
        // a failure after publication leaves the bundle intact for recovery
        // instead of orphaning catalog rows (finding F06).
        var published = false

        do {
            try checkCancellation()
            try layout.makeDirectories()

            let diskIDs = definition.disks.map(\.diskID)
            let created = try artifacts.createArtifacts(
                in: layout,
                diskIDs: diskIDs,
                diskSizeBytes: request.diskSizeBytes,
                needsEFI: definition.guest.kind != .macos,
                progress: { progress?(0.8 * $0) },
                isCancelled: checkCancellation
            )

            var finalDefinition = definition
            finalDefinition.boot.efiVariablesPath = created.efiVariablesPath
            prepareDriverMedia(for: &finalDefinition, request: request)

            if definition.guest.kind == .macos, case .restoreImage(let path) = definition.boot.source {
                let platform = try await installation.prepareArtifacts(
                    in: layout,
                    restoreImageURL: URL(fileURLWithPath: path)
                )
                try platform.hardwareModelData.write(to: layout.hardwareModelURL, options: .atomic)
                ensureMinimumResources(
                    definition: &finalDefinition,
                    cpuCount: platform.minimumCPUCount,
                    memoryBytes: platform.minimumMemoryBytes
                )
            }

            // Validate the complete definition against real artifacts before
            // committing the manifest (plan §3 VM-02, §16).
            let resolved = resolveArtifacts(
                definition: finalDefinition,
                layout: layout,
                networkAttachments: networkAttachments
            )
            let backendFactory = try registry.factory(for: finalDefinition)
            let backendIssues = backendFactory.validate(definition: finalDefinition, artifacts: resolved)
                .filter { $0.severity == .error && $0.field != "backend.entitlement" }
            guard backendIssues.isEmpty else {
                throw CreationError.validationFailed(backendIssues)
            }

            // Commit manifest and catalog rows together in one transaction so
            // the VM is never visible without its bundle or vice versa.
            try catalog.database.transaction {
                try repository.save(finalDefinition, bundleRoot: layout.root)
                let relativeRoot = relativeLibraryPath(root: root, libraryRoot: request.libraryRoot)
                try catalog.upsert(CatalogVMRecord(
                    definition: finalDefinition,
                    bundlePath: relativeRoot
                ))
                for disk in finalDefinition.disks {
                    try catalog.upsertDisk(DiskCatalogRecord(
                        id: disk.diskID,
                        path: "\(relativeRoot)/disks/\(disk.diskID.uuidString).raw",
                        sizeBytes: request.diskSizeBytes,
                        ownerVMID: finalDefinition.id
                    ))
                }
            }
            published = true

            try journal.finish(id: operation.id, outcome: .succeeded)
            try layout.cleanStaging()
            progress?(1.0)
            return CreatedVM(definition: finalDefinition, layout: layout, operationID: operation.id)
        } catch {
            // Only remove the bundle if it was never published. Once the
            // manifest and catalog rows are committed, leave the bundle in
            // place so a later launch can reconcile it (finding F06).
            if !published {
                try? layout.cleanStaging()
                try? FileManager.default.removeItem(at: layout.root)
            }
            let isCancel = (error as? CreationError) == .cancelled ||
                           (error as? StorageError) == .cancelled
            do {
                try journal.finish(
                    id: operation.id,
                    outcome: isCancel ? .cancelled : .failed,
                    errorCategory: isCancel ? "cancelled" : "creationFailed",
                    errorDetail: String(describing: error)
                )
            } catch {
                // Keep the original creation error visible.
            }
            if isCancel { throw CreationError.cancelled }
            throw error
        }
    }

    /// Switches an installed guest from its installation ISO to its target
    /// disk and bumps the manifest revision (plan §12: "After installation and
    /// shutdown, remove the installation media from the next boot configuration").
    @discardableResult
    public func completeInstallation(vmID: UUID) throws -> VMDefinition {
        guard let record = try catalog.vm(id: vmID),
              let root = catalogRoot(for: record.bundlePath)
        else {
            throw ManifestError.missing(libraryRoot?.appendingPathComponent("unknown") ?? URL(fileURLWithPath: "/"))
        }
        let layout = BundleLayout(root: root)
        var definition = try repository.load(bundleRoot: layout.root)
        guard case .iso = definition.boot.source else { return definition }

        let operation = OperationRecord(vmID: vmID, kind: "vm.completeInstallation")
        try journal.append(operation)
        do {
            definition.boot.source = .disk
            definition.revision += 1
            try repository.save(definition, bundleRoot: layout.root)
            try catalog.upsert(CatalogVMRecord(
                definition: definition,
                bundlePath: record.bundlePath,
                updatedAt: Date()
            ))
            try journal.finish(id: operation.id, outcome: .succeeded)
            return definition
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "manifestWriteFailed",
                errorDetail: error.localizedDescription
            )
            throw error
        }
    }

    /// Resolves every artifact referenced by a manifest from its bundle and
    /// the ISO catalog.
    public func resolveArtifacts(
        definition: VMDefinition,
        layout: BundleLayout,
        networkAttachments: BackendAttachmentSet = BackendAttachmentSet()
    ) -> ResolvedArtifacts {
        var isoURL: URL?
        if case .iso(let isoID) = definition.boot.source,
           let record = try? isoCatalog.iso(id: isoID) {
            isoURL = URL(fileURLWithPath: record.path)
        }
        let extraURLs = (definition.additionalISOs ?? []).compactMap { id in
            try? isoCatalog.iso(id: id).map { URL(fileURLWithPath: $0.path) }
        }
        return resolveVMArtifacts(
            definition: definition,
            layout: layout,
            isoURL: isoURL,
            additionalISOURLs: extraURLs,
            networkAttachments: networkAttachments
        )
    }

    // MARK: - Helpers

    /// Attaches the matching local VirtIO driver ISO to a new Windows VM when
    /// the configured hardware requires a driver (plan §6.B "Primera entrega").
    /// Existing VMs are never modified by this method.
    private func prepareDriverMedia(for definition: inout VMDefinition, request: CreationRequest) {
        guard definition.guest.kind == .windows, request.attachDriverMedia,
              let driverManager else { return }
        let readiness = driverManager.readiness(
            for: definition,
            architecture: definition.guest.architecture
        )
        guard let mediaID = readiness.preferredISOID else { return }
        if case .iso(let bootID) = definition.boot.source, bootID == mediaID { return }
        var additional = definition.additionalISOs ?? []
        if !additional.contains(mediaID) {
            additional.append(mediaID)
            definition.additionalISOs = additional
        }
    }

    private func draftDefinition(from request: CreationRequest) -> VMDefinition {
        let profile = compatibilityManager.profile(for: request.guest)
        let disks = (0..<max(1, request.diskCount)).map { _ in
            DiskAttachment(
                diskID: UUID(),
                controller: request.guest.kind == .windows ? profile.storageController : .virtioBlock
            )
        }
        // Resolve automatic selection to a concrete model at creation time so
        // future profile updates cannot silently change a VM's PCI hardware.
        let adapters = request.adapters.map { adapter -> NetworkAdapter in
            var resolved = adapter
            if request.guest.kind == .windows {
                if resolved.selectionPolicy == .automatic {
                    resolved.model = resolved.model ?? profile.nicModel
                } else if resolved.model == nil {
                    resolved.model = .virtio
                }
            }
            return resolved
        }
        return VMDefinition(
            name: request.name,
            notes: request.notes,
            guest: request.guest,
            cpuCount: request.cpuCount,
            memoryBytes: request.memoryBytes,
            boot: BootSpec(source: request.bootSource),
            disks: disks,
            adapters: adapters,
            shares: request.shares
        )
    }

    private func bundleRoot(for request: CreationRequest) -> URL {
        let sanitized = request.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let folder = sanitized.isEmpty ? "Untitled VM" : sanitized
        return request.libraryRoot.appendingPathComponent("\(folder).thisvirt")
    }

    private func relativeLibraryPath(root: URL, libraryRoot: URL) -> String {
        BundleLayout(root: libraryRoot).relativePath(of: root)
    }

    private func catalogRoot(for bundlePath: String) -> URL? {
        if bundlePath.hasPrefix("/") { return URL(fileURLWithPath: bundlePath) }
        return libraryRoot?.appendingPathComponent(bundlePath)
    }

    private func ensureMinimumResources(
        definition: inout VMDefinition,
        cpuCount: Int?,
        memoryBytes: UInt64?
    ) {
        if let cpuCount { definition.cpuCount = max(definition.cpuCount, cpuCount) }
        if let memoryBytes { definition.memoryBytes = max(definition.memoryBytes, memoryBytes) }
    }
}
