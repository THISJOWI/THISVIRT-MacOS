import Foundation
import Testing
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
@testable import Application

private struct FailingEFIStore: EFIVariableStoreCreating {
    func createEFIVariableStore(at url: URL) throws {
        throw NSError(domain: "TestEFI", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "simulated EFI creation failure"
        ])
    }
}

/// Creation workflow tests (plan §18 Phase 3: "failed creation cleans staging";
/// §3 VM-01; §16 journal-first).
struct VMCreationCoordinatorTests {
    private struct Context {
        let root: URL
        let libraryRoot: URL
        let catalog: CatalogStore
        let registry: BackendRegistry
        let coordinator: VMCreationCoordinator

        init(efiFactory: (any EFIVariableStoreCreating)? = nil) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-creation-test-\(UUID().uuidString)")
            libraryRoot = root.appendingPathComponent("Library")
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            registry = try TestBackendSupport.makeRegistry()
            let artifacts = ArtifactStore(efiFactory: efiFactory ?? FileEFIStore())
            coordinator = VMCreationCoordinator(
                catalog: catalog,
                artifacts: artifacts,
                registry: registry,
                libraryRoot: libraryRoot
            )
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        func request(name: String = "Ubuntu Server") throws -> CreationRequest {
            let iso = root.appendingPathComponent("ubuntu-arm64.iso")
            // A 512-byte RAW image is the smallest image VZ accepts as a disk.
            try Data(repeating: 0, count: 512).write(to: iso)
            let isoRecord = try isoCatalog.addISO(at: iso)
            return CreationRequest(
                name: name,
                guest: GuestProfile(kind: .linux, label: "Ubuntu 24.04 LTS (ARM64)"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                bootSource: .iso(isoRecord.id),
                isoURL: iso,
                diskSizeBytes: 8 * 1024 * 1024,
                libraryRoot: libraryRoot
            )
        }

        var isoCatalog: ISOCatalog { ISOCatalog(store: catalog) }
    }

    @Test("Creating a VM commits manifest, artifacts, catalog entry and journal")
    func createsCompleteBundle() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let request = try context.request()

        let created = try await context.coordinator.create(request)

        #expect(created.definition.name == "Ubuntu Server")
        #expect(created.definition.revision == 1)
        #expect(created.definition.boot.efiVariablesPath == "efi/variables")
        #expect(created.definition.disks.count == 1)
        #expect(FileManager.default.fileExists(atPath: created.layout.manifestURL.path))
        #expect(FileManager.default.fileExists(atPath: created.layout.efiVariablesURL.path))
        let disk = created.layout.diskURL(diskID: created.definition.disks[0].diskID)
        #expect(FileManager.default.fileExists(atPath: disk.path))
        #expect(try context.catalog.vm(id: created.definition.id)?.name == "Ubuntu Server")
        #expect(!FileManager.default.fileExists(atPath: created.layout.stagingDirectory.path))

        let record = try #require(try context.coordinator.journal.record(id: created.operationID))
        #expect(record.status == .succeeded)
        #expect(record.kind == "vm.create")

        let loaded = try context.coordinator.repository.load(bundleRoot: created.layout.root)
        #expect(loaded == created.definition)
        let resolved = context.coordinator.resolveArtifacts(
            definition: loaded,
            layout: created.layout
        )
        #expect(resolved.bootISOURL == request.isoURL)
        #expect(resolved.diskURLs[loaded.disks[0].diskID] == disk)
        let issues = try context.registry.factory(for: loaded).validate(definition: loaded, artifacts: resolved)
            .filter { $0.severity == .error && $0.field != "backend.entitlement" }
        #expect(issues.isEmpty)
    }

    @Test("A mid-creation failure removes the bundle, cleans staging and journals the error")
    func failedCreationCleansEverything() async throws {
        let context = try Context(efiFactory: FailingEFIStore())
        defer { context.cleanup() }
        let request = try context.request()

        do {
            _ = try await context.coordinator.create(request)
            Issue.record("Expected creation to fail")
        } catch {
            // expected
        }

        let bundle = context.libraryRoot.appendingPathComponent("Ubuntu Server.thisvirt")
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
        #expect(try context.catalog.vms().isEmpty)
        let failed = try context.coordinator.journal.records(status: .failed)
        #expect(failed.count == 1)
        #expect(failed.first?.kind == "vm.create")
        #expect(failed.first?.errorDetail?.contains("simulated EFI creation failure") == true)
    }

    @Test("Cancellation leaves no bundle or catalog entry and records cancelled")
    func cancelledCreationCleansUp() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let request = try context.request(name: "Cancelled VM")

        do {
            _ = try await context.coordinator.create(request, isCancelled: { true })
            Issue.record("Expected cancellation")
        } catch CreationError.cancelled {
            // expected
        }

        #expect(!FileManager.default.fileExists(
            atPath: context.libraryRoot.appendingPathComponent("Cancelled VM.thisvirt").path
        ))
        #expect(try context.catalog.vms().isEmpty)
        #expect(try context.coordinator.journal.records(status: .cancelled).count == 1)
    }

    @Test("Preflight reports invalid resources and duplicate names")
    func preflightValidation() async throws {
        let context = try Context()
        defer { context.cleanup() }
        var request = try context.request()
        request.cpuCount = 0
        request.diskSizeBytes = 513

        let fields = Set(await context.coordinator.validate(request: request).map(\.field))
        #expect(fields.contains("cpuCount"))
        #expect(fields.contains("diskSizeBytes"))

        _ = try await context.coordinator.create(try context.request())
        let duplicate = await context.coordinator.validate(request: try context.request())
        #expect(duplicate.contains { $0.field == "name" })
    }

    @Test("A new Windows VM automatically attaches the local ARM64 driver ISO")
    func autoAttachesWindowsDriverMedia() async throws {
        let context = try Context()
        defer { context.cleanup() }

        let driverISO = context.root.appendingPathComponent("virtio-win-0.1.240.iso")
        try Data(repeating: 0xAB, count: 2048).write(to: driverISO)
        let driverID = try context.isoCatalog.addISO(at: driverISO).id
        let driverStore = context.root.appendingPathComponent("DriverISOs/driver-catalog.json")
        try FileManager.default.createDirectory(at: driverStore.deletingLastPathComponent(), withIntermediateDirectories: true)
        let record = DriverISORecord(
            id: driverID,
            path: driverISO.path,
            name: driverISO.lastPathComponent,
            sizeBytes: 2048,
            source: "local",
            version: "0.1.240",
            channel: .stable,
            architectures: [.arm64],
            windowsVersions: ["w11"],
            families: [.netKVM],
            compatiblePCIIDs: [NICModel.virtio.expectedPCIID]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([record]).write(to: driverStore)

        let drivers = VirtIODriverManager(
            catalog: DriverISOManager(storeURL: driverStore, isoCatalog: context.isoCatalog)
        )
        let coordinator = VMCreationCoordinator(
            catalog: context.catalog,
            artifacts: ArtifactStore(efiFactory: FileEFIStore()),
            registry: try TestBackendSupport.makeRegistry(),
            libraryRoot: context.libraryRoot,
            driverManager: drivers
        )

        var request = try context.request(name: "Windows 11")
        request.guest = GuestProfile(kind: .windows, label: "Windows 11 ARM64 (Experimental)")
        request.adapters = [NetworkAdapter(mode: .nat, model: .virtio, selectionPolicy: .automatic)]

        let created = try await coordinator.create(request)
        #expect(created.definition.additionalISOs == [driverID])
        #expect(created.definition.adapters[0].effectiveNICModel == .virtio)
        #expect(created.definition.disks[0].controller == .nvme)
        let resolved = coordinator.resolveArtifacts(
            definition: created.definition,
            layout: created.layout
        )
        #expect(resolved.additionalISOURLs == [driverISO])

        var optedOut = request
        optedOut.name = "Windows No Media"
        optedOut.attachDriverMedia = false
        let withoutMedia = try await coordinator.create(optedOut)
        #expect(withoutMedia.definition.additionalISOs == nil)

        var linuxRequest = try context.request(name: "Linux VM")
        let linux = try await coordinator.create(linuxRequest)
        #expect(linux.definition.additionalISOs == nil)
    }

    @Test("Preflight warns when a Windows VM has no ARM64 driver medium")
    func warnsOnMissingDriverMedia() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let driverStore = context.root.appendingPathComponent("DriverISOs/driver-catalog.json")
        let drivers = VirtIODriverManager(
            catalog: DriverISOManager(storeURL: driverStore, isoCatalog: context.isoCatalog)
        )
        let coordinator = VMCreationCoordinator(
            catalog: context.catalog,
            artifacts: ArtifactStore(efiFactory: FileEFIStore()),
            registry: try TestBackendSupport.makeRegistry(),
            libraryRoot: context.libraryRoot,
            driverManager: drivers
        )
        var request = try context.request(name: "Windows Offline")
        request.guest = GuestProfile(kind: .windows, label: "Windows 11 ARM64 (Experimental)")
        let issues = await coordinator.validate(request: request)
        #expect(issues.contains { $0.field == "additionalISOs" && $0.severity == .warning })
        #expect(!issues.contains { $0.severity == .error })
    }

    @Test("Creation preflight reports an unregistered backend explicitly")
    func unregisteredBackendReported() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let coordinator = VMCreationCoordinator(
            catalog: context.catalog,
            artifacts: ArtifactStore(efiFactory: FileEFIStore()),
            registry: BackendRegistry(),
            libraryRoot: context.libraryRoot
        )

        let issues = await coordinator.validate(request: try context.request())
        #expect(issues.contains { $0.field == "backendID" && $0.severity == .error })
    }

    @Test("Completing installation switches boot source from ISO to disk")
    func completeInstallationEjectsISO() async throws {
        let context = try Context()
        defer { context.cleanup() }
        let created = try await context.coordinator.create(try context.request())

        let updated = try context.coordinator.completeInstallation(vmID: created.definition.id)

        #expect(updated.boot.source == .disk)
        #expect(updated.revision == created.definition.revision + 1)
        let saved = try context.coordinator.repository.load(bundleRoot: created.layout.root)
        #expect(saved == updated)
        #expect(try context.catalog.vm(id: created.definition.id)?.revision == updated.revision)
        #expect(try context.coordinator.journal.records().first?.kind == "vm.completeInstallation")
    }
}
