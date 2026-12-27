import Testing
@testable import Persistence

struct SQLDatabaseTests {
    @Test("Transactions allow queries and roll back failed work")
    func transactionReentry() throws {
        let database = try SQLDatabase(path: ":memory:")
        try database.execute("CREATE TABLE items (id INTEGER PRIMARY KEY)")
        try database.transaction {
            try database.execute("INSERT INTO items VALUES (1)")
            #expect(try database.firstValue("SELECT COUNT(*) FROM items") == .integer(1))
        }
        enum Failure: Error { case expected }
        do {
            try database.transaction {
                try database.execute("INSERT INTO items VALUES (2)")
                throw Failure.expected
            }
        } catch Failure.expected {}
        #expect(try database.firstValue("SELECT COUNT(*) FROM items") == .integer(1))
    }
}
