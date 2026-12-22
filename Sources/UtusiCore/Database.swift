import Foundation
import SQLite3

/// 保存の失敗。内容（クリップボードやスニペットの文字）は含めない
public enum StoreError: Error, Equatable {
    case sqlite(code: Int32)
    /// 新しい版のアプリが作ったデータで、この版では扱えない
    case newerSchema(Int)
    case invalidImage
    case notFound
    /// パスワードの入力待ち
    case locked
    /// 暗号化されたデータが壊れているか、書き換えられている
    case damaged
    /// 変換した結果が元のデータと一致しない
    case verificationFailed
}

enum SQLValue {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    init(_ data: Data?) { self = data.map(SQLValue.blob) ?? .null }
    init(_ text: String?) { self = text.map(SQLValue.text) ?? .null }
}

/// SQLite の薄いラッパー。排他は呼び出し側（Store）が行う
final class Database {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK else {
            sqlite3_close_v2(handle)
            handle = nil
            throw StoreError.sqlite(code: code)
        }
        sqlite3_busy_timeout(handle, 2000)
    }

    deinit { close() }

    /// 以後の操作はエラーになる
    func close() {
        sqlite3_close_v2(handle)
        handle = nil
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws {
        try query(sql, values) { _ in }
    }

    func query(_ sql: String, _ values: [SQLValue] = [], each: (Row) throws -> Void) throws {
        guard handle != nil else { throw StoreError.sqlite(code: SQLITE_MISUSE) }
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        for (i, value) in values.enumerated() { try bind(value, at: Int32(i + 1), to: statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW else { throw StoreError.sqlite(code: code) }
            try each(Row(statement: statement!))
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func bind(_ value: SQLValue, at i: Int32, to statement: OpaquePointer?) throws {
        switch value {
        case .null: try check(sqlite3_bind_null(statement, i))
        case .int(let n): try check(sqlite3_bind_int64(statement, i, n))
        case .real(let d): try check(sqlite3_bind_double(statement, i, d))
        case .text(let s):
            // 途中に NUL を含む文字列も切れないよう、長さを渡す
            let bytes = Array(s.utf8)
            try bytes.withUnsafeBytes { p in
                let base = p.bindMemory(to: CChar.self).baseAddress
                try check(base == nil ? sqlite3_bind_text(statement, i, "", 0, Self.transient)
                                      : sqlite3_bind_text(statement, i, base, Int32(p.count), Self.transient))
            }
        case .blob(let d):
            try d.withUnsafeBytes { p in
                try check(p.count == 0 ? sqlite3_bind_zeroblob(statement, i, 0)
                                       : sqlite3_bind_blob(statement, i, p.baseAddress, Int32(p.count), Self.transient))
            }
        }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw StoreError.sqlite(code: code) }
    }

    struct Row {
        let statement: OpaquePointer

        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func real(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func optionalReal(_ i: Int32) -> Double? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : real(i) }
        func text(_ i: Int32) -> String? { bytes(i).map { String(decoding: $0, as: UTF8.self) } }
        func data(_ i: Int32) -> Data? { bytes(i).map { Data($0) } }

        private func bytes(_ i: Int32) -> UnsafeRawBufferPointer? {
            guard sqlite3_column_type(statement, i) != SQLITE_NULL else { return nil }
            let p = sqlite3_column_blob(statement, i)
            return UnsafeRawBufferPointer(start: p, count: Int(sqlite3_column_bytes(statement, i)))
        }
    }
}
