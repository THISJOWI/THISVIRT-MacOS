import Foundation
import Testing
@testable import Domain

/// Validation and decoding fixtures (plan §8 — Domain tests).
struct DomainTests {

    @Test("A minimal definition defaults to the current schema version")
    func minimalDefinitionUsesCurrentSchema() {
        let definition = VMDefinition(
            name: "Empty VM",
            guest: GuestProfile(kind: .linux, label: "Generic Linux (ARM64)"),
            cpuCount: 2,
            memoryBytes: 2_147_483_648
        )

        #expect(definition.schemaVersion == VMDefinition.currentSchemaVersion)
        #expect(definition.revision == 1)
        #expect(definition.disks.isEmpty)
        #expect(definition.boot.source == .none)
    }

    @Test("Boot sources encode and decode with associated values")
    func bootSourceCoding() throws {
        let sources: [BootSource] = [.none, .disk, .iso(UUID()), .restoreImage("/tmp/Image.ipsw")]
        for source in sources {
            let encoded = try JSONEncoder().encode(source)
            let decoded = try JSONDecoder().decode(BootSource.self, from: encoded)
            #expect(decoded == source)
        }
    }

    @Test("Unknown future schema versions are not silently accepted as current")
    func schemaVersionIsPreservedOnDecode() throws {
        var definition = VMDefinition(
            name: "Future",
            guest: GuestProfile(kind: .macos, label: "macOS"),
            cpuCount: 4,
            memoryBytes: 8_589_934_592
        )
        definition.schemaVersion = VMDefinition.currentSchemaVersion + 1

        let encoded = try JSONEncoder().encode(definition)
        let decoded = try JSONDecoder().decode(VMDefinition.self, from: encoded)

        #expect(decoded.schemaVersion == definition.schemaVersion)
        // The catalog must reject newer schemas with a clear message in Phase 2;
        // the domain model only guarantees the version survives round-trips.
        #expect(decoded.schemaVersion > VMDefinition.currentSchemaVersion)
    }

    @Test("Capability reports keep their reasons")
    func capabilityReportCoding() throws {
        let report = CapabilityReport(
            id: "network.vmnet",
            level: .conditional,
            reason: "Requires the vmnet entitlement and a same-process network.",
            hostRequirement: "macOS 26.0"
        )
        let decoded = try JSONDecoder().decode(CapabilityReport.self, from: JSONEncoder().encode(report))
        #expect(decoded == report)
    }
}
