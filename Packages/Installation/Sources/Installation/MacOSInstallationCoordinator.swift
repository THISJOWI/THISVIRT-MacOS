import Foundation
import AppleBackend
import Storage
@preconcurrency import Virtualization

/// Platform artifacts unique to one macOS VM (plan §12: "Create auxiliary
/// storage, machine identity and the installation disk as required by the
/// platform configuration").
public struct MacOSPlatformArtifacts: Sendable, Equatable {
    public var hardwareModelData: Data
    public var machineIdentifierData: Data
    public var auxiliaryStorageURL: URL
    public var minimumCPUCount: Int?
    public var minimumMemoryBytes: UInt64?

    public init(
        hardwareModelData: Data,
        machineIdentifierData: Data,
        auxiliaryStorageURL: URL,
        minimumCPUCount: Int? = nil,
        minimumMemoryBytes: UInt64? = nil
    ) {
        self.hardwareModelData = hardwareModelData
        self.machineIdentifierData = machineIdentifierData
        self.auxiliaryStorageURL = auxiliaryStorageURL
        self.minimumCPUCount = minimumCPUCount
        self.minimumMemoryBytes = minimumMemoryBytes
    }
}

public enum InstallationError: Error, CustomStringConvertible, Equatable, Sendable {
    case incompatibleRestoreImage(String)
    case installationCancelled

    public var description: String {
        switch self {
        case .incompatibleRestoreImage(let detail): detail
        case .installationCancelled: "Installation was cancelled."
        }
    }
}

/// macOS restore-image compatibility checks and installation execution
/// (plan §12, §18 Phase 3: "then macOS installer").
public struct MacOSInstallationCoordinator: Sendable {
    private let inspector = VZMacOSRestoreImageInspector()

    public init() {}

    /// Inspects a local IPSW/restore image before creating a VM.
    public func inspectRestoreImage(at url: URL) async throws -> RestoreImageInfo {
        try await inspector.inspect(fileURL: url)
    }

    /// Generates the hardware model reference, per-VM machine identifier and
    /// auxiliary storage inside `layout`. Nothing is written outside the bundle.
    public func prepareArtifacts(
        in layout: BundleLayout,
        restoreImageURL: URL
    ) async throws -> MacOSPlatformArtifacts {
        let info = try await inspectRestoreImage(at: restoreImageURL)
        guard let hardwareData = info.hardwareModelData,
              let hardware = VZMacHardwareModel(dataRepresentation: hardwareData),
              hardware.isSupported
        else {
            throw InstallationError.incompatibleRestoreImage(
                "The restore image has no hardware model supported by this host."
            )
        }
        let identifierData = try inspector.makeMachineIdentifierData()
        try layout.makeDirectories()

        if FileManager.default.fileExists(atPath: layout.auxiliaryStorageURL.path) {
            try? FileManager.default.removeItem(at: layout.auxiliaryStorageURL)
        }
        _ = try VZMacAuxiliaryStorage(
            creatingStorageAt: layout.auxiliaryStorageURL,
            hardwareModel: hardware,
            options: []
        )
        try identifierData.write(to: layout.machineIdentifierURL, options: .atomic)

        return MacOSPlatformArtifacts(
            hardwareModelData: hardware.dataRepresentation,
            machineIdentifierData: identifierData,
            auxiliaryStorageURL: layout.auxiliaryStorageURL,
            minimumCPUCount: info.minimumCPUCount,
            minimumMemoryBytes: info.minimumMemoryBytes
        )
    }

    /// Runs `VZMacOSInstaller` on the VM's serial queue with progress and
    /// cancellation (plan §12: "Run the installer and report progress").
    public func runInstaller(
        machine: VZMachine,
        restoreImageURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async throws {
        do {
            try await machine.installMacOS(
                restoreImageURL: restoreImageURL,
                progress: progress,
                isCancelled: isCancelled
            )
        } catch let error as NSError where error.domain == VZErrorDomain &&
                                            error.code == VZError.operationCancelled.rawValue {
            throw InstallationError.installationCancelled
        }
    }
}
