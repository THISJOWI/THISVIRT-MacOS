import Testing
import Domain
@preconcurrency import Virtualization
@testable import AppleBackend

/// Verifies that concrete factories implement the registry contract and that
/// VZ attachments cross the Domain boundary opaquely (architecture plan §14).
struct BackendFactoryTests {
    private func definition(_ kind: GuestKind) -> VMDefinition {
        VMDefinition(
            name: "Factory Test",
            guest: GuestProfile(kind: kind, label: "Test"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024
        )
    }

    @Test("VZ factory reports its stable ID and guest-dependent capabilities")
    func vzFactoryContract() {
        let factory = VZBackendFactory()
        #expect(factory.id == .vz)

        let linux = factory.capabilities(for: definition(.linux))
        #expect(linux.contains { $0.id == "network.vmnet" && $0.level == .supported })
        let windows = factory.capabilities(for: definition(.windows))
        #expect(windows.contains { $0.id == "backend.engine" && $0.level == .unavailable })
    }

    @Test("Legacy QEMU factory reports its ID and experimental status")
    func legacyFactoryContract() {
        let factory = QemuLegacyBackendFactory()
        #expect(factory.id == .qemuLegacy)
        let reports = factory.capabilities(for: definition(.windows))
        #expect(reports.contains { $0.id == "guest.windows.arm64" && $0.level == .conditional })
    }

    @Test("VZ attachments survive type-erasure across the Domain boundary")
    func attachmentRoundTrip() {
        let id = UUID()
        let native = VZNATNetworkDeviceAttachment()
        let erased = NetworkAttachmentSet([id: native]).backendAttachments()
        #expect(erased.vzAttachment(for: id) === native)
        #expect(erased.isEmpty == false)
        #expect(erased.value(for: id, as: String.self) == nil)
    }
}
