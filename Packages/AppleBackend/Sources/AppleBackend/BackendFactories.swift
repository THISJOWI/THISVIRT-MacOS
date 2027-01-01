import Foundation
import Domain

/// Registry factory for Apple's Virtualization.framework backend
/// (architecture plan §14, §04).
public final class VZBackendFactory: BackendFactory, Sendable {
    public let id = BackendIdentifier.vz
    private let builder = VZConfigurationBuilder()
    private let capabilityProvider = VZCapabilityProvider()

    public init() {}

    public func capabilities(for definition: VMDefinition) -> [CapabilityReport] {
        var reports = capabilityProvider.reports()
        switch definition.guest.kind {
        case .linux, .macos:
            break
        case .windows:
            reports.append(CapabilityReport(
                id: "backend.engine",
                level: .unavailable,
                reason: "Apple Virtualization does not declare general Windows ARM64 guest support."
            ))
        case .other:
            reports.append(CapabilityReport(
                id: "backend.engine",
                level: .conditional,
                reason: "Guest compatibility with Apple Virtualization is not verified for this profile."
            ))
        }
        return reports
    }

    public func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] {
        builder.validate(definition: definition, artifacts: artifacts)
    }

    public func makeRuntime(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        onEvent: @escaping @Sendable (RuntimeEvent) -> Void
    ) throws -> any VMRuntime {
        let configuration = try builder.build(definition: definition, artifacts: artifacts)
        return VZMachine(configuration: configuration, onEvent: onEvent)
    }
}

/// Registry factory for the installed-QEMU Windows ARM64 compatibility path.
/// Kept available until the custom Windows acceptance gate passes
/// (architecture plan §04 "Legacy transition").
public final class QemuLegacyBackendFactory: BackendFactory, Sendable {
    public let id = BackendIdentifier.qemuLegacy

    public init() {}

    public func capabilities(for definition: VMDefinition) -> [CapabilityReport] {
        [
            CapabilityReport(
                id: "backend.engine",
                level: .conditional,
                reason: "Requires an installed qemu-system-aarch64 binary; Windows ARM64 remains experimental.",
                hostRequirement: "macOS 15.0 (HVF)"
            ),
            CapabilityReport(
                id: "guest.windows.arm64",
                level: .conditional,
                reason: "Legacy QEMU path retained for existing Windows VM records."
            )
        ]
    }

    public func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] {
        var issues = definition.validationIssues()
        if artifacts.diskURLs.isEmpty {
            issues.append(ValidationIssue(field: "disks", message: "At least one disk is required."))
        }
        for (index, disk) in definition.disks.enumerated()
            where artifacts.diskURLs[disk.diskID] == nil ||
                  !FileManager.default.fileExists(atPath: artifacts.diskURLs[disk.diskID]!.path) {
            issues.append(ValidationIssue(
                field: "disks[\(index)].diskID",
                message: "Disk image file is missing from the VM bundle."
            ))
        }
        if case .iso = definition.boot.source,
           let iso = artifacts.bootISOURL, !FileManager.default.fileExists(atPath: iso.path) {
            issues.append(ValidationIssue(field: "boot.source", message: "Installation ISO is missing at \(iso.path)."))
        }
        return issues
    }

    public func makeRuntime(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        onEvent: @escaping @Sendable (RuntimeEvent) -> Void
    ) throws -> any VMRuntime {
        WindowsQEMU(definition: definition, artifacts: artifacts, event: onEvent)
    }
}
