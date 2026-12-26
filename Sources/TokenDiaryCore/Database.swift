import Foundation
import SQLite3

/// 系统自带 SQLite 的薄封装。只在 UsageEngine 内部使用，不跨线程共享。
final class Database {
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL?) throws {
        var pointer: OpaquePointer?
        let code = sqlite3_open(url?.path ?? ":memory:", &pointer)
        guard code == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw UsageError("无法打开本机数据库（\(code)）")
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 3_000)
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = NORMAL")
        try migrate()
        if let url { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    /// 只读打开别的工具的数据库。
    init(reading url: URL) throws {
        // 正常关闭的 WAL 库没有 -wal 文件，普通只读方式打不开；此时没人在写，按不可变文件读。
        let live = FileManager.default.fileExists(atPath: url.path + "-wal")
        var pointer: OpaquePointer?
        let code = sqlite3_open_v2(url.absoluteString + (live ? "?mode=ro" : "?mode=ro&immutable=1"), &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard code == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw UsageError("无法读取 \(url.lastPathComponent)（\(code)）")
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 1_000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    static let schemaVersion = 1

    private func migrate() throws {
        let version = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= Self.schemaVersion else { throw UsageError("数据由更新版本的应用创建，请升级后再打开") }
        guard version < 1 else { return }
        try transaction {
            try execute("""
                CREATE TABLE events (
                    key TEXT PRIMARY KEY, ts INTEGER NOT NULL, source TEXT NOT NULL, model TEXT NOT NULL, project TEXT NOT NULL,
                    session TEXT NOT NULL, account TEXT NOT NULL,
                    input INTEGER NOT NULL, output INTEGER NOT NULL, cache_read INTEGER NOT NULL, cache_write INTEGER NOT NULL,
                    cache_write_long INTEGER NOT NULL, reasoning INTEGER NOT NULL, cost REAL, metadata TEXT
                )
                """)
            try execute("CREATE INDEX events_ts ON events (ts)")
            try execute("CREATE TABLE accounts (id TEXT PRIMARY KEY, source TEXT NOT NULL, label TEXT NOT NULL, alias TEXT)")
            try execute("CREATE TABLE files (path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime REAL NOT NULL, offset INTEGER NOT NULL, state TEXT)")
            try execute("""
                CREATE TABLE quota_samples (
                    provider TEXT NOT NULL, window TEXT NOT NULL, ts INTEGER NOT NULL, label TEXT NOT NULL,
                    remaining REAL NOT NULL, resets_at INTEGER, PRIMARY KEY (provider, window, ts)
                )
                """)
            try execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)")
            try execute("PRAGMA user_version = 1")
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        func data(_ column: Int32) -> Data {
            sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, column))) } ?? Data()
        }
        func optionalInt(_ column: Int32) -> Int? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column) }
    }

    @discardableResult
    func execute(_ sql: String, _ values: [Any?] = []) throws -> Int {
        _ = try query(sql, values) { _ in }
        return Int(sqlite3_changes(handle))
    }

    func query<T>(_ sql: String, _ values: [Any?] = [], map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql)
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let value as Int: sqlite3_bind_int64(statement, position, Int64(value))
            case let value as Double: sqlite3_bind_double(statement, position, value)
            case let value as String: sqlite3_bind_text(statement, position, value, -1, Self.transient)
            default: sqlite3_bind_null(statement, position)
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") }
        catch { _ = try? execute("ROLLBACK"); throw error }
    }

    func meta(_ key: String) throws -> String? {
        try query("SELECT value FROM meta WHERE key = ?", [key]) { $0.text(0) }.first
    }
    func setMeta(_ key: String, _ value: String) throws {
        try execute("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [key, value])
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        statements[sql] = statement
        return statement
    }

    private func failure() -> UsageError { UsageError("本机数据库出错：" + String(cString: sqlite3_errmsg(handle))) }
}
