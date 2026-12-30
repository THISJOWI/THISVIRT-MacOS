import Foundation
import Testing
import Domain
@testable import AppleBackend

/// Deterministic QEMU argument translation tests (plan §10 Fases 1-2, §12
/// "Traducción determinista de modelos a argumentos QEMU", "Correspondencia
/// entre selector de almacenamiento y argumentos reales", "Preservación de MAC
/// e identificadores al reiniciar").
struct WindowsQEMUArgumentsTests {
    private func fixture(
        model: NICModel? = nil,
        controller: StorageController = .nvme,
        mac: String? = nil,
        mode: AttachmentMode = .nat,
        bootISO: Bool = true
    ) -> (VMDefinition, ResolvedArtifacts, URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-qemu-args-\(UUID().uuidString)")
        let code = root.appendingPathComponent("edk2-aarch64-code.fd")
        let vars = root.appendingPathComponent("qemu-variables.fd")
        let iso = root.appendingPathComponent("win11-arm64.iso")
        let driverISO = root.appendingPathComponent("virtio-win.iso")
        let diskID = UUID()
        let disk = root.appendingPathComponent("disk.raw")
        let adapterID = UUID()
        let definition = VMDefinition(
            name: "Windows 11 ARM64",
            guest: GuestProfile(kind: .windows, label: "Windows 11 ARM64 (Experimental)"),
            cpuCount: 4,
            memoryBytes: 8 * 1024 * 1024 * 1024,
            boot: BootSpec(source: bootISO ? .iso(UUID()) : .disk),
            disks: [DiskAttachment(diskID: diskID, controller: controller)],
            additionalISOs: [UUID()],
            adapters: [NetworkAdapter(id: adapterID, mode: mode, macAddress: mac, model: model)]
        )
        let artifacts = ResolvedArtifacts(
            bootISOURL: bootISO ? iso : nil,
            additionalISOURLs: [driverISO],
            diskURLs: [diskID: disk],
            consoleLogURL: root.appendingPathComponent("console.log")
        )
        return (definition, artifacts, code, vars, root)
    }

    private func build(
        _ input: (VMDefinition, ResolvedArtifacts, URL, URL, URL)
    ) throws -> QEMUArgumentPlan {
        try WindowsQEMUArguments.build(
            definition: input.0,
            artifacts: input.1,
            efiCodeURL: input.2,
            efiVarsURL: input.3,
            bundleRoot: input.4
        )
    }

    @Test("Every NIC model maps to its exact QEMU device with stable ID and MAC")
    func nicModelTranslation() throws {
        for model in NICModel.allCases {
            let input = fixture(model: model, mac: "02:11:22:33:44:55")
            let plan = try build(input)
            let device = try #require(plan.arguments.enumerated().compactMap { index, arg in
                arg == "-device" && index + 1 < plan.arguments.count &&
                    plan.arguments[index + 1].contains(model.qemuDeviceName)
                    ? plan.arguments[index + 1] : nil
            }.first)
            #expect(device.contains("id=nic0"))
            #expect(device.contains("netdev=n0"))
            #expect(device.contains("mac=02:11:22:33:44:55"))
            #expect(plan.adapterDevices[input.0.adapters[0].id] == "nic0")
        }
    }

    @Test("Legacy adapters without a model keep virtio-net-pci")
    func legacyNICPreserved() throws {
        let plan = try build(fixture())
        #expect(plan.arguments.contains("virtio-net-pci,id=nic0,netdev=n0"))
    }

    @Test("Storage selector translates to nvme or virtio-blk-pci with bootindex")
    func storageControllerTranslation() throws {
        let nvme = try build(fixture(controller: .nvme))
        #expect(nvme.arguments.contains("nvme,drive=d0,serial=THISVIRT0,bootindex=2"))
        #expect(!nvme.arguments.contains { $0.hasPrefix("virtio-blk-pci,") })

        let virtio = try build(fixture(controller: .virtioBlock))
        #expect(virtio.arguments.contains("virtio-blk-pci,drive=d0,serial=THISVIRT0,bootindex=2"))
        #expect(!virtio.arguments.contains { $0.hasPrefix("nvme,drive=") })
    }

    @Test("Disk drive options are passed as a separate QEMU argument")
    func diskDriveArgumentIsSeparate() throws {
        let input = fixture()
        let plan = try build(input)
        let arguments = plan.arguments
        let index = try #require(arguments.firstIndex { $0.hasPrefix("if=none,id=d0,") })
        #expect(index > 0)
        if index > 0 {
            #expect(arguments[index - 1] == "-drive")
        }
        #expect(!arguments.contains { $0.hasPrefix("-drive ") })
    }

    @Test("Boot ISO, additional driver ISO and link state stay deterministic")
    func bootAndAdditionalMedia() throws {
        let input = fixture(mode: .none)
        let plan = try build(input)
        #expect(plan.arguments.contains("usb-storage,drive=install,bootindex=1"))
        #expect(plan.arguments.contains("usb-storage,drive=extraISO0"))
        #expect(plan.arguments.contains("-machine"))
        #expect(plan.arguments.contains("virt,accel=hvf"))
        #expect(plan.arguments.contains("ramfb"))

        let diskOnly = try build(fixture(bootISO: false))
        #expect(!diskOnly.arguments.contains { $0 == "install" })
    }

    @Test("Unsupported Windows attachments are rejected before launching QEMU")
    func rejectsUnsupportedModes() throws {
        let bridged = fixture(mode: .bridged)
        #expect(throws: QEMUError.self) { try build(bridged) }

        var withShare = fixture()
        withShare.0.shares = [DirectoryShare(name: "Data", path: "/tmp/data")]
        #expect(throws: QEMUError.self) { try build(withShare) }
    }
}
