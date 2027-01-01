import Foundation

/// Errors produced when registering or resolving a VM backend (architecture
/// plan §14: "Registration rejects duplicate identifiers. Unknown identifiers
/// fail explicitly.").
public enum BackendRegistryError: Error, CustomStringConvertible, Equatable, Sendable {
    case duplicateIdentifier(BackendIdentifier)
    case unknownIdentifier(BackendIdentifier)
    case unsupportedBackend(BackendIdentifier, reason: String)

    public var description: String {
        switch self {
        case .duplicateIdentifier(let id):
            "A backend is already registered with identifier '\(id.rawValue)'."
        case .unknownIdentifier(let id):
            "No backend is registered with identifier '\(id.rawValue)'."
        case .unsupportedBackend(let id, let reason):
            "Backend '\(id.rawValue)' is not available on this host: \(reason)"
        }
    }
}

/// Factory contract for one execution backend.
///
/// A factory validates a definition and its resolved artifacts, reports
/// host/configuration-specific capabilities, and constructs a `VMRuntime` with
/// no framework types leaking into `Domain` or `Application`.
public protocol BackendFactory: Sendable {
    var id: BackendIdentifier { get }
    func capabilities(for definition: VMDefinition) -> [CapabilityReport]
    func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue]
    func makeRuntime(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        onEvent: @escaping @Sendable (RuntimeEvent) -> Void
    ) throws -> any VMRuntime
}

/// Thread-safe map from stable backend identifiers to concrete factories.
/// Registration and resolution are synchronized; runtime calls are not.
public final class BackendRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var factories: [BackendIdentifier: any BackendFactory] = [:]

    public init() {}

    /// Registers a factory. A duplicate identifier is an error rather than a
    /// silent replacement so composition mistakes are caught at startup.
    public func register(_ factory: any BackendFactory) throws {
        try lock.withLock {
            guard factories[factory.id] == nil else {
                throw BackendRegistryError.duplicateIdentifier(factory.id)
            }
            factories[factory.id] = factory
        }
    }

    public func factory(for id: BackendIdentifier) throws -> any BackendFactory {
        try lock.withLock {
            guard let factory = factories[id] else {
                throw BackendRegistryError.unknownIdentifier(id)
            }
            return factory
        }
    }

    /// Resolves the backend bound to a manifest, falling back to the legacy
    /// guest path when an older manifest has no explicit `backendID`.
    public func factory(for definition: VMDefinition) throws -> any BackendFactory {
        try factory(for: definition.effectiveBackendID)
    }

    public var registeredIDs: [BackendIdentifier] {
        lock.withLock { factories.keys.sorted { $0.rawValue < $1.rawValue } }
    }

    /// Capability answers come from the registered backend, never inferred from
    /// the guest name in the UI (plan §7). An unregistered backend reports
    /// `unavailable` with the explicit reason.
    public func capabilities(for definition: VMDefinition) -> [CapabilityReport] {
        (try? factory(for: definition).capabilities(for: definition)) ?? [
            CapabilityReport(
                id: "backend",
                level: .unavailable,
                reason: BackendRegistryError.unknownIdentifier(definition.effectiveBackendID).description
            )
        ]
    }
}
