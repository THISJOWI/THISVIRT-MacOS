import Foundation
import Testing
import Persistence
@testable import Installation

/// ISO catalog tests (plan §11: ISOs are external, read-only artifacts).
struct ISOCatalogTests {
    private func makeCatalog() throws -> (ISOCatalog, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-iso-test-\(UUID().uuidString)")
        let store = try CatalogStore(directory: directory)
        return (ISOCatalog(store: store), directory)
    }

    @Test("Adding an ISO registers its path and size without copying it")
    func addAndListISO() throws {
        let (catalog, directory) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: directory) }
        let isoURL = directory.appendingPathComponent("ubuntu-arm64.iso")
        try Data(repeating: 0xAB, count: 1024).write(to: isoURL)

        let record = try catalog.addISO(at: isoURL, checksum: "sha256:abc")
        let listed = try #require(try catalog.isos().first)

        #expect(record.path == isoURL.path)
        #expect(record.sizeBytes == 1024)
        #expect(listed.checksum == "sha256:abc")
        let stored = try #require(try catalog.iso(id: record.id))
        #expect(stored.id == record.id)
        #expect(stored.path == record.path)
        #expect(stored.sizeBytes == record.sizeBytes)
        #expect(stored.checksum == record.checksum)

        // Re-adding the same path updates in place rather than duplicating.
        let again = try catalog.addISO(at: isoURL)
        #expect(again.id == record.id)
        #expect(try catalog.isos().count == 1)
    }

    @Test("Missing and empty ISOs are rejected")
    func rejectsInvalidISO() throws {
        let (catalog, directory) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(throws: ISOCatalog.Error.self) {
            try catalog.addISO(at: directory.appendingPathComponent("missing.iso"))
        }
        let empty = directory.appendingPathComponent("empty.iso")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        #expect(throws: ISOCatalog.Error.emptyFile(empty.path)) {
            try catalog.addISO(at: empty)
        }
    }

    @Test("Unregistering removes only the catalog reference, never the file")
    func unregisterKeepsFile() throws {
        let (catalog, directory) = try makeCatalog()
        defer { try? FileManager.default.removeItem(at: directory) }
        let isoURL = directory.appendingPathComponent("rocky.iso")
        try Data("iso".utf8).write(to: isoURL)
        let record = try catalog.addISO(at: isoURL)

        try catalog.unregister(id: record.id)

        #expect(try catalog.isos().isEmpty)
        #expect(FileManager.default.fileExists(atPath: isoURL.path))
        #expect(throws: ISOCatalog.Error.unknownISO(record.id)) {
            try catalog.unregister(id: record.id)
        }
    }
}
