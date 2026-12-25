import Foundation
import Storage
@preconcurrency import Virtualization

/// Creates an EFI variable store using Virtualization.framework while leaving
/// `Storage` free of Apple API imports (plan §8 module boundaries).
public struct VZEFIVariableStoreFactory: EFIVariableStoreCreating, Sendable {
    public init() {}

    public func createEFIVariableStore(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        _ = try VZEFIVariableStore(creatingVariableStoreAt: url, options: [])
    }
}

/// Information extracted from a local macOS restore image (IPSW) before
/// creating a macOS VM (plan §12: "inspect the restore image and select a
/// host-compatible hardware model").
public struct RestoreImageInfo: Sendable, Equatable {
    public var buildVersion: String
    public var operatingSystemVersion: String
    public var isSupported: Bool
    public var minimumCPUCount: Int?
    public var minimumMemoryBytes: UInt64?
    /// Serialized `VZMacHardwareModel.dataRepresentation`, stored in the bundle.
    public var hardwareModelData: Data?

    public init(
        buildVersion: String,
        operatingSystemVersion: String,
        isSupported: Bool,
        minimumCPUCount: Int? = nil,
        minimumMemoryBytes: UInt64? = nil,
        hardwareModelData: Data? = nil
    ) {
        self.buildVersion = buildVersion
        self.operatingSystemVersion = operatingSystemVersion
        self.isSupported = isSupported
        self.minimumCPUCount = minimumCPUCount
        self.minimumMemoryBytes = minimumMemoryBytes
        self.hardwareModelData = hardwareModelData
    }
}

public enum RestoreImageError: Error, CustomStringConvertible, Equatable, Sendable {
    case unsupportedImage(String)
    case noCompatibleConfiguration
    case invalidMachineIdentifier

    public var description: String {
        switch self {
        case .unsupportedImage(let detail): "The restore image is not supported on this host: \(detail)"
        case .noCompatibleConfiguration: "The restore image has no hardware configuration supported by this host."
        case .invalidMachineIdentifier: "Could not create a macOS machine identifier."
        }
    }
}

/// Probes local restore images with `VZMacOSRestoreImage` and generates the
/// per-VM macOS platform artifacts.
public struct VZMacOSRestoreImageInspector: Sendable {
    public init() {}

    public func inspect(fileURL: URL) async throws -> RestoreImageInfo {
        let image = try await VZMacOSRestoreImage.image(from: fileURL)
        let os = image.operatingSystemVersion
        let versionString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard image.isSupported else {
            throw RestoreImageError.unsupportedImage("build \(image.buildVersion) (\(versionString))")
        }
        guard let requirements = image.mostFeaturefulSupportedConfiguration,
              requirements.hardwareModel.isSupported
        else {
            throw RestoreImageError.noCompatibleConfiguration
        }
        return RestoreImageInfo(
            buildVersion: image.buildVersion,
            operatingSystemVersion: versionString,
            isSupported: true,
            minimumCPUCount: requirements.minimumSupportedCPUCount,
            minimumMemoryBytes: requirements.minimumSupportedMemorySize,
            hardwareModelData: requirements.hardwareModel.dataRepresentation
        )
    }

    /// Machine identity is unique per VM and must be persisted in its bundle.
    public func makeMachineIdentifierData() throws -> Data {
        VZMacMachineIdentifier().dataRepresentation
    }
}
