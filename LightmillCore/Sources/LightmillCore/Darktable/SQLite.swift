import Foundation
import CSQLite

/// A small SQLite wrapper: prepared statements, typed binds and column reads.
public final class SQLiteDatabase {
    public struct Failure: Error, CustomStringConvertible {
        public let code: Int32
        public let message: String
        public var description: String { "SQLite error \(code): \(message)" }
        var isDiskFull: Bool { code & 0xff == SQLITE_FULL }
    }

    public enum Value: Equatable {
        case null, int(Int64), double(Double), text(String), blob(Data)
    }

    let handle: OpaquePointer
    public let readOnly: Bool
    var transactionDepth = 0
    /// Set when writes are refused (`refuseWrites`): what they throw.
    private(set) var writeRefusal: Error?

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String, readOnly: Bool = false, create: Bool = false) throws {
        var db: OpaquePointer?
        var flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        if create && !readOnly { flags |= SQLITE_OPEN_CREATE }
        let rc = sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open \(path)"
            if let db { sqlite3_close(db) }
            throw Failure(code: rc, message: msg)
        }
        handle = db
        self.readOnly = readOnly
        sqlite3_busy_timeout(db, 5000)
    }

    deinit { sqlite3_close(handle) }

    func fail(_ rc: Int32) -> Error {
        if let writeRefusal, rc & 0xff == SQLITE_READONLY { return writeRefusal }
        return Failure(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// From now on SQLite turns away anything that would change the database
    /// (`query_only`), and every such statement and every transaction throws `error`.
    func refuseWrites(throwing error: Error) throws {
        try execute("PRAGMA query_only = ON")
        writeRefusal = error
    }

    /// `PRAGMA user_version`: a number the database's owner keeps in its header.
    func userVersion() throws -> Int { Int(try query("PRAGMA user_version").first?["user_version"]?.int ?? 0) }

    public func execute(_ sql: String) throws {
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw fail(rc) }
    }

    /// Runs a statement and returns all rows as column-name → value dictionaries.
    @discardableResult
    public func query(_ sql: String, _ params: [Value] = []) throws -> [[String: Value]] {
        var stmt: OpaquePointer?
        var rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw fail(rc) }
        defer { sqlite3_finalize(stmt) }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case .null: rc = sqlite3_bind_null(stmt, idx)
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): rc = sqlite3_bind_text(stmt, idx, v, -1, Self.transient)
            case .blob(let v):
                rc = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), Self.transient) }
            }
            guard rc == SQLITE_OK else { throw fail(rc) }
        }
        var rows: [[String: Value]] = []
        while true {
            rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw fail(rc) }
            var row: [String: Value] = [:]
            for c in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: row[name] = .double(sqlite3_column_double(stmt, c))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(stmt, c)))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, c))
                    row[name] = .blob(n > 0 ? Data(bytes: sqlite3_column_blob(stmt, c), count: n) : Data())
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// Runs `body` atomically. Transactions nest: an inner one becomes a savepoint, so
    /// a failure inside it rolls back only its own changes.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        if let writeRefusal { throw writeRefusal }
        let name = "sp\(transactionDepth)"
        try execute(transactionDepth == 0 ? "BEGIN IMMEDIATE" : "SAVEPOINT \(name)")
        transactionDepth += 1
        do {
            let result = try body()
            transactionDepth -= 1
            try execute(transactionDepth == 0 ? "COMMIT" : "RELEASE \(name)")
            return result
        } catch {
            transactionDepth -= 1
            if transactionDepth == 0 {
                try? execute("ROLLBACK")
            } else {
                try? execute("ROLLBACK TO \(name)")
                try? execute("RELEASE \(name)")
            }
            throw error
        }
    }

    public func tableExists(_ name: String) throws -> Bool {
        try !query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?", [.text(name)]).isEmpty
    }

    public func columns(of table: String) throws -> Set<String> {
        Set(try query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.string })
    }
}

public extension SQLiteDatabase.Value {
    var int: Int64? {
        switch self { case .int(let v): return v; case .double(let v): return Int64(exactly: v.rounded(.towardZero)); case .text(let s): return Int64(s); default: return nil }
    }
    var double: Double? {
        switch self { case .double(let v): return v; case .int(let v): return Double(v); case .text(let s): return Double(s); default: return nil }
    }
    var string: String? {
        switch self { case .text(let v): return v; case .int(let v): return String(v); case .blob(let d): return String(data: d, encoding: .utf8); default: return nil }
    }
    var data: Data? {
        switch self { case .blob(let d): return d; case .text(let s): return Data(s.utf8); default: return nil }
    }
}
