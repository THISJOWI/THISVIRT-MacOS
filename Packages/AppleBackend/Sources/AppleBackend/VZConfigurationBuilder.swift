import Foundation
import Domain
@preconcurrency import Virtualization

/// Type-erased set of backend network attachments keyed by `NetworkAdapter.id`.
/// Lets Application and Networking pass prepared attachments without exposing
/// `VZNetworkDeviceAttachment` in their APIs.
public struct NetworkAttachmentSet: @unchecked Sendable {
    public var attachments: [UUID: VZNetworkDeviceAttachment]

    public init(_ attachments: [UUID: VZNetworkDeviceAttachment] = [:]) {
        self.attachments = attachments
    }

    public subscript(id: UUID) -> VZNetworkDeviceAttachment? {
        attachments[id]
    }

    public var isEmpty: Bool { attachments.isEmpty }
}

/// External and bundle-owned artifacts needed to translate a `VMDefinition`
/// into a concrete `VZVirtualMachineConfiguration` (plan §8, §9).
///
/// Apple types never appear in `Domain`; resolution happens at the backend
/// boundary from a bundle layout + ISO catalog lookup.
public struct ResolvedArtifacts: Sendable {
    public var bootISOURL: URL?
    public var additionalISOURLs: [URL]
    /// Keyed by `DiskAttachment.diskID`.
    public var diskURLs: [UUID: URL]
    public var efiVariablesURL: URL?
    /// Where the guest serial console is appended. `nil` disables the console port.
    public var consoleLogURL: URL?
    /// macOS guest platform artifacts derived from a compatible restore image.
    public var macHardwareModel: Data?
    public var macMachineIdentifier: Data?
    public var auxiliaryStorageURL: URL?
    /// Backend-owned attachments for bridged / vmnet adapters, keyed by
    /// `NetworkAdapter.id` (created in the VM-owning process by `Networking`).
    public var networkAttachments: NetworkAttachmentSet

    public init(
        bootISOURL: URL? = nil,
        additionalISOURLs: [URL] = [],
        diskURLs: [UUID: URL] = [:],
        efiVariablesURL: URL? = nil,
        consoleLogURL: URL? = nil,
        macHardwareModel: Data? = nil,
        macMachineIdentifier: Data? = nil,
        auxiliaryStorageURL: URL? = nil,
        networkAttachments: NetworkAttachmentSet = NetworkAttachmentSet()
    ) {
        self.bootISOURL = bootISOURL
        self.additionalISOURLs = additionalISOURLs
        self.diskURLs = diskURLs
        self.efiVariablesURL = efiVariablesURL
        self.consoleLogURL = consoleLogURL
        self.macHardwareModel = macHardwareModel
        self.macMachineIdentifier = macMachineIdentifier
        self.auxiliaryStorageURL = auxiliaryStorageURL
        self.networkAttachments = networkAttachments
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
                message: "Apple Virtualization does not officially support Windows ARM64 graphics. The Virtio display may require a compatible guest driver; NVMe is recommended for Windows disks.",
                severity: .warning
            ))
            for (index, disk) in definition.disks.enumerated() where disk.controller == .virtioBlock {
                issues.append(ValidationIssue(
                    field: "disks[\(index)].controller",
                    message: "Windows may need a Virtio Block driver. NVMe uses the Windows inbox driver.",
                    severity: .warning
                ))
            }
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

        if artifacts.additionalISOURLs.count != (definition.additionalISOs ?? []).count {
            issues.append(ValidationIssue(field: "additionalISOs", message: "An additional ISO could not be resolved."))
        }
        for url in artifacts.additionalISOURLs where !FileManager.default.fileExists(atPath: url.path) {
            issues.append(ValidationIssue(field: "additionalISOs", message: "ISO is missing at \(url.path)."))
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
            case .bridged, .vmnet:
                if artifacts.networkAttachments[adapter.id] == nil {
                    issues.append(ValidationIssue(
                        field: "adapters[\(index)].mode",
                        message: "A \(adapter.mode.rawValue) network attachment is required."
                    ))
                }
            case .fileHandle:
                issues.append(ValidationIssue(
                    field: "adapters[\(index)].mode",
                    message: "File-handle networking is not available in this build."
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

        if definition.isClipboardSharingEnabled && definition.guest.kind != .linux {
            issues.append(ValidationIssue(
                field: "sharesClipboard",
                message: "Clipboard sharing through the SPICE agent is currently configured for Linux guests only; this setting has no effect for \(definition.guest.kind.rawValue) guests.",
                severity: .warning
            ))
        }

        return issues
    }

    // MARK: - Construction

    func buildValidated(definition: VMDefinition, artifacts: ResolvedArtifacts) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = definition.cpuCount
        configuration.memorySize = definition.memoryBytes

        try configurePlatform(definition: definition, artifacts: artifacts, configuration: configuration)
        try configureStorage(definition: definition, artifacts: artifacts, configuration: configuration)
        try configureNetwork(definition: definition, artifacts: artifacts, configuration: configuration)
        try configureConsole(definition: definition, artifacts: artifacts, configuration: configuration)
        Self.configureGraphics(definition: definition, configuration: configuration)
        try configureShares(definition: definition, configuration: configuration)
        configureUSB(configuration: configuration)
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
    ) throws {
        var devices: [VZStorageDeviceConfiguration] = []
        // ISO first: EFI firmware selects the installation medium ahead of the
        // blank target disk (plan §12: "Present the installation media and a
        // writable target disk through supported storage devices").
        if case .iso = definition.boot.source, let isoURL = artifacts.bootISOURL {
            do {
                let attachment = try VZDiskImageStorageDeviceAttachment(url: isoURL, readOnly: true)
                devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
            } catch {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "boot.source", message: "Cannot attach installation ISO: \(error.localizedDescription)")
                ])
            }
        }
        for url in artifacts.additionalISOURLs {
            let attachment = try VZDiskImageStorageDeviceAttachment(url: url, readOnly: true)
            devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
        }
        for (index, disk) in definition.disks.enumerated() {
            guard let url = artifacts.diskURLs[disk.diskID] else {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "disks[\(index)].diskID", message: "Disk image is missing from the VM bundle.")
                ])
            }
            do {
                let attachment = try VZDiskImageStorageDeviceAttachment(
                    url: url,
                    readOnly: disk.readOnly,
                    cachingMode: .cached,
                    synchronizationMode: .full
                )
                switch disk.controller {
                case .virtioBlock:
                    devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
                case .nvme:
                    devices.append(VZNVMExpressControllerDeviceConfiguration(attachment: attachment))
                }
            } catch {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "disks[\(index)].diskID", message: "Cannot attach disk image: \(error.localizedDescription)")
                ])
            }
        }
        configuration.storageDevices = devices
    }

    private func configureNetwork(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        configuration: VZVirtualMachineConfiguration
    ) throws {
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
            case .bridged, .vmnet:
                guard let attachment = artifacts.networkAttachments[adapter.id] else {
                    throw VZConfigurationError.invalidDefinition([
                        ValidationIssue(
                            field: "adapters[\(index)].mode",
                            message: "A \(adapter.mode.rawValue) network attachment is required."
                        )
                    ])
                }
                device.attachment = attachment
            case .fileHandle:
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(
                        field: "adapters[\(index)].mode",
                        message: "File-handle networking is not available in this build."
                    )
                ])
            }
            devices.append(device)
        }
        configuration.networkDevices = devices
    }

    /// Configures the boot-time virtio console devices: the append-only serial
    /// log port and, when enabled for a Linux guest, Apple's SPICE agent port
    /// for bidirectional clipboard sharing (docs/THISVIRT-portapapeles.md §5).
    ///
    /// Both devices are appended to `consoleDevices` so enabling the clipboard
    /// never replaces the existing console log device (finding: collection
    /// replacement). The SPICE port must keep `isConsole = false` and be named
    /// `VZSpiceAgentPortAttachment.spiceAgentPortName`.
    private func configureConsole(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        configuration: VZVirtualMachineConfiguration
    ) throws {
        var consoleDevices: [VZVirtioConsoleDeviceConfiguration] = []

        if let consoleURL = artifacts.consoleLogURL {
            let fileManager = FileManager.default
            if !fileManager.fileExists(atPath: consoleURL.path) {
                fileManager.createFile(atPath: consoleURL.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: consoleURL) else {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "console", message: "Cannot open console log for append: \(consoleURL.path). Console diagnostics will be unavailable.")
                ])
            }
            // Seek to end so each build appends rather than truncates.
            handle.seekToEndOfFile()
            let console = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.isConsole = true
            port.attachment = VZFileHandleSerialPortAttachment(
                fileHandleForReading: nil,
                fileHandleForWriting: handle
            )
            console.ports[0] = port
            consoleDevices.append(console)
        }

        if definition.isClipboardSharingEnabled && definition.guest.kind == .linux {
            let spice = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
            port.isConsole = false
            let attachment = VZSpiceAgentPortAttachment()
            attachment.sharesClipboard = true
            port.attachment = attachment
            spice.ports[0] = port
            consoleDevices.append(spice)
        }

        configuration.consoleDevices = consoleDevices
    }

    static func configureGraphics(definition: VMDefinition, configuration: VZVirtualMachineConfiguration) {
        if definition.guest.kind == .macos {
            let graphics = VZMacGraphicsDeviceConfiguration()
            graphics.displays = [
                VZMacGraphicsDisplayConfiguration(widthInPixels: 1280, heightInPixels: 800, pixelsPerInch: 144)
            ]
            configuration.graphicsDevices = [graphics]
            // macOS 13+ guests use the Mac keyboard (globe key, etc.); older
            // macOS guests need the USB HID keyboard. VZVirtualMachineView
            // forwards host key events through whichever device the guest claims.
            configuration.keyboards = [VZMacKeyboardConfiguration(), VZUSBKeyboardConfiguration()]
            configuration.pointingDevices = [VZMacTrackpadConfiguration()]
        } else {
            let graphics = VZVirtioGraphicsDeviceConfiguration()
            graphics.scanouts = [
                VZVirtioGraphicsScanoutConfiguration(widthInPixels: 1024, heightInPixels: 768)
            ]
            configuration.graphicsDevices = [graphics]
            // Linux/Windows/other guests require explicit USB HID input devices:
            // without them VZVirtualMachineView has no keyboard or pointing
            // device to forward events to, so all host keystrokes are dropped.
            configuration.keyboards = [VZUSBKeyboardConfiguration()]
            configuration.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        }
    }

    /// Always configures one virtiofs device so live share updates are possible
    /// even for VMs created without shares (VZVirtioFileSystemDevice.share can
    /// be changed at runtime, but its tag is fixed at creation).
    private func configureShares(definition: VMDefinition, configuration: VZVirtualMachineConfiguration) throws {
        let tag: String
        let share: VZDirectoryShare?
        switch definition.shares.count {
        case 0:
            tag = "THISVIRT"
            share = nil
        case 1:
            let first = definition.shares[0]
            do { try VZVirtioFileSystemDeviceConfiguration.validateTag(first.name) }
            catch {
                throw VZConfigurationError.invalidDefinition([
                    ValidationIssue(field: "shares", message: error.localizedDescription)
                ])
            }
            tag = first.name
            share = VZSingleDirectoryShare(
                directory: VZSharedDirectory(url: URL(fileURLWithPath: first.path), readOnly: first.readOnly)
            )
        default:
            tag = "THISVIRT"
            var directories: [String: VZSharedDirectory] = [:]
            for item in definition.shares {
                do { try VZVirtioFileSystemDeviceConfiguration.validateTag(item.name) }
                catch {
                    throw VZConfigurationError.invalidDefinition([
                        ValidationIssue(field: "shares", message: error.localizedDescription)
                    ])
                }
                directories[item.name] = VZSharedDirectory(
                    url: URL(fileURLWithPath: item.path),
                    readOnly: item.readOnly
                )
            }
            share = VZMultipleDirectoryShare(directories: directories)
        }
        let fileSystem = VZVirtioFileSystemDeviceConfiguration(tag: tag)
        fileSystem.share = share
        configuration.directorySharingDevices = [fileSystem]
    }

    /// Configure an XHCI controller at creation so USB mass storage can be
    /// attached/detached at runtime (plan §12: "For USB, configure a controller
    /// at creation").
    private func configureUSB(configuration: VZVirtualMachineConfiguration) {
        configuration.usbControllers = [VZXHCIControllerConfiguration()]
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
