import Foundation
import Virtualization
import Testing
import Domain
import Persistence
import AppleBackend
@testable import Networking

/// Networking capability and catalog tests (plan §18 Phase 7 gate).
struct NetworkRegistryTests {
    private func makeRegistry() throws -> (NetworkRegistry, CatalogStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-network-test-\(UUID().uuidString)")
        let store = try CatalogStore(directory: root)
        return (NetworkRegistry(store: store), store, root)
    }

    @Test("Cataloged bridged networks resolve to host interface attachments")
    func bridgedAttachmentResolution() throws {
        let (registry, store, root) = try makeRegistry()
        defer { try? FileManager.default.removeItem(at: root) }
        let interfaceName = VZBridgedNetworkInterface.networkInterfaces.first?.identifier
        let network = NetworkCatalogRecord(
            name: "Bridge",
            mode: NetworkMode.bridged.rawValue,
            interfaceName: interfaceName
        )
        try store.upsertNetwork(network)
        let adapterID = UUID()
        let definition = VMDefinition(
            name: "Bridged",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            adapters: [NetworkAdapter(id: adapterID, mode: .bridged, networkID: network.id)]
        )
        if let interfaceName {
            let attachments = try registry.attachments(for: definition)
            #expect(attachments.vzAttachment(for: adapterID) is VZBridgedNetworkDeviceAttachment)
        } else {
            #expect(throws: NetworkingError.bridgedInterfaceUnavailable("")) {
                try registry.attachments(for: definition)
            }
        }
    }

    @Test("Unprepared vmnet networks are refused rather than silently disconnected")
    func vmnetRequiresRuntimeHandle() throws {
        let (registry, store, root) = try makeRegistry()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = NetworkCatalogRecord(name: "Lab", mode: NetworkMode.hostOnly.rawValue)
        try store.upsertNetwork(network)
        let adapterID = UUID()
        let definition = VMDefinition(
            name: "Vmnet",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            adapters: [NetworkAdapter(id: adapterID, mode: .vmnet, networkID: network.id)]
        )
        #expect(throws: NetworkingError.attachmentNotReady) {
            try registry.attachments(for: definition)
        }
        #expect(try registry.networks().map(\.name) == ["Lab"])
    }
}
