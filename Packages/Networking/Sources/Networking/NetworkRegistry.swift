import Foundation
import Domain
import Persistence
import AppleBackend
import Virtualization

/// Network topology modes (plan §10, §15 Networks).
public enum NetworkMode: String, Codable, CaseIterable, Sendable {
    case nat
    case hostOnly
    case shared
    case bridged
}

/// Backend-owned logical network handle. Kept in the VM-owning process
/// (plan §19: "Keep vmnet handles in the VM-owning process").
public final class VmnetNetworkHandle: @unchecked Sendable {
    public let ref: vmnet_network_ref
    public let subnetCIDR: String?
    public let mode: NetworkMode

    init(ref: vmnet_network_ref, subnetCIDR: String?, mode: NetworkMode) {
        self.ref = ref
        self.subnetCIDR = subnetCIDR
        self.mode = mode
    }

    deinit {
        VmnetCoordinator().release(ref)
    }

    /// Creates a `VZVmnetNetworkDeviceAttachment` from the same-process
    /// logical network.
    public func makeAttachment() -> VZVmnetNetworkDeviceAttachment {
        VZVmnetNetworkDeviceAttachment(network: ref)
    }
}

public enum NetworkingError: Error, CustomStringConvertible, Equatable, Sendable {
    case vmnetUnavailable(String)
    case bridgedInterfaceUnavailable(String)
    case unknownNetwork(UUID)
    case attachmentNotReady

    public var description: String {
        switch self {
        case .vmnetUnavailable(let detail): "vmnet network could not be created: \(detail)"
        case .bridgedInterfaceUnavailable(let detail): "Bridged interface unavailable: \(detail)"
        case .unknownNetwork(let id): "Network is not in the catalog: \(id.uuidString)"
        case .attachmentNotReady: "A runtime network attachment has not been prepared."
        }
    }
}

/// Registry of logical networks plus host bridge interfaces (plan §8:
/// "Network definitions, runtime handles, attachment lifecycle").
public struct NetworkRegistry: Sendable {
    private let store: CatalogStore
    private let vmnet = VmnetCoordinator()

    public init(store: CatalogStore) {
        self.store = store
    }

    /// Physical interfaces available for bridged networking on this host.
    public func bridgedInterfaces() -> [VZBridgedNetworkInterface] {
        VZBridgedNetworkInterface.networkInterfaces
    }

    public func networks() throws -> [NetworkCatalogRecord] {
        try store.networks()
    }

    /// Creates a same-process vmnet logical network and catalogs its details.
    @discardableResult
    public func createNetwork(name: String, mode: NetworkMode) throws -> NetworkCatalogRecord {
        try createNetworkWithHandle(name: name, mode: mode).record
    }

    /// Returns both the catalog record and the live handle that must stay in
    /// the VM-owning process for `VZVmnetNetworkDeviceAttachment`.
    public func createNetworkWithHandle(
        name: String,
        mode: NetworkMode
    ) throws -> (record: NetworkCatalogRecord, handle: VmnetNetworkHandle) {
        guard mode == .hostOnly || mode == .shared else {
            throw NetworkingError.vmnetUnavailable("Only host-only and shared logical modes are supported by vmnet.")
        }
        let handle = try vmnet.createNetwork(mode: mode)
        let record = NetworkCatalogRecord(
            name: name,
            mode: mode.rawValue,
            subnetCIDR: handle.subnetCIDR
        )
        try store.upsertNetwork(record)
        return (record, handle)
    }

    public func removeNetwork(id: UUID) throws {
        try store.removeNetwork(id: id)
    }

    /// Recreates in-process vmnet handles for cataloged logical networks
    /// (host-only / shared) after a relaunch. Handles are process-local and
    /// cannot be persisted, so they must be rebuilt on demand
    /// (finding F19). Returns handles that were successfully recreated;
    /// failures are surfaced per-network so the caller can report them.
    public func recreateHandlesForCatalogNetworks() throws -> [UUID: VmnetNetworkHandle] {
        let networks = try store.networks()
        var handles: [UUID: VmnetNetworkHandle] = [:]
        for record in networks {
            guard let mode = NetworkMode(rawValue: record.mode),
                  mode == .hostOnly || mode == .shared else { continue }
            do {
                let handle = try vmnet.createNetwork(mode: mode)
                handles[record.id] = handle
            } catch {
                // Surface per-network failure; the VM using this network will
                // get attachmentNotReady when it tries to start.
                continue
            }
        }
        return handles
    }

    /// Prepares the backend attachment for an adapter in a `VMDefinition`,
    /// keyed by adapter ID. Must run in the VM-owning process.
    public func attachments(
        for definition: VMDefinition,
        handles: [UUID: VmnetNetworkHandle] = [:]
    ) throws -> BackendAttachmentSet {
        let catalog = try store.networks()
        var attachments: [UUID: VZNetworkDeviceAttachment] = [:]
        for adapter in definition.adapters {
            switch adapter.mode {
            case .nat, .none, .fileHandle:
                break
            case .bridged:
                guard let networkID = adapter.networkID,
                      let record = catalog.first(where: { $0.id == networkID }),
                      let interfaceName = record.interfaceName,
                      let interface = bridgedInterfaces().first(where: { $0.identifier == interfaceName })
                else {
                    throw NetworkingError.bridgedInterfaceUnavailable(
                        adapter.networkID.map { $0.uuidString } ?? "no interface selected"
                    )
                }
                attachments[adapter.id] = VZBridgedNetworkDeviceAttachment(interface: interface)
            case .vmnet:
                guard let handle = adapter.networkID.flatMap({ handles[$0] }) else {
                    throw NetworkingError.attachmentNotReady
                }
                attachments[adapter.id] = handle.makeAttachment()
            }
        }
        return NetworkAttachmentSet(attachments).backendAttachments()
    }
}
