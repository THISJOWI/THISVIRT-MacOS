import Foundation
import Domain

/// Driver availability for one configured VM (plan §8 `VirtIODriverManager`,
/// §6.C "Separar modelo de NIC, modo de conexión, estado de driver y
/// disponibilidad del medio").
public struct DriverReadiness: Equatable, Sendable {
    public var requiredFamilies: [DriverFamily]
    public var matchedRecords: [DriverFamily: DriverISORecord]
    public var missingFamilies: [DriverFamily]
    /// A single registered medium covering all required families, when one exists.
    public var preferredISOID: UUID?

    public var isReady: Bool { missingFamilies.isEmpty && preferredISOID != nil }

    public init(
        requiredFamilies: [DriverFamily],
        matchedRecords: [DriverFamily: DriverISORecord],
        missingFamilies: [DriverFamily],
        preferredISOID: UUID?
    ) {
        self.requiredFamilies = requiredFamilies
        self.matchedRecords = matchedRecords
        self.missingFamilies = missingFamilies
        self.preferredISOID = preferredISOID
    }
}

/// Relates configured devices to the driver families and local ISO media that
/// can satisfy them. Only inspects local media; no downloads are attempted.
public struct VirtIODriverManager: Sendable {
    private let catalog: DriverISOManager

    public init(catalog: DriverISOManager) {
        self.catalog = catalog
    }

    /// Families needed to install or operate the configured Windows hardware.
    public func requiredFamilies(for definition: VMDefinition) -> [DriverFamily] {
        guard definition.guest.kind == .windows else { return [] }
        var families: Set<DriverFamily> = []
        for adapter in definition.adapters {
            if let family = adapter.effectiveNICModel.requiredDriverFamily {
                families.insert(family)
            }
        }
        for disk in definition.disks where disk.controller == .virtioBlock {
            families.insert(.viostor)
        }
        return DriverFamily.allCases.filter { families.contains($0) }
    }

    public func readiness(
        for definition: VMDefinition,
        architecture: Architecture = .arm64
    ) -> DriverReadiness {
        let required = requiredFamilies(for: definition)
        guard !required.isEmpty else {
            return DriverReadiness(
                requiredFamilies: [], matchedRecords: [:], missingFamilies: [], preferredISOID: nil
            )
        }
        let available = (try? catalog.records()) ?? []
        let compatible = available.filter { record in
            record.offlineAvailable &&
            FileManager.default.fileExists(atPath: record.path) &&
            supports(record, architecture: architecture)
        }
        var matches: [DriverFamily: DriverISORecord] = [:]
        var missing: [DriverFamily] = []
        for family in required {
            if let best = compatible.filter({ $0.families.contains(family) }).min(by: Self.isBetter(_:_:)) {
                matches[family] = best
            } else {
                missing.append(family)
            }
        }
        let preferred = compatible
            .filter { record in required.allSatisfy { record.families.contains($0) } }
            .min(by: Self.isBetter(_:_:))?
            .id ?? matches.values.min(by: Self.isBetter(_:_:))?.id
        return DriverReadiness(
            requiredFamilies: required,
            matchedRecords: matches,
            missingFamilies: missing,
            preferredISOID: preferred
        )
    }

    /// Selects a medium for a single family and architecture.
    public func selectISO(
        for family: DriverFamily,
        architecture: Architecture = .arm64
    ) -> DriverISORecord? {
        let available = (try? catalog.records()) ?? []
        return available
            .filter { $0.offlineAvailable && $0.families.contains(family) && supports($0, architecture: architecture) }
            .min(by: Self.isBetter(_:_:))
    }

    private func supports(_ record: DriverISORecord, architecture: Architecture) -> Bool {
        switch architecture {
        case .arm64:
            // Refuse x64-only media: a Windows 11 directory or x64 INF cannot
            // satisfy an ARM64 kernel driver (plan §4 "Arquitecturas").
            return record.architectures.contains(.arm64)
        }
    }

    /// Stable ordering: stable channel first, higher version, then path.
    private static func isBetter(_ lhs: DriverISORecord, _ rhs: DriverISORecord) -> Bool {
        let channelRank: [DriverChannel: Int] = [.stable: 0, .latest: 1, .unknown: 2]
        let lRank = channelRank[lhs.channel] ?? 3
        let rRank = channelRank[rhs.channel] ?? 3
        if lRank != rRank { return lRank < rRank }
        let lVersion = lhs.version ?? ""
        let rVersion = rhs.version ?? ""
        if lVersion != rVersion { return lVersion > rVersion }
        return lhs.path < rhs.path
    }
}
