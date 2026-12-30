import Foundation
import Domain

/// Deterministic QEMU argument plan for a Windows ARM64 guest (plan §10 Fase 1,
/// "La UI refleja el hardware que se ejecuta"; Fase 2, "Traducción determinista
/// de modelos a argumentos QEMU").
///
/// Kept separate from `Process` management so argument translation can be
/// tested without launching QEMU. `adapterDevices` maps adapter UUIDs to the
/// QMP `-device` IDs used by `set_link`.
public struct QEMUArgumentPlan: Sendable, Equatable {
    public var arguments: [String]
    public var adapterDevices: [UUID: String]

    public init(arguments: [String], adapterDevices: [UUID: String]) {
        self.arguments = arguments
        self.adapterDevices = adapterDevices
    }
}

public enum WindowsQEMUArguments {
    public static func build(
        definition: VMDefinition,
        artifacts: ResolvedArtifacts,
        efiCodeURL: URL,
        efiVarsURL: URL,
        bundleRoot: URL
    ) throws -> QEMUArgumentPlan {
        guard definition.shares.isEmpty,
              definition.adapters.allSatisfy({ $0.mode == .nat || $0.mode == .none }),
              definition.adapters.allSatisfy({ $0.networkID == nil })
        else {
            throw QEMUError("Windows QEMU requires a VM bundle with NAT or disconnected networking and no shared folders.")
        }
        func path(_ url: URL) -> String { url.path.replacingOccurrences(of: ",", with: ",,") }

        var args = [
            "-machine", "virt,accel=hvf", "-cpu", "host", "-smp", String(definition.cpuCount),
            "-m", String(definition.memoryBytes / 1048576),
            "-drive", "if=pflash,format=raw,readonly=on,file=\(path(efiCodeURL))",
            "-drive", "if=pflash,format=raw,file=\(path(efiVarsURL))",
            "-device", "ramfb", "-device", "qemu-xhci", "-device", "usb-kbd",
            "-device", "usb-tablet",
            "-display", "none", "-qmp", "stdio",
            "-serial", "none", "-net", "none"
        ]
        if case .iso = definition.boot.source {
            guard let iso = artifacts.bootISOURL else { throw QEMUError("Installation ISO is missing.") }
            args += ["-drive", "if=none,id=install,format=raw,media=cdrom,readonly=on,file=\(path(iso))",
                     "-device", "usb-storage,drive=install,bootindex=1"]
        }
        for (i, iso) in artifacts.additionalISOURLs.enumerated() {
            args += ["-drive", "if=none,id=extraISO\(i),format=raw,media=cdrom,readonly=on,file=\(path(iso))",
                     "-device", "usb-storage,drive=extraISO\(i)"]
        }
        for (i, disk) in definition.disks.enumerated() {
            guard let url = artifacts.diskURLs[disk.diskID] else { throw QEMUError("Disk image is missing.") }
            let drive = "if=none,id=d\(i),format=raw,file=\(path(url))" + (disk.readOnly ? ",readonly=on" : "")
            let device: String
            switch disk.controller {
            case .nvme:
                device = "nvme,drive=d\(i),serial=THISVIRT\(i)"
            case .virtioBlock:
                device = "virtio-blk-pci,drive=d\(i),serial=THISVIRT\(i)"
            }
            args += ["-drive", drive, "-device", "\(device),bootindex=\(i + 2)"]
        }
        var adapterDevices: [UUID: String] = [:]
        for (i, adapter) in definition.adapters.enumerated() {
            let deviceID = "nic\(i)"
            adapterDevices[adapter.id] = deviceID
            let model = adapter.effectiveNICModel
            args += ["-netdev", "user,id=n\(i)",
                     "-device", "\(model.qemuDeviceName),id=\(deviceID),netdev=n\(i)" +
                        (adapter.macAddress.map { ",mac=\($0)" } ?? "")]
        }
        return QEMUArgumentPlan(arguments: args, adapterDevices: adapterDevices)
    }
}
