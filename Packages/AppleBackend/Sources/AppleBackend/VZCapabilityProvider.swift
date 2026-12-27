import Foundation
import Domain
@preconcurrency import Virtualization

/// Evidence-based capability reports from the Apple backend (plan §7, §5).
///
/// The UI renders these reports directly instead of inferring support from an
/// OS name. Phase-3 reports cover creation, installation media and the gates
/// deferred to later phases.
public struct VZCapabilityProvider: Sendable {
    public init() {}

    /// Returns true when this process carries `com.apple.security.virtualization`
    /// and can pass VZ configuration validation (capability register #1).
    public func hasVirtualizationEntitlement() -> Bool {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = VZVirtualMachineConfiguration.minimumAllowedCPUCount
        configuration.memorySize = VZVirtualMachineConfiguration.minimumAllowedMemorySize
        configuration.bootLoader = VZEFIBootLoader()
        return (try? configuration.validate()) != nil
    }

    public func reports(entitled: Bool? = nil) -> [CapabilityReport] {
        let isEntitled = entitled ?? hasVirtualizationEntitlement()
        return [
            CapabilityReport(
                id: "backend.virtualizationEntitlement",
                level: isEntitled ? .supported : .unavailable,
                reason: isEntitled
                    ? "The process has the com.apple.security.virtualization entitlement."
                    : "The com.apple.security.virtualization entitlement is required."
            ),
            CapabilityReport(
                id: "guest.linux.efiISO",
                level: .supported,
                reason: "EFI boot from an ARM64 ISO with a writable RAW target disk."
            ),
            CapabilityReport(
                id: "guest.macos.restoreImage",
                level: .conditional,
                reason: "Requires a local restore image (IPSW) supported by this host; Apple's macOS licensing terms apply.",
                hostRequirement: "macOS 12.0"
            ),
            CapabilityReport(
                id: "guest.windows.arm64",
                level: .unavailable,
                reason: "Windows ARM64 guests are an unverified research gate."
            ),
            CapabilityReport(
                id: "disk.raw",
                level: .supported,
                reason: "VZDiskImageStorageDeviceAttachment supports RAW images only, sized as a multiple of 512 bytes."
            ),
            CapabilityReport(
                id: "network.nat",
                level: .supported,
                reason: "System-managed NAT via VZNATNetworkDeviceAttachment."
            ),
            CapabilityReport(
                id: "network.bridged",
                level: .conditional,
                reason: "Requires a host physical interface and bridged networking permission; available interfaces are listed in Networks.",
                hostRequirement: "macOS 11.0"
            ),
            CapabilityReport(
                id: "network.vmnet",
                level: .supported,
                reason: "Host-only and shared logical networks validated on this host; handles stay in the VM-owning process.",
                hostRequirement: "macOS 26.0"
            ),
            CapabilityReport(
                id: "shares.virtiofs",
                level: .supported,
                reason: "Boot-time virtiofs directory shares."
            ),
            CapabilityReport(
                id: "state.saveRestore",
                level: .conditional,
                reason: "Deferred to the Phase 9 checkpoint gate; requires a compatible configuration.",
                hostRequirement: "macOS 14.0"
            )
        ]
    }
}
