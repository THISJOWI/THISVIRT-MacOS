import Foundation
import Domain
import Persistence

/// CPU architectures that may appear inside a VirtIO-Win driver ISO.
public enum DriverArchitecture: String, Codable, CaseIterable, Sendable {
    case arm64
    case amd64
    case x86
}

/// Distribution channel of a VirtIO-Win ISO.
public enum DriverChannel: String, Codable, CaseIterable, Sendable {
    case stable
    case latest
    case unknown
}

/// What was actually observed inside an ISO 9660 image (plan §6.A:
/// "Reconocer una ISO aportada por el usuario mediante su contenido, evitando
/// depender exclusivamente del nombre del archivo").
public struct VirtIOISOInspection: Codable, Equatable, Sendable {
    public var volumeIdentifier: String?
    public var detectedFamilies: [DriverFamily]
    public var detectedArchitectures: [DriverArchitecture]
    public var detectedWindowsVersions: [String]
    public var version: String?
    public var channel: DriverChannel
    public var hasGuestToolsInstaller: Bool

    public init(
        volumeIdentifier: String? = nil,
        detectedFamilies: [DriverFamily] = [],
        detectedArchitectures: [DriverArchitecture] = [],
        detectedWindowsVersions: [String] = [],
        version: String? = nil,
        channel: DriverChannel = .unknown,
        hasGuestToolsInstaller: Bool = false
    ) {
        self.volumeIdentifier = volumeIdentifier
        self.detectedFamilies = detectedFamilies
        self.detectedArchitectures = detectedArchitectures
        self.detectedWindowsVersions = detectedWindowsVersions
        self.version = version
        self.channel = channel
        self.hasGuestToolsInstaller = hasGuestToolsInstaller
    }

    public var isDriverMedia: Bool { !detectedFamilies.isEmpty }
}

/// A locally available driver medium. Shares its UUID with `ISOCatalogRecord`
/// so `VMDefinition.additionalISOs` resolves through the existing artifact path.
public struct DriverISORecord: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var path: String
    public var name: String
    public var sizeBytes: Int64
    public var source: String
    public var version: String?
    public var channel: DriverChannel
    public var architectures: [DriverArchitecture]
    public var windowsVersions: [String]
    public var families: [DriverFamily]
    public var compatiblePCIIDs: [String]
    public var validationStatus: HardwareValidationStatus
    public var offlineAvailable: Bool
    public var addedAt: Date

    public init(
        id: UUID,
        path: String,
        name: String,
        sizeBytes: Int64,
        source: String,
        version: String?,
        channel: DriverChannel,
        architectures: [DriverArchitecture],
        windowsVersions: [String],
        families: [DriverFamily],
        compatiblePCIIDs: [String],
        validationStatus: HardwareValidationStatus = .unverified,
        offlineAvailable: Bool = true,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.name = name
        self.sizeBytes = sizeBytes
        self.source = source
        self.version = version
        self.channel = channel
        self.architectures = architectures
        self.windowsVersions = windowsVersions
        self.families = families
        self.compatiblePCIIDs = compatiblePCIIDs
        self.validationStatus = validationStatus
        self.offlineAvailable = offlineAvailable
        self.addedAt = addedAt
    }
}

/// Bounded ISO 9660 directory reader. Reads only the volume descriptor and the
/// directory extents needed to identify driver packages, never extracting files.
public enum VirtIOISOInspector: Sendable {
    private static let sectorSize = 2048
    private static let maxRecords = 600
    private static let maxDepth = 4
    private static let windowsDirectories: Set<String> = [
        "w10", "w11", "2k19", "2k22", "2k25", "2k16", "2k12", "8.1", "7", "8", "vista", "xp"
    ]

    public static func inspect(at url: URL) -> VirtIOISOInspection {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let pvd = readSector(handle, sector: 16),
              pvd.count == sectorSize,
              pvd[0] == 1,
              String(bytes: pvd[1..<6], encoding: .ascii) == "CD001"
        else { return VirtIOISOInspection() }
        defer { try? handle.close() }

        let volumeID = String(bytes: pvd[40..<72], encoding: .ascii)?
            .trimmingCharacters(in: .whitespaces)
        let rootExtent = UInt32(littleEndianBytes: pvd[158..<162])
        let rootLength = UInt32(littleEndianBytes: pvd[166..<170])
        guard rootExtent > 0 else { return VirtIOISOInspection() }

        var entries: [String] = []
        walk(
            handle,
            extent: rootExtent,
            length: rootLength,
            prefix: "",
            depth: 0,
            entries: &entries
        )

        let lowered = entries.map { $0.lowercased() }
        let families = DriverFamily.allCases.filter { family in
            lowered.contains { path in
                family.archiveMarkers.contains { marker in
                    path.split(separator: "/").contains { $0.contains(marker) }
                }
            }
        }
        let architectures = DriverArchitecture.allCases.filter { arch in
            let tokens: Set<String>
            switch arch {
            case .arm64: tokens = ["arm64", "aarch64"]
            case .amd64: tokens = ["amd64", "x64"]
            case .x86: tokens = ["x86"]
            }
            return lowered.contains { path in
                !path.split(separator: "/").allSatisfy { !tokens.contains(String($0)) }
            }
        }
        let versions = Array(Set(lowered.flatMap { path in
            path.split(separator: "/").filter { Self.windowsDirectories.contains(String($0)) }.map(String.init)
        })).sorted()
        let nameAndVolume = "\(url.lastPathComponent) \(volumeID ?? "")"
        let version = parseVersion(nameAndVolume)
        let channel = parseChannel(nameAndVolume)
        let tools = lowered.contains { $0.hasSuffix("virtio-win-guest-tools.exe") }

        return VirtIOISOInspection(
            volumeIdentifier: volumeID,
            detectedFamilies: families,
            detectedArchitectures: architectures,
            detectedWindowsVersions: versions,
            version: version,
            channel: channel,
            hasGuestToolsInstaller: tools
        )
    }

    private static func readSector(_ handle: FileHandle, sector: UInt32) -> Data? {
        let offset = UInt64(sector) * UInt64(sectorSize)
        do {
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: sectorSize)
        } catch { return nil }
    }

    private static func walk(
        _ handle: FileHandle,
        extent: UInt32,
        length: UInt32,
        prefix: String,
        depth: Int,
        entries: inout [String]
    ) {
        guard depth <= maxDepth, entries.count < maxRecords, length > 0 else { return }
        let sectors = UInt32(min(UInt64(length) / UInt64(sectorSize) + 1, 64))
        guard let data = readDirectory(handle, extent: extent, sectors: sectors) else { return }
        var offset = 0
        var childDirectories: [(UInt32, UInt32, String)] = []
        while offset + 34 <= data.count, entries.count + childDirectories.count < maxRecords {
            let recordLength = Int(data[offset])
            guard recordLength >= 34, offset + recordLength <= data.count else { break }
            // Copy so indices are 0-based regardless of the slice's startIndex.
            let record = Data(data[offset..<(offset + recordLength)])
            let fileExtent = UInt32(littleEndianBytes: record[2..<6])
            let fileLength = UInt32(littleEndianBytes: record[10..<14])
            let flags = record[25]
            let nameLength = Int(record[32])
            let nameEnd = min(33 + nameLength, recordLength)
            if 33 < nameEnd,
               let rawName = String(bytes: record[33..<nameEnd], encoding: .ascii) {
                let name = rawName
                    .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                    .first.map(String.init) ?? rawName
                let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if name != "." && name != ".." {
                    entries.append(path)
                    if flags & 0x02 != 0, fileExtent > 0 {
                        childDirectories.append((fileExtent, fileLength, path))
                    }
                }
            }
            offset += recordLength
        }
        for child in childDirectories where entries.count < maxRecords {
            walk(handle, extent: child.0, length: child.1, prefix: child.2, depth: depth + 1, entries: &entries)
        }
    }

    private static func readDirectory(_ handle: FileHandle, extent: UInt32, sectors: UInt32) -> Data? {
        let offset = UInt64(extent) * UInt64(sectorSize)
        let length = UInt64(sectors) * UInt64(sectorSize)
        do {
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: Int(length))
        } catch { return nil }
    }

    private static func parseVersion(_ text: String) -> String? {
        let pattern = #"0\.1\.\d{2,4}"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    private static func parseChannel(_ text: String) -> DriverChannel {
        let lowered = text.lowercased()
        if lowered.contains("latest") || lowered.contains("prerelease") || lowered.contains("beta") || lowered.contains("rc") {
            return .latest
        }
        if lowered.contains("stable") || parseVersion(text) != nil { return .stable }
        return .unknown
    }
}

private extension UInt32 {
    init(littleEndianBytes bytes: Data.SubSequence) {
        var value: UInt32 = 0
        for (index, byte) in zip(0..<4, bytes) {
            value |= UInt32(byte) << (8 * index)
        }
        self = value
    }
}

/// Independent catalog of local VirtIO driver media (plan §6.A, §8 `DriverISOManager`).
///
/// Metadata lives in its own JSON store; the associated ISO is registered in
/// `ISOCatalog` under the same UUID so existing artifact resolution works for
/// boot-time `additionalISOs`. No network downloads are performed.
public struct DriverISOManager: Sendable {
    public enum Error: Swift.Error, Equatable, Sendable, CustomStringConvertible {
        case notDriverMedia(String)
        case notRegistered(UUID)
        case referencedByVMs(UUID, [UUID])
        case unreadableStore(String)

        public var description: String {
            switch self {
            case .notDriverMedia(let path): "No VirtIO driver packages were found inside \(path)."
            case .notRegistered(let id): "Driver medium \(id.uuidString) is not in the driver catalog."
            case .referencedByVMs(let id, let vms):
                "Driver medium \(id.uuidString) is still used by \(vms.count) VM(s) and cannot be removed."
            case .unreadableStore(let detail): "Driver catalog could not be read: \(detail)"
            }
        }
    }

    private let storeURL: URL
    private let isoCatalog: ISOCatalog
    /// Guards removal of a medium referenced by any VM definition.
    private let isReferenced: @Sendable (UUID) -> Bool
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        storeURL: URL,
        isoCatalog: ISOCatalog,
        isReferenced: @escaping @Sendable (UUID) -> Bool = { _ in false }
    ) {
        self.storeURL = storeURL
        self.isoCatalog = isoCatalog
        self.isReferenced = isReferenced
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func records() throws -> [DriverISORecord] {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return [] }
        do {
            return try decoder.decode([DriverISORecord].self, from: Data(contentsOf: storeURL))
        } catch {
            throw Error.unreadableStore(error.localizedDescription)
        }
    }

    /// Registers a medium by inspecting its ISO contents. Re-registering the
    /// same path refreshes metadata without duplicating the catalog entry.
    @discardableResult
    public func register(
        at url: URL,
        source: String = "local",
        validationStatus: HardwareValidationStatus = .unverified
    ) throws -> DriverISORecord {
        let inspection = VirtIOISOInspector.inspect(at: url)
        guard inspection.isDriverMedia else { throw Error.notDriverMedia(url.path) }
        let iso = try isoCatalog.addISO(at: url)
        let record = DriverISORecord(
            id: iso.id,
            path: iso.path,
            name: iso.name,
            sizeBytes: iso.sizeBytes,
            source: source,
            version: inspection.version,
            channel: inspection.channel,
            architectures: inspection.detectedArchitectures,
            windowsVersions: inspection.detectedWindowsVersions,
            families: inspection.detectedFamilies,
            compatiblePCIIDs: [NICModel.virtio.expectedPCIID],
            validationStatus: validationStatus,
            offlineAvailable: FileManager.default.fileExists(atPath: url.path),
            addedAt: iso.addedAt
        )
        var all = try records().filter { $0.id != record.id && $0.path != record.path }
        all.append(record)
        try save(all)
        return record
    }

    /// Classifies ISOs already in the generic catalog by content (offline-safe):
    /// a user-supplied VirtIO ISO added before this feature is recognized too.
    @discardableResult
    public func syncWithISOCatalog() throws -> [DriverISORecord] {
        var all = try records()
        var knownPaths = Set(all.map(\.path))
        for iso in try isoCatalog.isos() {
            let url = URL(fileURLWithPath: iso.path)
            guard !knownPaths.contains(iso.path),
                  FileManager.default.fileExists(atPath: iso.path) else { continue }
            if let record = try? register(at: url) {
                all.append(record)
                knownPaths.insert(iso.path)
            }
        }
        let validIDs = Set(try isoCatalog.isos().map(\.id))
        let pruned = all.filter { validIDs.contains($0.id) && FileManager.default.fileExists(atPath: $0.path) }
        if pruned.count != all.count { try save(pruned) }
        return pruned
    }

    /// Removes the driver catalog entry and its ISO catalog reference only when
    /// no VM definition still uses the medium (plan §10 Fase 3).
    public func unregister(id: UUID) throws {
        let all = try records()
        guard all.contains(where: { $0.id == id }) else { throw Error.notRegistered(id) }
        guard !isReferenced(id) else {
            let referencing = try isoCatalog.referencedVMIDs(id: id)
            throw Error.referencedByVMs(id, referencing)
        }
        try isoCatalog.unregister(id: id)
        try save(all.filter { $0.id != id })
    }

    private func save(_ records: [DriverISORecord]) throws {
        let directory = storeURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(records).write(to: storeURL, options: .atomic)
    }
}
