import Foundation
import Testing
import Domain
import Persistence
@testable import Activity

/// Journal tests (plan §18 Phase 2: interrupted operation replay; §3 OP-01).
struct OperationJournalTests {
    private func makeJournal() throws -> (OperationJournal, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("thisvirt-journal-test-\(UUID().uuidString)")
        let catalog = try CatalogStore(directory: directory)
        return (OperationJournal(catalog: catalog), directory)
    }

    @Test("An operation round-trips with its outcome and error detail")
    func appendFinishAndQuery() throws {
        let (journal, directory) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: directory) }

        let vmID = UUID()
        let record = OperationRecord(vmID: vmID, kind: "disk.copy", progress: 0.25)
        try journal.append(record)
        try journal.updateProgress(id: record.id, progress: 0.75)
        try journal.finish(
            id: record.id,
            outcome: .failed,
            errorCategory: "insufficientSpace",
            errorDetail: "Need 12 GB free, found 3 GB."
        )

        let found = try journal.record(id: record.id)
        let loaded = try #require(found)
        #expect(loaded.id == record.id)
        #expect(loaded.vmID == vmID)
        #expect(loaded.kind == "disk.copy")
        #expect(loaded.status == .failed)
        #expect(loaded.progress == 0.75)
        #expect(loaded.errorCategory == "insufficientSpace")
        #expect(loaded.finishedAt != nil)

        let byVM = try journal.records(vmID: vmID)
        #expect(byVM.map(\.id) == [record.id])
        #expect(try journal.records(status: .succeeded).isEmpty)
    }

    @Test("Interrupted operations are discoverable for replay after a crash")
    func interruptedOperationsAreReplayed() throws {
        let (journal, directory) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: directory) }

        let crashedCopy = OperationRecord(kind: "disk.copy")
        let crashedExport = OperationRecord(vmID: UUID(), kind: "bundle.export")
        let completed = OperationRecord(kind: "vm.start")
        try journal.append(crashedCopy)
        try journal.append(crashedExport)
        try journal.append(completed)
        try journal.finish(id: completed.id, outcome: .succeeded)

        let interrupted = try journal.interruptedOperations()
        #expect(interrupted.map(\.id) == [crashedCopy.id, crashedExport.id])

        // Recovery closes the record explicitly; it never guesses an outcome.
        try journal.finish(id: crashedCopy.id, outcome: .cancelled, errorCategory: "hostRestart")
        #expect(try journal.interruptedOperations().map(\.id) == [crashedExport.id])
    }

    @Test("Unknown operations fail loudly instead of creating phantom rows")
    func unknownOperationFails() throws {
        let (journal, directory) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: directory) }

        let missing = UUID()
        #expect(throws: OperationJournalError.unknownOperation(missing)) {
            try journal.finish(id: missing, outcome: .succeeded)
        }
        #expect(throws: OperationJournalError.unknownOperation(missing)) {
            try journal.updateProgress(id: missing, progress: 0.5)
        }
        #expect(try journal.records().isEmpty)
    }
}
