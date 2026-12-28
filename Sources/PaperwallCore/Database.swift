import Foundation
import SQLite3

public struct DatabaseError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public enum SQLValue: Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    case text(String), int(Int64), real(Double), null
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    static func bool(_ value: Bool) -> SQLValue { .int(value ? 1 : 0) }
    static func int(_ value: Int) -> SQLValue { .int(Int64(value)) }
}

/// One row, read by column position.
struct Row {
    let statement: OpaquePointer
    func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
    func int64(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    func real(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    func bool(_ i: Int32) -> Bool { sqlite3_column_int(statement, i) != 0 }
}

/// Small SQLite wrapper. The app and the MCP server open the same file, so it runs in WAL mode.
/// The connection is only touched while `lock` is held.
final class Database: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSRecursiveLock()

    init(path: String) throws {
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let pointer
        else { throw DatabaseError(message: String(localized: "Couldn't open the library at \(path).")) }
        handle = pointer
        sqlite3_busy_timeout(handle, 8000)
        // Switching modes ignores the busy timeout, so wait here when the app and an AI tool open a new library together.
        for attempt in 1... {
            do { try run("PRAGMA journal_mode=WAL"); break } catch {
                guard attempt < 100 else { throw error }
                usleep(50_000)
            }
        }
        try run("PRAGMA synchronous=NORMAL")
        try migrate()
    }

    deinit { sqlite3_close_v2(handle) }

    private func migrate() throws {
        try run("""
            CREATE TABLE IF NOT EXISTS sources(
                path TEXT PRIMARY KEY, include_images INTEGER NOT NULL DEFAULT 1)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS items(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL, path TEXT NOT NULL, hash TEXT NOT NULL, group_key TEXT NOT NULL,
                title TEXT NOT NULL, title_source TEXT NOT NULL DEFAULT 'auto',
                summary TEXT NOT NULL DEFAULT '',
                category TEXT NOT NULL DEFAULT '', category_source TEXT NOT NULL DEFAULT 'auto',
                favorite INTEGER NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0,
                missing INTEGER NOT NULL DEFAULT 0,
                size INTEGER NOT NULL DEFAULT 0, count INTEGER NOT NULL DEFAULT 1,
                date REAL NOT NULL, added REAL NOT NULL,
                body TEXT NOT NULL DEFAULT '',
                cover TEXT NOT NULL DEFAULT '', cover_width INTEGER NOT NULL DEFAULT 0,
                cover_height INTEGER NOT NULL DEFAULT 0, cover_failed INTEGER NOT NULL DEFAULT 0)
            """)
        try run("CREATE INDEX IF NOT EXISTS items_hash ON items(hash)")
        try run("CREATE INDEX IF NOT EXISTS items_group ON items(group_key)")
        try run("""
            CREATE TABLE IF NOT EXISTS copies(
                path TEXT PRIMARY KEY, item_id INTEGER NOT NULL REFERENCES items(id),
                size INTEGER NOT NULL, mtime REAL NOT NULL, hash TEXT NOT NULL)
            """)
        try run("CREATE INDEX IF NOT EXISTS copies_item ON copies(item_id)")
        try run("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        try transaction {
            let version = try query("PRAGMA user_version", [], { $0.int(0) }).first ?? 0
            if version < 1 {
                // Version 1 searches the words inside images and keeps longer page text, so pages are read again.
                try run("ALTER TABLE items ADD COLUMN text_read INTEGER NOT NULL DEFAULT 0")
                try run("UPDATE copies SET mtime=0 WHERE item_id IN (SELECT id FROM items WHERE kind='page')")
                try run("DELETE FROM meta WHERE key='last_scan'")
            }
            if version < 2 {
                // Version 2 adds tags. An item's tag names are kept one per line.
                try run("ALTER TABLE items ADD COLUMN tags TEXT NOT NULL DEFAULT ''")
                try run("CREATE TABLE tags(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, color TEXT NOT NULL)")
            }
            if version < 3 {
                // Version 3 shows videos, and GIFs apart from still images.
                try run("ALTER TABLE items ADD COLUMN duration REAL NOT NULL DEFAULT 0")
                try run("UPDATE items SET kind='gif' WHERE kind='image' AND path LIKE '%.gif'")
                try run("DELETE FROM meta WHERE key='last_scan'")
                try run("PRAGMA user_version=3")
            }
        }
    }

    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        _ = try query(sql, values) { _ in () }
        return Int(sqlite3_changes(handle))
    }

    func insert(_ sql: String, _ values: [SQLValue]) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        try run(sql, values)
        return sqlite3_last_insert_rowid(handle)
    }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            switch value {
            case .text(let v): sqlite3_bind_text(statement, i, v, -1, transient)
            case .int(let v): sqlite3_bind_int64(statement, i, v)
            case .real(let v): sqlite3_bind_double(statement, i, v)
            case .null: sqlite3_bind_null(statement, i)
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

    func transaction<T>(_ work: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try run("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try run("COMMIT")
            return result
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    private func failure() -> DatabaseError { DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }
}
