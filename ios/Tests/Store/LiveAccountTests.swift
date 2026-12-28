import XCTest
@testable import Fubiao

private final class SkippingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    func read() -> Date { lock.withLock { Date().addingTimeInterval(offset) } }
    func skip(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
}

/// 真实 HTTP；指定路径的下一条回应丢掉（请求照常到达服务器）。
private actor Dropping: SyncTransport {
    private let real = HTTPSyncTransport()
    private var drop: String?

    func lose(_ path: String) { drop = path }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let answer = try await exchange(request)
        return (answer.data, answer.status)
    }
    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
        let answer = try await real.exchange(request)
        if let drop, request.url?.path == drop {
            self.drop = nil
            throw URLError(.networkConnectionLost)
        }
        return answer
    }
    func download(_ request: URLRequest, to destination: URL) async throws -> Int {
        try await real.download(request, to: destination)
    }
}

/// 只对本机隔离的多用户服务端跑。验证码由本地 SMTP 替身写进 FUBIAO_LIVE_MAIL 目录。
///   FUBIAO_LIVE_ACCOUNTS=http://127.0.0.1:PORT FUBIAO_LIVE_MAIL=DIR FUBIAO_LIVE_INVITES=A,B swift test --filter LiveAccountTests
final class LiveAccountTests: XCTestCase {
    func testAccountsAgainstRealMultiUserServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["FUBIAO_LIVE_ACCOUNTS"], let mail = env["FUBIAO_LIVE_MAIL"],
              let invites = env["FUBIAO_LIVE_INVITES"]?.split(separator: ",").map(String.init), invites.count == 2 else {
            throw XCTSkip("needs an isolated local multi-user server")
        }
        XCTAssertTrue(address.hasPrefix("http://127.0.0.1:"))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let clock = SkippingClock(), transport = Dropping()
        let a = "a-\(UUID().uuidString.prefix(8))@example.invalid".lowercased()
        let b = "b-\(UUID().uuidString.prefix(8))@example.invalid".lowercased()

        /// 一个目录就是一台手机。
        func phone(_ name: String) throws -> AccountSpaces {
            let root = temporary.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let tokens = TokenShelf()
            var environment = SpaceEnvironment(root: root, appID: "app.live", reminders: ShelfReminders(),
                                               credentials: { TokenShelf.Credentials(shelf: tokens, account: $0) },
                                               temporary: root.appendingPathComponent("tmp"))
            environment.transport = transport
            environment.engine = { UnavailableRecordingEngine() }
            environment.defaults = UserDefaults(suiteName: root.appendingPathComponent("standard").path)!
            environment.suitePrefix = root.appendingPathComponent("space.").path
            environment.allowLoopback = true
            environment.now = { clock.read() }
            return AccountSpaces(environment)
        }

        func signIn(_ spaces: AccountSpaces, _ email: String, invite: String? = nil,
                    loseClaim: Bool = false) async throws -> SignedInAccount {
            let file = URL(fileURLWithPath: mail).appendingPathComponent("code-" + email)
            try? FileManager.default.removeItem(at: file)
            let server = try await spaces.probe(address: address)
            XCTAssertEqual(server.login, .email)
            do {
                _ = try await spaces.requestEmailCode(server, email: email, inviteCode: invite)
            } catch AccountError.rateLimited(let seconds) where invite == nil && (1...60).contains(seconds) {
                // 甲在原机和第二台手机上接连登录。测试时钟只影响本机，服务端按真实时间限频。
                try await Task.sleep(for: .seconds(seconds + 1))
                _ = try await spaces.requestEmailCode(server, email: email, inviteCode: invite)
            }
            var code: String?
            for _ in 0..<200 where code == nil {
                code = try? String(contentsOf: file, encoding: .utf8)
                if code == nil { try await Task.sleep(for: .milliseconds(50)) }
            }
            let received = try XCTUnwrap(code, "没收到验证码邮件")
            func attempt() async throws -> SignedInAccount {
                try await spaces.signIn(server, email: email, code: received, inviteCode: invite,
                                        deviceName: "联调", enableReminders: false)
            }
            if loseClaim {
                await transport.lose("/v1/pairing/claim")
                do {
                    _ = try await attempt()
                    XCTFail("回应丢了应当报错")
                } catch { XCTAssertEqual(error as? AccountError, .offline) }
            }
            return try await attempt()
        }

        func capture(_ spaces: AccountSpaces, _ draft: InboxDraft) async throws {
            _ = try await spaces.library().store.apply(.capture(id: UUID(), draft: draft))
            clock.skip(30)  // operations wait out the receipt window before they are sent
        }

        let first = try phone("one")
        let account = try await signIn(first, a, invite: invites[0], loseClaim: true)
        var library = try await first.library()
        _ = try await library.sync.setAuthorization(.allowStorageOnly)
        let source = temporary.appendingPathComponent("合成原件.bin")
        try Data((0..<(1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: source)
        let attachment = try await library.media.importFile(source, id: UUID(), kind: .file, filename: nil, mimeType: nil)
        try await capture(first, InboxDraft(text: "甲已传", attachments: [attachment]))
        var status = try await library.sync.syncNow()
        XCTAssertEqual(status.pending, [], "\(String(describing: status.block))")

        let quota = try await first.accountStatus()
        XCTAssertEqual(quota.email, a)
        XCTAssertGreaterThanOrEqual(quota.used.storageBytes, 1024 * 1024)
        XCTAssertGreaterThan(quota.limits.storageBytes, quota.used.storageBytes)
        let archive = try await first.exportArchive()
        XCTAssertEqual(try Data(contentsOf: archive).prefix(2), Data("PK".utf8))

        try await capture(first, InboxDraft(text: "甲待传"))
        guard case .needsConfirmation = try await first.signOut(leavingPendingOnDevice: false) else {
            return XCTFail("有未传内容时要先问")
        }
        let kept = try await first.signOut(leavingPendingOnDevice: true)
        XCTAssertEqual(kept, .signedOut(keptOnDevice: true))

        let other = try await signIn(first, b, invite: invites[1])
        XCTAssertNotEqual(other.accountID, account.accountID)
        library = try await first.library()
        _ = try await library.sync.setAuthorization(.allowStorageOnly)
        status = try await library.sync.syncNow()
        XCTAssertNil(status.block)
        let theirs = try await library.store.load().items
        XCTAssertEqual(theirs, [])
        let removed = try await first.deleteAccount(confirmation: "注销账号", email: b)
        XCTAssertEqual(removed, .deleted)

        let again = try await signIn(first, a)
        XCTAssertEqual(again.accountID, account.accountID)
        library = try await first.library()
        status = try await library.sync.syncNow()
        XCTAssertEqual(status.pending, [], "\(String(describing: status.block))")

        let second = try phone("two")
        _ = try await signIn(second, a)
        let another = try await second.library()
        _ = try await another.sync.setAuthorization(.allowStorageOnly)
        _ = try await another.sync.syncNow()
        let pulled = try await another.store.load().items.map(\.text).sorted()
        XCTAssertEqual(pulled, ["甲已传", "甲待传"], "服务器上每条只有一份")

        let gone = try await first.deleteAccount(confirmation: "注销账号", email: a)
        XCTAssertEqual(gone, .deleted)
        let revoked = try await another.sync.syncNow()
        XCTAssertEqual(revoked.block, .needsPairing)
        let stale = await second.signedInAccount()
        XCTAssertEqual(stale?.needsSignIn, true)
        let remaining = try await another.store.load().items.count
        XCTAssertEqual(remaining, 2, "令牌失效不清本机")
    }
}
