import Foundation
import Virtualization
import Testing
import Domain
import Storage
@testable import AppleBackend

/// Builder tests (plan §8: "Builder tests and real-host smoke tests"; §3 VM-02:
/// "Backend validation reports field-specific errors before start").
struct VZConfigurationBuilderTests {
    private let builder = VZConfigurationBuilder()
    private let efiFactory = VZEFIVariableStoreFactory()

    private struct Fixture {
        let root: URL
        let iso: URL
        let diskID: UUID
        let disk: URL
        let efi: URL
        let share: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-builder-test-\(UUID().uuidString)")
            let layout = BundleLayout(root: root)
            try layout.makeDirectories()
            iso = root.appendingPathComponent("install.iso")
            diskID = UUID()
            disk = layout.diskURL(diskID: diskID)
            efi = layout.efiVariablesURL
            share = root.appendingPathComponent("shared")
            try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
            // VZ requires a disk image with a sector-aligned length.
            FileManager.default.createFile(atPath: iso.path, contents: Data(count: 2048 * 32))
            try ArtifactStore().createSparseRawImage(at: disk, sizeBytes: 4 * 1024 * 1024)
            try VZEFIVariableStoreFactory().createEFIVariableStore(at: efi)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }

        var artifacts: ResolvedArtifacts {
            ResolvedArtifacts(
                bootISOURL: iso,
                diskURLs: [diskID: disk],
                efiVariablesURL: efi,
                consoleLogURL: root.appendingPathComponent("console.log")
            )
        }

        var artifactsWithoutLog: ResolvedArtifacts {
            var resolved = artifacts
            resolved.consoleLogURL = nil
            return resolved
        }

        var definition: VMDefinition {
            VMDefinition(
                name: "Linux Installer",
                guest: GuestProfile(kind: .linux, label: "Ubuntu 24.04 LTS (ARM64)"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .iso(UUID()), efiVariablesPath: "efi/variables"),
                disks: [DiskAttachment(diskID: diskID)],
                adapters: [NetworkAdapter(mode: .nat)],
                shares: [DirectoryShare(name: "Shared", path: share.path, readOnly: true)]
            )
        }
    }

    /// The unit-test runner is not signed with the virtualization entitlement,
    /// so VZ's own `validate()` reports `backend.entitlement` here. The real
    /// entitlement path is exercised by the signed host smoke runner.
    private func actionableErrors(_ issues: [ValidationIssue]) -> [ValidationIssue] {
        issues.filter { $0.severity == .error && $0.field != "backend.entitlement" }
    }

    private func virtioConsoles(
        in configuration: VZVirtualMachineConfiguration
    ) -> [VZVirtioConsoleDeviceConfiguration] {
        configuration.consoleDevices.compactMap { $0 as? VZVirtioConsoleDeviceConfiguration }
    }

    @Test("A valid Linux definition builds a complete VZ configuration")
    func buildsValidLinuxConfiguration() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let definition = fixture.definition
        let issues = actionableErrors(builder.validate(definition: definition, artifacts: fixture.artifacts))
        #expect(issues.isEmpty)

        // build() also calls VZ validate(); with an entitled process it succeeds.
        // Here we translate the entitlement-only failure into an expectation.
        do {
            let configuration = try builder.build(definition: definition, artifacts: fixture.artifacts)
            #expect(configuration.cpuCount == 2)
            #expect(configuration.memorySize == 2 * 1024 * 1024 * 1024)
            #expect(configuration.storageDevices.count == 2) // ISO + target disk
            #expect(configuration.networkDevices.count == 1)
            #expect(configuration.consoleDevices.count == 1)
            #expect(configuration.graphicsDevices.count == 1)
            #expect(configuration.directorySharingDevices.count == 1)
            #expect(configuration.entropyDevices.count == 1)
        } catch VZConfigurationError.invalidDefinition(let issues)
            where issues.allSatisfy({ $0.field == "backend.entitlement" }) {
            // Unsigned test runner; builder-level validation above already passed.
        }
    }

    @Test("Linux guests get USB HID keyboard and pointing devices")
    func linuxGuestsGetInputDevices() {
        let configuration = VZVirtualMachineConfiguration()
        VZConfigurationBuilder.configureGraphics(
            definition: VMDefinition(
                name: "Linux",
                guest: GuestProfile(kind: .linux, label: "Ubuntu 24.04 LTS (ARM64)"),
                cpuCount: 2,
                memoryBytes: 2 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables")
            ),
            configuration: configuration
        )
        #expect(configuration.keyboards.count == 1)
        #expect(configuration.keyboards.first is VZUSBKeyboardConfiguration)
        #expect(configuration.pointingDevices.count == 1)
        #expect(configuration.pointingDevices.first is VZUSBScreenCoordinatePointingDeviceConfiguration)
    }

    @Test("macOS guests get both Mac and USB keyboard devices")
    func macOSGuestsGetKeyboardDevices() {
        let configuration = VZVirtualMachineConfiguration()
        VZConfigurationBuilder.configureGraphics(
            definition: VMDefinition(
                name: "macOS",
                guest: GuestProfile(kind: .macos, label: "macOS 27"),
                cpuCount: 2,
                memoryBytes: 4 * 1024 * 1024 * 1024,
                boot: BootSpec(source: .disk, efiVariablesPath: "efi/variables")
            ),
            configuration: configuration
        )
        #expect(configuration.keyboards.count == 2)
        #expect(configuration.keyboards.contains { $0 is VZMacKeyboardConfiguration })
        #expect(configuration.keyboards.contains { $0 is VZUSBKeyboardConfiguration })
        #expect(configuration.pointingDevices.first is VZMacTrackpadConfiguration)
    }

    @Test("EFI variable store factory creates a real VZ variable store")
    func createsRealEFIVariableStore() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-efi-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("efi/variables")

        try efiFactory.createEFIVariableStore(at: url)

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.size] as? NSNumber)?.intValue ?? 0 > 0)
    }

    @Test("Invalid fields are reported individually before a VM starts")
    func reportsFieldSpecificErrors() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var definition = fixture.definition
        definition.name = "   "
        definition.cpuCount = 0
        definition.memoryBytes = 128 * 1024 * 1024
        definition.adapters = [NetworkAdapter(mode: .bridged, macAddress: "zz:zz")]
        definition.shares = [DirectoryShare(
            name: String(repeating: "x", count: 40),
            path: "/nonexistent/thisvirt"
        )]

        let fields = Set(builder.validate(definition: definition, artifacts: fixture.artifacts).map(\.field))
        #expect(fields.contains("name"))
        #expect(fields.contains("cpuCount"))
        #expect(fields.contains("memoryBytes"))
        #expect(fields.contains("adapters[0].mode"))
        #expect(fields.contains("adapters[0].macAddress"))
        #expect(fields.contains("shares[0].path"))
        #expect(fields.contains("shares[0].name"))
    }

    @Test("Missing ISO, disk and EFI artifacts produce distinct field errors")
    func reportsMissingArtifacts() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var artifacts = fixture.artifacts
        artifacts.bootISOURL = nil
        artifacts.diskURLs = [:]
        artifacts.efiVariablesURL = nil

        let fields = Set(builder.validate(definition: fixture.definition, artifacts: artifacts).map(\.field))
        #expect(fields.contains("boot.source"))
        #expect(fields.contains("disks[0].diskID"))
        #expect(fields.contains("boot.efiVariablesPath"))
    }

    @Test("A misaligned disk image is rejected with its disk field")
    func rejectsMisalignedDisk() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try Data("not raw".utf8).write(to: fixture.disk)

        let fields = builder.validate(definition: fixture.definition, artifacts: fixture.artifacts)
            .map(\.field)
        #expect(fields.contains("disks[0].diskID"))
    }

    @Test("macOS guests require platform artifacts derived from a restore image")
    func macOSRequiresPlatformArtifacts() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var definition = fixture.definition
        definition.guest = GuestProfile(kind: .macos, label: "macOS 26")
        definition.boot = BootSpec(source: .restoreImage("/tmp/restore.ipsw"))

        let fields = Set(builder.validate(definition: definition, artifacts: fixture.artifacts).map(\.field))
        #expect(fields.contains("guest"))
        #expect(fields.contains("disks[0]"))
    }

    @Test("Enabling clipboard sharing adds the SPICE port without losing the console log")
    func addsSpiceClipboardPortAlongsideConsoleLog() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var definition = fixture.definition
        definition.sharesClipboard = true
        #expect(actionableErrors(builder.validate(definition: definition, artifacts: fixture.artifacts)).isEmpty)

        let configuration = try builder.buildValidated(definition: definition, artifacts: fixture.artifacts)
        let consoles = virtioConsoles(in: configuration)
        #expect(consoles.count == 2)
        #expect(configuration.consoleDevices.count == consoles.count)

        let logPort = try #require(consoles[0].ports[0])
        #expect(logPort.isConsole == true)
        #expect(logPort.attachment is VZFileHandleSerialPortAttachment)

        let spicePort = try #require(consoles[1].ports[0])
        #expect(spicePort.name == VZSpiceAgentPortAttachment.spiceAgentPortName)
        #expect(spicePort.isConsole == false)
        let spiceAttachment = try #require(spicePort.attachment as? VZSpiceAgentPortAttachment)
        #expect(spiceAttachment.sharesClipboard == true)
    }

    @Test("Clipboard sharing configures only the SPICE port when no console log is resolved")
    func addsSpiceClipboardPortWithoutConsoleLog() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var definition = fixture.definition
        definition.sharesClipboard = true
        #expect(actionableErrors(builder.validate(definition: definition, artifacts: fixture.artifactsWithoutLog)).isEmpty)

        let configuration = try builder.buildValidated(definition: definition, artifacts: fixture.artifactsWithoutLog)
        let consoles = virtioConsoles(in: configuration)
        #expect(consoles.count == 1)
        let port = try #require(consoles[0].ports[0])
        #expect(port.name == VZSpiceAgentPortAttachment.spiceAgentPortName)
        #expect(port.attachment is VZSpiceAgentPortAttachment)
    }

    @Test("Disabled or absent clipboard preference leaves console devices unchanged")
    func disabledClipboardLeavesConsoleDevicesUnchanged() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        for preference in [nil, false] {
            var definition = fixture.definition
            definition.sharesClipboard = preference
            #expect(actionableErrors(builder.validate(definition: definition, artifacts: fixture.artifacts)).isEmpty)
            #expect(actionableErrors(builder.validate(definition: definition, artifacts: fixture.artifactsWithoutLog)).isEmpty)

            let withLog = try builder.buildValidated(definition: definition, artifacts: fixture.artifacts)
            let logConsoles = virtioConsoles(in: withLog)
            #expect(logConsoles.count == 1)
            #expect(logConsoles[0].ports[0]?.isConsole == true)

            let withoutLog = try builder.buildValidated(definition: definition, artifacts: fixture.artifactsWithoutLog)
            #expect(virtioConsoles(in: withoutLog).isEmpty)
        }
    }

    @Test("Clipboard preference warns and is ignored for non-Linux guests")
    func warnsForNonLinuxGuests() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        for kind in [GuestKind.windows, .other] {
            var definition = fixture.definition
            definition.guest = GuestProfile(kind: kind, label: kind.rawValue)
            definition.sharesClipboard = true
            let issues = builder.validate(definition: definition, artifacts: fixture.artifactsWithoutLog)
            #expect(issues.contains { $0.field == "sharesClipboard" && $0.severity == .warning })
            // Windows QEMU does not implement shared folders: validation rejects
            // that combination before start instead of failing in the backend.
            if kind == .windows {
                #expect(issues.contains { $0.field == "shares" && $0.severity == .error })
            } else {
                #expect(actionableErrors(issues).isEmpty)
                let configuration = try builder.buildValidated(definition: definition, artifacts: fixture.artifactsWithoutLog)
                #expect(configuration.consoleDevices.isEmpty)
            }
        }
    }
}
