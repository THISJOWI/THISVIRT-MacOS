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
        let coordinator: VMCreationCoordinator

        init(efiFactory: (any EFIVariableStoreCreating)? = nil) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-creation-test-\(UUID().uuidString)")
            libraryRoot = root.appendingPathComponent("Library")
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            let artifacts = ArtifactStore(efiFactory: efiFactory ?? VZEFIVariableStoreFactory())
            coordinator = VMCreationCoordinator(
                catalog: catalog,
                artifacts: artifacts,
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
        let issues = context.coordinator.builder.validate(definition: loaded, artifacts: resolved)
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
