import Foundation
import Testing
import Domain
import Persistence
@testable import Installation

/// Minimal ISO 9660 writer used to verify content-based driver recognition
/// without depending on the file name (plan §6.A).
private func makeISO9660(volumeID: String, paths: [String]) -> Data {
    let sectorSize = 2048
    final class Node {
        var children: [String: Node] = [:]
        var isFile: Bool = false
        init(isFile: Bool = false) { self.isFile = isFile }
    }
    let root = Node()
    for path in paths {
        let parts = path.split(separator: "/").map(String.init)
        var cursor = root
        for (index, part) in parts.enumerated() {
            if index == parts.count - 1 {
                cursor.children[part] = Node(isFile: true)
            } else {
                cursor.children[part] = cursor.children[part] ?? Node()
                cursor = cursor.children[part]!
            }
        }
    }
    var sectors: [Data] = Array(repeating: Data(repeating: 0, count: sectorSize), count: 16)
    // Sector 16 is the primary volume descriptor; sector 17 is the root dir.
    var pvd = Data(repeating: 0, count: sectorSize)
    pvd[0] = 1
    for (offset, char) in "CD001".utf8.enumerated() { pvd[1 + offset] = char }
    let volume = Array(volumeID.uppercased().utf8.prefix(32))
    for (offset, byte) in volume.enumerated() { pvd[40 + offset] = byte }
    pvd[156] = 34
    writeLE(UInt32(17), into: &pvd, at: 158)
    writeLE(UInt32(sectorSize), into: &pvd, at: 166)
    pvd[181] = 2
    pvd[185] = 1
    pvd[189] = 1
    sectors.append(pvd)

    func directoryRecord(name: String, extent: UInt32, length: UInt32, isDirectory: Bool) -> Data {
        let nameBytes = Array(name.uppercased().utf8)
        let recordLength = 33 + nameBytes.count + (nameBytes.count.isMultiple(of: 2) ? 1 : 0)
        var entry = Data(repeating: 0, count: recordLength)
        entry[0] = UInt8(recordLength)
        writeLE(extent, into: &entry, at: 2)
        writeLE(length, into: &entry, at: 10)
        entry[25] = isDirectory ? 2 : 0
        entry[32] = UInt8(nameBytes.count)
        for (offset, byte) in nameBytes.enumerated() { entry[33 + offset] = byte }
        return entry
    }

    func writeDirectory(_ node: Node, at sector: Int) {
        var data = directoryRecord(name: ".", extent: UInt32(sector), length: UInt32(sectorSize), isDirectory: true)
        data.append(directoryRecord(name: "..", extent: 17, length: UInt32(sectorSize), isDirectory: true))
        for key in node.children.keys.sorted() {
            let child = node.children[key]!
            if child.isFile {
                data.append(directoryRecord(name: key, extent: 0, length: 1, isDirectory: false))
            } else {
                let index = sectors.count
                sectors.append(Data(repeating: 0, count: sectorSize))
                data.append(directoryRecord(name: key, extent: UInt32(index), length: UInt32(sectorSize), isDirectory: true))
                writeDirectory(child, at: index)
            }
        }
        sectors[sector] = data
    }

    sectors.append(Data(repeating: 0, count: sectorSize))
    writeDirectory(root, at: 17)
    return Data(sectors.joined())
}

private func writeLE(_ value: UInt32, into data: inout Data, at offset: Int) {
    for index in 0..<4 {
        data[offset + index] = UInt8((value >> (8 * index)) & 0xFF)
    }
}

struct DriverISOCatalogTests {
    private struct Context {
        let root: URL
        let catalog: CatalogStore
        let isoCatalog: ISOCatalog
        var driverCatalog: DriverISOManager

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("thisvirt-driver-iso-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
            isoCatalog = ISOCatalog(store: catalog, libraryRoot: root)
            driverCatalog = DriverISOManager(
                storeURL: root.appendingPathComponent("DriverISOs/driver-catalog.json"),
                isoCatalog: isoCatalog
            )
        }

        func virtioISO(name: String, volumeID: String = "VIRTIO-WIN 0.1.240") throws -> URL {
            let url = root.appendingPathComponent(name)
            let data = makeISO9660(volumeID: volumeID, paths: [
                "NetKVM/arm64/w11/netkvm.inf",
                "NetKVM/amd64/w11/netkvm.inf",
                "viostor/arm64/w11/viostor.inf",
                "virtio-win-guest-tools.exe"
            ])
            try data.write(to: url)
            return url
        }

        mutating func expectReferences(_ ids: Set<UUID>) {
            // Re-create with a live reference predicate for removal tests.
            driverCatalog = DriverISOManager(
                storeURL: root.appendingPathComponent("DriverISOs/driver-catalog.json"),
                isoCatalog: isoCatalog,
                isReferenced: { ids.contains($0) }
            )
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("Recognises VirtIO driver families, ARM64 binaries and version from ISO contents")
    func inspectsISOContents() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-inspector-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("unrelated-name.iso")
        try makeISO9660(volumeID: "VIRTIO-WIN 0.1.240", paths: [
            "NetKVM/arm64/w11/netkvm.inf",
            "NetKVM/amd64/w10/netkvm.inf",
            "viostor/arm64/w11/viostor.inf",
            "virtio-win-guest-tools.exe"
        ]).write(to: url)

        let info = VirtIOISOInspector.inspect(at: url)

        #expect(info.isDriverMedia)
        #expect(info.detectedFamilies.contains(.netKVM))
        #expect(info.detectedFamilies.contains(.viostor))
        #expect(info.detectedFamilies.contains(.guestTools))
        #expect(info.detectedArchitectures.contains(.arm64))
        #expect(info.detectedArchitectures.contains(.amd64))
        #expect(info.detectedWindowsVersions.contains("w11"))
        #expect(info.version == "0.1.240")
        #expect(info.channel == .stable)
        #expect(info.hasGuestToolsInstaller)
    }

    @Test("Non-driver ISOs are rejected and plain files do not crash the inspector")
    func rejectsNonDriverMedia() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-inspector-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let linux = dir.appendingPathComponent("ubuntu.iso")
        try makeISO9660(volumeID: "UBUNTU 24.04", paths: ["EFI/BOOT/BOOTAA64.EFI"]).write(to: linux)
        #expect(!VirtIOISOInspector.inspect(at: linux).isDriverMedia)

        let bogus = dir.appendingPathComponent("broken.iso")
        try Data("not an iso".utf8).write(to: bogus)
        #expect(!VirtIOISOInspector.inspect(at: bogus).isDriverMedia)
    }

    @Test("Registering a driver ISO shares its ID with the generic ISO catalog")
    func registersAndSyncsDriverISO() throws {
        let context = try Context()
        defer { context.cleanup() }
        let url = try context.virtioISO(name:"random-file-name.iso")

        let record = try context.driverCatalog.register(at: url)
        #expect(record.families.contains(.netKVM))
        #expect(record.architectures.contains(.arm64))
        #expect(try context.isoCatalog.iso(id: record.id)?.path == url.path)
        #expect(try context.driverCatalog.records().count == 1)

        // Sync discovers already-cataloged media by content after a relaunch.
        let fresh = DriverISOManager(
            storeURL: context.root.appendingPathComponent("DriverISOs/driver-catalog.json"),
            isoCatalog: context.isoCatalog
        )
        #expect(try fresh.syncWithISOCatalog().count == 1)
        #expect(try fresh.records().first?.id == record.id)
    }

    @Test("Removing a driver medium respects references from other VMs")
    func refusesRemovalWhenReferenced() throws {
        var context = try Context()
        defer { context.cleanup() }
        let url = try context.virtioISO(name:"virtio-win-0.1.240.iso")
        let record = try context.driverCatalog.register(at: url)

        context.expectReferences([record.id])
        #expect(throws: DriverISOManager.Error.self) {
            try context.driverCatalog.unregister(id: record.id)
        }
        #expect(try context.isoCatalog.iso(id: record.id) != nil)

        context.expectReferences([])
        try context.driverCatalog.unregister(id: record.id)
        #expect(try context.driverCatalog.records().isEmpty)
        #expect(try context.isoCatalog.iso(id: record.id) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}

struct VirtIODriverManagerTests {
    private func windowsDefinition(model: NICModel = .virtio, controller: StorageController = .nvme) -> VMDefinition {
        VMDefinition(
            name: "Windows",
            guest: GuestProfile(kind: .windows, label: "Windows 11 ARM64 (Experimental)"),
            cpuCount: 4,
            memoryBytes: 8 * 1024 * 1024 * 1024,
            disks: [DiskAttachment(diskID: UUID(), controller: controller)],
            adapters: [NetworkAdapter(mode: .nat, model: model, selectionPolicy: .manual)]
        )
    }

    @Test("Selects ARM64 media only and reports missing families honestly")
    func selectsARM64Media() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-driver-selection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
        let isoCatalog = ISOCatalog(store: catalog, libraryRoot: root)
        let driverCatalog = DriverISOManager(
            storeURL: root.appendingPathComponent("DriverISOs/driver-catalog.json"),
            isoCatalog: isoCatalog
        )
        let x64URL = root.appendingPathComponent("x64-only.iso")
        try makeISO9660(volumeID: "VIRTIO-WIN 0.1.239", paths: [
            "NetKVM/amd64/w11/netkvm.inf"
        ]).write(to: x64URL)
        try driverCatalog.register(at: x64URL)

        let drivers = VirtIODriverManager(catalog: driverCatalog)
        let x64Only = drivers.readiness(for: windowsDefinition())
        #expect(x64Only.missingFamilies == [.netKVM])
        #expect(x64Only.preferredISOID == nil)

        let arm64URL = root.appendingPathComponent("virtio-win-0.1.240.iso")
        try makeISO9660(volumeID: "VIRTIO-WIN 0.1.240", paths: [
            "NetKVM/arm64/w11/netkvm.inf",
            "viostor/arm64/w11/viostor.inf"
        ]).write(to: arm64URL)
        let arm64 = try driverCatalog.register(at: arm64URL)

        let ready = drivers.readiness(for: windowsDefinition())
        #expect(ready.isReady)
        #expect(ready.preferredISOID == arm64.id)
        #expect(ready.matchedRecords[.netKVM]?.id == arm64.id)

        let emulated = drivers.readiness(for: windowsDefinition(model: .e1000))
        #expect(emulated.requiredFamilies.isEmpty)
        #expect(emulated.preferredISOID == nil)
    }

    @Test("Assistant reports pending verification until a guest report or confirmation exists")
    func assistantPhases() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-assistant-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
        let isoCatalog = ISOCatalog(store: catalog, libraryRoot: root)
        let driverCatalog = DriverISOManager(
            storeURL: root.appendingPathComponent("DriverISOs/driver-catalog.json"),
            isoCatalog: isoCatalog
        )
        let url = root.appendingPathComponent("virtio-win-0.1.240.iso")
        try makeISO9660(volumeID: "VIRTIO-WIN 0.1.240", paths: [
            "NetKVM/arm64/w11/netkvm.inf"
        ]).write(to: url)
        let media = try driverCatalog.register(at: url)
        let drivers = VirtIODriverManager(catalog: driverCatalog)
        let assistant = WindowsInstallationAssistant(drivers: drivers)

        var definition = windowsDefinition()
        definition.additionalISOs = [media.id]
        let duringSetup = assistant.plan(for: definition, installingFromISO: true)
        #expect(duringSetup.phase == .requiresGuestAction)
        #expect(duringSetup.guestToolsStatus == .pendingVerification)
        #expect(duringSetup.guestToolsStatus.displayText == "Estado pendiente de comprobar")
        #expect(duringSetup.steps.contains { $0.id == "setup.netkvm" })

        let confirmed = assistant.plan(for: definition, userConfirmed: true)
        #expect(confirmed.phase == .completed)
        #expect(confirmed.guestToolsStatus == .observed(version: nil))

        let observed = assistant.plan(
            for: definition,
            report: GuestDriverReport(guestToolsVersion: "0.1.240")
        )
        #expect(observed.guestToolsStatus == .observed(version: "0.1.240"))

        let changed = assistant.plan(for: definition, hardwareChanged: true)
        #expect(changed.guestToolsStatus == .unknown)
        #expect(changed.warnings.contains { $0.contains("hardware cambió") })

        let withoutMedia = assistant.plan(for: definition)
        #expect(withoutMedia.phase == .driversAvailable)
        #expect(WindowsInstallationAssistant(drivers: drivers)
            .plan(for: windowsDefinition(model: .e1000))
            .expectedDevices.contains { $0.expectedPCIID == NICModel.e1000.expectedPCIID })
    }
}
