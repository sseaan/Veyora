import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct SQLiteError: Error, LocalizedError, Sendable {
    public let code: Int32
    public let message: String

    public var errorDescription: String? { "SQLite \(code): \(message)" }

    init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }
}

public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public static func text(_ value: String?) -> SQLValue {
        value.map { .text($0) } ?? .null
    }

    public static func int(_ value: Int?) -> SQLValue {
        value.map { .int(Int64($0)) } ?? .null
    }

    public static func int64(_ value: Int64?) -> SQLValue {
        value.map { .int($0) } ?? .null
    }

    public static func double(_ value: Double?) -> SQLValue {
        value.map { .double($0) } ?? .null
    }
}

/// One result row, addressed by column name.
public struct Row: Sendable {
    let columns: [String: SQLValue]

    public func value(_ name: String) -> SQLValue? { columns[name] }

    public func string(_ name: String) -> String? {
        if case .text(let value) = columns[name] { return value }
        return nil
    }

    public func int(_ name: String) -> Int64? {
        switch columns[name] {
        case .int(let value): return value
        case .double(let value): return Int64(value)
        default: return nil
        }
    }

    public func double(_ name: String) -> Double? {
        switch columns[name] {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    public func blob(_ name: String) -> Data? {
        if case .blob(let data) = columns[name] { return data }
        return nil
    }

    public func bool(_ name: String) -> Bool? {
        int(name).map { $0 != 0 }
    }
}

/// Thin, synchronous SQLite wrapper. The app is personal-scale and single-user,
/// so one connection on the main actor is enough; WAL keeps writes cheap.
public final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private let path: String
    private var inTransaction = false

    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &db, flags, nil)
        guard result == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let db { sqlite3_close(db) }
            throw SQLiteError(code: result, message: message)
        }
        handle = db
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA foreign_keys=ON")
        try execute("PRAGMA busy_timeout=5000")
        try execute("PRAGMA synchronous=NORMAL")
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    public var databasePath: String { path }

    public var userVersion: Int32 {
        get throws {
            let rows = try query("PRAGMA user_version")
            return Int32(rows.first?.int("user_version") ?? 0)
        }
    }

    public func setUserVersion(_ version: Int32) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    public func execute(_ sql: String, _ parameters: [SQLValue] = []) throws {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw error(result)
        }
    }

    public func query(_ sql: String, _ parameters: [SQLValue] = []) throws -> [Row] {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw error(result) }
            rows.append(readRow(statement))
        }
        return rows
    }

    public func executeScript(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "script failed"
            if let errorMessage { sqlite3_free(errorMessage) }
            throw SQLiteError(code: result, message: message)
        }
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        if inTransaction { return try body() }
        try execute("BEGIN IMMEDIATE")
        inTransaction = true
        do {
            let value = try body()
            try execute("COMMIT")
            inTransaction = false
            return value
        } catch {
            try? execute("ROLLBACK")
            inTransaction = false
            throw error
        }
    }

    // MARK: - Private

    private func prepare(_ sql: String, _ parameters: [SQLValue]) throws -> OpaquePointer {
        guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "database is closed") }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw error(result) }
        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let bindResult: Int32
            switch parameter {
            case .null:
                bindResult = sqlite3_bind_null(statement, index)
            case .int(let value):
                bindResult = sqlite3_bind_int64(statement, index, value)
            case .double(let value):
                bindResult = sqlite3_bind_double(statement, index, value)
            case .text(let value):
                bindResult = sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
            case .blob(let data):
                bindResult = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), sqliteTransient)
                }
            }
            guard bindResult == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw error(bindResult)
            }
        }
        return statement
    }

    private func readRow(_ statement: OpaquePointer) -> Row {
        var columns: [String: SQLValue] = [:]
        let count = sqlite3_column_count(statement)
        for index in 0..<count {
            let name = String(cString: sqlite3_column_name(statement, index))
            switch sqlite3_column_type(statement, index) {
            case SQLITE_NULL:
                columns[name] = .null
            case SQLITE_INTEGER:
                columns[name] = .int(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                columns[name] = .double(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                columns[name] = .text(String(cString: sqlite3_column_text(statement, index)))
            case SQLITE_BLOB:
                if let pointer = sqlite3_column_blob(statement, index) {
                    let length = sqlite3_column_bytes(statement, index)
                    columns[name] = .blob(Data(bytes: pointer, count: Int(length)))
                } else {
                    columns[name] = .blob(Data())
                }
            default:
                columns[name] = .null
            }
        }
        return Row(columns: columns)
    }

    private func error(_ code: Int32) -> SQLiteError {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
        return SQLiteError(code: code, message: message)
    }
}
