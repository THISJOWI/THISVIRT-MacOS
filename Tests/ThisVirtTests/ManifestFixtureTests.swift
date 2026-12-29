import Foundation
import Testing
import Domain

/// Manifest fixture tests (plan §8 — Domain: "Validation and decoding fixtures").
///
/// The fixture in `Tests/Fixtures/VMDefinition.v1.json` is the canonical
/// example of a version 1 manifest. It must keep decoding as long as the
/// package supports schema version 1; migrations are added in Phase 2.
struct ManifestFixtureTests {
    private static var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()          // ManifestFixtureTests.swift
            .deletingLastPathComponent()          // ThisVirtTests
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("VMDefinition.v1.json")
    }

    private static func loadFixtureData() throws -> Data {
        try Data(contentsOf: fixtureURL)
    }

    @Test("Decodes a version 1 manifest fixture")
    func decodesVersion1Manifest() throws {
        let definition = try JSONDecoder().decode(VMDefinition.self, from: Self.loadFixtureData())

        #expect(definition.id.uuidString == "5F2B7C19-3D64-4A8E-9B02-7C41D0E5A6F3")
        #expect(definition.schemaVersion == 1)
        #expect(definition.revision == 3)
        #expect(definition.name == "Ubuntu 24.04 ARM64")
        #expect(definition.guest.kind == .linux)
        #expect(definition.guest.architecture == .arm64)
        #expect(definition.cpuCount == 4)
        #expect(definition.memoryBytes == 4_294_967_296)
        #expect(definition.disks.count == 1)
        #expect(definition.disks[0].controller == .virtioBlock)
        #expect(definition.adapters.count == 1)
        #expect(definition.adapters[0].mode == .nat)
        #expect(definition.shares.count == 1)
        #expect(definition.shares[0].readOnly == true)
        #expect(definition.sharesClipboard == nil)
        #expect(!definition.isClipboardSharingEnabled)
        if case .iso = definition.boot.source {} else {
            Issue.record("Expected boot source to be an ISO reference")
        }
        #expect(definition.boot.efiVariablesPath == "efi/variables")
    }

    @Test("Round-trips a manifest without losing values")
    func roundTripsManifest() throws {
        let original = try JSONDecoder().decode(VMDefinition.self, from: Self.loadFixtureData())
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(VMDefinition.self, from: encoded)

        #expect(original == decoded)
    }

    @Test("Rejects a manifest with a mismatched field type")
    func rejectsInvalidManifest() {
        let malformed = Data(#"{"cpuCount": "four"}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(VMDefinition.self, from: malformed)
        }
    }
}
