import Foundation
import Testing
import Domain
@testable import Devices

/// Device change plan tests (plan §12 runtime change contract; §18 Phase 8).
struct DevicePlannerTests {
    private let planner = DevicePlanner()

    private let shareID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func definition(
        cpu: Int = 2,
        memoryGB: UInt64 = 4,
        shares: [DirectoryShare]? = nil
    ) -> VMDefinition {
        VMDefinition(
            name: "Test",
            guest: GuestProfile(kind: .linux, label: "Linux"),
            cpuCount: cpu,
            memoryBytes: memoryGB * 1024 * 1024 * 1024,
            boot: BootSpec(source: .disk),
            shares: shares ?? [DirectoryShare(id: shareID, name: "Data", path: "/tmp/data")]
        )
    }

    @Test("No changes produces an empty preview")
    func noChanges() {
        let vm = definition()
        #expect(planner.plan(desired: vm, current: vm).isEmpty)
    }

    @Test("Primary share path update is classified as a live update")
    func liveShareUpdate() {
        let current = definition()
        let desired = definition(shares: [DirectoryShare(id: shareID, name: "Data", path: "/tmp/new-data")])
        let changes = planner.plan(desired: desired, current: current)

        #expect(changes.count == 1)
        #expect(changes[0].category == .directoryShare)
        #expect(changes[0].decision == .liveUpdate)
        #expect(changes[0].guestAction != nil)
    }

    @Test("Multiple shares and CPU/memory changes require restart")
    func restartRequired() {
        let current = definition()
        let desired = definition(
            cpu: 4,
            memoryGB: 8,
            shares: [
                DirectoryShare(id: shareID, name: "Data", path: "/tmp/data"),
                DirectoryShare(name: "Extra", path: "/tmp/extra")
            ]
        )
        let changes = planner.plan(desired: desired, current: current)
        #expect(changes.contains { $0.category == .compute && $0.decision == .restartRequired })
        #expect(changes.contains { $0.category == .directoryShare && $0.decision == .restartRequired })
    }

    @Test("Existing network links can change live; topology and MAC changes require restart")
    func networkChanges() {
        var current = definition()
        current.adapters = [NetworkAdapter(mode: .nat)]
        var desired = current
        desired.adapters[0].mode = .none
        #expect(planner.plan(desired: desired, current: current).contains { $0.category == .network && $0.decision == .liveUpdate })
        desired.adapters[0].macAddress = "02:00:00:00:00:01"
        #expect(planner.plan(desired: desired, current: current).contains { $0.category == .network && $0.decision == .restartRequired })
        desired = current
        desired.adapters.append(NetworkAdapter())
        #expect(planner.plan(desired: desired, current: current).contains { $0.category == .network && $0.decision == .restartRequired })
    }

    @Test("Changing a NIC model requires a restart with a guest networking note")
    func nicModelChangeRequiresRestart() {
        var current = definition()
        current.adapters = [NetworkAdapter(mode: .nat, model: .virtio, selectionPolicy: .manual)]
        var desired = current
        desired.adapters[0].model = .e1000
        let changes = planner.plan(desired: desired, current: current)
        #expect(changes.count == 1)
        #expect(changes[0].category == .network)
        #expect(changes[0].decision == .restartRequired)
        #expect(changes[0].guestAction?.contains("Reconfigure networking") == true)

        // Link-only changes on identical NIC hardware remain live.
        desired = current
        desired.adapters[0].mode = .none
        #expect(planner.plan(desired: desired, current: current)[0].decision == .liveUpdate)
    }

    @Test("Clipboard sharing preference changes require a restart")
    func clipboardSharingChange() {
        let current = definition()
        var desired = current
        desired.sharesClipboard = true

        let enabled = planner.plan(desired: desired, current: current)
        #expect(enabled.count == 1)
        #expect(enabled[0].category == .clipboard)
        #expect(enabled[0].decision == .restartRequired)
        #expect(enabled[0].guestAction?.contains("spice-vdagent") == true)

        let disabled = planner.plan(desired: current, current: desired)
        #expect(disabled.count == 1)
        #expect(disabled[0].category == .clipboard)
        #expect(disabled[0].decision == .restartRequired)
        #expect(disabled[0].guestAction == nil)
    }

    @Test("Disabled capabilities surface unavailable decisions")
    func unavailableCapability() {
        let caps = DeviceCapabilities(liveDirectoryShareUpdate: false, usbMassStorage: false)
        let current = definition()
        let desired = definition(shares: [DirectoryShare(id: shareID, name: "Data", path: "/tmp/other")])
        let changes = planner.plan(desired: desired, current: current, capabilities: caps)
        #expect(changes.allSatisfy { $0.decision == .unavailable || $0.decision == .restartRequired })
        #expect(changes.contains { $0.category == .usbMassStorage && $0.decision == .unavailable })
    }
}
