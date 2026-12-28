import Foundation
import SQLite3

enum StoreError: LocalizedError {
    case database(Int32), unsupportedVersion, damaged, empty, pastTime, stale, expired, wrongKind, differentLibrary, invalidConfiguration
    case closed

    var errorDescription: String? {
        switch self {
        case .database: return "本机资料库读写失败，请检查可用空间后重试。"
        case .unsupportedVersion: return "资料库由更新版本创建，请更新浮标后重试。"
        case .damaged: return "本机资料暂时无法读取，原件已保留。"
        case .empty: return "先写一点内容。"
        case .pastTime: return "请选择将来的提醒时间。"
        case .stale: return "内容已变化，请重新查看。"
        case .expired: return "这次撤销已过期。"
        case .wrongKind: return "请为未完成的待办设置提醒。"
        case .differentLibrary: return "这份分享属于另一个资料库。"
        case .invalidConfiguration: return "当前构建的资料库配置无效。"
        case .closed: return "已经换了账号，这一页的内容请重新打开。"
        }
    }
}

/// 首页打开资料库失败时说什么。认得出是手机空间满了才这么说，认不出就用错误自己的说法。
func openFailureMessage(_ error: any Error, scratch: URL = FileManager.default.temporaryDirectory) -> String {
    isOutOfSpace(error, scratch: scratch)
        ? "手机存储空间满了，浮标暂时打不开。记录都还在，腾出一点空间后点「重新打开」。"
        : error.localizedDescription
}

private func isOutOfSpace(_ error: any Error, scratch: URL) -> Bool {
    guard case StoreError.database(let status) = error else { return saysNoSpace(error) }
    switch status & 0xff {
    case SQLITE_FULL: return true
    case SQLITE_IOERR, SQLITE_CANTOPEN:
        // SQLite 建不出 -wal/-shm 时会改用只读再试一次，系统错误码被盖成“没有这个文件”，看不出原因。
        // 当场往应用容器里写一小块，系统说没空间才算。
        let probe = scratch.appendingPathComponent("space-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: probe) }
        do {
            try Data(count: 4096).write(to: probe)
            return false
        } catch { return saysNoSpace(error) }
    default: return false
    }
}

private func saysNoSpace(_ error: any Error) -> Bool {
    let value = error as NSError
    if value.domain == NSPOSIXErrorDomain && value.code == Int(ENOSPC) { return true }
    if value.domain == NSCocoaErrorDomain && value.code == NSFileWriteOutOfSpaceError { return true }
    return (value.userInfo[NSUnderlyingErrorKey] as? NSError).map { saysNoSpace($0) } ?? false
}

// One connection, confined to the actor that opened it. SQL never interpolates user content.
final class SQLite {
    enum Value {
        case text(String), number(Double), blob(Data), null
    }

    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(file: URL) throws {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard status == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw StoreError.database(status)
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
        // A newer library is refused before anything, the journal mode included, is written to it.
        guard try version() <= Self.schema else { throw StoreError.unsupportedVersion }
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=FULL")
        try transaction {
            switch try version() {
            case 4: break
            case 3: try migrateCache()
            case 2:
                try migrateMedia()
                try migrateCache()
            case 1:
                try migrateSync()
                try migrateMedia()
                try migrateCache()
            case 0:
                try exec("CREATE TABLE items (id TEXT PRIMARY KEY, created REAL NOT NULL, payload BLOB NOT NULL)")
                try exec("CREATE TABLE draft (slot INTEGER PRIMARY KEY CHECK(slot=1), revision INTEGER NOT NULL, payload BLOB NOT NULL)")
                try exec("CREATE TABLE capture_ids (id TEXT PRIMARY KEY)")
                try exec("CREATE TABLE imports (id TEXT PRIMARY KEY)")
                try exec("""
                    CREATE TABLE outbox (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT UNIQUE NOT NULL,
                        item_id TEXT NOT NULL, intent TEXT NOT NULL, payload BLOB NOT NULL, available_at REAL NOT NULL
                    )
                    """)
                try exec("CREATE TABLE undo (id TEXT PRIMARY KEY, expires REAL NOT NULL, payload BLOB NOT NULL)")
                try migrateSync()
                try migrateMedia()
                try migrateCache()
            default: throw StoreError.unsupportedVersion
            }
        }
    }

    /// For an actor that only reads, beside the one that writes. The library must already be open for writing.
    init(reading file: URL) throws {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil)
        guard status == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw StoreError.database(status)
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
    }

    /// Every query inside sees the same committed state.
    func reading<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN")
        defer { try? exec("COMMIT") }
        return try body()
    }

    private static let schema: Int32 = 4

    private func version() throws -> Int32 {
        try rows("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first ?? 0
    }

    private func migrateSync() throws {
        try exec("CREATE TABLE sync_state (slot INTEGER PRIMARY KEY CHECK(slot=1), payload BLOB NOT NULL)")
        try exec("CREATE TABLE sync_items (id TEXT PRIMARY KEY, payload BLOB NOT NULL, seen INTEGER NOT NULL)")
        try exec("CREATE TABLE sync_reminders (id TEXT PRIMARY KEY, item_id TEXT NOT NULL, payload BLOB NOT NULL)")
        try exec("CREATE TABLE sync_redirects (id TEXT PRIMARY KEY, target TEXT NOT NULL)")
        try exec("ALTER TABLE outbox ADD COLUMN request BLOB")
        try exec("ALTER TABLE outbox ADD COLUMN issue BLOB")
        try exec("ALTER TABLE outbox ADD COLUMN base_item BLOB")
        try exec("CREATE INDEX outbox_item ON outbox(item_id,sequence)")
        try exec("PRAGMA user_version=2")
    }

    private func migrateMedia() throws {
        try exec("""
            CREATE TABLE media_assets (
                id TEXT PRIMARY KEY,
                payload BLOB NOT NULL,
                owner TEXT,
                discarding INTEGER NOT NULL DEFAULT 0 CHECK(discarding IN (0,1))
            )
            """)
        try exec("CREATE INDEX media_owner ON media_assets(owner)")
        try exec("PRAGMA user_version=3")
    }

    /// Server data fetched on demand, and small local lists. Losing a row only means fetching it again.
    private func migrateCache() throws {
        try exec("""
            CREATE TABLE IF NOT EXISTS cache (
                kind TEXT NOT NULL, id TEXT NOT NULL, parent TEXT, sort REAL NOT NULL DEFAULT 0, payload BLOB NOT NULL,
                PRIMARY KEY(kind,id)
            )
            """)
        try exec("CREATE INDEX IF NOT EXISTS cache_parent ON cache(parent)")
        try exec("PRAGMA user_version=4")
    }

    /// 之后的读写都报 `StoreError.closed`。删账号目录前必须先关掉。
    func close() {
        sqlite3_close(handle)
        handle = nil
    }

    deinit { sqlite3_close(handle) }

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

    func exec(_ sql: String, _ values: [Value] = []) throws {
        _ = try rows(sql, values) { _ in () }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], _ read: (OpaquePointer) throws -> T) throws -> [T] {
        guard let handle else { throw StoreError.closed }
        var stmt: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil))
        guard let stmt else { throw StoreError.damaged }
        defer { sqlite3_finalize(stmt) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let .text(s): try check(sqlite3_bind_text(stmt, index, s, -1, transient))
            case let .number(n): try check(sqlite3_bind_double(stmt, index, n))
            case .null: try check(sqlite3_bind_null(stmt, index))
            case let .blob(data):
                try data.withUnsafeBytes {
                    try check(sqlite3_bind_blob64(stmt, index, $0.baseAddress, UInt64($0.count), transient))
                }
            }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: result.append(try read(stmt))
            case SQLITE_DONE: return result
            default: throw StoreError.database(sqlite3_extended_errcode(handle))
            }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ stmt: OpaquePointer, _ column: Int32 = 0) throws -> T {
        guard let pointer = sqlite3_column_blob(stmt, column) else { throw StoreError.damaged }
        let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, column)))
        return try JSONDecoder().decode(type, from: data)
    }

    private func check(_ status: Int32) throws {
        guard status == SQLITE_OK else { throw StoreError.database(status) }
    }
}
