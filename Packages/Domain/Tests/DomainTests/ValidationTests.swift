import Foundation
import Testing
@testable import Domain

/// Field-specific validation fixtures (plan §3, VM-02).
struct ValidationTests {

    private func makeValidDefinition() -> VMDefinition {
        VMDefinition(
            name: "Test VM",
            guest: GuestProfile(kind: .linux, label: "Generic Linux (ARM64)"),
            cpuCount: 2,
            memoryBytes: 2_147_483_648
        )
    }

    @Test("A sensible definition has no issues")
    func validDefinitionHasNoIssues() {
        var definition = makeValidDefinition()
        definition.adapters = [NetworkAdapter(mode: .nat)]
        definition.disks = [DiskAttachment(diskID: UUID())]

        #expect(definition.validationIssues().isEmpty)
        #expect(definition.isValid)
    }

    @Test("Empty names and undersized resources are field-specific errors")
    func resourceAndNameIssues() {
        var definition = makeValidDefinition()
        definition.name = "   "
        definition.cpuCount = 0
        definition.memoryBytes = 1024

        let issues = definition.validationIssues()
        let fields = issues.map(\.field)
        #expect(fields.contains("name"))
        #expect(fields.contains("cpuCount"))
        #expect(fields.contains("memoryBytes"))
        #expect(issues.allSatisfy { $0.severity == .error })
        #expect(!definition.isValid)
    }

    @Test("A vmnet adapter without a network reference is rejected")
    func vmnetRequiresNetworkReference() {
        var definition = makeValidDefinition()
        definition.adapters = [NetworkAdapter(mode: .vmnet, networkID: nil)]

        let issues = definition.validationIssues()
        #expect(issues.map(\.field) == ["adapters[0].networkID"])
    }

    @Test("Duplicate disk attachments and bad MAC addresses are reported with indices")
    func duplicateDisksAndMacAddresses() {
        var definition = makeValidDefinition()
        let diskID = UUID()
        definition.disks = [
            DiskAttachment(diskID: diskID),
            DiskAttachment(diskID: diskID)
        ]
        definition.adapters = [NetworkAdapter(mode: .nat, macAddress: "not-a-mac")]

        let issues = definition.validationIssues()
        #expect(issues.map(\.field).contains("disks[1].diskID"))
        #expect(issues.map(\.field).contains("adapters[0].macAddress"))
    }
}
