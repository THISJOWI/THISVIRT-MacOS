import Foundation
import Observation
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
import Application

/// MainActor-observed lifecycle snapshots (plan §9: observed state comes from
/// backend callbacks and operation results, never from the catalog).
@MainActor
@Observable
final class LifecycleStore: @unchecked Sendable {
    var snapshots: [UUID: LifecycleSnapshot] = [:]
    var lastEvent: String?
    var lastError: String?

    func apply(_ snapshot: LifecycleSnapshot, event: RuntimeEvent?) {
        snapshots[snapshot.vmID] = snapshot
        if let event {
            switch event {
            case .state(let state, let error):
                lastEvent = "\(state.rawValue)\(error.map { ": \($0)" } ?? "")"
                if state == .failed { lastError = error }
            case .attachmentDisconnected(let detail):
                lastEvent = "Attachment disconnected: \(detail)"
                lastError = lastEvent
            }
        }
        if let error = snapshot.lastError {
            lastError = error
        }
    }

    func clearError() {
        lastError = nil
    }
}

/// Dependency assembly for the application layer (plan §7, §8 — App/Composition).
///
/// All Apple API usage stays behind `AppleBackend` / `Installation`; UI code
/// observes read models and calls `VMCreationCoordinator` /
/// `VMLifecycleCoordinator`.
@MainActor
@Observable
final class AppEnvironment {

    static func make() -> AppEnvironment {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?.appendingPathComponent("ThisVirt", isDirectory: true)
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("ThisVirt")
        return AppEnvironment(supportRoot: support)
    }

    let supportRoot: URL
    let libraryRoot: URL
    let catalog: CatalogStore?
    let creationCoordinator: VMCreationCoordinator?
    let lifecycle: VMLifecycleCoordinator?
    let lifecycleStore = LifecycleStore()
    let installation: MacOSInstallationCoordinator
    let capabilityProvider = VZCapabilityProvider()
    let setupError: String?

    var vms: [CatalogVMRecord] = []
    var isos: [ISOCatalogRecord] = []
    var capabilityReports: [CapabilityReport] = []
    var lifecycleMessage: String?
    var showCreationWizard = false

    private init(supportRoot: URL) {
        self.supportRoot = supportRoot
        let libraryRoot = supportRoot.appendingPathComponent("Library", isDirectory: true)
        self.libraryRoot = libraryRoot
        let installation = MacOSInstallationCoordinator()
        self.installation = installation
        let lifecycleStore = self.lifecycleStore

        let setup: Result<(CatalogStore, VMCreationCoordinator, VMLifecycleCoordinator), any Error>
        do {
            let catalog = try CatalogStore(
                directory: supportRoot.appendingPathComponent("Catalog", isDirectory: true)
            )
            let coordinator = VMCreationCoordinator(
                catalog: catalog,
                installation: installation,
                libraryRoot: libraryRoot
            )
            let lifecycle = VMLifecycleCoordinator(
                journal: OperationJournal(catalog: catalog),
                makeRuntime: { definition, artifacts, onEvent in
                    let configuration = try VZConfigurationBuilder().build(
                        definition: definition,
                        artifacts: artifacts
                    )
                    return VZMachine(configuration: configuration, onEvent: onEvent)
                },
                onUpdate: { snapshot, event in
                    Task { @MainActor in lifecycleStore.apply(snapshot, event: event) }
                }
            )
            setup = .success((catalog, coordinator, lifecycle))
        } catch {
            setup = .failure(error)
        }

        switch setup {
        case .success(let (catalog, coordinator, lifecycle)):
            self.catalog = catalog
            self.creationCoordinator = coordinator
            self.lifecycle = lifecycle
            self.setupError = nil
            try? refresh()
        case .failure(let error):
            self.catalog = nil
            self.creationCoordinator = nil
            self.lifecycle = nil
            self.setupError = error.localizedDescription
        }
        capabilityReports = capabilityProvider.reports()
    }

    func refresh() throws {
        guard let catalog else { return }
        vms = try catalog.vms()
        isos = try catalog.isos()
    }

    @discardableResult
    func addISO(at url: URL) throws -> ISOCatalogRecord {
        guard let catalog else {
            throw NSError(domain: "ThisVirt", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Catalog is unavailable."
            ])
        }
        let record = try ISOCatalog(store: catalog).addISO(at: url)
        try refresh()
        return record
    }

    func removeISO(id: UUID) throws {
        guard let catalog else { return }
        try ISOCatalog(store: catalog).unregister(id: id)
        try refresh()
    }

    /// Loads the manifest of a cataloged VM from its bundle (without trusting
    /// catalog fields as configuration source of truth, plan §8).
    func definition(for record: CatalogVMRecord) -> VMDefinition? {
        try? VMRepository().load(bundleRoot: bundleRoot(for: record))
    }

    func bundleRoot(for record: CatalogVMRecord) -> URL {
        record.bundlePath.hasPrefix("/")
            ? URL(fileURLWithPath: record.bundlePath)
            : libraryRoot.appendingPathComponent(record.bundlePath)
    }

    /// Switches a VM from installation media to its installed disk.
    func completeInstallation(vmID: UUID) throws {
        guard let creationCoordinator else { return }
        _ = try creationCoordinator.completeInstallation(vmID: vmID)
        try refresh()
    }

    /// Loads a VM into its backend runtime, validating artifacts first.
    func loadVM(vmID: UUID) async {
        guard let lifecycle,
              let record = try? catalog?.vm(id: vmID)
        else { return }
        let root = bundleRoot(for: record)
        var isoURL: URL?
        if case .iso(let isoID) = definition(for: record)?.boot.source {
            isoURL = try? creationCoordinator?.isoCatalog.iso(id: isoID)
                .map { URL(fileURLWithPath: $0.path) }
        }
        do {
            _ = try await lifecycle.load(vmID: vmID, bundleRoot: root, isoURL: isoURL)
            lifecycleMessage = nil
        } catch {
            lifecycleMessage = String(describing: error)
        }
    }

    /// Sends one serialized lifecycle command to a VM.
    func send(_ command: LifecycleCommand, vmID: UUID) async {
        guard let lifecycle else { return }
        do {
            _ = try await lifecycle.execute(command, vmID: vmID)
            lifecycleMessage = nil
            lifecycleStore.clearError()
        } catch {
            lifecycleMessage = String(describing: error)
        }
    }

    func operations(for vmID: UUID, limit: Int = 20) -> [OperationRecord] {
        guard let catalog else { return [] }
        return (try? OperationJournal(catalog: catalog).records(vmID: vmID, limit: limit)) ?? []
    }

    var runningVMCount: Int {
        lifecycleStore.snapshots.values.filter {
            switch $0.state {
            case .stopped, .failed: false
            default: true
            }
        }.count
    }

    var hostSummary: String {
        "\(ProcessInfo.processInfo.operatingSystemVersionString) · \(libraryRoot.path)"
    }
}
