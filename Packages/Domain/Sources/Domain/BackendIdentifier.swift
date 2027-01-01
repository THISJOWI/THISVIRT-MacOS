import Foundation

/// Stable backend identifier stored in a versioned VM manifest.
///
/// Backends are assembled at the edge from this string; Domain contains no
/// framework objects or host-specific imports (architecture plan §14). Unknown
/// identifiers are preserved as values so the registry can reject them
/// explicitly instead of silently routing a VM to a different engine.
public struct BackendIdentifier: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// Apple Virtualization.framework backend (current default for Linux and
    /// macOS guests).
    public static let vz = Self(rawValue: "com.thisvirt.vz")
    /// Installed-QEMU compatibility path for experimental Windows ARM64 guests.
    /// Retained until the custom Windows acceptance gate passes (plan §04).
    public static let qemuLegacy = Self(rawValue: "com.thisvirt.qemu.legacy")
    /// Reserved identifier for the in-development THISVIRT Hypervisor.framework
    /// VMM. Not registered until controlled guest execution is verified.
    public static let thisVirtVMM = Self(rawValue: "com.thisvirt.vmm")

    /// Routes manifests written before backend IDs existed using the guest path
    /// they were created with (plan §14 "Evolution").
    public static func legacy(for guestKind: GuestKind) -> Self {
        guestKind == .windows ? .qemuLegacy : .vz
    }
}
