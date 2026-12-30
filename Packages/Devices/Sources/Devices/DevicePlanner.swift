import Foundation
import Domain
import AppleBackend

/// Host/guest device capabilities used by the planner (plan §12).
public struct DeviceCapabilities: Sendable, Equatable {
    public var liveDirectoryShareUpdate: Bool
    public var usbMassStorage: Bool
    public var usbControllerAtCreation: Bool
    public var liveNetworkUpdate: Bool
    public var liveNetworkHotPlug: Bool

    public init(
        liveDirectoryShareUpdate: Bool = true,
        usbMassStorage: Bool = true,
        usbControllerAtCreation: Bool = true,
        liveNetworkUpdate: Bool = true,
        liveNetworkHotPlug: Bool = false
    ) {
        self.liveDirectoryShareUpdate = liveDirectoryShareUpdate
        self.usbMassStorage = usbMassStorage
        self.usbControllerAtCreation = usbControllerAtCreation
        self.liveNetworkUpdate = liveNetworkUpdate
        self.liveNetworkHotPlug = liveNetworkHotPlug
    }

    public static let appleSilentHost = DeviceCapabilities()
}

public enum DeviceCategory: String, Sendable, Hashable {
    case directoryShare
    case clipboard
    case usbMassStorage
    case disk
    case compute
    case network
}

/// How a requested device change can be applied (plan §12 runtime change
/// contract: "live update, restart required or unavailable").
public enum DeviceChangeDecision: String, Sendable, Equatable {
    case liveUpdate
    case restartRequired
    case unavailable
}

public struct DeviceChange: Sendable, Equatable, Identifiable {
    public var id: String
    public var category: DeviceCategory
    public var decision: DeviceChangeDecision
    public var label: String
    public var reason: String
    /// Guest action required after applying the change.
    public var guestAction: String?

    public init(
        id: String,
        category: DeviceCategory,
        decision: DeviceChangeDecision,
        label: String,
        reason: String,
        guestAction: String? = nil
    ) {
        self.id = id
        self.category = category
        self.decision = decision
        self.label = label
        self.reason = reason
        self.guestAction = guestAction
    }
}

/// Compares desired and current definitions and classifies every difference
/// without mutating either one (plan §12: "Compute a change plan without
/// mutating the running VM"; "Show a preview before changing hardware").
public struct DevicePlanner: Sendable {
    public init() {}

    public func plan(
        desired: VMDefinition,
        current: VMDefinition,
        capabilities: DeviceCapabilities = .appleSilentHost
    ) -> [DeviceChange] {
        var changes: [DeviceChange] = []

        let desiredShares = Dictionary(uniqueKeysWithValues: desired.shares.map { ($0.id, $0) })
        let currentShares = Dictionary(uniqueKeysWithValues: current.shares.map { ($0.id, $0) })

        for id in desiredShares.keys.sorted() {
            guard let new = desiredShares[id] else { continue }
            let bootTag = current.shares.count == 1 ? current.shares[0].name : "THISVIRT"
            if currentShares[id] == nil {
                if desiredShares.count > 1 || !capabilities.liveDirectoryShareUpdate || new.name != bootTag {
                    changes.append(DeviceChange(
                        id: "share.add.\(id.uuidString)",
                        category: .directoryShare,
                        decision: .restartRequired,
                        label: "Add shared folder \(new.name)",
                        reason: "Live virtiofs updates support one primary share; multiple shares apply at next boot.",
                        guestAction: "Mount the share inside the guest after restart."
                    ))
                } else {
                    changes.append(DeviceChange(
                        id: "share.add.\(id.uuidString)",
                        category: .directoryShare,
                        decision: .liveUpdate,
                        label: "Add shared folder \(new.name)",
                        reason: "VZVirtioFileSystemDevice.share can be updated at runtime.",
                        guestAction: "Mount the share inside the guest (tag: \(new.name))."
                    ))
                }
            } else if currentShares[id] != new {
                changes.append(DeviceChange(
                    id: "share.update.\(id.uuidString)",
                    category: .directoryShare,
                    decision: desiredShares.count > 1 || !capabilities.liveDirectoryShareUpdate || new.name != bootTag
                        ? .restartRequired : .liveUpdate,
                    label: "Update shared folder \(new.name)",
                    reason: "Path or access mode changed.",
                    guestAction: "Remount in the guest if the path changed."
                ))
            }
        }

        for id in currentShares.keys.sorted() where desiredShares[id] == nil {
            let removed = currentShares[id]!
            changes.append(DeviceChange(
                id: "share.remove.\(id.uuidString)",
                category: .directoryShare,
                decision: current.shares.count <= 1 && capabilities.liveDirectoryShareUpdate ? .liveUpdate : .restartRequired,
                label: "Remove shared folder \(removed.name)",
                reason: "Removing the primary share updates live; multiple shares require restart.",
                guestAction: "Unmount in the guest before removing."
            ))
        }

        if desired.sharesClipboard != current.sharesClipboard {
            changes.append(DeviceChange(
                id: "sharing.clipboard",
                category: .clipboard,
                decision: .restartRequired,
                label: desired.isClipboardSharingEnabled ? "Enable clipboard sharing" : "Disable clipboard sharing",
                reason: "The SPICE agent console port is built when the VM is loaded; restart the VM to apply.",
                guestAction: desired.isClipboardSharingEnabled && desired.guest.kind == .linux
                    ? "Install and run spice-vdagent in a Linux desktop session." : nil
            ))
        }
        if desired.cpuCount != current.cpuCount {
            changes.append(DeviceChange(
                id: "compute.cpu",
                category: .compute,
                decision: .restartRequired,
                label: "CPU count \(current.cpuCount) → \(desired.cpuCount)",
                reason: "CPU topology is boot-time configuration."
            ))
        }
        if desired.memoryBytes != current.memoryBytes {
            changes.append(DeviceChange(
                id: "compute.memory",
                category: .compute,
                decision: .restartRequired,
                label: "Memory \(current.memoryBytes / (1024 * 1024 * 1024)) GB → \(desired.memoryBytes / (1024 * 1024 * 1024)) GB",
                reason: "Memory allocation is boot-time configuration."
            ))
        }
        if desired.additionalISOs != current.additionalISOs {
            changes.append(DeviceChange(
                id: "media.iso", category: .disk, decision: .restartRequired,
                label: "Additional ISO media", reason: "ISO media changes apply at next boot."
            ))
        }
        if desired.disks != current.disks {
            changes.append(DeviceChange(
                id: "disks",
                category: .disk,
                decision: .restartRequired,
                label: "Disk attachment changes",
                reason: "Disk hot-plug is out of scope for MVP; changes apply at next boot."
            ))
        }
        if desired.adapters != current.adapters {
            let keepsExisting = Array(desired.adapters.prefix(current.adapters.count)).map(\.id) == current.adapters.map(\.id)
            let sameHardware = zip(current.adapters, desired.adapters).allSatisfy {
                $0.macAddress == $1.macAddress && $0.effectiveNICModel == $1.effectiveNICModel
            }
            let canAddLive = capabilities.liveNetworkHotPlug && keepsExisting && sameHardware
                && desired.adapters.allSatisfy { ($0.mode == .nat || $0.mode == .none) && $0.networkID == nil }
            let canRelinkLive = capabilities.liveNetworkUpdate
                && desired.adapters.map(\.id) == current.adapters.map(\.id) && sameHardware
            changes.append(DeviceChange(
                id: "adapters",
                category: .network,
                decision: canAddLive || canRelinkLive ? .liveUpdate : .restartRequired,
                label: "Network adapter changes",
                reason: canAddLive
                    ? "QEMU can attach new adapters while the VM runs."
                    : "Changing a NIC model creates a new PCI device in Windows and requires a restart; existing adapters with unchanged hardware can reconnect live.",
                guestAction: !sameHardware
                    ? "Reconfigure networking in the guest after restart if Windows creates a new adapter instance."
                    : nil
            ))
        }
        if !capabilities.usbMassStorage {
            changes.append(DeviceChange(
                id: "usb.capability",
                category: .usbMassStorage,
                decision: .unavailable,
                label: "USB mass storage",
                reason: "USB mass storage is not available in this build.",
                guestAction: "Eject the USB device in the guest before detaching."
            ))
        }

        return changes
    }
}
