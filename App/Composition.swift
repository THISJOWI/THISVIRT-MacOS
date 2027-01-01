import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Observation
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
import Networking
import Devices
import Monitoring
import Application
import Console

/// Thread-safe observed busy states shared with `StorageService`'s
/// `@Sendable vmIsBusy` predicate. Updated whenever the MainActor lifecycle
/// store receives a snapshot, so offline storage work can reject active VMs
/// without capturing MainActor-isolated state (findings F07, F10).
final class VMBusyState: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [UUID: RuntimeState] = [:]

    func update(_ state: RuntimeState, for vmID: UUID) {
        lock.lock()
        states[vmID] = state
        lock.unlock()
    }

    func isBusy(_ vmID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let state = states[vmID] else { return false }
        switch state {
        case .stopped, .failed: return false
        default: return true
        }
    }
}

/// MainActor-observed lifecycle snapshots (plan §9: observed state comes from
/// backend callbacks and operation results, never from the catalog).
@MainActor
@Observable
final class LifecycleStore: @unchecked Sendable {
    var snapshots: [UUID: LifecycleSnapshot] = [:]
    var lastEvent: String?
    var lastError: String?
    var busyState: VMBusyState?

    func apply(_ snapshot: LifecycleSnapshot, event: RuntimeEvent?) {
        snapshots[snapshot.vmID] = snapshot
        busyState?.update(snapshot.state, for: snapshot.vmID)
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
    let storageService: StorageService?
    let networkRegistry: NetworkRegistry?
    let devicePlanner = DevicePlanner()
    let deviceCoordinator: DeviceChangeCoordinator?
    let checkpointCoordinator: CheckpointCoordinator?
    let hostSampler = HostSampler()
    let lifecycleStore = LifecycleStore()
    let consoleFullScreen = ConsoleFullScreenController()
    let consoleZoom = ConsoleZoom()
    let qemuConsoleZoom = ConsoleZoom(initialScale: 1)
    let consoleFocus = ConsoleFocusController()
    var selectedVMID: UUID?
    /// Set when a view requests a dedicated VM workspace window; consumed by
    /// the root scene via `openWindow(value:)` (plan §5, Fase 4).
    var workspaceRequestID: UUID?

    /// Internal development fallback: keep the legacy embedded detail pane in
    /// the library instead of dedicated workspace windows (plan §5).
    var integratedDetailEnabled: Bool {
        UserDefaults.standard.bool(forKey: "dev.thisvirt.integratedDetail")
    }

    func openWorkspace(vmID: UUID) {
        selectedVMID = vmID
        workspaceRequestID = vmID
    }

    func isOwnedBundle(for record: CatalogVMRecord) -> Bool {
        bundleRoot(for: record).path.hasPrefix(libraryRoot.path + "/")
    }

    var consoleTargetID: UUID? { consoleFullScreen.openVMID ?? selectedVMID }

    var activeConsoleZoom: ConsoleZoom {
        if let id = consoleTargetID, vms.first(where: { $0.id == id })?.guestKind == .windows {
            return qemuConsoleZoom
        }
        return consoleZoom
    }

    func sendToSelectedVM(_ command: LifecycleCommand) {
        guard let id = consoleTargetID else { return }
        Task {
            await send(command, vmID: id)
            if command == .forceStop || isShutdownCommand(command) {
                if consoleFullScreen.openVMID == id,
                   lifecycleStore.snapshots[id]?.state == .stopped {
                    consoleFullScreen.close()
                }
            }
        }
    }

    private func isShutdownCommand(_ command: LifecycleCommand) -> Bool {
        if case .requestStop = command { return true }
        return false
    }

    @ObservationIgnored private var devicesPanel: NSPanel?

    func showConsoleDevices(vmID: UUID? = nil) {
        guard let id = vmID ?? consoleTargetID, let record = vms.first(where: { $0.id == id }) else { return }
        devicesPanel?.close()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "\(record.name) — Settings"
        panel.contentViewController = NSHostingController(rootView: DeviceManagerView(record: record) { [weak panel] in
            panel?.close()
        }.environment(self))
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        devicesPanel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func sendConsoleKey(_ chord: ConsoleKeyChord) {
        if consoleFullScreen.isOpen {
            consoleFullScreen.send(chord)
        } else if let id = selectedVMID {
            Task {
                if let windows = await lifecycle?.consoleCommands(vmID: id) as? WindowsQEMU {
                    try? windows.command("sendkey " + chord.qemuKeys)
                } else {
                    consoleFocus.send(chord)
                }
            }
        }
    }
    let leaseCoordinator = OfflineLeaseCoordinator()
    let installation: MacOSInstallationCoordinator
    /// Backend factories are registered at the composition edge; Application
    /// and Domain depend only on the registry contract (architecture §14).
    let backendRegistry = BackendRegistry()
    let capabilityProvider = VZCapabilityProvider()
    let hardwareCompatibility = HardwareCompatibilityManager()
    let guestToolsManager = GuestToolsManager()
    var driverISOManager: DriverISOManager?
    var driverManager: VirtIODriverManager?
    let setupError: String?

    var vms: [CatalogVMRecord] = []
    var isos: [ISOCatalogRecord] = []
    var disks: [DiskCatalogRecord] = []
    var networks: [NetworkCatalogRecord] = []
    /// vmnet logical network handles MUST live in the VM-owning process.
    var vmnetHandles: [UUID: VmnetNetworkHandle] = [:]
    var storageMessage: String?
    var networkMessage: String?
    var deviceMessage: String?
    var attachedUSBDevices: [UUID: [UUID]] = [:]
    var liveMediaNames: [UUID: String] = [:]
    var checkpoints: [CheckpointManifest] = []
    var checkpointCompatibility: [UUID: CheckpointCompatibility] = [:]
    var checkpointMessage: String?
    /// Observed clipboard-sharing preference per VM, read from each manifest.
    var clipboardSharingByVM: [UUID: Bool] = [:]
    var driverRecords: [DriverISORecord] = []
    var windowsPlans: [UUID: WindowsInstallationPlan] = [:]
    var guestReports: [UUID: GuestDriverReport] = [:]
    var guestToolsConfirmed: Set<UUID> = []
    var capabilityReports: [CapabilityReport] = []
    var lifecycleMessage: String?
    var presets: [VMPreset] = []
    var selectedPreset: VMPreset?
    var hostSample: HostSample?
    var hostMessage: String?
    var showCreationWizard = false
    var navigateToSection: String?

    private init(supportRoot: URL) {
        self.supportRoot = supportRoot
        let busyState = VMBusyState()
        self.lifecycleStore.busyState = busyState
        let libraryRoot = supportRoot.appendingPathComponent("Library", isDirectory: true)
        self.libraryRoot = libraryRoot
        let installation = MacOSInstallationCoordinator()
        self.installation = installation
        let lifecycleStore = self.lifecycleStore
        let leaseCoordinator = self.leaseCoordinator

        let setup: Result<(CatalogStore, VMCreationCoordinator, VMLifecycleCoordinator, StorageService, NetworkRegistry, DeviceChangeCoordinator, CheckpointCoordinator), any Error>
        do {
            let catalog = try CatalogStore(
                directory: supportRoot.appendingPathComponent("Catalog", isDirectory: true)
            )
            let sharedISOCatalog = ISOCatalog(store: catalog, libraryRoot: libraryRoot)
            let driverCatalog = DriverISOManager(
                storeURL: supportRoot.appendingPathComponent("DriverISOs/driver-catalog.json"),
                isoCatalog: sharedISOCatalog,
                isReferenced: { id in
                    (try? sharedISOCatalog.referencedVMIDs(id: id).isEmpty == false) ?? false
                }
            )
            try? driverCatalog.syncWithISOCatalog()
            let drivers = VirtIODriverManager(catalog: driverCatalog)
            self.driverISOManager = driverCatalog
            self.driverManager = drivers
            try backendRegistry.register(VZBackendFactory())
            try backendRegistry.register(QemuLegacyBackendFactory())
            let coordinator = VMCreationCoordinator(
                catalog: catalog,
                artifacts: ArtifactStore(efiFactory: VZEFIVariableStoreFactory()),
                registry: backendRegistry,
                installation: installation,
                libraryRoot: libraryRoot,
                driverManager: drivers
            )
            let lifecycle = VMLifecycleCoordinator(
                journal: OperationJournal(catalog: catalog),
                registry: backendRegistry,
                onUpdate: { snapshot, event in
                    Task { @MainActor in lifecycleStore.apply(snapshot, event: event) }
                },
                leaseCoordinator: leaseCoordinator
            )
            let storage = StorageService(
                catalog: catalog,
                libraryRoot: libraryRoot,
                leaseCoordinator: leaseCoordinator,
                vmIsBusy: { vmID in busyState.isBusy(vmID) }
            )
            let networking = NetworkRegistry(store: catalog)
            let devices = DeviceChangeCoordinator(catalog: catalog)
            let checkpoints = CheckpointCoordinator(catalog: catalog)
            setup = .success((catalog, coordinator, lifecycle, storage, networking, devices, checkpoints))
        } catch {
            setup = .failure(error)
        }

        switch setup {
        case .success(let (catalog, coordinator, lifecycle, storage, networking, devices, checkpoints)):
            self.catalog = catalog
            self.creationCoordinator = coordinator
            self.lifecycle = lifecycle
            self.storageService = storage
            self.networkRegistry = networking
            self.deviceCoordinator = devices
            self.checkpointCoordinator = checkpoints
            self.setupError = nil
            // Reconcile bridged interfaces by stable interface identifier so a
            // relaunch does not create duplicate rows (finding F20).
            let existingInterfaces = try? catalog.networks().filter { $0.mode == NetworkMode.bridged.rawValue }
            let existingInterfaceNames = Set(existingInterfaces?.compactMap { $0.interfaceName } ?? [])
            for interface in networking.bridgedInterfaces() {
                guard !existingInterfaceNames.contains(interface.identifier) else { continue }
                try? catalog.upsertNetwork(NetworkCatalogRecord(
                    name: interface.localizedDisplayName ?? interface.identifier,
                    mode: NetworkMode.bridged.rawValue,
                    interfaceName: interface.identifier
                ))
            }
            // Recreate process-local vmnet handles for cataloged logical
            // networks so they can be attached after relaunch (finding F19).
            do {
                vmnetHandles = try networking.recreateHandlesForCatalogNetworks()
            } catch {
                networkMessage = "Could not restore logical networks: \(error.localizedDescription)"
            }
            try? catalog.seedBuiltInPresetsIfEmpty()
            try? refresh()
        case .failure(let error):
            self.catalog = nil
            self.creationCoordinator = nil
            self.lifecycle = nil
            self.storageService = nil
            self.networkRegistry = nil
            self.deviceCoordinator = nil
            self.checkpointCoordinator = nil
            self.driverISOManager = nil
            self.driverManager = nil
            self.setupError = error.localizedDescription
        }
        capabilityReports = capabilityProvider.reports() + [
            CapabilityReport(
                id: "backend.registry",
                level: .supported,
                reason: "Registered backends: " + backendRegistry.registeredIDs.map(\.rawValue).joined(separator: ", ")
            )
        ]
    }

    func refresh() throws {
        guard let catalog else { return }
        vms = try catalog.vms()
        isos = try catalog.isos()
        disks = try catalog.disks()
        networks = try catalog.networks()
        presets = try catalog.presets()
        clipboardSharingByVM = Dictionary(uniqueKeysWithValues: vms.compactMap { record in
            definition(for: record).map { ($0.id, $0.isClipboardSharingEnabled) }
        })
        driverRecords = (try? driverISOManager?.records()) ?? []
        if let driverManager {
            let assistant = WindowsInstallationAssistant(
                compatibility: hardwareCompatibility,
                drivers: driverManager,
                tools: guestToolsManager
            )
            var plans: [UUID: WindowsInstallationPlan] = [:]
            for record in vms where record.guestKind == .windows {
                guard let definition = definition(for: record) else { continue }
                let hardwareChanged = windowsPlans[record.id].map { plan in
                    plan.expectedDevices != hardwareCompatibility.expectedDevices(for: definition)
                } ?? false
                plans[record.id] = assistant.plan(
                    for: definition,
                    installingFromISO: {
                        if case .iso = definition.boot.source { return true }
                        return false
                    }(),
                    report: guestReports[record.id],
                    userConfirmed: guestToolsConfirmed.contains(record.id),
                    hardwareChanged: hardwareChanged
                )
            }
            windowsPlans = plans
        }
    }

    /// Recomputes the assistant state for a VM after a guest-side confirmation.
    func confirmWindowsTools(vmID: UUID) {
        guestToolsConfirmed.insert(vmID)
        try? refresh()
        deviceMessage = "Windows tools marked as confirmed for this VM."
    }

    /// Persists the per-VM clipboard preference through the journaled manifest
    /// commit path. The SPICE agent port is boot-time configuration, so a
    /// running VM must be stopped and started again to apply the change.
    @discardableResult
    func setClipboardSharing(vmID: UUID, enabled: Bool) -> Bool {
        guard let catalog, let deviceCoordinator,
              let record = try? catalog.vm(id: vmID),
              var definition = definition(for: record)
        else { return false }
        guard definition.isClipboardSharingEnabled != enabled else { return true }
        definition.sharesClipboard = enabled
        do {
            _ = try deviceCoordinator.stageForNextBoot(definition, bundleRoot: bundleRoot(for: record))
            try refresh()
            deviceMessage = enabled
                ? "Clipboard sharing enabled for \(record.name). Restart the VM to apply."
                : "Clipboard sharing disabled for \(record.name). Restart the VM to apply."
            return true
        } catch {
            deviceMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func addISO(at url: URL) throws -> ISOCatalogRecord {
        guard let catalog else {
            throw NSError(domain: "ThisVirt", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Catalog is unavailable."
            ])
        }
        let record = try ISOCatalog(store: catalog, libraryRoot: libraryRoot).addISO(at: url)
        // Recognise VirtIO driver media by inspecting ISO contents, not by name.
        _ = try? driverISOManager?.register(at: url)
        try refresh()
        return record
    }

    func removeISO(id: UUID) throws {
        guard let catalog else { return }
        let isoCatalog = ISOCatalog(store: catalog, libraryRoot: libraryRoot)
        let referenced = try isoCatalog.referencedVMIDs(id: id)
        guard referenced.isEmpty else {
            deviceMessage = "This ISO is used by \(referenced.count) VM(s); detach it from those VMs first."
            return
        }
        try? driverISOManager?.unregister(id: id)
        try isoCatalog.unregister(id: id)
        try refresh()
    }

    /// Registers a local VirtIO-Win ISO in the dedicated driver catalog and
    /// makes it available for automatic mounting in new Windows VMs.
    @discardableResult
    func registerDriverISO(at url: URL) throws -> DriverISORecord {
        guard let driverISOManager else {
            throw NSError(domain: "ThisVirt", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Driver catalog is unavailable."
            ])
        }
        let record = try driverISOManager.register(at: url, source: "user")
        try refresh()
        deviceMessage = "Registered driver medium \(record.name) (version \(record.version ?? "unknown"))."
        return record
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
        let extraIDs = definition(for: record)?.additionalISOs ?? []
        let extraURLs = extraIDs.compactMap { id in isos.first { $0.id == id }.map { URL(fileURLWithPath: $0.path) } }
        guard extraURLs.count == extraIDs.count else {
            lifecycleMessage = "An attached ISO is missing from the catalog."
            return
        }
        let attachments = networkAttachments(for: definition(for: record))
        do {
            _ = try await lifecycle.load(
                vmID: vmID,
                bundleRoot: root,
                isoURL: isoURL,
                additionalISOURLs: extraURLs,
                networkAttachments: attachments ?? BackendAttachmentSet()
            )
            lifecycleMessage = nil
        } catch {
            lifecycleMessage = String(describing: error)
        }
    }

    /// Prepares bridged/vmnet attachments in the VM-owning process.
    ///
    /// Resolution errors are surfaced as a typed result instead of being
    /// masked to nil (finding F21). Returns nil only when there is no
    /// definition or registry; otherwise the error is stored in
    /// `networkMessage`.
    func networkAttachments(for definition: VMDefinition?) -> BackendAttachmentSet? {
        guard let networkRegistry, let definition else { return nil }
        do {
            return try networkRegistry.attachments(for: definition, handles: vmnetHandles)
        } catch {
            networkMessage = String(describing: error)
            return nil
        }
    }

    @discardableResult
    func createNetwork(name: String, mode: NetworkMode) -> NetworkCatalogRecord? {
        guard let networkRegistry else { return nil }
        do {
            let created = try networkRegistry.createNetworkWithHandle(name: name, mode: mode)
            let record = created.record
            vmnetHandles[record.id] = created.handle
            try refresh()
            networkMessage = "Created \(mode.rawValue) network \(name) (\(record.subnetCIDR ?? "subnet unknown"))."
            return record
        } catch {
            networkMessage = String(describing: error)
            return nil
        }
    }

    func removeNetwork(id: UUID) {
        guard let networkRegistry else { return }
        do {
            try networkRegistry.removeNetwork(id: id)
            vmnetHandles.removeValue(forKey: id)
            try refresh()
            networkMessage = nil
        } catch {
            networkMessage = String(describing: error)
        }
    }

    /// Opens a dedicated full-screen window showing only the VM console, with
    /// keyboard focus captured for the guest.
    func openConsoleFullScreen(vmID: UUID, capturesSystemKeys: Bool = true) async {
        if let windows = await lifecycle?.consoleCommands(vmID: vmID) as? WindowsQEMU {
            let name = (try? catalog?.vm(id: vmID))?.name ?? "Virtual Machine"
            consoleFullScreen.openWindows(runtime: windows, vmID: vmID, title: name, zoom: qemuConsoleZoom, environment: self)
            return
        }
        guard let attachment = await lifecycle?.consoleAttachment(vmID: vmID) as? any ConsoleAttachable else {
            lifecycleMessage = "Console is not available for this VM. Load the VM first."
            return
        }
        let vmRecord = try? catalog?.vm(id: vmID)
        let name = vmRecord?.name ?? "Virtual Machine"
        consoleFullScreen.open(
            attachment: attachment,
            vmID: vmID,
            title: name,
            zoom: consoleZoom,
            environment: self,
            capturesSystemKeys: capturesSystemKeys,
            automaticallyReconfiguresDisplay: vmRecord.map {
                ConsolePresentation.supportsAutomaticDisplayResize(for: $0.guestKind)
            } ?? true
        )
    }

    enum VMDeletionError: Error, CustomStringConvertible, Sendable {
        case vmActive(RuntimeState)
        case busy(UUID)

        public var description: String {
            switch self {
            case .vmActive(let state):
                "Stop the virtual machine before deleting it (current state: \(state.rawValue))."
            case .busy(let id):
                "Virtual machine \(id.uuidString) has an operation in progress; try again shortly."
            }
        }
    }

    /// Deletes a VM from the catalog and optionally removes its library bundle.
    /// The guest must be stopped first so VZ releases its disk images and EFI
    /// variable store; the runtime and any full-screen console are detached
    /// before files are touched.
    func deleteVM(record: CatalogVMRecord, deleteFiles: Bool) async throws {
        if consoleFullScreen.openVMID == record.id {
            consoleFullScreen.close()
        }
        let state = lifecycleStore.snapshots[record.id]?.state ?? .stopped
        guard state == .stopped || state == .failed else {
            throw VMDeletionError.vmActive(state)
        }
        guard let lease = await leaseCoordinator.acquire(vmID: record.id) else {
            throw VMDeletionError.busy(record.id)
        }
        defer { Task { await lease.release() } }

        try await lifecycle?.unload(vmID: record.id)
        let root = bundleRoot(for: record)
        let owned = root.path.hasPrefix(libraryRoot.path + "/")
        if deleteFiles && owned && FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        if let catalog {
            for disk in try catalog.disks(ownerVMID: record.id) {
                try catalog.removeDisk(id: disk.id)
            }
            try catalog.removeVM(id: record.id)
        }
        lifecycleStore.snapshots.removeValue(forKey: record.id)
        lifecycleStore.clearError()
        try refresh()
        storageMessage = (deleteFiles && owned)
            ? "Deleted \(record.name) and its bundle files."
            : "Removed \(record.name) from the library."
    }

    /// Sends one serialized lifecycle command to a VM.
    func send(_ command: LifecycleCommand, vmID: UUID) async {
        guard let lifecycle else { return }
        do {
            if command == .start {
                await loadVM(vmID: vmID)
                if lifecycleMessage != nil { return }
            }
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

    /// Copies an owned disk to an independent file chosen by the user.
    func copyDisk(diskID: UUID, to destination: URL) async {
        guard let storageService else { return }
        do {
            _ = try await storageService.copyDisk(diskID: diskID, to: destination)
            try refresh()
            storageMessage = "Independent disk copy created."
        } catch {
            storageMessage = String(describing: error)
        }
    }

    func growDisk(diskID: UUID, toBytes target: UInt64) async {
        guard let storageService else { return }
        do {
            _ = try await storageService.growDisk(diskID: diskID, toBytes: target)
            try refresh()
            storageMessage = "Disk grown to \(target / (1024 * 1024 * 1024)) GB. Guest partitions must be extended inside the OS."
        } catch {
            storageMessage = String(describing: error)
        }
    }

    func exportVM(vmID: UUID, to destination: URL) async {
        guard let storageService else { return }
        do {
            _ = try await storageService.exportVM(vmID: vmID, to: destination)
            storageMessage = "Bundle exported to \(destination.lastPathComponent)."
        } catch {
            storageMessage = String(describing: error)
        }
    }

    func importVM(from source: URL) {
        guard let storageService else { return }
        do {
            _ = try storageService.importVM(from: source, intoLibrary: libraryRoot)
            try refresh()
            storageMessage = "Imported \(source.lastPathComponent)."
        } catch {
            storageMessage = String(describing: error)
        }
    }

    /// Create new sparse disks only when the user stages the configuration.
    @discardableResult
    func stageDevices(_ desired: VMDefinition, bundleRoot: URL, newDisks: [UUID: UInt64]) -> Bool {
        guard let catalog, let deviceCoordinator else { return false }
        let layout = BundleLayout(root: bundleRoot)
        var created: [UUID] = []
        do {
            for disk in desired.disks {
                guard let size = newDisks[disk.diskID] else { continue }
                let url = layout.diskURL(diskID: disk.diskID)
                try ArtifactStore().createSparseRawImage(at: url, sizeBytes: size)
                created.append(disk.diskID)
                try catalog.upsertDisk(DiskCatalogRecord(
                    id: disk.diskID,
                    path: BundleLayout(root: libraryRoot).relativePath(of: url),
                    sizeBytes: size, ownerVMID: desired.id
                ))
            }
            _ = try deviceCoordinator.stageForNextBoot(desired, bundleRoot: bundleRoot)
            deviceMessage = "Devices staged for next boot."
            try? refresh()
            return true
        } catch {
            for id in created {
                try? catalog.removeDisk(id: id)
                try? FileManager.default.removeItem(at: layout.diskURL(diskID: id))
            }
            deviceMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func applyDeviceChanges(desired: VMDefinition, bundleRoot: URL, live: Bool) async -> Bool {
        guard let deviceCoordinator else { return false }
        do {
            if live {
                guard lifecycleStore.snapshots[desired.id]?.state == .running,
                      let runtime = await lifecycle?.deviceRuntime(vmID: desired.id) else {
                    deviceMessage = "Start the VM before applying live changes."
                    return false
                }
                guard let attachments = networkAttachments(for: desired) else {
                    deviceMessage = networkMessage ?? "Could not resolve network attachments."
                    return false
                }
                _ = try await deviceCoordinator.applyLiveShareUpdate(
                    desired: desired, bundleRoot: bundleRoot, runtime: runtime,
                    networkAttachments: attachments
                )
            } else {
                _ = try deviceCoordinator.stageForNextBoot(desired, bundleRoot: bundleRoot)
            }
            try refresh()
            deviceMessage = live ? "Live device change applied." : "Change staged for next boot."
            return true
        } catch {
            deviceMessage = error.localizedDescription
            return false
        }
    }

    func refreshAttachedUSB(vmID: UUID) async {
        attachedUSBDevices[vmID] = await lifecycle?.deviceRuntime(vmID: vmID)?.attachedUSBDevices() ?? []
    }

    func attachUSB(vmID: UUID, diskURL: URL, readOnly: Bool) async {
        guard let deviceCoordinator,
              let runtime = await lifecycle?.deviceRuntime(vmID: vmID) else {
            deviceMessage = "The VM must be running to connect media."
            return
        }
        do {
            let uuid = try await deviceCoordinator.attachUSBMassStorage(
                vmID: vmID,
                diskURL: diskURL,
                readOnly: readOnly,
                runtime: runtime
            )
            liveMediaNames[uuid] = diskURL.lastPathComponent
            await refreshAttachedUSB(vmID: vmID)
            deviceMessage = "Connected \(diskURL.lastPathComponent). Eject in the guest before detaching."
        } catch {
            deviceMessage = error.localizedDescription
        }
    }

    func detachUSB(vmID: UUID, uuid: UUID) async {
        guard let deviceCoordinator,
              let runtime = await lifecycle?.deviceRuntime(vmID: vmID) else { return }
        do {
            try await deviceCoordinator.detachUSBMassStorage(vmID: vmID, uuid: uuid, runtime: runtime)
            liveMediaNames.removeValue(forKey: uuid)
            await refreshAttachedUSB(vmID: vmID)
            deviceMessage = nil
        } catch {
            deviceMessage = error.localizedDescription
        }
    }

    func refreshCheckpoints(for record: CatalogVMRecord) {
        guard let checkpointCoordinator, let definition = definition(for: record) else {
            checkpoints = []
            checkpointCompatibility = [:]
            return
        }
        let layout = BundleLayout(root: bundleRoot(for: record))
        checkpoints = checkpointCoordinator.list(in: layout)
        var compatibility: [UUID: CheckpointCompatibility] = [:]
        for manifest in checkpoints {
            compatibility[manifest.id] = checkpointCoordinator.validate(
                manifest,
                definition: definition,
                layout: layout
            )
        }
        checkpointCompatibility = compatibility
    }

    func saveCheckpoint(vmID: UUID, bundleRoot: URL) async {
        guard let checkpointCoordinator,
              let runtime = await lifecycle?.checkpointRuntime(vmID: vmID) else { return }
        do {
            _ = try await checkpointCoordinator.create(
                vmID: vmID,
                bundleRoot: bundleRoot,
                runtime: runtime
            )
            checkpointMessage = "Session saved and bound to the current disk generation."
            if let record = vms.first(where: { $0.id == vmID }) { refreshCheckpoints(for: record) }
        } catch {
            checkpointMessage = String(describing: error)
        }
    }

    func restoreCheckpoint(_ manifest: CheckpointManifest, bundleRoot: URL, vmID: UUID) async {
        guard let checkpointCoordinator,
              let runtime = await lifecycle?.checkpointRuntime(vmID: vmID) else { return }
        do {
            _ = try await checkpointCoordinator.restore(
                manifest,
                bundleRoot: bundleRoot,
                runtime: runtime
            )
            _ = try await lifecycle?.execute(.resume, vmID: vmID)
            checkpointMessage = "Saved session restored and resumed."
        } catch {
            checkpointMessage = String(describing: error)
        }
    }

    func sampleHost() async {
        let allocations = vms.map { record in
            AllocatedVM(
                id: record.id,
                cpuCount: record.cpuCount,
                memoryBytes: record.memoryBytes,
                state: lifecycleStore.snapshots[record.id]?.state ?? .stopped
            )
        }
        do {
            hostSample = try await hostSampler.sample(allocatedVMs: allocations)
            hostMessage = nil
        } catch {
            hostMessage = error.localizedDescription
        }
    }

    func operations(status: OperationStatus? = nil, limit: Int = 100) -> [OperationRecord] {
        guard let catalog else { return [] }
        return (try? OperationJournal(catalog: catalog).records(status: status, limit: limit)) ?? []
    }

    func interruptedOperations() -> [OperationRecord] {
        guard let catalog else { return [] }
        return (try? OperationJournal(catalog: catalog).interruptedOperations()) ?? []
    }

    func recoverInterruptedOperation(id: UUID) {
        guard let catalog else { return }
        do {
            try OperationJournal(catalog: catalog).finish(
                id: id,
                outcome: .cancelled,
                errorCategory: "hostRestart",
                errorDetail: "Recovered as cancelled after relaunch; artifacts remain intact."
            )
        } catch {
            hostMessage = error.localizedDescription
        }
    }

    func addISOFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Add Installation ISO"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { _ = try? addISO(at: url) }
    }

    func importBundleFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Virtual Machine Bundle"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importVM(from: url)
    }

    func usePreset(_ preset: VMPreset) {
        selectedPreset = preset
        showCreationWizard = true
    }

    func savePreset(_ preset: VMPreset) {
        guard let catalog else { return }
        _ = try? catalog.upsertPreset(preset)
        try? refresh()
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
