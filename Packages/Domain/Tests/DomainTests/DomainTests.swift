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

    @Test("Boot source manifest JSON stays portable and stable")
    func bootSourceJSONShapeIsStable() throws {
        let id = UUID(uuidString: "B7D8E9F0-1A2B-4C3D-8E5F-60718293A4B5")!
        let isoJSON = String(data: try JSONEncoder().encode(BootSource.iso(id)), encoding: .utf8)!
        #expect(isoJSON == #"{"iso":"B7D8E9F0-1A2B-4C3D-8E5F-60718293A4B5"}"#)

        let noneJSON = String(data: try JSONEncoder().encode(BootSource.none), encoding: .utf8)!
        #expect(noneJSON == #""none""#)

        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BootSource.self, from: Data(#"{"network":{}}"#.utf8))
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

    @Test("Clipboard sharing is optional and defaults to disabled for legacy manifests")
    func clipboardSharingDefaultsToDisabled() throws {
        let definition = VMDefinition(
            name: "Legacy VM",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2_147_483_648
        )
        #expect(definition.sharesClipboard == nil)
        #expect(!definition.isClipboardSharingEnabled)

        let encoded = try JSONEncoder().encode(definition)
        let parsed = try JSONSerialization.jsonObject(with: encoded)
        let object = try #require(parsed as? [String: Any])
        #expect(object["sharesClipboard"] == nil)

        let legacyJSON = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(VMDefinition.self, from: legacyJSON)
        #expect(decoded.sharesClipboard == nil)
    }

    @Test("Clipboard sharing preference round-trips as true and false")
    func clipboardSharingRoundTrip() throws {
        for value in [true, false] {
            var definition = VMDefinition(
                name: "Shared Clipboard",
                guest: GuestProfile(kind: .linux, label: "Linux"),
                cpuCount: 2,
                memoryBytes: 2_147_483_648,
                sharesClipboard: value
            )
            let encoded = try JSONEncoder().encode(definition)
            let decoded = try JSONDecoder().decode(VMDefinition.self, from: encoded)
            #expect(decoded.sharesClipboard == value)
            #expect(decoded.isClipboardSharingEnabled == value)

            definition.sharesClipboard = nil
            #expect(!definition.isClipboardSharingEnabled)
        }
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
