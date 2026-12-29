import Foundation
import SQLite3

final class SQLiteFile {
    enum Failure: Error, Equatable {
        case unreadable
        case query(String)
    }

    enum Value {
        case null
        case int(Int64)
        case double(Double)
        case text(String)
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
        let rows = (try? records("PRAGMA table_info(\(table))")) ?? []
        return Set(rows.compactMap { row in
            guard let index = row.columns["name"], case .text(let name) = row.values[index] else { return nil }
            return name
        })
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
                default:
                    values.append(.null)
                }
            }
            result.append(Record(columns: columns, values: values))
        }
        return result
    }
}
