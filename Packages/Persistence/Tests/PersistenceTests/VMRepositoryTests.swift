import Foundation
import Testing
import Domain
@testable import Persistence

/// Manifest repository tests (plan §18 Phase 2 exit: "Round-trip, migration
/// and interrupted-write tests pass").
struct VMRepositoryTests {
    private let repository = VMRepository()

    private func makeBundle() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-repo-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeDefinition() -> VMDefinition {
        VMDefinition(
            id: UUID(uuidString: "5F2B7C19-3D64-4A8E-9B02-7C41D0E5A6F3")!,
            name: "Round Trip",
            notes: "saved and loaded",
            guest: GuestProfile(kind: .linux, label: "Ubuntu 24.04 LTS (ARM64)"),
            cpuCount: 4,
            memoryBytes: 4_294_967_296,
            boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables"),
            disks: [DiskAttachment(diskID: UUID())],
            adapters: [NetworkAdapter(mode: .nat)],
            shares: [DirectoryShare(name: "Shared", path: "/tmp/shared", readOnly: true)]
        )
    }

    @Test("Save then load returns an identical definition")
    func roundTrip() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        let original = makeDefinition()

        try repository.save(original, bundleRoot: bundle)
        let loaded = try repository.load(bundleRoot: bundle)

        #expect(loaded == original)
        let contents = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
        #expect(contents == [VMRepository.manifestFileName])
    }

    @Test("A failed write leaves the previous manifest intact and fully readable")
    func interruptedWritePreservesOriginal() throws {
        let bundle = try makeBundle()
        let original = makeDefinition()
        try repository.save(original, bundleRoot: bundle)

        // Make the bundle directory read-only so staging cannot be created —
        // the analogue of a write that dies before the atomic rename.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: bundle.path
        )
        var writeFailed = false
        do {
            var mutated = original
            mutated.name = "Should Never Land"
            try repository.save(mutated, bundleRoot: bundle)
        } catch {
            writeFailed = true
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bundle.path
        )

        #expect(writeFailed)
        let loaded = try repository.load(bundleRoot: bundle)
        #expect(loaded == original)

        // No staging leftovers are visible to the next operation.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
        #expect(leftovers == [VMRepository.manifestFileName])
        try? FileManager.default.removeItem(at: bundle)
    }

    @Test("An unversioned legacy draft migrates to the current schema")
    func migratesLegacyDraftManifest() throws {
        let fixtureURL = try #require(
            Bundle.module.url(forResource: "Manifest.v0-legacy", withExtension: "json", subdirectory: "Fixtures")
        )
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        try FileManager.default.copyItem(
            at: fixtureURL,
            to: bundle.appendingPathComponent(VMRepository.manifestFileName)
        )

        let loaded = try repository.load(bundleRoot: bundle)

        #expect(loaded.schemaVersion == VMDefinition.currentSchemaVersion)
        #expect(loaded.revision == 1)
        #expect(loaded.name == "Legacy Draft VM")
        #expect(loaded.adapters.isEmpty)
        #expect(loaded.shares.isEmpty)
        #expect(loaded.disks.count == 1)
        #expect(loaded.sharesClipboard == nil)
        #expect(loaded.backendID == .vz)
        #expect(loaded.effectiveBackendID == .vz)
    }

    @Test("A version 1 manifest migrates to explicit VirtIO NIC models")
    func migratesVersion1AdaptersToVirtIO() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        let manifest: [String: Any] = [
            "id": UUID().uuidString,
            "schemaVersion": 1,
            "revision": 4,
            "name": "Legacy Windows",
            "notes": "",
            "guest": ["kind": "windows", "label": "Windows 11 ARM64", "architecture": "arm64"],
            "cpuCount": 4,
            "memoryBytes": 8_589_934_592,
            "boot": ["source": "disk"],
            "disks": [],
            "adapters": [
                ["id": UUID().uuidString, "mode": "nat", "macAddress": "02:11:22:33:44:55"]
            ],
            "shares": []
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: bundle.appendingPathComponent(VMRepository.manifestFileName))

        let loaded = try repository.load(bundleRoot: bundle)
        #expect(loaded.schemaVersion == VMDefinition.currentSchemaVersion)
        #expect(loaded.adapters.count == 1)
        #expect(loaded.adapters[0].model == .virtio)
        #expect(loaded.adapters[0].effectiveNICModel == .virtio)
        #expect(loaded.adapters[0].selectionPolicy == .manual)
        #expect(loaded.adapters[0].macAddress == "02:11:22:33:44:55")
        #expect(loaded.backendID == .qemuLegacy)
        #expect(loaded.effectiveBackendID == .qemuLegacy)

        // Re-saving and reloading preserves the explicit model.
        try repository.save(loaded, bundleRoot: bundle)
        #expect(try repository.load(bundleRoot: bundle) == loaded)
    }

    @Test("Migration pins an explicit backend ID without changing bound engines")
    func migratesExplicitBackendID() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        let manifest: [String: Any] = [
            "id": UUID().uuidString,
            "schemaVersion": 2,
            "revision": 7,
            "name": "Custom Engine VM",
            "notes": "",
            "guest": ["kind": "linux", "label": "Linux", "architecture": "arm64"],
            "cpuCount": 2,
            "memoryBytes": 2_147_483_648,
            "boot": ["source": "disk"],
            "disks": [],
            "adapters": [],
            "shares": [],
            "backendID": BackendIdentifier.thisVirtVMM.rawValue
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: bundle.appendingPathComponent(VMRepository.manifestFileName))

        let loaded = try repository.load(bundleRoot: bundle)
        #expect(loaded.schemaVersion == 3)
        #expect(loaded.backendID == .thisVirtVMM)
        #expect(loaded.effectiveBackendID == .thisVirtVMM)

        try repository.save(loaded, bundleRoot: bundle)
        #expect(try repository.load(bundleRoot: bundle) == loaded)
    }

    @Test("Clipboard sharing preference survives a manifest save and load")
    func persistsClipboardSharingPreference() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        var definition = makeDefinition()
        definition.sharesClipboard = true

        try repository.save(definition, bundleRoot: bundle)
        let loaded = try repository.load(bundleRoot: bundle)
        #expect(loaded.sharesClipboard == true)
        #expect(loaded.isClipboardSharingEnabled)

        definition.sharesClipboard = false
        try repository.save(definition, bundleRoot: bundle)
        #expect(try repository.load(bundleRoot: bundle).sharesClipboard == false)
    }

    @Test("Manifests from a newer build are rejected with a clear message")
    func rejectsNewerSchemaVersion() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }

        var object: [String: Any] = [
            "id": UUID().uuidString,
            "schemaVersion": VMDefinition.currentSchemaVersion + 1,
            "name": "Future VM",
            "notes": "",
            "guest": ["kind": "linux", "label": "Future", "architecture": "arm64"],
            "cpuCount": 2,
            "memoryBytes": 2_147_483_648,
            "boot": ["source": "none"],
            "disks": [],
            "adapters": [],
            "shares": []
        ]
        object["revision"] = 7
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: repository.manifestURL(bundleRoot: bundle))

        #expect(throws: ManifestError.self) {
            try repository.load(bundleRoot: bundle)
        }
        do {
            _ = try repository.load(bundleRoot: bundle)
            Issue.record("Expected an unsupportedSchemaVersion error")
        } catch ManifestError.unsupportedSchemaVersion(let found, let supported) {
            #expect(found == VMDefinition.currentSchemaVersion + 1)
            #expect(supported == VMDefinition.currentSchemaVersion)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Missing and corrupt manifests produce distinct errors")
    func missingAndCorruptManifests() throws {
        let bundle = try makeBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }

        #expect(throws: ManifestError.self) {
            try repository.load(bundleRoot: bundle)
        }

        try Data("not json at all".utf8).write(to: repository.manifestURL(bundleRoot: bundle))
        do {
            _ = try repository.load(bundleRoot: bundle)
            Issue.record("Expected a corrupt manifest error")
        } catch ManifestError.corrupt {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
