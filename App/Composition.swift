import Foundation
import Observation
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
import Application

/// Dependency assembly for the application layer (plan §7, §8 — App/Composition).
///
/// All Apple API usage stays behind `AppleBackend` / `Installation`; UI code
/// observes read models and calls `VMCreationCoordinator`.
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
    let installation: MacOSInstallationCoordinator
    let capabilityProvider = VZCapabilityProvider()
    let setupError: String?

    var vms: [CatalogVMRecord] = []
    var isos: [ISOCatalogRecord] = []
    var capabilityReports: [CapabilityReport] = []
    var showCreationWizard = false

    private init(supportRoot: URL) {
        self.supportRoot = supportRoot
        let libraryRoot = supportRoot.appendingPathComponent("Library", isDirectory: true)
        self.libraryRoot = libraryRoot
        let installation = MacOSInstallationCoordinator()
        self.installation = installation

        let setup: Result<(CatalogStore, VMCreationCoordinator), any Error>
        do {
            let catalog = try CatalogStore(
                directory: supportRoot.appendingPathComponent("Catalog", isDirectory: true)
            )
            let coordinator = VMCreationCoordinator(
                catalog: catalog,
                installation: installation,
                libraryRoot: libraryRoot
            )
            setup = .success((catalog, coordinator))
        } catch {
            setup = .failure(error)
        }

        switch setup {
        case .success(let (catalog, coordinator)):
            self.catalog = catalog
            self.creationCoordinator = coordinator
            self.setupError = nil
            try? refresh()
        case .failure(let error):
            self.catalog = nil
            self.creationCoordinator = nil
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
        let root = record.bundlePath.hasPrefix("/")
            ? URL(fileURLWithPath: record.bundlePath)
            : libraryRoot.appendingPathComponent(record.bundlePath)
        return try? VMRepository().load(bundleRoot: root)
    }

    /// Switches a VM from installation media to its installed disk.
    func completeInstallation(vmID: UUID) throws {
        guard let creationCoordinator else { return }
        _ = try creationCoordinator.completeInstallation(vmID: vmID)
        try refresh()
    }

    var hostSummary: String {
        "\(ProcessInfo.processInfo.operatingSystemVersionString) · \(libraryRoot.path)"
    }
}
