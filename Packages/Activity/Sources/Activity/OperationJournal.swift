import Foundation
import Domain
import Persistence

/// Durable operation journal (plan §8 — Activity: "Durable operation summaries
/// and recovery records"; §16: "journal file operations before changing
/// catalog references").
///
/// Every user-visible operation gets a record before it mutates anything, and
/// a terminal outcome when it finishes. Operations still marked `running`
/// after a relaunch are interrupted operations: the Activity screen offers
/// resume-or-cleanup instead of silently pretending they completed (plan §3
/// OP-01, §16).
public enum OperationStatus: String, Codable, CaseIterable, Sendable {
    case running
    case succeeded
    case failed
    case cancelled
}

public struct OperationRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The VM this operation belongs to, when there is one.
    public var vmID: UUID?
    /// Stable operation kind, e.g. `disk.copy`, `vm.start`, `bundle.export`.
    public var kind: String
    public var status: OperationStatus
    public var startedAt: Date
    public var finishedAt: Date?
    /// 0…1 while running, `nil` when the operation has no measurable progress.
    public var progress: Double?
    /// Structured error category for filtering (plan §9: "a structured error
    /// category"), plus a user-readable detail.
    public var errorCategory: String?
    public var errorDetail: String?

    public init(
        id: UUID = UUID(),
        vmID: UUID? = nil,
        kind: String,
        status: OperationStatus = .running,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        progress: Double? = nil,
        errorCategory: String? = nil,
        errorDetail: String? = nil
    ) {
        self.id = id
        self.vmID = vmID
        self.kind = kind
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.progress = progress
        self.errorCategory = errorCategory
        self.errorDetail = errorDetail
    }
}

public enum OperationJournalError: Error, Equatable, Sendable {
    case unknownOperation(UUID)
}

/// Append/query interface over the `operations` table owned by the catalog
/// schema (plan §8: Activity depends on Persistence).
public final class OperationJournal: @unchecked Sendable {
    private let database: SQLDatabase

    public init(database: SQLDatabase) {
        self.database = database
    }

    /// Convenience: journal against a catalog store.
    public convenience init(catalog: CatalogStore) {
        self.init(database: catalog.database)
    }

    /// Records the start of an operation. Call this BEFORE mutating anything
    /// (plan §16: journal first, then act).
    public func append(_ record: OperationRecord) throws {
        try database.execute(
            """
            INSERT INTO operations (id, vm_id, kind, status, started_at, finished_at,
                                    progress, error_category, error_detail)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                .text(record.id.uuidString),
                record.vmID.map { .text($0.uuidString) } ?? .null,
                .text(record.kind),
                .text(record.status.rawValue),
                .real(record.startedAt.timeIntervalSince1970),
                record.finishedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                record.progress.map(SQLValue.real) ?? .null,
                record.errorCategory.map(SQLValue.text) ?? .null,
                record.errorDetail.map(SQLValue.text) ?? .null
            ]
        )
    }

    /// Closes an operation with its outcome (plan §4: "Record operation IDs
    /// and outcomes").
    public func finish(
        id: UUID,
        outcome: OperationOutcome,
        errorCategory: String? = nil,
        errorDetail: String? = nil,
        at date: Date = Date()
    ) throws {
        let status: OperationStatus
        switch outcome {
        case .succeeded: status = .succeeded
        case .failed: status = .failed
        case .cancelled: status = .cancelled
        }
        let changes = try database.execute(
            """
            UPDATE operations
            SET status = ?, finished_at = ?, error_category = ?, error_detail = ?
            WHERE id = ? AND status = 'running'
            """,
            arguments: [
                .text(status.rawValue),
                .real(date.timeIntervalSince1970),
                errorCategory.map(SQLValue.text) ?? .null,
                errorDetail.map(SQLValue.text) ?? .null,
                .text(id.uuidString)
            ]
        )
        _ = changes
        if try record(id: id) == nil {
            throw OperationJournalError.unknownOperation(id)
        }    }

    /// Updates progress for a running operation.
    public func updateProgress(id: UUID, progress: Double) throws {
        let clamped = min(max(progress, 0), 1)
        try database.execute(
            "UPDATE operations SET progress = ? WHERE id = ? AND status = 'running'",
            arguments: [.real(clamped), .text(id.uuidString)]
        )
        if try record(id: id) == nil {
            throw OperationJournalError.unknownOperation(id)
        }
    }

    public func record(id: UUID) throws -> OperationRecord? {
        try database.query("SELECT * FROM operations WHERE id = ?", arguments: [.text(id.uuidString)])
            .first
            .map(Self.record(from:))
    }

    /// Activity screen query (plan §15 — filter by VM, operation and outcome).
    public func records(
        vmID: UUID? = nil,
        status: OperationStatus? = nil,
        limit: Int = 100
    ) throws -> [OperationRecord] {
        var conditions: [String] = []
        var arguments: [SQLValue] = []
        if let vmID {
            conditions.append("vm_id = ?")
            arguments.append(.text(vmID.uuidString))
        }
        if let status {
            conditions.append("status = ?")
            arguments.append(.text(status.rawValue))
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE \(conditions.joined(separator: " AND "))"
        arguments.append(.integer(Int64(limit)))
        return try database.query(
            """
            SELECT * FROM operations
            \(whereClause)
            ORDER BY started_at DESC
            LIMIT ?
            """,
            arguments: arguments
        ).map(Self.record(from:))
    }

    /// Operations that never reached a terminal state — the replay set for
    /// crash recovery (plan §18 Phase 2 tests: "interrupted operation replay").
    public func interruptedOperations() throws -> [OperationRecord] {
        try database.query(
            "SELECT * FROM operations WHERE status = 'running' ORDER BY started_at"
        ).map(Self.record(from:))
    }

    private static func record(from row: SQLRow) -> OperationRecord {
        OperationRecord(
            id: UUID(uuidString: row["id"]?.string ?? "") ?? UUID(),
            vmID: row["vm_id"]?.string.flatMap(UUID.init(uuidString:)),
            kind: row["kind"]?.string ?? "",
            status: OperationStatus(rawValue: row["status"]?.string ?? "") ?? .running,
            startedAt: Date(timeIntervalSince1970: row["started_at"]?.double ?? 0),
            finishedAt: row["finished_at"]?.double.map(Date.init(timeIntervalSince1970:)),
            progress: row["progress"]?.double,
            errorCategory: row["error_category"]?.string,
            errorDetail: row["error_detail"]?.string
        )
    }
}
