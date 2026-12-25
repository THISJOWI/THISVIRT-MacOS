import Foundation
import Domain
@preconcurrency import Virtualization

/// External and bundle-owned artifacts needed to translate a `VMDefinition`
/// into a concrete `VZVirtualMachineConfiguration` (plan §8, §9).
///
/// Apple types never appear in `Domain`; resolution happens at the backend
/// boundary from a bundle layout + ISO catalog lookup.
public struct ResolvedArtifacts: Sendable {
    public var bootISOURL: URL?
    /// Keyed by `DiskAttachment.diskID`.
    public var diskURLs: [UUID: URL]
    public var efiVariablesURL: URL?
    /// Where the guest serial console is appended. `nil` disables the console port.
    public var consoleLogURL: URL?
    /// macOS guest platform artifacts derived from a compatible restore image.
    public var macHardwareModel: Data?
    public var macMachineIdentifier: Data?
    public var auxiliaryStorageURL: URL?

    public init(
        bootISOURL: URL? = nil,
        diskURLs: [UUID: URL] = [:],
        efiVariablesURL: URL? = nil,
        consoleLogURL: URL? = nil,
        macHardwareModel: Data? = nil,
        macMachineIdentifier: Data? = nil,
        auxiliaryStorageURL: URL? = nil
    ) {
        self.bootISOURL = bootISOURL
        self.diskURLs = diskURLs
        self.efiVariablesURL = efiVariablesURL
        self.consoleLogURL = consoleLogURL
        self.macHardwareModel = macHardwareModel
        self.macMachineIdentifier = macMachineIdentifier
        self.auxiliaryStorageURL = auxiliaryStorageURL
    }
}

/// Backend-side validation failure (plan §3 VM-02: field-specific errors).
public enum VZConfigurationError: Error, CustomStringConvertible, Equatable, Sendable {
    case invalidDefinition([ValidationIssue])

    public var description: String {
        switch self {
        case .invalidDefinition(let issues):
            return issues.map { "\($0.field): \($0.message)" }.joined(separator: "; ")
        }
    }
}

/// Translates `VMDefinition` + resolved artifacts into VZ configuration and
/// reports field-specific validation issues before anything starts (plan §3
/// VM-02, §8).
///
/// Known SDK limits (capability register):
/// - RAW disks only, size a multiple of 512 bytes.
/// - EFI variable store is per-VM and created with `VZEFIVariableStore`.
/// - All `VZVirtualMachine` access is confined to `VZMachine`'s serial queue.
public final class VZConfigurationBuilder: Sendable {
    public init() {}

    /// Full validation: domain rules + artifact checks + VZ `validate()`.
    /// Returns every discovered issue in a deterministic order.
    public func validate(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] {
        var issues = definition.validationIssues()
        issues += validateResources(definition: definition, artifacts: artifacts)
        guard issues.allSatisfy({ $0.severity != .error }) else { return issues }

        do {
            let configuration = try buildValidated(definition: definition, artifacts: artifacts)
            try configuration.validate()
        } catch let error as VZConfigurationError {
            switch error {
            case .invalidDefinition(let extra): issues += extra
            }
        } catch {
            issues.append(mappedIssue(for: error, definition: definition))
        }
        return issues
    }

    /// Builds a configuration that has passed `configuration.validate()`.
    public func build(definition: VMDefinition, artifacts: ResolvedArtifacts) throws -> VZVirtualMachineConfiguration {
        var issues = definition.validationIssues()
        issues += validateResources(definition: definition, artifacts: artifacts)
        guard issues.allSatisfy({ $0.severity != .error }) else {
            throw VZConfigurationError.invalidDefinition(issues)
        }
        let configuration = try buildValidated(definition: definition, artifacts: artifacts)
        do {
            try configuration.validate()
        } catch {
            throw VZConfigurationError.invalidDefinition([mappedIssue(for: error, definition: definition)])
        }
        return configuration
    }

    // MARK: - Resource checks

    private func validateResources(definition: VMDefinition, artifacts: ResolvedArtifacts) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        let limits = VZVirtualMachineConfiguration.self

        if definition.cpuCount < limits.minimumAllowedCPUCount || definition.cpuCount > limits.maximumAllowedCPUCount {
            issues.append(ValidationIssue(
                field: "cpuCount",
                message: "CPU count must be between \(limits.minimumAllowedCPUCount) and \(limits.maximumAllowedCPUCount) on this host."
            ))
        }
        if definition.memoryBytes < limits.minimumAllowedMemorySize || definition.memoryBytes > limits.maximumAllowedMemorySize {
            issues.append(ValidationIssue(
                field: "memoryBytes",
                message: "Memory must be between \(limits.minimumAllowedMemorySize / (1024 * 1024)) MB and \(limits.maximumAllowedMemorySize / (1024 * 1024 * 1024)) GB on this host."
            ))
        }

        switch definition.guest.kind {
        case .linux:
            if artifacts.efiVariablesURL == nil || !FileManager.default.fileExists(atPath: artifacts.efiVariablesURL!.path) {
                issues.append(ValidationIssue(
                    field: "boot.efiVariablesPath",
                    message: "EFI variable store is missing from the VM bundle."
                ))
            }
        case .macos:
            if artifacts.macHardwareModel == nil {
                issues.append(ValidationIssue(field: "guest", message: "A macOS hardware model is required."))
            } else if let data = artifacts.macHardwareModel,
                      let model = VZMacHardwareModel(dataRepresentation: data), !model.isSupported {
                issues.append(ValidationIssue(field: "guest", message: "This macOS hardware model is not supported on this host."))
            }
            if artifacts.macMachineIdentifier == nil || VZMacMachineIdentifier(dataRepresentation: artifacts.macMachineIdentifier!) == nil {
                issues.append(ValidationIssue(field: "guest", message: "A valid macOS machine identifier is required."))
            }
            if artifacts.auxiliaryStorageURL == nil || !FileManager.default.fileExists(atPath: artifacts.auxiliaryStorageURL!.path) {
                issues.append(ValidationIssue(field: "disks[0]", message: "macOS auxiliary storage is missing from the VM bundle."))
            }
        case .windows:
            issues.append(ValidationIssue(
                field: "guest",
                message: "Windows ARM64 guests are experimental and unverified on this host.",
                severity: .warning
            ))
            fallthrough
        case .other:
            if artifacts.efiVariablesURL == nil || !FileManager.default.fileExists(atPath: artifacts.efiVariablesURL!.path) {
                issues.append(ValidationIssue(
                    field: "boot.efiVariablesPath",
                    message: "EFI variable store is missing from the VM bundle."
                ))
            }
        }

        if case .iso = definition.boot.source {
            if let iso = artifacts.bootISOURL {
                if !FileManager.default.fileExists(atPath: iso.path) {
                    issues.append(ValidationIssue(field: "boot.source", message: "Installation ISO is missing at \(iso.path)."))
                }
            } else {
                issues.append(ValidationIssue(field: "boot.source", message: "No installation ISO is selected or cataloged."))
            }
        }

        for (index, disk) in definition.disks.enumerated() {
            guard let url = artifacts.diskURLs[disk.diskID] else {
                issues.append(ValidationIssue(field: "disks[\(index)].diskID", message: "Disk image is missing from the VM bundle."))
                continue
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                issues.append(ValidationIssue(field: "disks[\(index)].diskID", message: "Disk image file does not exist: \(url.lastPathComponent)."))
                continue
            }
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
               (size.uint64Value == 0 || size.uint64Value % 512 != 0) {
                issues.append(ValidationIssue(field: "disks[\(index)].diskID", message: "Disk image must be a non-empty RAW image whose size is a multiple of 512 bytes."))
            }
        }

        for (index, adapter) in definition.adapters.enumerated() {
            switch adapter.mode {
            case .nat, .none:
                break
            case .bridged, .vmnet, .fileHandle:
                issues.append(ValidationIssue(
                    field: "adapters[\(index)].mode",
                    message: "\(adapter.mode.rawValue) networking is not enabled in this build yet."
                ))
            }
            if let mac = adapter.macAddress, VZMACAddress(string: mac) == nil {
                issues.append(ValidationIssue(field: "adapters[\(index)].macAddress", message: "MAC address is not valid."))
            }
        }

        for (index, share) in definition.shares.enumerated() {
            if !FileManager.default.fileExists(atPath: share.path) {
                issues.append(ValidationIssue(field: "shares[\(index)].path", message: "Shared directory does not exist: \(share.path)"))
            }
            do {
                try VZVirtioFileSystemDeviceConfiguration.validateTag(share.name)
            } catch {
                issues.append(ValidationIssue(field: "shares[\(index)].name", message: "Share name '\(share.name)' is not a valid virtiofs tag: \(error.localizedDescription)"))
            }
        }

        return issues
    }

    // MARK: - Construction

    private func buildValidated(definition: VMDefinition, artifacts: ResolvedArtifacts) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = definition.cpuCount
        configuration.memorySize = definition.memoryBytes

        try configurePlatform(definition: definition, artifacts: artifacts, configuration: configuration)
        configureStorage(definition: definition, artifacts: artifacts, configuration: configuration)
        try configureNetwork(definition: definition, configuration: configuration)
        configureConsole(artifacts: artifacts, configuration: configuration)
        configureGraphics(definition: definition, configuration: configuration)
        try configureShares(definition: definition, configuration: configuration)
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        return configuration
    }

    private func configurePlatform(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        configuration: VZVirtualMachineConfiguration
    ) throws {
        switch definition.guest.kind {
        case .macos:
            let platform = VZMacPlatformConfiguration()
            guard let hardwareData = artifacts.macHardwareModel,
                  let hardware = VZMacHardwareModel(dataRepresentation: hardwareData),
                  let identifierData = artifacts.macMachineIdentifier,
                  let identifier = VZMacMachineIdentifier(dataRepresentation: identifierData),
                  let auxiliaryURL = artifacts.auxiliaryStorageURL
            else {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "guest", message: "macOS platform artifacts could not be loaded.")
                ])
            }
            platform.hardwareModel = hardware
            platform.machineIdentifier = identifier
            platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: auxiliaryURL)
            configuration.platform = platform
            configuration.bootLoader = VZMacOSBootLoader()
        case .linux, .windows, .other:
            let bootLoader = VZEFIBootLoader()
            if let efiURL = artifacts.efiVariablesURL {
                bootLoader.variableStore = VZEFIVariableStore(url: efiURL)
            }
            configuration.bootLoader = bootLoader
        }
    }

    private func configureStorage(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        configuration: VZVirtualMachineConfiguration
    ) {
        var devices: [VZStorageDeviceConfiguration] = []
        // ISO first: EFI firmware selects the installation medium ahead of the
        // blank target disk (plan §12: "Present the installation media and a
        // writable target disk through supported storage devices").
        if case .iso = definition.boot.source, let isoURL = artifacts.bootISOURL,
           let attachment = try? VZDiskImageStorageDeviceAttachment(url: isoURL, readOnly: true) {
            devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
        }
        for disk in definition.disks {
            guard let url = artifacts.diskURLs[disk.diskID],
                  let attachment = try? VZDiskImageStorageDeviceAttachment(
                      url: url,
                      readOnly: disk.readOnly,
                      cachingMode: .cached,
                      synchronizationMode: .full
                  )
            else { continue }
            switch disk.controller {
            case .virtioBlock:
                devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
            case .nvme:
                devices.append(VZNVMExpressControllerDeviceConfiguration(attachment: attachment))
            }
        }
        configuration.storageDevices = devices
    }

    private func configureNetwork(definition: VMDefinition, configuration: VZVirtualMachineConfiguration) throws {
        var devices: [VZNetworkDeviceConfiguration] = []
        for (index, adapter) in definition.adapters.enumerated() {
            let device = VZVirtioNetworkDeviceConfiguration()
            if let mac = adapter.macAddress, let address = VZMACAddress(string: mac) {
                device.macAddress = address
            }
            switch adapter.mode {
            case .nat:
                device.attachment = VZNATNetworkDeviceAttachment()
            case .none:
                device.attachment = nil
            case .bridged, .vmnet, .fileHandle:
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(
                        field: "adapters[\(index)].mode",
                        message: "\(adapter.mode.rawValue) networking is not enabled in this build yet."
                    )
                ])
            }
            devices.append(device)
        }
        configuration.networkDevices = devices
    }

    private func configureConsole(artifacts: ResolvedArtifacts, configuration: VZVirtualMachineConfiguration) {
        guard let consoleURL = artifacts.consoleLogURL else { return }
        let fileManager = FileManager.default
        fileManager.createFile(atPath: consoleURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: consoleURL) else { return }
        let console = VZVirtioConsoleDeviceConfiguration()
        let port = VZVirtioConsolePortConfiguration()
        port.isConsole = true
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: nil,
            fileHandleForWriting: handle
        )
        console.ports[0] = port
        configuration.consoleDevices = [console]
    }

    private func configureGraphics(definition: VMDefinition, configuration: VZVirtualMachineConfiguration) {
        if definition.guest.kind == .macos {
            let graphics = VZMacGraphicsDeviceConfiguration()
            graphics.displays = [
                VZMacGraphicsDisplayConfiguration(widthInPixels: 1280, heightInPixels: 800, pixelsPerInch: 144)
            ]
            configuration.graphicsDevices = [graphics]
            configuration.keyboards = [VZMacKeyboardConfiguration()]
            configuration.pointingDevices = [VZMacTrackpadConfiguration()]
        } else {
            let graphics = VZVirtioGraphicsDeviceConfiguration()
            graphics.scanouts = [
                VZVirtioGraphicsScanoutConfiguration(widthInPixels: 1024, heightInPixels: 768)
            ]
            configuration.graphicsDevices = [graphics]
        }
    }

    private func configureShares(definition: VMDefinition, configuration: VZVirtualMachineConfiguration) throws {
        var devices: [VZDirectorySharingDeviceConfiguration] = []
        for share in definition.shares {
            do {
                try VZVirtioFileSystemDeviceConfiguration.validateTag(share.name)
            } catch {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "shares", message: error.localizedDescription)
                ])
            }
            let directory = VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: share.readOnly)
            let fileSystem = VZVirtioFileSystemDeviceConfiguration(tag: share.name)
            fileSystem.share = VZSingleDirectoryShare(directory: directory)
            devices.append(fileSystem)
        }
        configuration.directorySharingDevices = devices
    }

    // MARK: - VZ error → field

    private func mappedIssue(for error: Error, definition: VMDefinition) -> ValidationIssue {
        let nsError = error as NSError
        let message = nsError.localizedDescription
        let lower = message.lowercased()
        let field: String
        if nsError.domain == VZErrorDomain && nsError.code == VZError.invalidDiskImage.rawValue {
            field = definition.boot.source.isISO ? "boot.source" : "disks[0]"
        } else if nsError.domain == VZErrorDomain && nsError.code == VZError.virtualMachineLimitExceeded.rawValue {
            field = lower.contains("cpu") ? "cpuCount" : "memoryBytes"
        } else if lower.contains("cpu") {
            field = "cpuCount"
        } else if lower.contains("memory") {
            field = "memoryBytes"
        } else if lower.contains("entitlement") {
            field = "backend.entitlement"
        } else if lower.contains("iso") || lower.contains("boot") {
            field = "boot.source"
        } else if lower.contains("network") {
            field = "adapters"
        } else if lower.contains("directory") || lower.contains("share") {
            field = "shares"
        } else if lower.contains("graphics") || lower.contains("display") {
            field = "graphics"
        } else {
            field = "configuration"
        }
        return ValidationIssue(field: field, message: message)
    }
}

private extension BootSource {
    var isISO: Bool {
        if case .iso = self { return true }
        return false
    }
}
