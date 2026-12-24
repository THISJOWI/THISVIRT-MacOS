/// Capability reporting (plan §7, §5).
///
/// The backend answers capability queries with host OS, guest kind and device
/// configuration as inputs. The UI must not infer capability from an OS name
/// alone; it renders these reports directly.

/// Support level for a requested capability, using the plan's evidence levels.
public enum CapabilityLevel: String, Codable, CaseIterable, Sendable {
    /// An Apple API explicitly provides the operation on this host.
    case supported
    /// Support depends on host version, guest, configuration or distribution
    /// conditions that must be surfaced to the user.
    case conditional
    /// Not available on this host or in this configuration.
    case unavailable
}

/// Result of a capability query.
public struct CapabilityReport: Codable, Equatable, Identifiable, Sendable {
    /// Stable capability key, e.g. `network.vmnet`, `state.saveRestore`.
    public var id: String
    public var level: CapabilityLevel
    /// User-readable explanation. Required for `conditional` and `unavailable`.
    public var reason: String?
    /// Minimum host requirement when the limitation is version-bound,
    /// e.g. `macOS 26.0`.
    public var hostRequirement: String?

    public init(id: String, level: CapabilityLevel, reason: String? = nil, hostRequirement: String? = nil) {
        self.id = id
        self.level = level
        self.reason = reason
        self.hostRequirement = hostRequirement
    }
}
