import Foundation
import Testing
@testable import Domain

private struct StubFactory: BackendFactory, Sendable {
    let id: BackendIdentifier
    let report: CapabilityReport

    func capabilities(for definition: VMDefinition) -> [CapabilityReport] { [report] }
    func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] { [] }
    func makeRuntime(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        onEvent: @escaping @Sendable (RuntimeEvent) -> Void
    ) throws -> any VMRuntime {
        throw BackendRegistryError.unsupportedBackend(id, reason: "stub factory")
    }
}

/// Backend registry and identifier contract (architecture plan §14).
struct BackendRegistryTests {
    private func definition(kind: GuestKind = .linux, backendID: BackendIdentifier? = nil) -> VMDefinition {
        VMDefinition(
            name: "Test VM",
            guest: GuestProfile(kind: kind, label: "Test"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            backendID: backendID
        )
    }

    @Test("Identifiers are stable strings and legacy routing follows guest kind")
    func stableIdentifiersAndLegacyRouting() throws {
        #expect(BackendIdentifier.vz.rawValue == "com.thisvirt.vz")
        #expect(BackendIdentifier.qemuLegacy.rawValue == "com.thisvirt.qemu.legacy")
        #expect(BackendIdentifier.thisVirtVMM.rawValue == "com.thisvirt.vmm")
        #expect(BackendIdentifier.legacy(for: .linux) == .vz)
        #expect(BackendIdentifier.legacy(for: .macos) == .vz)
        #expect(BackendIdentifier.legacy(for: .windows) == .qemuLegacy)

        let encoded = try JSONEncoder().encode(definition())
        let decoded = try JSONDecoder().decode(VMDefinition.self, from: encoded)
        #expect(decoded.backendID == .vz)
        #expect(decoded.effectiveBackendID == .vz)
    }

    @Test("Legacy manifests without backendID route by guest kind")
    func legacyManifestDecoding() throws {
        let json = """
        {"id":"\(UUID().uuidString)","schemaVersion":2,"revision":1,"name":"Old Windows","notes":"","guest":{"kind":"windows","label":"Win","architecture":"arm64"},"cpuCount":4,"memoryBytes":8589934592,"boot":{"source":"disk"},"disks":[],"adapters":[],"shares":[]}
        """
        let decoded = try JSONDecoder().decode(VMDefinition.self, from: Data(json.utf8))
        #expect(decoded.backendID == nil)
        #expect(decoded.effectiveBackendID == .qemuLegacy)
    }

    @Test("Duplicate registration is rejected and unknown identifiers fail explicitly")
    func registrationAndResolution() throws {
        let registry = BackendRegistry()
        let first = StubFactory(id: .vz, report: CapabilityReport(id: "first", level: .supported))
        try registry.register(first)

        #expect(throws: BackendRegistryError.duplicateIdentifier(.vz)) {
            try registry.register(StubFactory(id: .vz, report: CapabilityReport(id: "second", level: .supported)))
        }
        #expect(registry.registeredIDs == [.vz])
        #expect(try registry.factory(for: definition()).id == .vz)

        let unknown = BackendIdentifier(rawValue: "com.example.futureVMM")
        #expect(throws: BackendRegistryError.unknownIdentifier(unknown)) {
            _ = try registry.factory(for: unknown)
        }
        #expect(throws: BackendRegistryError.unknownIdentifier(.qemuLegacy)) {
            _ = try registry.factory(for: definition(kind: .windows))
        }
        let reports = registry.capabilities(for: definition(kind: .windows))
        #expect(reports.count == 1)
        #expect(reports[0].level == .unavailable)
    }

    @Test("Capability answers come from the registered backend")
    func capabilitiesFromRegisteredFactory() throws {
        let registry = BackendRegistry()
        try registry.register(StubFactory(
            id: .thisVirtVMM,
            report: CapabilityReport(id: "backend.engine", level: .conditional, reason: "Experimental")
        ))
        let reports = registry.capabilities(for: definition(backendID: .thisVirtVMM))
        #expect(reports.map(\.id) == ["backend.engine"])
        #expect(reports[0].level == .conditional)
    }

    @Test("Opaque attachment handles downcast only inside the backend")
    func opaqueAttachments() {
        let token = NSObject()
        let set = BackendAttachmentSet([UUID(): BackendAttachment(token)])
        #expect(set.value(for: set.attachments.keys.first!, as: NSObject.self) === token)
        #expect(set.value(for: set.attachments.keys.first!, as: String.self) == nil)
        #expect(!set.isEmpty)
    }
}
