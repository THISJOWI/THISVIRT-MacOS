import Foundation
import Testing
import Domain
import Persistence
import Activity
import AppleBackend
@testable import Application

private final class FakeDeviceRuntime: DeviceRuntime, @unchecked Sendable {
    var shares: [DirectoryShare] = []
    var attached: [UUID] = []
    var failLiveUpdate = false
    var failDetach = false
    var liveUpdateCalls = 0

    func updateDirectoryShares(_ shares: [DirectoryShare]) async throws {
        liveUpdateCalls += 1
        if failLiveUpdate {
            throw NSError(domain: "FakeDevice", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "guest refused share update"
            ])
        }
        self.shares = shares
    }

    func attachUSBMassStorage(diskURL: URL, readOnly: Bool) async throws -> UUID {
        let id = UUID()
        attached.append(id)
        return id
    }

    func detachUSBMassStorage(uuid: UUID) async throws {
        if failDetach {
            throw DeviceBackendError.usbDeviceNotFound(uuid)
        }
        attached.removeAll { $0 == uuid }
    }

    func attachedUSBDevices() async -> [UUID] { attached }
}

/// Device change application tests (plan §12 runtime change contract; §18
/// Phase 8: "Supported operations and failure cases verified").
struct DeviceChangeCoordinatorTests {
    private func makeContext() throws -> (URL, CatalogStore, DeviceChangeCoordinator, VMDefinition) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-device-test-\(UUID().uuidString)")
        let catalog = try CatalogStore(directory: root.appendingPathComponent("Catalog"))
        let bundle = root.appendingPathComponent("Test.thisvirt")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let definition = VMDefinition(
            name: "Test",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            boot: BootSpec(source: .disk),
            shares: [DirectoryShare(name: "Data", path: "/tmp/old")]
        )
        try VMRepository().save(definition, bundleRoot: bundle)
        try catalog.upsert(CatalogVMRecord(definition: definition, bundlePath: "Test.thisvirt"))
        return (root, catalog, DeviceChangeCoordinator(catalog: catalog), definition)
    }

    @Test("Live share update commits manifest only after backend succeeds")
    func liveShareUpdateSuccess() async throws {
        let (root, _, coordinator, current) = try makeContext()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = FakeDeviceRuntime()
        var desired = current
        desired.shares = [DirectoryShare(id: current.shares[0].id, name: "Data", path: "/tmp/new")]
        let bundle = root.appendingPathComponent("Test.thisvirt")

        let committed = try await coordinator.applyLiveShareUpdate(
            desired: desired,
            bundleRoot: bundle,
            runtime: runtime
        )
        #expect(committed.revision == current.revision + 1)
        #expect(runtime.shares == desired.shares)
        #expect(try VMRepository().load(bundleRoot: bundle) == committed)
        #expect(try coordinator.journal.records().first?.kind == "devices.liveShareUpdate")
    }

    @Test("Failed live update retains previous manifest and journals the error")
    func liveShareUpdateFailure() async throws {
        let (root, _, coordinator, current) = try makeContext()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = FakeDeviceRuntime()
        runtime.failLiveUpdate = true
        var desired = current
        desired.shares = [DirectoryShare(id: current.shares[0].id, name: "Data", path: "/tmp/new")]
        let bundle = root.appendingPathComponent("Test.thisvirt")

        do {
            _ = try await coordinator.applyLiveShareUpdate(desired: desired, bundleRoot: bundle, runtime: runtime)
            Issue.record("Expected live update failure")
        } catch {
            // expected
        }
        #expect(try VMRepository().load(bundleRoot: bundle) == current)
        let record = try #require(try coordinator.journal.records().first)
        #expect(record.status == .failed)
        #expect(record.errorCategory == "liveDeviceUpdateFailed")
    }

    @Test("Deferred changes bump revision and are recorded for next boot")
    func deferredStaging() throws {
        let (root, _, coordinator, current) = try makeContext()
        defer { try? FileManager.default.removeItem(at: root) }
        var desired = current
        desired.cpuCount = 4
        let bundle = root.appendingPathComponent("Test.thisvirt")

        let staged = try coordinator.stageForNextBoot(desired, bundleRoot: bundle)
        #expect(staged.cpuCount == 4)
        #expect(staged.revision == current.revision + 1)
        #expect(try coordinator.journal.records().first?.kind == "devices.deferred")
    }

    @Test("USB detach failure keeps the device attached and explains the error")
    func usbFailureRetainsDevice() async throws {
        let (root, _, coordinator, current) = try makeContext()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = FakeDeviceRuntime()
        let uuid = try await coordinator.attachUSBMassStorage(
            vmID: current.id,
            diskURL: root.appendingPathComponent("usb.raw"),
            readOnly: true,
            runtime: runtime
        )
        runtime.failDetach = true
        do {
            try await coordinator.detachUSBMassStorage(vmID: current.id, uuid: uuid, runtime: runtime)
            Issue.record("Expected detach failure")
        } catch {
            // expected
        }
        #expect(await runtime.attachedUSBDevices() == [uuid])
        let records = try coordinator.journal.records()
        #expect(records.first?.kind == "devices.usbDetach")
        #expect(records.first?.errorCategory == "usbDetachFailed")
    }
}
