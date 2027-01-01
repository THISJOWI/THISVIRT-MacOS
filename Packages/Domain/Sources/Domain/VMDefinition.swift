import Foundation

/// Root configuration record for a managed virtual machine (plan §9).
///
/// `VMDefinition` is the source of truth for VM configuration: it lives in the
/// bundle manifest, is versioned by `schemaVersion`, and is incremented by
/// `revision` on every committed change. Runtime pointers and observed state
/// are never persisted here — observed state comes from the backend at runtime
/// (plan §9, "Keep desired state separate from observed state").
public struct VMDefinition: Codable, Identifiable, Equatable, Sendable {
    /// Stable identity shared by the manifest, catalog and activity records.
    public var id: UUID
    /// Manifest schema version. Bumped when the encoded shape changes;
    /// migrations are validated against `MigrationFixtures` in Phase 2.
    public var schemaVersion: Int
    /// Monotonic configuration revision, incremented on every committed edit.
    public var revision: Int
    /// User-visible name, unique only by convention.
    public var name: String
    /// Free-form notes. Application metadata, not guest state.
    public var notes: String
    /// User-selected guest profile. A profile is a label, not guest detection.
    public var guest: GuestProfile
    /// Configured virtual CPU count (allocation, not utilization).
    public var cpuCount: Int
    /// Configured memory in bytes (allocation, not guest usage).
    public var memoryBytes: UInt64
    /// Boot media and EFI variable storage reference.
    public var boot: BootSpec
    /// Disks attached at boot. Runtime hot-plug is out of scope for MVP.
    public var disks: [DiskAttachment]
    /// Additional read-only installation media, referenced by ISO catalog ID.
    public var additionalISOs: [UUID]?
    /// Network adapters attached at boot.
    public var adapters: [NetworkAdapter]
    /// Directory shares exposed to the guest.
    public var shares: [DirectoryShare]
    /// Bidirectional clipboard sharing through Apple's SPICE agent console port.
    /// Optional so manifests written before this preference keep decoding with
    /// sharing disabled. Currently applied to Linux guests only
    /// (`docs/THISVIRT-portapapeles.md`).
    public var sharesClipboard: Bool?
    /// Stable execution backend bound to this VM (architecture plan §14).
    /// Optional so pre-v3 manifests decode and route through the legacy guest
    /// path; migrations and new manifests always write it explicitly.
    public var backendID: BackendIdentifier?

    /// Effective clipboard-sharing state: off unless explicitly enabled.
    public var isClipboardSharingEnabled: Bool { sharesClipboard == true }

    /// Backend used to execute this VM, resolving legacy manifests by guest
    /// kind (architecture plan §14 "Evolution").
    public var effectiveBackendID: BackendIdentifier {
        backendID ?? .legacy(for: guest.kind)
    }

    /// Current manifest schema written by this build (v3 adds an explicit
    /// backend identifier; v2 added NIC model and selection policy).
    public static let currentSchemaVersion = 3

    public init(
        id: UUID = UUID(),
        schemaVersion: Int = VMDefinition.currentSchemaVersion,
        revision: Int = 1,
        name: String,
        notes: String = "",
        guest: GuestProfile,
        cpuCount: Int,
        memoryBytes: UInt64,
        boot: BootSpec = BootSpec(),
        disks: [DiskAttachment] = [],
        additionalISOs: [UUID]? = nil,
        adapters: [NetworkAdapter] = [],
        shares: [DirectoryShare] = [],
        sharesClipboard: Bool? = nil,
        backendID: BackendIdentifier? = nil
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.name = name
        self.notes = notes
        self.guest = guest
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.boot = boot
        self.disks = disks
        self.additionalISOs = additionalISOs
        self.adapters = adapters
        self.shares = shares
        self.sharesClipboard = sharesClipboard
        self.backendID = backendID ?? .legacy(for: guest.kind)
    }
}

// MARK: - Guest

/// Guest operating system family selected by the user (plan §3, VM-02).
///
/// This is a profile selection, not a promise of automatic guest detection.
public enum GuestKind: String, Codable, CaseIterable, Sendable {
    case linux
    case macos
    case windows
    case other
}

/// CPU architecture of the guest. Informational only: Apple Silicon hosts run
/// ARM64 guests; Rosetta does not make an x86 OS bootable (plan §2).
public enum Architecture: String, Codable, CaseIterable, Sendable {
    case arm64
}

/// User-selected guest profile: family, human label and architecture are
/// displayed separately in the UI (plan §3, VM-02 acceptance).
public struct GuestProfile: Codable, Equatable, Sendable {
    public var kind: GuestKind
    public var label: String
    public var architecture: Architecture

    public init(kind: GuestKind, label: String, architecture: Architecture = .arm64) {
        self.kind = kind
        self.label = label
        self.architecture = architecture
    }
}

// MARK: - Boot

/// Where the VM boots from.
///
/// References to installation media are catalog IDs, never copied file paths,
/// so bundles stay portable and ISOs are reused across VMs (plan §11).
///
/// `Codable` is hand-written on purpose: the synthesized encoding wraps
/// payloads in `{ "iso": { "_0": ... } }`, which is unstable and unreadable in
/// a manifest that is the source of truth. The contract is:
/// `"none" | "disk" | { "iso": "<uuid>" } | { "restoreImage": "<path>" }`.
public enum BootSource: Equatable, Sendable {
    /// No boot media: an empty VM that may require media before it can boot
    /// (plan §3, "Create an empty VM without install media when requested").
    case none
    /// Boot from the first attached installed disk.
    case disk
    /// Boot from a cataloged read-only ISO image.
    case iso(UUID)
    /// Boot from a macOS restore image (IPSW) path staged for installation.
    case restoreImage(String)
}

extension BootSource: Codable {
    private enum CodingKeys: String, CodingKey {
        case iso
        case restoreImage
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            if container.contains(.iso) {
                self = .iso(try container.decode(UUID.self, forKey: .iso))
            } else if container.contains(.restoreImage) {
                self = .restoreImage(try container.decode(String.self, forKey: .restoreImage))
            } else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "Expected a 'iso' or 'restoreImage' boot source"
                    )
                )
            }
            return
        }
        let single = try decoder.singleValueContainer()
        switch try single.decode(String.self) {
        case "none": self = .none
        case "disk": self = .disk
        case let name:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unknown boot source '\(name)'"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .none:
            var container = encoder.singleValueContainer()
            try container.encode("none")
        case .disk:
            var container = encoder.singleValueContainer()
            try container.encode("disk")
        case .iso(let id):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .iso)
        case .restoreImage(let path):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(path, forKey: .restoreImage)
        }
    }
}

/// Boot configuration (plan §9, `BootSpec` sketch).
public struct BootSpec: Codable, Equatable, Sendable {
    public var source: BootSource
    /// Bundle-relative path of the EFI variable store, created during VM
    /// creation. Kept with the bundle; never shared between VMs (plan §12).
    public var efiVariablesPath: String?

    public init(source: BootSource = .none, efiVariablesPath: String? = nil) {
        self.source = source
        self.efiVariablesPath = efiVariablesPath
    }
}

// MARK: - Storage

/// Controller presented to the guest for a disk attachment.
public enum StorageController: String, Codable, CaseIterable, Sendable {
    case virtioBlock
    case nvme
}

/// A disk attached at boot (plan §9, `DiskAttachment` sketch).
public struct DiskAttachment: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Catalog ID of the managed disk record (format, sizes, ownership live
    /// with the disk, not with the attachment — plan §11).
    public var diskID: UUID
    public var readOnly: Bool
    public var controller: StorageController

    public init(id: UUID = UUID(), diskID: UUID, readOnly: Bool = false, controller: StorageController = .virtioBlock) {
        self.id = id
        self.diskID = diskID
        self.readOnly = readOnly
        self.controller = controller
    }
}

// MARK: - Networking

/// Attachment mode for a network adapter (plan §10).
///
/// Modes map to host capabilities; availability is reported by the capability
/// query, never inferred from the name (plan §7).
public enum AttachmentMode: String, Codable, CaseIterable, Sendable {
    /// No attachment; adapter present but disconnected.
    case none
    /// System-managed NAT (VZNATNetworkDeviceAttachment).
    case nat
    /// Bridged to a physical interface (conditional on host support).
    case bridged
    /// vmnet logical network; requires `networkID` and same-process ownership.
    case vmnet
    /// File-handle transport (application-managed socket; not in MVP scope).
    case fileHandle
}

/// A network adapter attached at boot (plan §9).
public struct NetworkAdapter: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var mode: AttachmentMode
    /// Network catalog ID; required when `mode == .vmnet`.
    public var networkID: UUID?
    /// Optional requested MAC address; `nil` lets the host assign one.
    public var macAddress: String?
    /// Exposed PCI network hardware. `nil` in manifests written before schema 2
    /// means `.virtio`, so existing VMs keep their effective hardware.
    public var model: NICModel?
    /// Whether the model came from the compatibility profile or user selection.
    public var selectionPolicy: NICSelectionPolicy?

    public init(
        id: UUID = UUID(),
        mode: AttachmentMode = .nat,
        networkID: UUID? = nil,
        macAddress: String? = nil,
        model: NICModel? = nil,
        selectionPolicy: NICSelectionPolicy? = nil
    ) {
        self.id = id
        self.mode = mode
        self.networkID = networkID
        self.macAddress = macAddress
        self.model = model
        self.selectionPolicy = selectionPolicy
    }
}

// MARK: - Sharing

/// A host directory exposed to the guest (plan §9).
public struct DirectoryShare: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Host path. Sharing is boot-time configuration for MVP; live updates
    /// are exercised in Phase 8 against supported hosts (plan §12).
    public var path: String
    public var readOnly: Bool

    public init(id: UUID = UUID(), name: String, path: String, readOnly: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.readOnly = readOnly
    }
}
