import SQLite3
import XCTest

/// 直接读验收应用的主库来核对。库在模拟器的数据容器里现找，重装后路径会换。
enum AcceptanceDatabase {
    /// 没有这一行和库读不了分开报，前者多半是界面上那一步没成。
    enum Failure: Error { case noRow(String), sqlite(String) }

    private static func message(_ database: OpaquePointer?) -> String {
        "\(sqlite3_extended_errcode(database)) \(String(cString: sqlite3_errmsg(database)))"
    }

    /// 主库旁边还在的原件目录数。
    static func originalsOnDisk() throws -> Int {
        let ready = (try folder()) + "/CaptureMedia-v1/ready"
        return try FileManager.default.contentsOfDirectory(atPath: ready).filter { UUID(uuidString: $0) != nil }.count
    }

    private static func folder() throws -> String {
        guard let device = ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"]
        else { throw XCTSkip("只在模拟器上核对") }
        let containers = device + "/Containers/Data/Application"
        return try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: containers)
            .map { containers + "/" + $0 + "/Library/Application Support/Fubiao/acceptance" }
            .first { FileManager.default.fileExists(atPath: $0 + "/inbox.sqlite3") }, "找不到验收主库")
    }

    static func number(_ sql: String) throws -> Double {
        let path = (try folder()) + "/inbox.sqlite3"
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw Failure.sqlite(message(database)) }
        sqlite3_busy_timeout(database, 3000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.sqlite(message(database)) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: break
        case SQLITE_DONE: throw Failure.noRow(sql)
        default: throw Failure.sqlite(message(database))
        }
        return sqlite3_column_double(statement, 0)
    }
}
