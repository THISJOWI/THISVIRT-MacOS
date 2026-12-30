import Foundation
import Testing
@testable import Domain

/// NIC model persistence, effective hardware and Windows validation (plan §8,
/// §12 "Decodificación de manifiestos anteriores sin modelo de NIC").
struct HardwareCatalogTests {
    @Test("Legacy adapters without a model decode with VirtIO as effective hardware")
    func legacyManifestDefaultsToVirtIO() throws {
        let json = """
        {
          "id": "5F2B7C19-3D64-4A8E-9B02-7C41D0E5A6F3",
          "schemaVersion": 1,
          "revision": 1,
          "name": "Windows 11",
          "notes": "",
          "guest": {"kind": "windows", "label": "Windows 11 ARM64", "architecture": "arm64"},
          "cpuCount": 4,
          "memoryBytes": 8589934592,
          "boot": {"source": "disk"},
          "disks": [],
          "adapters": [{"id": "11111111-2222-3333-4444-555555555555", "mode": "nat"}],
          "shares": []
        }
        """
        let definition = try JSONDecoder().decode(VMDefinition.self, from: Data(json.utf8))
        #expect(definition.adapters.count == 1)
        #expect(definition.adapters[0].model == nil)
        #expect(definition.adapters[0].effectiveNICModel == .virtio)
        #expect(definition.adapters[0].effectiveNICModel.qemuDeviceName == "virtio-net-pci")
        #expect(definition.adapters[0].selectionPolicy == nil)
    }

    @Test("NIC models round-trip with policies and expose QEMU and PCI identities")
    func nicModelRoundTrip() throws {
        for model in NICModel.allCases {
            var definition = VMDefinition(
                name: "Windows",
                guest: GuestProfile(kind: .windows, label: "Windows 11 ARM64"),
                cpuCount: 4,
                memoryBytes: 8_589_934_592,
                adapters: [NetworkAdapter(mode: .nat, model: model, selectionPolicy: .manual)]
            )
            let decoded = try JSONDecoder().decode(VMDefinition.self, from: JSONEncoder().encode(definition))
            #expect(decoded.adapters[0].model == model)
            #expect(decoded.adapters[0].effectiveNICModel == model)
            #expect(decoded.adapters[0].selectionPolicy == .manual)
            #expect(!model.qemuDeviceName.isEmpty)
            #expect(model.expectedPCIID.contains(":"))
            definition.adapters[0].selectionPolicy = .automatic
            #expect(definition.adapters[0].selectionPolicy == .automatic)
        }
    }

    @Test("Windows validates unsupported attachment modes and warns on experimental NICs")
    func windowsValidation() {
        func definition(model: NICModel, mode: AttachmentMode = .nat) -> VMDefinition {
            VMDefinition(
                name: "Windows",
                guest: GuestProfile(kind: .windows, label: "Windows 11 ARM64"),
                cpuCount: 4,
                memoryBytes: 8_589_934_592,
                adapters: [NetworkAdapter(mode: mode, model: model)]
            )
        }
        let virtio = definition(model: .virtio)
        #expect(virtio.validationIssues().contains { $0.field == "adapters[0].model" && $0.severity == .warning })
        #expect(virtio.isValid)

        let emulated = definition(model: .e1000)
        #expect(emulated.validationIssues().contains { $0.message.contains("not been validated") })

        let bridged = definition(model: .virtio, mode: .bridged)
        #expect(bridged.validationIssues().contains { $0.field == "adapters[0].mode" && $0.severity == .error })

        var shares = virtio
        shares.shares = [DirectoryShare(name: "Data", path: "/tmp/data")]
        #expect(shares.validationIssues().contains { $0.field == "shares" && $0.severity == .error })
    }
}
