import Foundation
import SQLite3

/// Thin, dependency-free SQLite wrapper (plan §7: SQLite for the searchable
/// catalog; plan §4: atomicity and serialization).
///
/// The database is opened in serialized mode and every public method also
/// takes an internal lock, so repositories and journals stay safe across the
/// per-VM operation queues introduced in Phase 4.
public enum SQLError: Error, CustomStringConvertible, Sendable {
    case open(path: String, message: String)
    case prepare(sql: String, message: String)
    case step(sql: String, code: Int32, message: String)
    case bind(index: Int32, message: String)
    case script(message: String)

    public var description: String {
        switch self {
        case .open(let path, let message):
            "Unable to open database at \(path): \(message)"
        case .prepare(let sql, let message):
            "Unable to prepare statement '\(sql)': \(message)"
        case .step(let sql, let code, let message):
            "Statement '\(sql)' failed (\(code)): \(message)"
        case .bind(let index, let message):
            "Unable to bind argument \(index): \(message)"
        case .script(let message):
            "Database script failed: \(message)"
        }
    }
}

/// A single SQL value exchanged with the database.
public enum SQLValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public var integer: Int64? {
        if case .integer(let value) = self { value } else { nil }
    }

    public var double: Double? {
        switch self {
        case .real(let value): value
        case .integer(let value): Double(value)
        default: nil
        }
    }

    public var string: String? {
        if case .text(let value) = self { value } else { nil }
    }

    public var data: Data? {
        if case .blob(let value) = self { value } else { nil }
    }
}

/// A row keyed by column name.
public typealias SQLRow = [String: SQLValue]

public final class SQLDatabase: @unchecked Sendable {
    private let handle: OpaquePointer
    // Transactions call public query/execute methods while holding the lock.
    private let lock = NSRecursiveLock()

    // SQLITE_TRANSIENT tells SQLite to copy the bytes we hand it.
    private static let transient = unsafeBitCast(
        OpaquePointer(bitPattern: -1),
        to: sqlite3_destructor_type.self
    )

    public init(path: String) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(result)"
            throw SQLError.open(path: path, message: message)
        }
        self.handle = database
        // Durability default for a catalog that must survive power loss (plan §4).
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Executes a statement with bound arguments and discards any rows.
    public func execute(_ sql: String, arguments: [SQLValue] = []) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked(sql, arguments: arguments)
    }

    /// Runs `work` inside a single SQLite transaction with the internal lock
    /// held for the whole block, so multiple catalog rows commit atomically.
    /// If `work` throws, the transaction is rolled back and the error
    /// rethrown (finding F06: filesystem actions, catalog writes and journal
    /// transitions must not have separate commit points).
    public func transaction<T>(_ work: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("BEGIN")
        do {
            let result = try work()
            try executeUnlocked("COMMIT")
            return result
        } catch {
            try? executeUnlocked("ROLLBACK")
            throw error
        }
    }

    /// Statement execution assumed to be called with the lock already held.
    private func executeUnlocked(_ sql: String, arguments: [SQLValue] = []) throws {
        let statement = try prepare(sql, arguments: arguments)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw SQLError.step(sql: sql, code: result, message: currentMessage())
        }
    }

    /// Executes a multi-statement script (schema migrations).
    public func executeScript(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "error \(result)"
            sqlite3_free(errorMessage)
            throw SQLError.script(message: message)
        }
    }

    /// Runs a query and returns all rows.
    public func query(_ sql: String, arguments: [SQLValue] = []) throws -> [SQLRow] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare(sql, arguments: arguments)
        defer { sqlite3_finalize(statement) }

        var rows: [SQLRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                rows.append(readRow(statement))
            } else if result == SQLITE_DONE {
                return rows
            } else {
                throw SQLError.step(sql: sql, code: result, message: currentMessage())
            }
        }
    }

    /// Convenience: first column of the first row, if any.
    public func firstValue(_ sql: String, arguments: [SQLValue] = []) throws -> SQLValue? {
        try query(sql, arguments: arguments).first?.values.first
    }

    // MARK: - Internals (called with the lock held)

    private func prepare(_ sql: String, arguments: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            throw SQLError.prepare(sql: sql, message: currentMessage())
        }
        for (offset, value) in arguments.enumerated() {
            let index = Int32(offset + 1)
            let bindResult: Int32
            switch value {
            case .null:
                bindResult = sqlite3_bind_null(statement, index)
            case .integer(let number):
                bindResult = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                bindResult = sqlite3_bind_double(statement, index, number)
            case .text(let text):
                bindResult = sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .blob(let data):
                bindResult = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
                }
            }
            guard bindResult == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw SQLError.bind(index: index, message: currentMessage())
            }
        }
        return statement
    }

    private func readRow(_ statement: OpaquePointer) -> SQLRow {
        var row: SQLRow = [:]
        let columnCount = sqlite3_column_count(statement)
        for index in 0..<columnCount {
            let name = String(cString: sqlite3_column_name(statement, index))
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER:
                row[name] = .integer(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                row[name] = .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                if let text = sqlite3_column_text(statement, index) {
                    row[name] = .text(String(cString: text))
                } else {
                    row[name] = .null
                }
            case SQLITE_BLOB:
                if let bytes = sqlite3_column_blob(statement, index) {
                    let count = Int(sqlite3_column_bytes(statement, index))
                    row[name] = .blob(Data(bytes: bytes, count: count))
                } else {
                    row[name] = .null
                }
            default:
                row[name] = .null
            }
        }
        return row
    }

    private func currentMessage() -> String {
        String(cString: sqlite3_errmsg(handle))
    }
}
