import Foundation
import SQLite3
import XCTest
@testable import Fubiao

/// 多用户服务的假实现：账号接口自己答，其余请求按令牌交给那个账号自己的资料库。
actor AccountsServer: SyncTransport {
    let id = UUID()
    static let code = "123456"

    var login: String? = "email"
    var platforms: [String]? = ["ios", "android", "macos"]
    private var accounts: [String: UUID] = [:]           // email
    private var libraries: [UUID: UploadServer] = [:]
    private var tokens: [String: UUID] = [:]
    private var pairing: [String: (account: UUID, device: String?)] = [:]
    private(set) var codesRequested = 0
    private(set) var verifications = 0
    private(set) var claims: [[String: Any]] = []
    private(set) var requests: [String] = []
    private var lose: [String: URLError.Code] = [:]      // 照常处理，但回应丢了
    private var refusals: [String: (Int, String)] = [:]  // 下一次直接拒绝
    private var holds: [String: @Sendable () async -> Void] = [:]
    private var claimedAccount: String?
    private var verifiedAccount: String?
    private var offline = false

    func set(login: String?, platforms: [String]?) { self.login = login; self.platforms = platforms }
    func setOffline(_ value: Bool) { offline = value }
    func loseReply(_ route: String, _ code: URLError.Code = .networkConnectionLost) { lose[route] = code }
    func refuse(_ route: String, _ status: Int, _ code: String) { refusals[route] = (status, code) }
    /// 回应发出前先做这件事，模拟请求在途时换了账号。
    func hold(_ route: String, _ action: @escaping @Sendable () async -> Void) { holds[route] = action }
    func claim(returns account: String?) { claimedAccount = account }
    func verify(returns account: String?) { verifiedAccount = account }
    func account(_ email: String) -> UUID {
        if let id = accounts[email] { return id }
        let value = UUID()
        accounts[email] = value
        libraries[value] = UploadServer(id: id)
        return value
    }
    func library(_ email: String) -> UploadServer { libraries[account(email)]! }
    func revoke(_ email: String) {
        let id = account(email)
        tokens = tokens.filter { $0.value != id }
    }
    func exists(_ email: String) -> Bool { accounts[email] != nil }
    func deviceIDs() -> [String] { claims.compactMap { $0["device_id"] as? String } }
    func claimFlags() -> [Bool] { claims.map { $0["account_isolation"] as? Bool == true } }
    func claimPlatforms() -> [String] { claims.compactMap { $0["platform"] as? String } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let answer = try await exchange(request)
        return (answer.data, answer.status)
    }

    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
        if offline { throw URLError(.notConnectedToInternet) }
        let parts = request.url!.path.split(separator: "/").dropFirst().map(String.init)
        let route = (request.httpMethod ?? "GET") + " " + (parts.first ?? "")
            + (["auth", "pairing", "account", "devices"].contains(parts.first ?? "") && parts.count > 1
               ? "/" + parts.dropFirst().joined(separator: "/") : "")
        requests.append(route)
        if let (status, code) = refusals.removeValue(forKey: route) {
            return (try json(["error": ["code": code]]), status, status == 429 ? 42 : nil)
        }
        let (data, status) = try await answer(request, route, parts)
        if let action = holds.removeValue(forKey: route) { await action() }
        if let code = lose.removeValue(forKey: route) { throw URLError(code) }
        return (data, status, nil)
    }

    private func answer(_ request: URLRequest, _ route: String, _ parts: [String]) async throws -> (Data, Int) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch route {
        case "GET health":
            var value: [String: Any] = ["server_id": id.uuidString]
            value["login_method"] = login
            value["supported_platforms"] = platforms
            return (try json(value), 200)
        case "POST auth/email/code":
            codesRequested += 1
            return (try json(["status": "sent", "expires_in": 600]), 202)
        case "POST auth/email/verify":
            verifications += 1
            guard body["code"] as? String == Self.code else { return try error(403, "login_failed") }
            let account = self.account(body["email"] as! String)
            let code = "PAIR-\(verifications)"
            pairing[code] = (account, nil)
            return (try json(["code": code, "expires_at": "2099-01-01T00:00:00Z", "pairing_uri": "shiye://pair",
                              "account_id": verifiedAccount ?? account.uuidString.lowercased()]), 201)
        case "POST pairing/claim":
            claims.append(body)
            guard body["account_isolation"] as? Bool == true else { return try error(409, "client_upgrade_required") }
            let code = body["code"] as! String, device = body["device_id"] as! String
            guard let entry = pairing[code], entry.device == nil || entry.device == device else {
                return try error(403, "pairing_code_invalid")
            }
            pairing[code] = (entry.account, device)
            let token = "token-" + UUID().uuidString
            tokens[token] = entry.account
            return (try json(["token": token, "server_id": id.uuidString, "device": self.device(device, primary: true),
                              "account_id": claimedAccount ?? entry.account.uuidString.lowercased()]), 201)
        default: break
        }
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        guard let account = tokens[token], let library = libraries[account] else { return try error(401, "device_revoked") }
        let email = accounts.first { $0.value == account }!.key
        switch route {
        case "PATCH devices/me":
            let claimed = claims.last!["device_id"] as! String
            return (try json(device(claimed, primary: body["is_primary_reminder"] as? Bool ?? true)), 200)
        case "GET account":
            let quota: [String: Any] = ["daily_model_calls": 100, "daily_social_calls": 5,
                                        "monthly_transcribe_minutes": 60, "storage_bytes": 1000]
            return (try json(["account_id": account.uuidString, "email": email, "plan": "trial", "limits": quota,
                              "used": quota, "daily_resets_at": "2099-01-01T00:00:00Z",
                              "monthly_resets_at": "2099-01-01T00:00:00Z", "monthly_allowance_used_up": false,
                              "service_paused": false]), 200)
        case "POST account/delete":
            guard body["confirm"] as? String == "注销账号", body["email"] as? String == email else {
                return try error(400, "validation_error")
            }
            accounts[email] = nil
            libraries[account] = nil
            tokens = tokens.filter { $0.value != account }
            return (try json(["status": "deleted", "account_id": account.uuidString]), 200)
        case "GET export":
            return (Data("PK-synthetic".utf8), 200)
        default:
            return try await library.send(request)
        }
    }

    private func device(_ id: String, primary: Bool) -> [String: Any] {
        ["id": id, "platform": "ios", "is_primary_reminder": primary, "is_current": true]
    }
    private func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    private func error(_ status: Int, _ code: String) throws -> (Data, Int) {
        (try json(["error": ["code": code]]), status)
    }
}

/// 握住打开过的库：没有显式关掉的连接不会被 `deinit` 悄悄收走。
final class OpenedLibraries: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SpaceLibrary] = []
    func add(_ library: SpaceLibrary) { lock.withLock { values.append(library) } }
    var all: [SpaceLibrary] { lock.withLock { values } }
}

/// 钥匙串替身：按 服务器 + 账号 + 设备 分开存。
final class TokenShelf: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    struct Credentials: SyncCredentials {
        let shelf: TokenShelf
        let account: UUID?
        private func key(_ server: UUID, _ device: UUID) -> String { "\(server)/\(account?.uuidString ?? "-")/\(device)" }
        func read(server: UUID, device: UUID) throws -> String? { shelf.lock.withLock { shelf.values[key(server, device)] } }
        func save(_ value: String, server: UUID, device: UUID) throws {
            shelf.lock.withLock { shelf.values[key(server, device)] = value }
        }
        func remove(server: UUID, device: UUID) throws {
            shelf.lock.withLock { shelf.values[key(server, device)] = nil }
        }
    }

    func count(_ account: UUID) -> Int { lock.withLock { values.keys.filter { $0.contains(account.uuidString) }.count } }
    var total: Int { lock.withLock { values.count } }
}

actor ShelfReminders: ReminderCenter {
    private(set) var pending = Set<String>()
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    private var watcher: (@Sendable () -> Void)?
    /// 下一次查系统通知时做一件事：换空间关旧库时会查。
    func onNextInventory(_ action: @escaping @Sendable () -> Void) { watcher = action }
    func inventory() -> ReminderInventory {
        watcher?()
        watcher = nil
        return .init(pending: pending, delivered: [])
    }
    func remove(pending ids: Set<String>, delivered: Set<String>) { pending.subtract(ids) }
    func schedule(id: String, at date: Date) { pending.insert(id) }
}

final class AccountSpaceTests: XCTestCase {
    private var temporary: URL!
    private var root: URL { temporary.appendingPathComponent("library", isDirectory: true) }
    private var suite: String!
    private var defaults: UserDefaults!
    private let server = AccountsServer()
    private let tokens = TokenShelf()
    private let reminders = ShelfReminders()
    private let clock = UploadClock()
    private let libraries = OpenedLibraries()
    private var handoff: ShareHandoff!
    private let address = "https://accounts.example.invalid"
    private let a = "a@example.invalid", b = "b@example.invalid"

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "fubiao.test." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        handoff = ShareHandoff(root: temporary.appendingPathComponent("group"), library: "acceptance")
    }

    /// 路径形式的 suite 名，偏好文件落在临时目录里。
    private var suitePrefix: String { temporary.appendingPathComponent("space.").path }

    private func page(_ space: AccountSpaceID) -> UserDefaults { UserDefaults(suiteName: suitePrefix + space.key)! }

    /// 关掉打开过的所有库。模拟进程结束，也在删测试目录前用：开着库删文件，SQLite 会报 6922。
    private func closeLibraries() async {
        for library in libraries.all {
            await library.media.shutDown()
            await library.store.close()
        }
    }

    override func tearDown() async throws {
        await closeLibraries()
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: temporary)
    }

    /// 同一批文件上的新实例等于应用重启。
    private func spaces() -> AccountSpaces {
        let tokens = tokens, clock = clock
        var environment = SpaceEnvironment(root: root, appID: "app.test", reminders: reminders,
                                           credentials: { TokenShelf.Credentials(shelf: tokens, account: $0) },
                                           temporary: temporary.appendingPathComponent("tmp"))
        environment.transport = server
        environment.engine = { UnavailableRecordingEngine() }
        environment.handoff = handoff
        environment.defaults = defaults
        environment.suitePrefix = suitePrefix
        environment.now = { clock.read() }
        let libraries = libraries
        environment.opened = { libraries.add($0) }
        return AccountSpaces(environment)
    }

    @discardableResult
    private func signIn(_ spaces: AccountSpaces, _ email: String, allow: Bool = true) async throws -> SignedInAccount {
        let probe = try await spaces.probe(address: address)
        let account = try await spaces.signIn(probe, email: email, code: AccountsServer.code, inviteCode: nil,
                                              deviceName: "测试机", enableReminders: true)
        if allow { _ = try await spaces.library().sync.setAuthorization(.allowStorageOnly) }
        return account
    }

    @discardableResult
    private func capture(_ spaces: AccountSpaces, _ text: String, attachment: String? = nil,
                         remind: Bool = false) async throws -> UUID {
        let library = try await spaces.library()
        var draft = InboxDraft(text: text)
        if remind { draft.reminderAt = clock.read().addingTimeInterval(86_400) }
        if let attachment {
            let file = temporary.appendingPathComponent(UUID().uuidString)
            try Data(attachment.utf8).write(to: file)
            draft.attachments = [try await library.media.importFile(file, id: UUID(), kind: .file,
                                                                    filename: "附件.txt", mimeType: nil)]
        }
        let id = UUID()
        _ = try await library.store.apply(.capture(id: id, draft: draft))
        clock.advance(10)
        return id
    }

    private func texts(_ spaces: AccountSpaces) async throws -> [String] {
        try await spaces.library().store.load().items.map(\.text).sorted()
    }

    private func captured(_ email: String) async -> [String] {
        await server.library(email).captures.compactMap { $0["text"] as? String }.sorted()
    }

    private func share(_ text: String, space: AccountSpaceID) throws -> UUID {
        let id = UUID()
        try handoff.commit(ShareManifest(id: id, library: "acceptance", capturedAt: clock.read(), texts: [text],
                                         space: space.key))
        return id
    }

    private func directory(_ id: UUID) -> URL { root.appendingPathComponent("accounts/" + id.uuidString.lowercased()) }

    private func unwrapped<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    private func assertThrows(_ expected: AccountError, _ work: () async throws -> some Any,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("应当抛出 \(expected)", file: file, line: line)
        } catch { XCTAssertEqual(error as? AccountError, expected, "\(error)", file: file, line: line) }
    }

    // MARK: - 隔离

    func testAnotherAccountSeesNothingAndTheFirstUploadsOnceOnReturn() async throws {
        let spaces = spaces()
        let first = try await signIn(spaces, a)
        await server.setOffline(true)
        let item = try await capture(spaces, "甲的秘密", attachment: "甲的附件", remind: true)
        let old = try await spaces.library()
        try await old.store.saveDraft(InboxDraft(text: "甲没写完"))
        let firstSuite = old.suite
        XCTAssertEqual(firstSuite, suitePrefix + first.space.key)
        page(first.space).set("甲改到一半", forKey: "edit.draft." + item.uuidString)
        page(first.space).set(Data("甲没问出去".utf8), forKey: "ask.draft")
        let prefix = "app.test.reminder.\(first.space.key)."
        _ = try await old.store.reconcileReminders()
        let scheduled = await reminders.pending
        XCTAssertFalse(scheduled.isEmpty)
        XCTAssertTrue(scheduled.allSatisfy { $0.hasPrefix(prefix) })
        await server.setOffline(false)

        guard case .needsConfirmation(let summary) = try await spaces.signOut(leavingPendingOnDevice: false) else {
            return XCTFail("有未传内容时要先问")
        }
        XCTAssertEqual(summary, PendingUploads(records: 1, attachments: 1, recordings: 0, hasDraft: true))
        XCTAssertEqual(tokens.count(first.accountID), 1)
        let result = try await spaces.signOut(leavingPendingOnDevice: true)
        XCTAssertEqual(result, .signedOut(keptOnDevice: true))
        XCTAssertEqual(tokens.count(first.accountID), 0)
        let afterSignOut = await reminders.pending
        XCTAssertEqual(afterSignOut, [])
        do {
            _ = try await old.store.load()
            XCTFail("旧空间的对象不能再读写")
        } catch {}

        let second = try await signIn(spaces, b)
        XCTAssertNotEqual(second.accountID, first.accountID)
        XCTAssertEqual(second.server, first.server)
        XCTAssertNotEqual(directory(second.accountID), directory(first.accountID))
        let shared = try share("分给甲的分享", space: first.space)
        let library = try await spaces.library()
        let report = await library.importer!.run()
        XCTAssertEqual(report.elsewhere, 1)
        let seen = try await texts(spaces)
        XCTAssertEqual(seen, [])
        let hits = try await library.store.search("甲")
        XCTAssertEqual(hits, [])
        let pending = try await spaces.pendingUploads()
        XCTAssertTrue(pending.isEmpty)
        let draft = try await library.store.load().draft
        XCTAssertEqual(draft, InboxDraft())
        XCTAssertNotEqual(library.suite, firstSuite)
        XCTAssertNil(page(second.space).string(forKey: "edit.draft." + item.uuidString))
        XCTAssertNil(page(second.space).data(forKey: "ask.draft"))
        XCTAssertNil(defaults.string(forKey: "edit.draft." + item.uuidString))
        let theirs = await reminders.pending
        XCTAssertEqual(theirs, [])
        _ = try await library.sync.syncNow()
        let leaked = await captured(b)
        XCTAssertEqual(leaked, [])
        let clean = try await spaces.signOut(leavingPendingOnDevice: false)
        XCTAssertEqual(clean, .signedOut(keptOnDevice: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory(second.accountID).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: handoff.root
            .appendingPathComponent("committed/" + shared.uuidString).path))

        let again = try await signIn(spaces, a, allow: false)  // 之前同意过的授权继续有效
        XCTAssertEqual(again.accountID, first.accountID)
        XCTAssertEqual(page(first.space).string(forKey: "edit.draft." + item.uuidString), "甲改到一半")
        let back = try await spaces.library()
        _ = await back.importer!.run()
        clock.advance(10)
        _ = try await back.sync.syncNow()
        _ = try await back.sync.syncNow()
        let uploaded = await captured(a)
        XCTAssertEqual(uploaded, ["分给甲的分享", "甲的秘密"])
        let chunks = await server.library(a).chunks
        XCTAssertEqual(chunks.reduce(0) { $0 + $1.2 }, Data("甲的附件".utf8).count)
        let restored = try await back.store.load().draft
        XCTAssertEqual(restored.text, "甲没写完")
        let flags = await server.claimFlags(), platforms = await server.claimPlatforms()
        XCTAssertEqual(flags, [true, true, true])
        XCTAssertEqual(platforms, ["ios", "ios", "ios"])
        let devices = await server.deviceIDs()
        XCTAssertEqual(devices.first, devices.last, "同一账号重登沿用设备编号")
    }

    func testResponseArrivingAfterTheSwitchChangesNothing() async throws {
        let spaces = spaces()
        try await signIn(spaces, a)
        try await capture(spaces, "在途的一条")
        let old = try await spaces.library()
        let other = b
        await server.hold("POST items") { [self] in
            _ = try? await spaces.signOut(leavingPendingOnDevice: true)
            _ = try? await signIn(spaces, other)
        }
        _ = try? await old.sync.syncNow()
        let now = try await spaces.signedInAccount()
        XCTAssertEqual(now?.email, b)
        let seen = try await texts(spaces)
        XCTAssertEqual(seen, [])

        _ = try await spaces.signOut(leavingPendingOnDevice: false)
        try await signIn(spaces, a)
        let pending = try await spaces.pendingUploads()
        XCTAssertEqual(pending.records, 1, "旧空间没有收下换账号后才到的回应")
        _ = try await spaces.library().sync.syncNow()
        let uploaded = await captured(a)
        XCTAssertEqual(uploaded, ["在途的一条"], "同一个操作编号重发，服务器只有一份")
        let after = try await spaces.pendingUploads()
        XCTAssertTrue(after.isEmpty)
    }

    func testNothingUploadsWithoutConsent() async throws {
        let spaces = spaces()
        try await signIn(spaces, a, allow: false)
        try await capture(spaces, "还没同意", attachment: "原件")
        let status = try await spaces.library().sync.syncNow()
        XCTAssertEqual(status.block, .needsApproval)
        let writes = await server.library(a).writes
        XCTAssertEqual(writes, [])
    }

    // MARK: - 中断和失败

    func testAFailedSwitchKeepsTheOldSpace() async throws {
        let spaces = spaces()
        try await capture(spaces, "默认空间的")
        let pointer = root.appendingPathComponent("space.json")
        try FileManager.default.createDirectory(at: pointer, withIntermediateDirectories: true)  // 指针写不进去
        do {
            try await signIn(spaces, a)
            XCTFail("写不下指针不能算登录成功")
        } catch {}
        let space = await spaces.currentSpace()
        XCTAssertEqual(space, .standard)
        let seen = try await texts(spaces)
        XCTAssertEqual(seen, ["默认空间的"])
    }

    /// 进程里开着这个账号数据库的描述符数。没查找过的库只有读写连接这一个（查找连接用到才开）。
    private func openDatabases(_ account: UUID) -> Int {
        let wanted = directory(account).appendingPathComponent("inbox.sqlite3").resolvingSymlinksInPath().path
        return Self.openFiles().filter { $0.path == wanted }.count
    }

    private static func openFiles() -> [(path: String, unlinked: Bool)] {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let descriptors = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []
        return descriptors.compactMap { Int32($0) }.compactMap { fd in
            var info = stat()
            guard fstat(fd, &info) == 0, fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
            return (URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path, info.st_nlink == 0)
        }
    }

    /// 还开着、文件却已经删掉或挪进回收目录的数据库。SQLite 这时给 `SQLITE_IOERR_VNODE`（6922）。
    private func abandonedDatabases() -> [String] {
        let root = temporary.resolvingSymlinksInPath().lastPathComponent
        return Self.openFiles().filter {
            $0.path.contains(root) && $0.path.contains(".sqlite3")
                && ($0.unlinked || $0.path.contains("/trash/") || !FileManager.default.fileExists(atPath: $0.path))
        }.map(\.path)
    }

    func testAFailedConnectClosesTheAccountLibrary() async throws {
        let spaces = spaces()
        let id = await server.account(a)
        _ = try await spaces.library()
        let probe = try await spaces.probe(address: address)
        await server.refuse("PATCH devices/me", 500, "server_error")
        do {
            _ = try await spaces.signIn(probe, email: a, code: AccountsServer.code, inviteCode: nil,
                                        deviceName: "测试机", enableReminders: false)
            XCTFail("设备设置没写上不能算登录成功")
        } catch {}
        XCTAssertEqual(openDatabases(id), 0)
        _ = try await spaces.signIn(probe, email: a, code: AccountsServer.code, inviteCode: nil,
                                    deviceName: "测试机", enableReminders: false)
        let space = await spaces.currentSpace()
        XCTAssertEqual(space, .account(id))
        XCTAssertEqual(openDatabases(id), 1)
    }

    func testRestartAfterBeingKilledBetweenSteps() async throws {
        var running = spaces()
        let first = try await signIn(running, a)
        try await capture(running, "甲的")
        await closeLibraries()
        running = spaces()  // 切换已提交后重启
        let space = try await running.library().space
        XCTAssertEqual(space, first.space)

        // 退出时指针写好、目录还没删就被杀。
        let files = AccountSpaceFiles(root: root)
        try files.save(.init(current: .standard, removing: [first.accountID]))
        page(first.space).set("甲改到一半", forKey: "edit.draft.x")
        await closeLibraries()
        running = spaces()
        let after = try await running.library().space
        XCTAssertEqual(after, .standard)
        XCTAssertNil(page(first.space).string(forKey: "edit.draft.x"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory(first.accountID).path))
        XCTAssertEqual(tokens.count(first.accountID), 0)
        XCTAssertEqual(files.pointer().removing, [])
    }

    func testLostClaimReplyIsRetriedWithTheSameDeviceAndCode() async throws {
        let spaces = spaces()
        await server.loseReply("POST pairing/claim")
        await assertThrows(.offline) { try await self.signIn(spaces, self.a) }
        let space = await spaces.currentSpace()
        XCTAssertEqual(space, .standard)
        XCTAssertEqual(tokens.total, 0)
        let account = try await signIn(spaces, a)
        XCTAssertEqual(account.email, a)
        let verifications = await server.verifications, devices = await server.deviceIDs()
        XCTAssertEqual(verifications, 1, "验证码只能用一次，重试直接领取")
        XCTAssertEqual(Set(devices).count, 1)
        XCTAssertEqual(tokens.total, 1)
    }

    func testMismatchedOrUnsafeAccountIDWritesNothing() async throws {
        let spaces = spaces()
        await server.claim(returns: UUID().uuidString)
        await assertThrows(.accountMismatch) { try await self.signIn(spaces, self.a) }
        await server.claim(returns: nil)
        await server.verify(returns: "../../escape")
        await assertThrows(.invalidResponse) { try await self.signIn(spaces, self.a) }
        XCTAssertEqual(tokens.total, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("accounts").path))
        let space = await spaces.currentSpace()
        XCTAssertEqual(space, .standard)
    }

    func testAnOldServiceGetsNoCodeRequest() async throws {
        let spaces = spaces()
        for (login, platforms) in [("email", nil), ("email", ["android"]), (nil, ["ios"])] as [(String?, [String]?)] {
            await server.set(login: login, platforms: platforms)
            let probe = try await spaces.probe(address: address)
            await assertThrows(.serverNotReady) {
                try await spaces.requestEmailCode(probe, email: self.a, inviteCode: nil)
            }
            await assertThrows(.serverNotReady) {
                try await spaces.signIn(probe, email: self.a, code: AccountsServer.code, inviteCode: nil,
                                        deviceName: "", enableReminders: true)
            }
        }
        let codes = await server.codesRequested, verifications = await server.verifications
        XCTAssertEqual(codes, 0)
        XCTAssertEqual(verifications, 0)
    }

    func testLoginErrorsCarryNoSecrets() async throws {
        let spaces = spaces()
        let probe = try await spaces.probe(address: address)
        do {
            _ = try await spaces.signIn(probe, email: a, code: "999999", inviteCode: "INVITE-SECRET",
                                        deviceName: "", enableReminders: true)
            XCTFail("验证码不对")
        } catch {
            XCTAssertEqual(error as? AccountError, .loginFailed)
            for text in ["\(error)", error.localizedDescription] {
                XCTAssertFalse(text.contains("999999") || text.contains(a) || text.contains("INVITE"))
            }
        }
        await server.refuse("POST auth/email/code", 429, "rate_limited")
        await assertThrows(.rateLimited(retryAfter: 42)) {
            try await spaces.requestEmailCode(probe, email: self.a, inviteCode: nil)
        }
    }

    func testARevokedTokenKeepsEverythingUntilSigningInAgain() async throws {
        let spaces = spaces()
        try await signIn(spaces, a)
        try await capture(spaces, "撤销前记的")
        await server.revoke(a)
        let status = try await spaces.library().sync.syncNow()
        XCTAssertEqual(status.block, .needsPairing)
        let account = await spaces.signedInAccount()
        XCTAssertEqual(account?.needsSignIn, true)
        await assertThrows(.needsSignIn) { try await spaces.accountStatus() }
        let seen = try await texts(spaces)
        XCTAssertEqual(seen, ["撤销前记的"])

        try await signIn(spaces, a)  // 原地重新登录，授权要重新给
        let again = await spaces.signedInAccount()
        XCTAssertEqual(again?.needsSignIn, false)
        _ = try await spaces.library().sync.syncNow()
        let uploaded = await captured(a)
        XCTAssertEqual(uploaded, ["撤销前记的"])
    }

    // MARK: - 账号信息、导出和注销

    func testStatusIsCachedAndExportIsSaved() async throws {
        let spaces = spaces()
        let account = try await signIn(spaces, a)
        let status = try await spaces.accountStatus()
        XCTAssertEqual(status.accountID, account.accountID)
        XCTAssertEqual(status.limits.storageBytes, 1000)
        await server.setOffline(true)
        let cached = await spaces.cachedAccountStatus()
        XCTAssertEqual(cached, status)
        await server.setOffline(false)
        let file = try await spaces.exportArchive()
        XCTAssertEqual(try Data(contentsOf: file), Data("PK-synthetic".utf8))
        try await signIn(spaces, b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "换账号时删掉上一个账号的导出包")
        let other = await spaces.cachedAccountStatus()
        XCTAssertNil(other)
    }

    func testDeletionClearsTheSpaceOnlyWhenTheServerConfirms() async throws {
        let spaces = spaces()
        let account = try await signIn(spaces, a)
        try await capture(spaces, "要删的")
        await assertThrows(.confirmationMismatch) { try await spaces.deleteAccount(confirmation: "删", email: self.a) }
        await assertThrows(.confirmationMismatch) { try await spaces.deleteAccount(confirmation: "注销账号", email: self.b) }
        await server.setOffline(true)
        await assertThrows(.offline) { try await spaces.deleteAccount(confirmation: "注销账号", email: self.a) }
        await server.setOffline(false)

        await server.refuse("POST account/delete", 500, "internal_error")
        let unsure = try await spaces.deleteAccount(confirmation: "注销账号", email: a)
        XCTAssertEqual(unsure, .uncertain)
        await server.loseReply("POST account/delete", .timedOut)  // 服务器其实删掉了
        let lost = try await spaces.deleteAccount(confirmation: "注销账号", email: a)
        XCTAssertEqual(lost, .uncertain)
        let retried = try await spaces.deleteAccount(confirmation: "注销账号", email: a)
        XCTAssertEqual(retried, .uncertain, "401 不能当成已经删除")
        let kept = try await texts(spaces)
        XCTAssertEqual(kept, ["要删的"])
        XCTAssertEqual(tokens.count(account.accountID), 1)

        let second = try await signIn(spaces, b)
        _ = try share("分给乙的", space: second.space)
        let done = try await spaces.deleteAccount(confirmation: "注销账号", email: b)
        XCTAssertEqual(done, .deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory(second.accountID).path))
        XCTAssertEqual(tokens.count(second.accountID), 0)
        XCTAssertEqual(try handoff.entries(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory(account.accountID).path), "别的账号不受影响")
    }

    // MARK: - 默认空间移入

    func testAConfirmedDeletionIsRecordedBeforeTheLibraryCloses() async throws {
        let spaces = spaces()
        let account = try await signIn(spaces, a)
        let reminders = reminders, file = root.appendingPathComponent("space.json")
        let seen = temporary.appendingPathComponent("pointer-while-closing.json")
        await server.hold("POST account/delete") {
            await reminders.onNextInventory { try? FileManager.default.copyItem(at: file, to: seen) }
        }
        let result = try await spaces.deleteAccount(confirmation: "注销账号", email: a)
        XCTAssertEqual(result, .deleted)
        // 这时被杀，重启也得知道要清掉这个账号。
        let pointer = try JSONDecoder().decode(AccountSpaceFiles.Pointer.self, from: Data(contentsOf: seen))
        XCTAssertEqual(pointer.current, .standard)
        XCTAssertEqual(pointer.removing, [account.accountID])
    }

    func testLocalContentMovesOnceAndOnlyAfterConfirmation() async throws {
        var running = spaces()
        let first = try await capture(running, "登录前一", attachment: "登录前的原件", remind: true)
        try await capture(running, "登录前二")
        try await running.library().store.saveDraft(InboxDraft(text: "没写完"))
        defaults.set("改到一半", forKey: "manual.draft." + first.uuidString)
        defaults.set("版本/p3", forKey: "read.position." + first.uuidString)
        defaults.set("旧的编辑", forKey: "edit.draft." + first.uuidString)
        let original = try await running.library().store.load().items.first { $0.id == first }!.attachments[0]
        defaults.set([original.id.uuidString: "仍含位置"], forKey: "attachment.location")
        _ = try share("登录前分享的", space: .standard)

        let account = try await signIn(running, a)
        page(account.space).set("账号里更新的编辑", forKey: "edit.draft." + first.uuidString)
        let empty = try await texts(running)
        XCTAssertEqual(empty, [])
        let offered = try await running.localContentToMove()
        XCTAssertEqual(offered, LocalContent(records: 3, recordings: 0, hasDraft: true))
        try await running.postponeMovingLocalContent()
        let postponed = try await running.localContentToMove()
        XCTAssertEqual(postponed?.postponed, true)

        // 写进账号空间、还没从默认空间删掉就被杀。
        let source = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite3"), reminders: UploadReminders(),
                                          notificationPrefix: "unused.")
        let target = try await running.library()
        let record = try await source.movingRecord(first)!
        try await target.store.adoptMoved(record, from: source.mediaFiles)
        await source.close()

        let result = try await running.moveLocalContent()
        XCTAssertEqual(result, MoveResult(moved: 3, draftKept: false))
        let again = try await running.moveLocalContent()
        XCTAssertEqual(again, MoveResult())
        let moved = try await texts(running)
        XCTAssertEqual(moved, ["登录前一", "登录前二", "登录前分享的"])
        let moving = page(account.space)
        XCTAssertEqual(moving.string(forKey: "manual.draft." + first.uuidString), "改到一半")
        XCTAssertEqual(moving.string(forKey: "read.position." + first.uuidString), "版本/p3")
        XCTAssertEqual(moving.string(forKey: "edit.draft." + first.uuidString), "账号里更新的编辑")
        XCTAssertEqual(moving.dictionary(forKey: "attachment.location") as? [String: String],
                       [original.id.uuidString: "仍含位置"])
        XCTAssertNil(defaults.string(forKey: "manual.draft." + first.uuidString))
        XCTAssertNil(defaults.string(forKey: "edit.draft." + first.uuidString))
        let library = try await running.library()
        let loaded = try await library.store.load()
        XCTAssertEqual(loaded.draft.text, "没写完")
        let attachment = try XCTUnwrap(loaded.items.first { $0.id == first }?.attachments.first)
        let file = try await library.store.localMediaFile(attachment)
        XCTAssertEqual(try Data(contentsOf: file), Data("登录前的原件".utf8))
        let scheduled = await reminders.pending
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertTrue(scheduled.first!.hasPrefix("app.test.reminder.\(account.space.key)."))

        _ = try await library.sync.syncNow()
        let uploaded = await captured(a)
        XCTAssertEqual(uploaded, ["登录前一", "登录前二", "登录前分享的"])
        _ = try await running.signOut(leavingPendingOnDevice: true)
        let left = try await texts(running)
        XCTAssertEqual(left, [])
        running = spaces()
        let nothing = try await running.localContentToMove()
        XCTAssertNil(nothing)
    }

    func testAHalfDoneMoveResumesAfterRestart() async throws {
        var running = spaces()
        try await capture(running, "没移完的")
        let account = try await signIn(running, a)
        let files = AccountSpaceFiles(root: root)
        var pointer = files.pointer()
        pointer.moving = account.accountID
        try files.save(pointer)
        running = spaces()
        _ = try await running.library()
        for _ in 0..<200 where files.pointer().moving != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(files.pointer().moving)
        let moved = try await texts(running)
        XCTAssertEqual(moved, ["没移完的"])
    }

    /// 默认空间里一条记录带着对话草稿（文字和原件）。
    private func draftedRecord(_ running: AccountSpaces) async throws -> (UUID, TalkDraft) {
        let record = try await capture(running, "聊过一半")
        let library = try await running.library()
        let attachment = try await library.media.importFile(try file("对话.txt", "对话原件"), id: UUID(), kind: .file,
                                                            filename: "对话.txt", mimeType: nil)
        try await library.store.editChatDraft(record, .text("还没发出去的话"))
        let draft = try await library.store.editChatDraft(record, .attach(attachment))
        defaults.set(UUID().uuidString, forKey: "talk.todo." + UUID().uuidString)
        return (record, draft)
    }

    private func assertMoved(_ record: UUID, _ draft: TalkDraft, _ running: AccountSpaces, _ account: SignedInAccount,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let target = try await running.library()
        let moved = try await target.store.chatDraft(record)
        XCTAssertEqual(moved, draft, file: file, line: line)
        clock.advance(8 * 24 * 3600)
        let recoverable = try await target.store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [], file: file, line: line)
        let kept = await content(target.store, draft.attachments[0])
        XCTAssertEqual(kept, Data("对话原件".utf8), file: file, line: line)
        let source = try standardStore()
        let left = try await source.chatDraft(record)
        XCTAssertTrue(left.isEmpty, file: file, line: line)
        let loose = try await source.looseMedia()
        XCTAssertEqual(loose.map(\.id), [], file: file, line: line)
        XCTAssertFalse(try source.mediaFiles.availableIDs().contains(draft.attachments[0].id), file: file, line: line)
        await source.close()
        let marks = { (values: [String: Any]) in values.keys.filter { $0.hasPrefix("talk.todo.") }.count }
        XCTAssertEqual(marks(page(account.space).dictionaryRepresentation()), 1, file: file, line: line)
        XCTAssertEqual(marks(defaults.persistentDomain(forName: suite) ?? [:]), 0, file: file, line: line)
    }

    func testChatDraftsMoveWithTheirRecords() async throws {
        let running = spaces()
        let (record, draft) = try await draftedRecord(running)
        let account = try await signIn(running, a)
        _ = try await running.moveLocalContent()
        try await assertMoved(record, draft, running, account)

        // 账号里传完以后只剩没发出去的话，退出前照样要问。
        let library = try await running.library()
        _ = try await library.sync.syncNow()
        let pending = try await running.pendingUploads()
        XCTAssertTrue(pending.hasDraft)
        guard case .needsConfirmation = try await running.signOut(leavingPendingOnDevice: false) else {
            return XCTFail("还有没发出去的话")
        }
    }

    func testMovingAChatDraftResumesAfterCopyingOnlyTheFiles() async throws {
        let running = spaces()
        let (record, draft) = try await draftedRecord(running)
        let account = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        for one in draft.attachments { try target.store.mediaFiles.adopt(one.id, from: source.mediaFiles) }
        _ = try await target.store.recoverableMediaRecords()  // 只复制、没记行时被扫到
        await source.close()
        _ = try await running.moveLocalContent()
        try await assertMoved(record, draft, running, account)
    }

    func testMovingAChatDraftResumesAfterTheAccountCommitted() async throws {
        let running = spaces()
        let (record, draft) = try await draftedRecord(running)
        let account = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        let moving = try unwrapped(await source.movingRecord(record))
        try await target.store.adoptMoved(moving, from: source.mediaFiles)
        await source.close()
        _ = try await running.moveLocalContent()
        try await assertMoved(record, draft, running, account)
    }

    func testMovingAChatDraftResumesAfterTheSourceRowsWereRemoved() async throws {
        let running = spaces()
        let (record, draft) = try await draftedRecord(running)
        let account = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        let moving = try unwrapped(await source.movingRecord(record))
        try await target.store.adoptMoved(moving, from: source.mediaFiles)
        SpaceDrafts(standard: defaults, suitePrefix: suitePrefix)
            .move(record: record, attachments: moving.media.map(\.id), from: .standard, to: account.space)
        // 来源的行删了、原件文件还没删就被杀。
        try await source.forgetMoved(record, media: [])
        await source.close()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("inbox.sqlite3").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DELETE FROM media_assets", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        _ = try await running.moveLocalContent()
        try await assertMoved(record, draft, running, account)
    }

    func testAnExistingLibraryStaysInTheDefaultSpace() async throws {
        let file = root.appendingPathComponent("inbox.sqlite3")
        let old = try SQLiteInboxStore(file: file, reminders: UploadReminders(), notificationPrefix: "app.test.reminder.")
        _ = try await old.apply(.capture(id: UUID(), draft: InboxDraft(text: "升级前记的")))
        await old.close()
        let spaces = spaces()
        let library = try await spaces.library()
        XCTAssertEqual(library.space, .standard)
        let seen = try await texts(spaces)
        XCTAssertEqual(seen, ["升级前记的"])
        try await signIn(spaces, a)
        _ = try await spaces.signOut(leavingPendingOnDevice: false)
        let still = try await texts(spaces)
        XCTAssertEqual(still, ["升级前记的"])
    }

    // MARK: - 移入中途出事

    /// 默认空间的另一个连接：用来摆出「移到一半进程死了」留下的样子。
    private func standardStore() throws -> SQLiteInboxStore {
        try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite3"), reminders: UploadReminders(),
                             notificationPrefix: "unused.")
    }

    private func file(_ name: String, _ content: String) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func content(_ store: SQLiteInboxStore, _ attachment: InboxAttachment) async -> Data? {
        guard let url = try? await store.localMediaFile(attachment) else { return nil }
        return try? Data(contentsOf: url)
    }

    func testAScanAfterACrashBetweenCopyingAndRecordingKeepsTheOwner() async throws {
        let running = spaces()
        let first = try await capture(running, "带原件", attachment: "原件内容")
        _ = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        let record = try unwrapped(await source.movingRecord(first))
        for one in record.media { try target.store.mediaFiles.adopt(one.id, from: source.mediaFiles) }
        _ = try await target.store.recoverableMediaRecords()  // 只复制、没记行时被扫到
        await source.close()
        _ = try await running.moveLocalContent()
        let orphans = try await target.store.recoverableMediaRecords()
        XCTAssertEqual(orphans.count, 0, "已归属记录的原件又被当成无主")
        clock.advance(8 * 24 * 3600)
        _ = try await target.store.recoverableMediaRecords()
        let item = try unwrapped(await target.store.load().items.first { $0.id == first })
        let kept = await content(target.store, item.attachments[0])
        XCTAssertEqual(kept, Data("原件内容".utf8))
    }

    func testAScanAfterACrashKeepsDraftAndLooseOriginals() async throws {
        let running = spaces()
        let library = try await running.library()
        let drafted = try await library.media.importFile(try file("草稿.txt", "草稿原件"), id: UUID(), kind: .file,
                                                         filename: "草稿.txt", mimeType: nil)
        try await library.store.saveDraft(InboxDraft(text: "没写完", attachments: [drafted]))
        let loose = try await library.media.importFile(try file("散件.txt", "散件原件"), id: UUID(), kind: .file,
                                                       filename: "散件.txt", mimeType: nil)
        _ = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        for id in [drafted.id, loose.id] { try target.store.mediaFiles.adopt(id, from: source.mediaFiles) }
        _ = try await target.store.recoverableMediaRecords()
        await source.close()
        _ = try await running.moveLocalContent()

        clock.advance(8 * 24 * 3600)
        let recoverable = try await target.store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [], "散件过了清理期是正常清掉；草稿原件不能在这里")
        let draft = try await target.store.load().draft
        XCTAssertEqual(draft.attachments, [drafted])
        let kept = await content(target.store, drafted)
        XCTAssertEqual(kept, Data("草稿原件".utf8))
        try await target.store.saveDraft(InboxDraft(text: "接着写", attachments: [drafted]))  // 归属对才存得下
    }

    func testRedoingAMoveDoesNotBringBackWhatWasDeletedInTheAccount() async throws {
        let running = spaces()
        let first = try await capture(running, "移过又删掉", attachment: "删掉的原件")
        let library = try await running.library()
        let loose = try await library.media.importFile(try file("散件.txt", "散件原件"), id: UUID(), kind: .file,
                                                       filename: "散件.txt", mimeType: nil)
        _ = try await signIn(running, a)
        // 账号里已经写好、默认空间还没删就被杀。
        let source = try standardStore()
        let target = try await running.library()
        let record = try unwrapped(await source.movingRecord(first))
        let one = try unwrapped(await source.looseMedia().first)
        try await target.store.adoptMoved(record, from: source.mediaFiles)
        try await target.store.adoptLoose(one, from: source.mediaFiles)
        await source.close()
        let item = try unwrapped(await target.store.load().items.first { $0.id == first })
        _ = try await target.store.delete(item, removeExternalCopies: false, undoWindow: 4)
        clock.advance(60)
        try await target.store.purgeDeletions()  // 撤销期过后记录和原件一起清掉
        try await target.store.discardMedia(loose.id)
        XCTAssertFalse(try target.store.mediaFiles.availableIDs().contains(record.media[0].id))

        _ = try await running.moveLocalContent()
        let items = try await target.store.load().items
        XCTAssertEqual(items.map(\.text), [])
        let files = try target.store.mediaFiles.availableIDs()
        XCTAssertFalse(files.contains(record.media[0].id), "删掉的记录不该再落一份无主原件")
        XCTAssertFalse(files.contains(loose.id), "账号里丢掉的原件不该回来")
        let left = try await running.localContentToMove()
        XCTAssertNil(left)
    }

    func testRedoingAMoveDoesNotWriteTheDraftTwice() async throws {
        let running = spaces()
        let library = try await running.library()
        let drafted = try await library.media.importFile(try file("草稿.txt", "草稿原件"), id: UUID(), kind: .file,
                                                         filename: "草稿.txt", mimeType: nil)
        try await library.store.saveDraft(InboxDraft(text: "这句话", attachments: [drafted]))
        _ = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        let (draft, revision) = try await source.draft()
        let media = try await source.draftMedia()
        let adopted = try await target.store.adoptDraft(draft, revision: revision, media: media, from: source.mediaFiles)
        XCTAssertTrue(adopted)
        await source.close()
        _ = try await target.store.apply(.capture(id: UUID(), draft: draft))  // 账号里已经记下了

        let result = try await running.moveLocalContent()
        XCTAssertFalse(result.draftKept)
        let after = try await target.store.load()
        XCTAssertEqual(after.draft, InboxDraft())
        XCTAssertEqual(after.items.map(\.text), ["这句话"])
        let kept = await content(target.store, drafted)
        XCTAssertEqual(kept, Data("草稿原件".utf8))

        // 之后默认空间里又写了一模一样的一句，照样移得过来。
        _ = try await running.signOut(leavingPendingOnDevice: true)
        try await running.library().store.saveDraft(InboxDraft(text: "又一句"))
        _ = try await signIn(running, a)
        _ = try await running.moveLocalContent()
        let moved = try await running.library().store.load().draft
        XCTAssertEqual(moved.text, "又一句")
    }

    func testAKeptDraftCopiesNoOriginals() async throws {
        let running = spaces()
        let library = try await running.library()
        let drafted = try await library.media.importFile(try file("草稿.txt", "草稿原件"), id: UUID(), kind: .file,
                                                         filename: "草稿.txt", mimeType: nil)
        try await library.store.saveDraft(InboxDraft(text: "默认空间的草稿", attachments: [drafted]))
        _ = try await signIn(running, a)
        let target = try await running.library()
        try await target.store.saveDraft(InboxDraft(text: "账号里的草稿"))
        let result = try await running.moveLocalContent()
        XCTAssertTrue(result.draftKept)
        XCTAssertFalse(try target.store.mediaFiles.availableIDs().contains(drafted.id))
    }

    func testMovingNeverChangesAnOwnedRow() async throws {
        let running = spaces()
        let library = try await running.library()
        let loose = try await library.media.importFile(try file("散件.txt", "散件原件"), id: UUID(), kind: .file,
                                                       filename: "散件.txt", mimeType: nil)
        _ = try await signIn(running, a)
        let source = try standardStore()
        let target = try await running.library()
        try target.store.mediaFiles.adopt(loose.id, from: source.mediaFiles)
        _ = try await target.store.recoverableMediaRecords()
        try await target.store.saveDraft(InboxDraft(text: "账号里先用上了", attachments: [loose]))
        await source.close()
        _ = try await running.moveLocalContent()
        let owner = try await target.store.mediaRecord(loose.id)?.owner
        XCTAssertEqual(owner, "draft")
    }

    // MARK: - 反复切换

    /// 切换的同时不停读、查、同步、移入。返回遇到过的错误。
    private static func churn(_ spaces: AccountSpaces, _ file: URL, _ date: Date) async -> [String] {
        let jobs: [@Sendable () async throws -> Void] = [
            {  // 记一条带原件和提醒的，切换时多半落在半路
                let library = try await spaces.library()
                let original = try await library.media.importFile(file, id: UUID(), kind: .file,
                                                                  filename: "半路.txt", mimeType: nil)
                _ = try await library.store.apply(.capture(id: UUID(), draft: InboxDraft(
                    text: "半路记的", reminderAt: date, attachments: [original])))
            },
            { _ = try await spaces.library().store.load() },
            { _ = try await spaces.library().store.search("条") },
            { _ = try await spaces.library().sync.syncNow() },
            { _ = try await spaces.localContentToMove() },
            { _ = try await spaces.pendingUploads() },
            { _ = try await spaces.library().media.recoverableMedia() },
            { _ = try await spaces.accountStatus() }
        ]
        return await withTaskGroup(of: [String].self) { group in
            for job in jobs {
                group.addTask {
                    var seen: [String] = []
                    for _ in 0..<6 {
                        do { try await job() } catch { seen.append(String(describing: error)) }
                        await Task.yield()
                    }
                    return seen
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    func testRepeatedSwitchingNeverRemovesAnOpenLibrary() async throws {
        // 先确认检查办法认得出这种情况：开着库删掉目录。
        let probe = temporary.appendingPathComponent("selfcheck", isDirectory: true)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        let held = try SQLiteInboxStore(file: probe.appendingPathComponent("inbox.sqlite3"), reminders: UploadReminders(),
                                        notificationPrefix: "unused.")
        try FileManager.default.removeItem(at: probe)
        XCTAssertFalse(abandonedDatabases().isEmpty)
        await held.close()
        XCTAssertEqual(abandonedDatabases(), [])

        let spaces = spaces()
        let file = temporary.appendingPathComponent("半路.txt")
        try Data("半路原件".utf8).write(to: file)
        var errors: [String: Int] = [:]
        var removed = 0
        for round in 0..<240 {
            try await capture(spaces, "默认第 \(round) 条", attachment: "默认原件 \(round)")
            let email = round % 5 < 3 ? a : b
            let account = try await signIn(spaces, email)
            try await capture(spaces, "账号第 \(round) 条", attachment: "账号原件 \(round)")
            async let noise = Self.churn(spaces, file, clock.read().addingTimeInterval(86_400))
            // 查待传时的 `localContentToMove` 不占独占位，移入和退出要占。
            if round % 2 == 0 { _ = try await spaces.moveLocalContent() }
            switch round % 4 {
            case 0:
                _ = try await spaces.signOut(leavingPendingOnDevice: true)
            case 1:
                _ = try? await spaces.library().sync.syncNow()
                if case .needsConfirmation = try await spaces.signOut(leavingPendingOnDevice: false) {
                    _ = try await spaces.signOut(leavingPendingOnDevice: true)
                }
            case 2:
                let result = try await spaces.deleteAccount(confirmation: "注销账号", email: email)
                XCTAssertEqual(result, .deleted)
            default:
                try await signIn(spaces, email == a ? b : a)  // 不退出直接换账号
                _ = try await spaces.signOut(leavingPendingOnDevice: true)
            }
            for error in await noise { errors[error, default: 0] += 1 }
            if !FileManager.default.fileExists(atPath: directory(account.accountID).path) { removed += 1 }
            XCTAssertEqual(abandonedDatabases(), [], "第 \(round) 轮")
        }
        print("切换压力：删掉账号目录 \(removed) 次；后台操作遇到的错误 \(errors.sorted { $0.key < $1.key })")
        XCTAssertGreaterThan(removed, 0)
        XCTAssertEqual(errors.keys.filter { $0.contains("database") || $0.contains("damaged") }, [])
    }

    // MARK: - 页面草稿

    func testPageDraftsCountAsPendingAndGoWhenTheAccountIsCleared() async throws {
        let spaces = spaces()
        let account = try await signIn(spaces, a)
        let item = try await capture(spaces, "传完的")
        _ = try await spaces.library().sync.syncNow()
        let local = page(account.space)
        local.set("记录已经不在的草稿", forKey: "manual.draft." + UUID().uuidString)
        local.set(true, forKey: "manual.draft." + item.uuidString + ".partial")
        let nothing = try await spaces.pendingUploads()
        XCTAssertTrue(nothing.isEmpty)

        for key in ["ask.draft", "ask.draft.scoped", "edit.draft." + item.uuidString, "manual.draft." + item.uuidString] {
            local.set("没发出去", forKey: key)
            let pending = try await spaces.pendingUploads()
            XCTAssertEqual(pending, PendingUploads(hasDraft: true), key)
            let result = try await spaces.signOut(leavingPendingOnDevice: false)
            XCTAssertEqual(result, .needsConfirmation(pending), key)
            local.removeObject(forKey: key)
        }
        local.set("没问出去", forKey: "ask.draft")
        let kept = try await spaces.signOut(leavingPendingOnDevice: true)
        XCTAssertEqual(kept, .signedOut(keptOnDevice: true))
        XCTAssertEqual(page(account.space).string(forKey: "ask.draft"), "没问出去")

        try await signIn(spaces, a)
        page(account.space).removeObject(forKey: "ask.draft")
        let clean = try await spaces.signOut(leavingPendingOnDevice: false)
        XCTAssertEqual(clean, .signedOut(keptOnDevice: false))
        XCTAssertNil(page(account.space).object(forKey: "manual.draft." + item.uuidString + ".partial"))

        let other = try await signIn(spaces, b)
        page(other.space).set("要注销的", forKey: "ask.draft")
        _ = try await spaces.deleteAccount(confirmation: "注销账号", email: b)
        XCTAssertNil(page(other.space).object(forKey: "ask.draft"))
    }

    // MARK: - 服务错误码

    func testStorageFullKeepsTheOriginalAndOnlyRetriesByHand() async throws {
        let spaces = spaces()
        try await signIn(spaces, a)
        try await capture(spaces, "带原件", attachment: "很大的原件")
        try await capture(spaces, "纯文字")
        await server.refuse("PATCH attachments", 413, "storage_full")
        let sync = try await spaces.library().sync
        let status = try await sync.syncNow()
        let held = try XCTUnwrap(status.pending.first { $0.canRetry })
        XCTAssertEqual(held.state, .rejected(ServiceErrorCode.message(for: "storage_full")!))
        let uploaded = await captured(a)
        XCTAssertEqual(uploaded, ["带原件", "纯文字"], "一条放不下不挡别的")
        _ = try await sync.syncNow()
        let attempts = await server.requests.filter { $0 == "PATCH attachments" }.count
        XCTAssertEqual(attempts, 1, "不自动重试")
        let pending = try await spaces.pendingUploads()
        XCTAssertEqual(pending.attachments, 1)
        let after = try await sync.retryPending(held.id)
        XCTAssertEqual(after.pending, [])
        let chunks = await server.library(a).chunks
        XCTAssertEqual(chunks.reduce(0) { $0 + $1.2 }, Data("很大的原件".utf8).count)
    }
}
