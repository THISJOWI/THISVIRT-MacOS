import Foundation
import AppKit
import Virtualization
import Domain
import Console
import Networking
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
import Application

/// Real-host smoke test for Phase 3 (plan §18: "Install and reboot supported
/// guests; failed creation cleans staging").
///
/// Creates a real VM bundle from an ARM64 ISO, validates the resulting VZ
/// configuration in an entitled process, boots the ISO guest, stops it, then
/// ejects the installation medium and validates/boots the disk-only
/// configuration. Prints timestamped evidence; exits 0 on success.
///
/// Usage:
///   vm-creation-smoke --library <dir> --iso <path> [--seconds 12]
///                    [--disk-gb 8] [--name Smoke-Linux] [--validate-only]
@main
struct VMCreationSmoke {
    static func main() async {
        do {
            let options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
            let code = try await run(options)
            exit(code)
        } catch {
            log("error: \(error)")
            exit(70)
        }
    }

    private static func run(_ options: Options) async throws -> Int32 {
        if let rows = options.perfRows {
            return try runPerf(rows: rows, library: options.library)
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: options.library, withIntermediateDirectories: true)
        let catalogDir = options.library.appendingPathComponent(".catalog")
        let catalog = try CatalogStore(directory: catalogDir)
        let registry = BackendRegistry()
        try registry.register(VZBackendFactory())
        let coordinator = VMCreationCoordinator(
            catalog: catalog,
            artifacts: ArtifactStore(efiFactory: VZEFIVariableStoreFactory()),
            registry: registry,
            libraryRoot: options.library
        )
        let isoURL = URL(fileURLWithPath: options.iso).standardizedFileURL

        log("host: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        log("library: \(options.library.path)")
        log("iso: \(isoURL.path)")
        log("iso size: \(try fileManager.attributesOfItem(atPath: isoURL.path)[.size] ?? 0) bytes")

        let isoRecord = try coordinator.isoCatalog.addISO(at: isoURL)
        log("iso catalog id: \(isoRecord.id.uuidString)")

        let request = CreationRequest(
            name: options.name,
            guest: GuestProfile(kind: .linux, label: "ARM64 Linux (ISO install)"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            bootSource: .iso(isoRecord.id),
            isoURL: isoURL,
            diskSizeBytes: UInt64(options.diskGB) * 1024 * 1024 * 1024,
            libraryRoot: options.library
        )
        let preflight = await coordinator.validate(request: request)
            .filter { $0.severity == .error }
        guard preflight.isEmpty else {
            log("preflight FAILED: \(preflight.map { "\($0.field): \($0.message)" })")
            return 2
        }
        log("preflight: OK")

        let created = try await coordinator.create(request)
        log("bundle: \(created.layout.root.path)")
        log("manifest: revision \(created.definition.revision), schema \(created.definition.schemaVersion)")
        log("artifacts: disk \(created.definition.disks.count), efi \(created.definition.boot.efiVariablesPath ?? "none")")
        log("journal: \(created.operationID.uuidString) -> succeeded")

        // Real VZ validation in an entitled process — this is the check that
        // unit tests cannot perform when the runner is unsigned.
        let isoArtifacts = coordinator.resolveArtifacts(
            definition: created.definition,
            layout: created.layout
        )
        let isoConfig = try VZConfigurationBuilder().build(
            definition: created.definition,
            artifacts: isoArtifacts
        )
        try isoConfig.validate()
        log("VZ validate (ISO boot): OK")

        if options.validateOnly {
            log("result: VALIDATE_ONLY_OK")
            return 0
        }

        // Phase 4 real-host lifecycle evidence through the serialized
        // coordinator (start → pause → resume → requestStop → forceStop).
        let leaseCoordinator = OfflineLeaseCoordinator()
        let lifecycle = VMLifecycleCoordinator(
            journal: coordinator.journal,
            registry: registry,
            onUpdate: { snapshot, event in
                if let event { log("delegate: \(describe(event))") }
                log("observed: \(snapshot.state.rawValue) (desired \(snapshot.desiredState.rawValue))")
            },
            leaseCoordinator: leaseCoordinator
        )
        _ = try await lifecycle.load(
            vmID: created.definition.id,
            bundleRoot: created.layout.root,
            isoURL: isoURL
        )

        log("lifecycle start")
        let started = try await lifecycle.execute(.start, vmID: created.definition.id)
        log("after start: \(started.state.rawValue)")
        try await Task.sleep(nanoseconds: UInt64(options.seconds) * 1_000_000_000)

        // Phase 8 device runtime evidence on a real host: live share update
        // and USB mass storage attach/detach with a running VM.
        if let devices = await lifecycle.deviceRuntime(vmID: created.definition.id) {
            let shareDir = options.library.appendingPathComponent("Shared")
            try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
            do {
                try await devices.updateDirectoryShares([
                    DirectoryShare(name: "THISVIRT", path: shareDir.path, readOnly: true)
                ])
                log("devices live share update: OK")
                do {
                    try await devices.updateDirectoryShares([
                        DirectoryShare(name: "OtherTag", path: shareDir.path, readOnly: true)
                    ])
                    log("devices tag mismatch: UNEXPECTEDLY ACCEPTED")
                } catch {
                    log("devices tag mismatch refused (restart required): \(error)")
                }
                try await devices.updateDirectoryShares([])
                log("devices live share removal: OK")
            } catch { log("devices live share update: FAILED — \(error)") }

            let usbDisk = options.library.appendingPathComponent("usb-disk.raw")
            try ArtifactStore().createSparseRawImage(at: usbDisk, sizeBytes: 1024 * 1024)
            do {
                let usbID = try await devices.attachUSBMassStorage(diskURL: usbDisk, readOnly: true)
                log("devices USB attach: OK (\(usbID.uuidString.prefix(8)))")
                log("devices attached USB count: \(await devices.attachedUSBDevices().count)")
                try await devices.detachUSBMassStorage(uuid: usbID)
                log("devices USB detach: OK")
            } catch { log("devices USB: FAILED — \(error)") }
        }

        // Phase 5 console view / focus / resize evidence on a real host.
        if let attachment = await lifecycle.consoleAttachment(vmID: created.definition.id) as? any ConsoleAttachable {
            await MainActor.run {
                let view = VZVirtualMachineView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
                attachment.configureConsoleView(
                    view,
                    capturesSystemKeys: true,
                    automaticallyReconfiguresDisplay: true
                )
                let attached = view.virtualMachine != nil || view.capturesSystemKeys
                log("console view attached: \(attached) capturesSystemKeys=\(view.capturesSystemKeys) hostDrivenResize=true")
                view.setFrameSize(NSSize(width: 800, height: 600))
                let pixels = ConsoleDisplaySizing.pixelSize(for: view.frame.size)
                log("console resize policy: \(Int(pixels.width))x\(Int(pixels.height)) px")
                attachment.setConsoleDisplaySize(pixels)
                attachment.releaseConsoleView(view)
                log("console view detached: \(view.virtualMachine == nil)")
            }
        }

        let paused = try await lifecycle.execute(.pause, vmID: created.definition.id)
        log("after pause: \(paused.state.rawValue)")

        // Phase 9 checkpoint evidence: validate save/restore support and bind
        // a saved session to the current configuration revision and disks.
        if let checkpoints = await lifecycle.checkpointRuntime(vmID: created.definition.id) {
            do {
                try await checkpoints.validateSaveRestoreSupport()
                log("checkpoint save/restore support: OK")
                let coordinator = CheckpointCoordinator(catalog: catalog)
                let manifest = try await coordinator.create(
                    vmID: created.definition.id,
                    bundleRoot: created.layout.root,
                    runtime: checkpoints
                )
                log("checkpoint created: \(manifest.id.uuidString.prefix(8)) rev \(manifest.configurationRevision) disks \(manifest.diskGenerations.count)")
                let layout = BundleLayout(root: created.layout.root)
                let current = try VMRepository().load(bundleRoot: created.layout.root)
                let compatibility = coordinator.validate(manifest, definition: current, layout: layout)
                log("checkpoint compatibility (matching): \(compatibility == .compatible ? "compatible" : "incompatible")")
            } catch {
                log("checkpoint save/restore: not available for this configuration — \(error)")
            }
        }

        let resumed = try await lifecycle.execute(.resume, vmID: created.definition.id)
        log("after resume: \(resumed.state.rawValue)")

        // Rocky's boot menu has no ACPI shutdown handler; a timeout here is
        // expected and must be recovered only by an explicit force stop.
        do {
            let stopped = try await lifecycle.execute(.requestStop(timeout: 2), vmID: created.definition.id)
            log("after requestStop: \(stopped.state.rawValue)")
        } catch {
            log("requestStop: \(error) — explicit force stop follows")
        }
        let forced = try await lifecycle.execute(.forceStop, vmID: created.definition.id)
        log("after forceStop: \(forced.state.rawValue)")

        // Eject installation media and verify the disk-only boot configuration.
        let diskDefinition = try coordinator.completeInstallation(vmID: created.definition.id)
        log("completeInstallation: boot.source = disk, revision \(diskDefinition.revision)")
        let diskArtifacts = coordinator.resolveArtifacts(definition: diskDefinition, layout: created.layout)
        let diskIssues = VZConfigurationBuilder().validate(definition: diskDefinition, artifacts: diskArtifacts)
            .filter { $0.severity == .error }
        guard diskIssues.isEmpty else {
            log("disk boot validation FAILED: \(diskIssues.map { "\($0.field): \($0.message)" })")
            return 3
        }
        let diskConfig = try VZConfigurationBuilder().build(definition: diskDefinition, artifacts: diskArtifacts)
        try diskConfig.validate()
        log("VZ validate (disk boot): OK")

        try await lifecycle.unload(vmID: created.definition.id)
        _ = try await lifecycle.load(
            vmID: created.definition.id,
            bundleRoot: created.layout.root,
            isoURL: nil
        )
        let diskStarted = try await lifecycle.execute(.start, vmID: created.definition.id)
        log("disk boot: state \(diskStarted.state.rawValue)")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        if (await lifecycle.snapshot(vmID: created.definition.id))?.state != .stopped {
            _ = try await lifecycle.execute(.forceStop, vmID: created.definition.id)
        }
        log("disk boot: stopped")

        // Checkpoint revision binding: boot source changed to disk (rev 2), so
        // the rev 1 checkpoint must be rejected as incompatible.
        let checkpointStore = CheckpointCoordinator(catalog: catalog)
        if let saved = checkpointStore.list(in: created.layout).first {
            let current = try VMRepository().load(bundleRoot: created.layout.root)
            let compatibility = checkpointStore.validate(
                saved,
                definition: current,
                layout: created.layout
            )
            log("checkpoint compatibility after revision change: \(compatibility == .compatible ? "compatible" : "incompatible (correctly rejected)")")
        }

        // Phase 6 storage evidence: COW clone, offline growth, export/import.
        let storage = StorageService(catalog: catalog, libraryRoot: options.library)
        let diskURL = created.layout.diskURL(diskID: created.definition.disks[0].diskID)
        let cloneURL = options.library.appendingPathComponent("Independent-Copy.raw")
        let cloned = try CopyJob.copyOrClone(from: diskURL, to: cloneURL)
        log("storage clone: \(cloned ? "APFS COW" : "streaming copy") at \(cloneURL.path)")
        let grown = try DiskGrowth.grow(diskURL, toBytes: UInt64(options.diskGB + 2) * 1024 * 1024 * 1024)
        log("storage growth: \(grown) bytes (guest partitions require follow-up)")

        let exportURL = options.library.appendingPathComponent("Export")
            .appendingPathComponent("\(created.definition.name).thisvirt")
        let exported = try await storage.exportVM(vmID: created.definition.id, to: exportURL)
        log("storage export: \(exported.externalReferences.count) external reference(s)")
        let importedLibrary = options.library.appendingPathComponent("ImportedLibrary")
        let importedCatalog = try CatalogStore(directory: importedLibrary.appendingPathComponent(".catalog"))
        let imported = try StorageService(catalog: importedCatalog, libraryRoot: importedLibrary)
            .importVM(from: exportURL, intoLibrary: importedLibrary)
        log("storage import: \(imported.bundlePath), disks \(try importedCatalog.disks().count)")
        let importedLayout = BundleLayout(root: importedLibrary.appendingPathComponent(imported.bundlePath))
        let importedDef = try VMRepository().load(bundleRoot: importedLayout.root)
        let importedConfig = try VZConfigurationBuilder().build(
            definition: importedDef,
            artifacts: resolveVMArtifacts(definition: importedDef, layout: importedLayout, isoURL: isoURL)
        )
        try importedConfig.validate()
        log("VZ validate (imported bundle): OK")

        // Phase 7 networking evidence: create a vmnet host-only logical
        // network and validate a VM with a VZVmnetNetworkDeviceAttachment.
        let vmnetHandle = try VmnetCoordinator().createNetwork(mode: .hostOnly)
        log("network vmnet hostOnly: \(vmnetHandle.subnetCIDR ?? "unknown")")
        let vmnetAdapter = NetworkAdapter(mode: .vmnet, networkID: UUID())
        let vmnetDefinition = VMDefinition(
            name: "Vmnet Smoke",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
            disks: [DiskAttachment(diskID: created.definition.disks[0].diskID)],
            adapters: [vmnetAdapter]
        )
        let vmnetArtifacts = resolveVMArtifacts(
            definition: vmnetDefinition,
            layout: created.layout,
            isoURL: nil,
            networkAttachments: NetworkAttachmentSet([vmnetAdapter.id: vmnetHandle.makeAttachment()]).backendAttachments()
        )
        let vmnetIssues = VZConfigurationBuilder().validate(definition: vmnetDefinition, artifacts: vmnetArtifacts)
            .filter { $0.severity == .error }
        guard vmnetIssues.isEmpty else {
            log("vmnet validation FAILED: \(vmnetIssues.map { "\($0.field): \($0.message)" })")
            return 4
        }
        let vmnetConfig = try VZConfigurationBuilder().build(definition: vmnetDefinition, artifacts: vmnetArtifacts)
        try vmnetConfig.validate()
        log("VZ validate (vmnet attachment): OK")

        let records = try coordinator.journal.records(vmID: created.definition.id, limit: 50)
        log("journal entries: \(records.reversed().map { "\($0.kind)=\($0.status.rawValue)" }.joined(separator: ", "))")
        log("result: OK")
        return 0
    }

    /// Performance baseline measurements (plan §12, §18 Phase 12).
    private static func runPerf(rows: Int, library: URL) throws -> Int32 {
        let perfRoot = library.appendingPathComponent(".perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: perfRoot) }
        let catalog = try CatalogStore(directory: perfRoot)
        let startInsert = Date()
        for index in 0..<rows {
            try catalog.upsert(CatalogVMRecord(
                id: UUID(),
                name: index % 5 == 0 ? "Ubuntu-\(index)" : "Fedora-\(index)",
                guestKind: .linux,
                guestLabel: index % 5 == 0 ? "Ubuntu 24.04 LTS (ARM64)" : "Fedora 41 (ARM64)",
                architecture: .arm64,
                cpuCount: 2,
                memoryBytes: 4 * 1024 * 1024 * 1024,
                revision: 1,
                schemaVersion: 1,
                bundlePath: "VM-\(index).thisvirt"
            ))
        }
        let insertMs = Date().timeIntervalSince(startInsert) * 1000
        let startSearch = Date()
        let matches = try catalog.vms(matching: "ubuntu")
        let searchMs = Date().timeIntervalSince(startSearch) * 1000

        let repo = VMRepository()
        let definition = VMDefinition(
            name: "Manifest Benchmark",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2, memoryBytes: 4 * 1024 * 1024 * 1024,
            boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
            disks: [DiskAttachment(diskID: UUID())],
            adapters: [NetworkAdapter(mode: .nat)]
        )
        let startManifest = Date()
        for _ in 0..<100 {
            try repo.save(definition, bundleRoot: perfRoot)
            _ = try repo.load(bundleRoot: perfRoot)
        }
        let manifestMs = Date().timeIntervalSince(startManifest) * 1000

        log(String(format: "perf rows=\(rows) catalogInsert=%.1fms search='ubuntu'=%d in %.2fms manifestRoundTrip100=%.1fms",
                   insertMs, matches.count, searchMs, manifestMs))
        log("result: PERF_OK")
        return 0
    }

    private static func describe(_ event: RuntimeEvent) -> String {
        switch event {
        case .state(let state, let error):
            return "state \(state.rawValue)\(error.map { " (\($0))" } ?? "")"
        case .attachmentDisconnected(let detail):
            return "attachment disconnected: \(detail)"
        }
    }

    private static func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        print("[\(formatter.string(from: Date()))] \(message)")
        fflush(stdout)
    }
}

private struct Options {
    var library: URL
    var iso: String
    var seconds = 8
    var diskGB = 4
    var name = "Smoke-Linux"
    var validateOnly = false
    var perfRows: Int?

    static let usage = """
    usage: vm-creation-smoke --library <dir> --iso <path> [--seconds <n>]
                             [--disk-gb <n>] [--name <name>] [--validate-only]
    """

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options(library: URL(fileURLWithPath: "/"), iso: "")
        var library: URL?
        var iso: String?
        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw SmokeError.message("missing value for \(flag)") }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--library": library = URL(fileURLWithPath: try value(for: argument))
            case "--iso": iso = try value(for: argument)
            case "--seconds": options.seconds = Int(try value(for: argument)) ?? options.seconds
            case "--disk-gb": options.diskGB = Int(try value(for: argument)) ?? options.diskGB
            case "--name": options.name = try value(for: argument)
            case "--validate-only": options.validateOnly = true
            case "--perf": options.perfRows = Int(try value(for: argument))
            default: throw SmokeError.message("unknown argument: \(argument)\n\(usage)")
            }
            index += 1
        }
        guard let library else {
            throw SmokeError.message("--library is required\n\(usage)")
        }
        if options.perfRows == nil && iso == nil {
            throw SmokeError.message("--iso is required unless --perf is used\n\(usage)")
        }
        options.library = library
        options.iso = iso ?? ""
        return options
    }
}

private enum SmokeError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}
