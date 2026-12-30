import Foundation
import Domain

/// A concrete hardware profile resolved for a guest (plan §8
/// `HardwareCompatibilityManager`, §9 "Compatibilidad automática").
public struct HardwareProfile: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var nicModel: NICModel
    public var storageController: StorageController
    public var selectionPolicy: NICSelectionPolicy
    public var summary: String
    public var warnings: [String]

    public init(
        id: String,
        label: String,
        nicModel: NICModel,
        storageController: StorageController,
        selectionPolicy: NICSelectionPolicy,
        summary: String,
        warnings: [String] = []
    ) {
        self.id = id
        self.label = label
        self.nicModel = nicModel
        self.storageController = storageController
        self.selectionPolicy = selectionPolicy
        self.summary = summary
        self.warnings = warnings
    }
}

/// Selects hardware profiles by guest architecture and current test evidence
/// (plan §5 "Decisión recomendada", §13 "Ruta de menor impacto").
///
/// Until a clean Windows 11 ARM64 installation proves native support for an
/// emulated Intel NIC, VirtIO remains the default and the driver medium is
/// prepared as part of the assistant. Existing VMs are never re-profiled.
public struct HardwareCompatibilityManager: Sendable {
    public init() {}

    public func profile(for guest: GuestProfile) -> HardwareProfile {
        switch guest.kind {
        case .windows:
            return HardwareProfile(
                id: "windows-arm64-virtio",
                label: "Compatibilidad automática (Windows ARM64)",
                nicModel: .virtio,
                storageController: .nvme,
                selectionPolicy: .automatic,
                summary: "VirtIO Net + NVMe. NVMe uses the Windows inbox driver; NetKVM ARM64 is required for networking.",
                warnings: [
                    "VirtIO Net requires the NetKVM ARM64 driver during Windows Setup.",
                    "Emulated Intel/Realtek NICs are experimental on Windows ARM64 until clean-install tests are recorded."
                ]
            )
        case .linux, .macos, .other:
            return HardwareProfile(
                id: "default-\(guest.kind.rawValue)",
                label: "Predeterminado",
                nicModel: .virtio,
                storageController: .virtioBlock,
                selectionPolicy: .automatic,
                summary: "VirtIO Net + VirtIO Block."
            )
        }
    }

    /// Guest-visible devices the assistant should report for a Windows VM.
    public func expectedDevices(for definition: VMDefinition) -> [HardwareDeviceProfile] {
        guard definition.guest.kind == .windows else { return [] }
        var devices: [HardwareDeviceProfile] = definition.adapters.map { adapter in
            let model = adapter.effectiveNICModel
            return HardwareDeviceProfile(
                id: "nic.\(adapter.id.uuidString)",
                label: "\(model.displayName) (\(model.expectedPCIID))",
                requiredDriverFamily: model.requiredDriverFamily,
                expectedPCIID: model.expectedPCIID,
                status: model.windowsARM64Status,
                note: model.requiresGuestDriver
                    ? "Install the ARM64 NetKVM INF from the VirtIO driver ISO."
                    : "Native ARM64 support is not confirmed; check Device Manager for an Unknown Device."
            )
        }
        for (index, disk) in definition.disks.enumerated() {
            let family: DriverFamily? = disk.controller == .virtioBlock ? .viostor : nil
            devices.append(HardwareDeviceProfile(
                id: "disk.\(disk.id.uuidString)",
                label: index == 0 ? "Boot disk (\(disk.controller.rawValue))" : "Disk \(index + 1) (\(disk.controller.rawValue))",
                requiredDriverFamily: family,
                expectedPCIID: family == .viostor ? "1af4:1042" : nil,
                status: family == nil ? .inboxDriver : .requiresDriver,
                note: family == nil
                    ? "Windows includes an NVMe driver; keep NVMe on the boot disk."
                    : "VirtIO Block requires the viostor ARM64 driver during Setup."
            ))
        }
        devices.append(HardwareDeviceProfile(
            id: "display.ramfb",
            label: "ramfb framebuffer",
            requiredDriverFamily: nil,
            status: .inboxDriver,
            note: "Base display for installation; virtio-gpu-pci is not enabled."
        ))
        devices.append(HardwareDeviceProfile(
            id: "usb.xhci",
            label: "QEMU XHCI (keyboard, tablet, USB media)",
            requiredDriverFamily: nil,
            status: .inboxDriver,
            note: "Also used to present installation and driver ISOs."
        ))
        return devices
    }
}
