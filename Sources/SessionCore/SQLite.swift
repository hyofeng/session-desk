import Foundation
#if os(Windows)
import CSessionStream
#else
import SQLite3
#endif

// 每次扫描或写事务独占一个连接，绝不创建缺失的客户端数据库。
final class Database {
    private let db: OpaquePointer
    private let name: String

    init(_ url: URL, writing: Bool = false) throws {
        _ = try FileStamp.file(url)
        name = url.lastPathComponent
        var connection: OpaquePointer?
        let flags = (writing ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW
        let hasJournal = ["-wal", "-journal", "-shm"].contains {
            FileManager.default.fileExists(atPath: url.diskPath + $0)
        }
        // 空闲的 WAL 库没有共享内存时，避免只读浏览在源目录创建 -shm。
        let uri = !writing && !hasJournal ? url.absoluteString + "?immutable=1" : url.absoluteString
        let status = sqlite3_open_v2(uri, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw LibraryError("无法打开 \(name)（SQLite \(status)）")
        }
        db = connection
        sqlite3_busy_timeout(db, 3000)
        if !writing { try execute("PRAGMA query_only = ON") }
    }

    deinit { sqlite3_close(db) }

    private var error: LibraryError {
        LibraryError("\(name) · " + String(cString: sqlite3_errmsg(db)))
    }

    func rows(_ sql: String, _ arguments: [String] = []) throws -> [[String: String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw error
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in arguments.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw error
            }
        }
        var result = [[String: String]]()
        let names = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                var row = [String: String]()
                for (index, name) in names.enumerated() {
                    if let value = sqlite3_column_text(statement, Int32(index)) {
                        let size = Int(sqlite3_column_bytes(statement, Int32(index)))
                        row[name] = String(decoding: UnsafeBufferPointer(start: value, count: size), as: UTF8.self)
                    }
                }
                result.append(row)
            default: throw error
            }
        }
    }

    func execute(_ sql: String, _ arguments: [String] = []) throws {
        _ = try rows(sql, arguments)
    }

    var changes: Int { Int(sqlite3_changes(db)) }

    func hasTable(_ name: String) throws -> Bool {
        try !rows("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [name]).isEmpty
    }

    func transaction(_ action: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try action()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
