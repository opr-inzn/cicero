import Foundation
import SQLite3

final class SQLiteFile {
    enum Failure: Error, Equatable {
        case unreadable
        case query(String)
    }

    typealias Row = [String: Any]

    enum Value {
        case null
        case int(Int64)
        case double(Double)
        case text(String)
        case blob(Data)
    }

    struct Record {
        let columns: [String: Int]
        let values: [Value]

        func int(_ column: String) -> Int {
            guard let index = columns[column] else { return 0 }
            switch values[index] {
            case .int(let value): return Int(value)
            case .double(let value): return Int(exactly: value.rounded(.towardZero)) ?? 0
            case .text(let value): return Int(value.trimmingCharacters(in: .whitespaces)) ?? 0
            default: return 0
            }
        }

        func double(_ column: String) -> Double {
            guard let index = columns[column] else { return 0 }
            switch values[index] {
            case .int(let value): return Double(value)
            case .double(let value): return value.isFinite ? value : 0
            case .text(let value): return Double(value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil } ?? 0
            default: return 0
            }
        }

        func text(_ column: String) -> String? {
            guard let index = columns[column] else { return nil }
            let raw: String? = switch values[index] {
            case .text(let value): value
            case .int(let value): String(value)
            default: nil
            }
            guard let raw, !raw.isEmpty else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private var handle: OpaquePointer?

    // Opened for writing, so SQLite takes in a copied log: only ever open Cicero's own copy, never another app's file.
    init(copy url: URL) throws {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        guard let uri = components.string,
              sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else {
            sqlite3_close(handle)
            throw Failure.unreadable
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    func columns(of table: String) -> Set<String> {
        let rows = (try? self.rows("PRAGMA table_info(\(table))")) ?? []
        return Set(rows.compactMap { $0["name"] as? String })
    }

    func rows(_ sql: String) throws -> [Row] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.query(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Failure.query(String(cString: sqlite3_errmsg(handle))) }
            var row: Row = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, column)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, column)
                case SQLITE_TEXT: row[name] = sqlite3_column_text(statement, column).map { String(cString: $0) }
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    row[name] = sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: count) } ?? Data()
                default: break
                }
            }
            rows.append(row)
        }
        return rows
    }

    func records(_ sql: String) throws -> [Record] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.query(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        let count = Int(sqlite3_column_count(statement))
        var columns: [String: Int] = [:]
        columns.reserveCapacity(count)
        for index in 0..<count {
            columns[String(cString: sqlite3_column_name(statement, Int32(index)))] = index
        }
        var result: [Record] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Failure.query(String(cString: sqlite3_errmsg(handle))) }
            var values: [Value] = []
            values.reserveCapacity(count)
            for index in 0..<count {
                let col = Int32(index)
                switch sqlite3_column_type(statement, col) {
                case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(statement, col)))
                case SQLITE_FLOAT: values.append(.double(sqlite3_column_double(statement, col)))
                case SQLITE_TEXT:
                    if let ptr = sqlite3_column_text(statement, col) {
                        values.append(.text(String(cString: ptr)))
                    } else {
                        values.append(.null)
                    }
                case SQLITE_BLOB:
                    let bytes = Int(sqlite3_column_bytes(statement, col))
                    values.append(.blob(sqlite3_column_blob(statement, col).map { Data(bytes: $0, count: bytes) } ?? Data()))
                default:
                    values.append(.null)
                }
            }
            result.append(Record(columns: columns, values: values))
        }
        return result
    }
}

extension Dictionary where Key == String, Value == Any {
    func int(_ column: String) -> Int {
        switch self[column] {
        case let value as Int64: Int(value)
        case let value as Double: Int(exactly: value.rounded(.towardZero)) ?? 0
        case let value as String: Int(value.trimmingCharacters(in: .whitespaces)) ?? 0
        default: 0
        }
    }

    func double(_ column: String) -> Double {
        switch self[column] {
        case let value as Int64: Double(value)
        case let value as Double: value.isFinite ? value : 0
        case let value as String: Double(value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil } ?? 0
        default: 0
        }
    }

    func text(_ column: String) -> String? {
        let text: String? = switch self[column] {
        case let value as String: value
        case let value as Int64: String(value)
        default: nil
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
