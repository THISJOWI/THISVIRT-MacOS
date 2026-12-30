import Foundation

/// Validation confidence for one hardware/driver combination (plan §6, §13).
///
/// `unverified` means no clean Windows installation test has been recorded for
/// this combination yet. It must never be presented as a confirmed compatibility
/// claim in the UI.
public enum HardwareValidationStatus: String, Codable, CaseIterable, Sendable {
    /// Handled by a driver shipped with Windows.
    case inboxDriver
    /// Requires an explicit VirtIO-Win package (INF or installer).
    case requiresDriver
    /// Confirmed on the documented guest/QEMU/firmware matrix.
    case validated
    /// Plausible but not yet confirmed by a clean-install test.
    case unverified
    /// Known not to work with the configured guest/backend.
    case incompatible
}

/// Windows driver family shipped by VirtIO-Win (plan §4, §6).
public enum DriverFamily: String, Codable, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }
    case netKVM
    case viostor
    case vioscsi
    case balloon
    case vioserial
    case viorng
    case viogpu
    case vioinput
    case guestTools
    case guestAgent

    /// Directory or file names used to recognise this family inside an ISO by
    /// inspecting its contents rather than relying on the file name (plan §6.A).
    public var archiveMarkers: [String] {
        switch self {
        case .netKVM: ["netkvm"]
        case .viostor: ["viostor"]
        case .vioscsi: ["vioscsi"]
        case .balloon: ["balloon"]
        case .vioserial: ["vioserial"]
        case .viorng: ["viorng"]
        case .viogpu: ["viogpu"]
        case .vioinput: ["vioinput"]
        case .guestTools: ["virtio-win-guest-tools.exe", "guest-tools"]
        case .guestAgent: ["qemu-ga", "qemu-ga-x86", "qemu-ga-arm"]
        }
    }

    public var displayName: String {
        switch self {
        case .netKVM: "NetKVM (VirtIO Network)"
        case .viostor: "viostor (VirtIO Block)"
        case .vioscsi: "vioscsi (VirtIO SCSI)"
        case .balloon: "Balloon (Memory)"
        case .vioserial: "vioserial (Serial / Guest Agent channel)"
        case .viorng: "viorng (Entropy)"
        case .viogpu: "viogpu (Display)"
        case .vioinput: "vioinput (Input)"
        case .guestTools: "VirtIO Guest Tools installer"
        case .guestAgent: "QEMU Guest Agent"
        }
    }
}

/// Network interface hardware model exposed to the guest (plan §5, §8).
///
/// The case is persisted in `NetworkAdapter.model`. A missing key in an older
/// manifest decodes to `nil`, whose effective model is `.virtio` so existing
/// VMs keep the exact same QEMU `-device` argument.
public enum NICModel: String, Codable, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }

    /// Paravirtualised VirtIO PCI NIC; needs NetKVM on Windows.
    case virtio
    /// Intel E1000 (82540EM); candidate for native Windows compatibility.
    case e1000
    /// Intel E1000e (82571EB); alternative emulated NIC.
    case e1000e
    /// Realtek RTL8139; 100 Mb/s recovery NIC for older guests.
    case rtl8139

    public var qemuDeviceName: String {
        switch self {
        case .virtio: "virtio-net-pci"
        case .e1000: "e1000"
        case .e1000e: "e1000e"
        case .rtl8139: "rtl8139"
        }
    }

    public var displayName: String {
        switch self {
        case .virtio: "VirtIO Net (performance, NetKVM required)"
        case .e1000: "Intel E1000 (emulated, unconfirmed on ARM64)"
        case .e1000e: "Intel E1000e (emulated, unconfirmed on ARM64)"
        case .rtl8139: "Realtek RTL8139 (100 Mb/s, recovery)"
        }
    }

    /// PCI vendor:device identifier expected in Windows Device Manager.
    public var expectedPCIID: String {
        switch self {
        case .virtio: "1af4:1000"
        case .e1000: "8086:100e"
        case .e1000e: "8086:10f5"
        case .rtl8139: "10ec:8139"
        }
    }

    /// Driver family needed by this NIC on Windows, when any.
    public var requiredDriverFamily: DriverFamily? {
        self == .virtio ? .netKVM : nil
    }

    public var requiresGuestDriver: Bool { requiredDriverFamily != nil }

    /// Compatibility status for the currently supported Windows ARM64 target.
    /// Emulated Intel/Realtek models are offered as experimental alternatives:
    /// no evidence is sufficient yet to declare native ARM64 support (plan §5).
    public var windowsARM64Status: HardwareValidationStatus {
        switch self {
        case .virtio: .requiresDriver
        case .e1000, .e1000e, .rtl8139: .unverified
        }
    }
}

/// How the NIC model was chosen (plan §8 "modelo de NIC opcional y política de
/// selección"; §9 "Compatibilidad automática").
public enum NICSelectionPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }
    /// Chosen by the hardware compatibility profile at creation time.
    case automatic
    /// Chosen explicitly by the user and persisted on the adapter.
    case manual
}

/// Expected guest-visible hardware for one Windows profile (plan §8, §9).
public struct HardwareDeviceProfile: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var requiredDriverFamily: DriverFamily?
    public var expectedPCIID: String?
    public var status: HardwareValidationStatus
    public var note: String

    public init(
        id: String,
        label: String,
        requiredDriverFamily: DriverFamily? = nil,
        expectedPCIID: String? = nil,
        status: HardwareValidationStatus,
        note: String = ""
    ) {
        self.id = id
        self.label = label
        self.requiredDriverFamily = requiredDriverFamily
        self.expectedPCIID = expectedPCIID
        self.status = status
        self.note = note
    }
}

/// Effective NIC model for an adapter, preserving legacy behaviour.
public extension NetworkAdapter {
    /// Legacy manifests have no `model`; VirtIO is their effective hardware.
    var effectiveNICModel: NICModel { model ?? .virtio }
}
