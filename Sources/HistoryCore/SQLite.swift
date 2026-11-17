import Darwin
import Foundation
import SQLite3

struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class Database {
    let handle: OpaquePointer

    init(_ url: URL, readOnly: Bool = false) throws {
        var connection: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let status = sqlite3_open_v2(url.path, &connection, flags | SQLITE_OPEN_URI, nil)
        guard status == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw DatabaseError(message: "无法打开数据库（SQLite \(status)）")
        }
        handle = connection
        sqlite3_busy_timeout(handle, 2_000)
        try execute("PRAGMA trusted_schema = OFF")
    }

    deinit { sqlite3_close(handle) }

    var error: DatabaseError {
        DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    func prepare(_ sql: String) throws -> Statement {
        try Statement(self, sql)
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    func backup(to destination: Database) throws {
        guard let copy = sqlite3_backup_init(destination.handle, "main", handle, "main") else {
            throw destination.error
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var status: Int32
        repeat {
            status = sqlite3_backup_step(copy, 128)
            if status == SQLITE_BUSY || status == SQLITE_LOCKED { usleep(50_000) }
        } while [SQLITE_OK, SQLITE_BUSY, SQLITE_LOCKED].contains(status)
            && ProcessInfo.processInfo.systemUptime < deadline
        let finish = sqlite3_backup_finish(copy)
        guard status == SQLITE_DONE, finish == SQLITE_OK else {
            throw DatabaseError(message: "无法完成 SQLite 快照（\(status)/\(finish)），稍后会重试")
        }
        try destination.execute("PRAGMA journal_mode = DELETE")
    }
}

final class Statement {
    private let database: Database
    private let handle: OpaquePointer

    init(_ database: Database, _ sql: String) throws {
        self.database = database
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database.handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw database.error }
        handle = statement
    }

    deinit { sqlite3_finalize(handle) }

    func bind(_ value: String, _ index: Int32) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let status = value.withCString { sqlite3_bind_text(handle, index, $0, Int32(value.utf8.count), transient) }
        guard status == SQLITE_OK else { throw database.error }
    }

    func bind(_ value: Int, _ index: Int32) throws {
        guard sqlite3_bind_int64(handle, index, Int64(value)) == SQLITE_OK else { throw database.error }
    }

    @discardableResult
    func step() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw database.error
        }
    }

    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(handle, column) }

    func text(_ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(handle, column) else { return "" }
        let buffer = UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(handle, column)))
        return String(decoding: buffer, as: UTF8.self)
    }
}
