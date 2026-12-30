import Foundation

/// Field-specific validation (plan §3 VM-02: "Backend validation reports
/// field-specific errors before start").
///
/// Validation answers "is this definition representable and safe to hand to
/// the backend". Host-dependent limits (available RAM, CPU topology) are NOT
/// checked here — those come from the capability query at start time (plan §7).

/// One validation problem, addressed by a stable field key the UI can bind to.
public struct ValidationIssue: Codable, Equatable, Identifiable, Sendable {
    public enum Severity: String, Codable, Sendable {
        /// The definition cannot start until fixed.
        case error
        /// The definition works but something is likely unintended.
        case warning
    }

    /// Stable field key, e.g. `name`, `cpuCount`, `adapters[0].networkID`.
    public var field: String
    public var message: String
    public var severity: Severity

    public var id: String { "\(field):\(message)" }

    public init(field: String, message: String, severity: Severity = .error) {
        self.field = field
        self.message = message
        self.severity = severity
    }
}

public extension VMDefinition {
    /// Minimum resources accepted for a bootable VM. Raising these later is a
    /// product decision; they exist so a zero-resource VM fails before VZ does.
    static let minimumCPUCount = 1
    static let minimumMemoryBytes: UInt64 = 512 * 1024 * 1024

    /// Returns every problem in a deterministic field order.
    func validationIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(ValidationIssue(field: "name", message: "Name must not be empty."))
        }
        if cpuCount < Self.minimumCPUCount {
            issues.append(
                ValidationIssue(
                    field: "cpuCount",
                    message: "CPU count must be at least \(Self.minimumCPUCount)."
                )
            )
        }
        if memoryBytes < Self.minimumMemoryBytes {
            issues.append(
                ValidationIssue(
                    field: "memoryBytes",
                    message: "Memory must be at least \(Self.minimumMemoryBytes / (1024 * 1024)) MB."
                )
            )
        }

        if case .restoreImage(let path) = boot.source,
           path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(ValidationIssue(field: "boot.source", message: "Restore image path must not be empty."))
        }

        var seenDisks = Set<UUID>()
        for (index, disk) in disks.enumerated() {
            if !seenDisks.insert(disk.diskID).inserted {
                issues.append(
                    ValidationIssue(
                        field: "disks[\(index)].diskID",
                        message: "The same disk is attached twice."
                    )
                )
            }
        }

        var seenAdapters = Set<UUID>()
        for (index, adapter) in adapters.enumerated() {
            if !seenAdapters.insert(adapter.id).inserted {
                issues.append(
                    ValidationIssue(
                        field: "adapters[\(index)].id",
                        message: "Adapter IDs must be unique."
                    )
                )
            }
            if adapter.mode == .vmnet && adapter.networkID == nil {
                issues.append(
                    ValidationIssue(
                        field: "adapters[\(index)].networkID",
                        message: "A vmnet adapter must reference a network."
                    )
                )
            }
            if let mac = adapter.macAddress, !Self.isValidMACAddress(mac) {
                issues.append(
                    ValidationIssue(
                        field: "adapters[\(index)].macAddress",
                        message: "MAC address must be six colon-separated hex octets."
                    )
                )
            }
            if guest.kind == .windows {
                if adapter.mode != .nat && adapter.mode != .none {
                    issues.append(
                        ValidationIssue(
                            field: "adapters[\(index)].mode",
                            message: "Windows QEMU supports NAT or disconnected networking only."
                        )
                    )
                }
                let model = adapter.effectiveNICModel
                if model.windowsARM64Status == .unverified {
                    issues.append(
                        ValidationIssue(
                            field: "adapters[\(index)].model",
                            message: "\(model.displayName) has not been validated on Windows ARM64; a clean-install test is required.",
                            severity: .warning
                        )
                    )
                } else if model.requiresGuestDriver {
                    issues.append(
                        ValidationIssue(
                            field: "adapters[\(index)].model",
                            message: "VirtIO Net requires the NetKVM ARM64 driver. Keep the VirtIO driver ISO available during installation.",
                            severity: .warning
                        )
                    )
                }
            }
        }

        if guest.kind == .windows && !shares.isEmpty {
            issues.append(
                ValidationIssue(
                    field: "shares",
                    message: "Shared folders are not available for Windows QEMU guests."
                )
            )
        }

        for (index, share) in shares.enumerated() {
            if share.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(
                    ValidationIssue(
                        field: "shares[\(index)].path",
                        message: "Shared directory path must not be empty."
                    )
                )
            }
        }

        return issues
    }

    /// True when there are no error-severity issues.
    var isValid: Bool { !validationIssues().contains { $0.severity == .error } }

    private static func isValidMACAddress(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return false }
        return parts.allSatisfy { part in
            part.count == 2 && part.allSatisfy { $0.isHexDigit }
        }
    }
}
