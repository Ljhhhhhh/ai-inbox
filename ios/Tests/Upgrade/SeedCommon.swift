// 覆盖安装验收的造数代码，不属于当前任何目标。`ios/acceptance_upgrade.py` 把它和对应库版本的 SeedVn.swift
// 复制进旧提交的源码树，用旧代码在旧应用的进程里写数据。这个文件必须能对三个旧版本编译。
import XCTest
import UserNotifications
@testable import Fubiao

enum Seed {
    static let appID = "app.fubiao.ios.acceptance"
    static let library = "acceptance"
    static var environment: [String: String] { ProcessInfo.processInfo.environment }
    static var folder: URL { URL(fileURLWithPath: environment["FUBIAO_SEED_DIR"]!, isDirectory: true) }
    static var handoffRoot: URL { folder.appendingPathComponent("handoff", isDirectory: true) }
    static func text(_ name: String) -> String { environment["FUBIAO_SEED_MARK"]! + " " + name }

    /// 与旧应用打开资料库用的是同一个位置。
    static func database() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let root = support.appendingPathComponent("Fubiao/" + library, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("inbox.sqlite3")
    }

    /// 临时授权不弹框，系统照样登记待发通知。等应用自己的启动流程先跑完。
    static func prepare() async throws {
        let center = UNUserNotificationCenter.current()
        _ = try await center.requestAuthorization(options: [.alert, .sound, .provisional])
        try await Task.sleep(for: .seconds(3))
    }

    static func original(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(("原件:" + text).utf8).write(to: url)
        return url
    }

    static func finish(_ result: [String: Any]) async throws {
        var result = result
        result["notifications"] = await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier).sorted()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: folder.appendingPathComponent("seed.json"), options: .atomic)
    }
}
