import Foundation
import SQLite3

/// A small wrapper over the SQLite that ships with macOS (no dependency).
/// Not thread-safe on its own: the Library's index actor owns it.
final class SQLiteDB {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { "The Library's index: \(message)" }
    }

    private let handle: OpaquePointer

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open"
            sqlite3_close(db)
            throw Failure(message: message)
        }
        handle = db
        sqlite3_busy_timeout(db, 3_000)
    }

    deinit { sqlite3_close_v2(handle) }

    func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(error)
            throw Failure(message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(message: errorMessage)
        }
        return Statement(statement, db: self)
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }
    var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }
}

enum SQLValue {
    case int(Int64), double(Double), text(String), blob(Data), null
}

final class Statement {
    private let statement: OpaquePointer
    private unowned let db: SQLiteDB
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ statement: OpaquePointer, db: SQLiteDB) {
        self.statement = statement
        self.db = db
    }

    deinit { sqlite3_finalize(statement) }

    /// Reset and bind values to ?1, ?2…
    @discardableResult
    func bind(_ values: SQLValue...) -> Statement { bind(values) }

    @discardableResult
    func bind(_ values: [SQLValue]) -> Statement {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, index, v)
            case .double(let v): sqlite3_bind_double(statement, index, v)
            case .text(let v): sqlite3_bind_text(statement, index, v, -1, Self.transient)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(v.count), Self.transient) }
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return self
    }

    /// The next row (true), or done (false).
    func step() throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw SQLiteDB.Failure(message: db.errorMessage)
        }
    }

    /// Run to the end, ignoring rows.
    func run() throws { while try step() {} }

    /// Every row, read by `row`.
    func rows<T>(_ row: (Statement) -> T) throws -> [T] {
        var out: [T] = []
        while try step() { out.append(row(self)) }
        return out
    }

    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }

    func text(_ i: Int32) -> String? {
        guard let c = sqlite3_column_text(statement, i) else { return nil }
        return String(cString: c)
    }

    func blob(_ i: Int32) -> Data? {
        guard sqlite3_column_type(statement, i) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(statement, i))
        guard count > 0, let bytes = sqlite3_column_blob(statement, i) else { return Data() }
        return Data(bytes: bytes, count: count)
    }
}
