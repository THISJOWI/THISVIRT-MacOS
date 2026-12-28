import Foundation
import CoreFoundation
import vmnet

/// Creates vmnet logical networks using the macOS 26.0+ configuration API
/// (capability register: `vmnet_network_configuration_create`,
/// `vmnet_network_create`). Same-process ownership is enforced by the framework.
public struct VmnetCoordinator: Sendable {
    public init() {}

    public func createNetwork(mode: NetworkMode) throws -> VmnetNetworkHandle {
        let vmnetMode: vmnet_mode_t
        switch mode {
        case .hostOnly: vmnetMode = vmnet_mode_t(rawValue: 1000)! // VMNET_HOST_MODE
        case .shared: vmnetMode = vmnet_mode_t(rawValue: 1001)!   // VMNET_SHARED_MODE
        case .nat, .bridged:
            throw NetworkingError.vmnetUnavailable("Mode \(mode.rawValue) is not a vmnet logical network mode.")
        }

        var status = vmnet_return_t(rawValue: 1001)! // VMNET_FAILURE
        guard let configuration = vmnet_network_configuration_create(vmnetMode, &status) else {
            throw NetworkingError.vmnetUnavailable("configuration create status \(status.rawValue)")
        }
        defer { release(configuration) }

        guard let network = vmnet_network_create(configuration, &status) else {
            throw NetworkingError.vmnetUnavailable("network create status \(status.rawValue)")
        }

        var subnet = in_addr()
        var mask = in_addr()
        vmnet_network_get_ipv4_subnet(network, &subnet, &mask)
        let networkAddress = UInt32(bigEndian: subnet.s_addr) & UInt32(bigEndian: mask.s_addr)
        let networkAddr = in_addr(s_addr: UInt32(bigEndian: networkAddress))
        let cidr = String(cString: inet_ntoa(networkAddr)) + "/" + String(prefixLength(mask))
        return VmnetNetworkHandle(ref: network, subnetCIDR: cidr, mode: mode)
    }

    private func prefixLength(_ mask: in_addr) -> Int {
        var bits = 0
        var value = UInt32(bigEndian: mask.s_addr)
        while value & 0x8000_0000 != 0 {
            bits += 1
            value <<= 1
        }
        return bits
    }

    private func prefixLength(_ mask: in_addr) -> String {
        var bits = 0
        var value = UInt32(bigEndian: mask.s_addr)
        while value & 0x8000_0000 != 0 {
            bits += 1
            value <<= 1
        }
        return String(bits)
    }

    /// vmnet imports its handles as `OpaquePointer` (CF_RETURNS_RETAINED),
    /// so Swift ARC does not manage them. `Unmanaged.release()` performs the
    /// equivalent of the `CFRelease()` required by Apple's vmnet headers.
    func release(_ object: OpaquePointer) {
        Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(object)).release()
    }
}
