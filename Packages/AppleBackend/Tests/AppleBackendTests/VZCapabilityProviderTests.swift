import Testing
import Domain
@testable import AppleBackend

struct VZCapabilityProviderTests {
    @Test("Capability reports label supported, conditional and gated features")
    func reportsCoverCreationGates() {
        let reports = VZCapabilityProvider().reports(entitled: true)
        let byID = Dictionary(uniqueKeysWithValues: reports.map { ($0.id, $0) })

        #expect(byID["backend.virtualizationEntitlement"]?.level == .supported)
        #expect(byID["guest.linux.efiISO"]?.level == .supported)
        #expect(byID["guest.macos.restoreImage"]?.level == .conditional)
        #expect(byID["guest.windows.arm64"]?.level == .unavailable)
        #expect(byID["network.nat"]?.level == .supported)
        #expect(byID["network.bridged"]?.level == .conditional)
        #expect(byID["network.vmnet"]?.level == .supported)
        #expect(byID["network.vmnet"]?.hostRequirement == "macOS 26.0")
        #expect(reports.allSatisfy {
            $0.level == .supported || $0.reason != nil
        })
    }

    @Test("Missing entitlement is reported as unavailable")
    func reportsMissingEntitlement() {
        let report = VZCapabilityProvider().reports(entitled: false)
            .first { $0.id == "backend.virtualizationEntitlement" }
        #expect(report?.level == .unavailable)
        #expect(report?.reason?.contains("com.apple.security.virtualization") == true)
    }
}
