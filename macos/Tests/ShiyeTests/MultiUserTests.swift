import CryptoKit
import Foundation
import UserNotifications
import XCTest
@testable import Shiye

final class MultiUserTests: XCTestCase {
    private func tempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-mu-\(UUID().wire)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - 1. 旧版升级与单人模式兼容

    @MainActor
    func testLegacyDefaultSpaceUpgradesInPlaceWithoutRePair() throws {
        let root = try tempRoot()
        let deviceId = UUID()
        let audioId = UUID()
        let entryId = UUID()

        // 模拟升级前遗留数据：没有 active-space.json、没有 accountId 字段、旧版 device-auth.json 也不含 accountId。
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Audio"), withIntermediateDirectories: true)
        try Data([0x11, 0x22, 0x33]).write(to: root.appendingPathComponent("Audio/\(audioId.wire).m4a"))

        var legacyEntry = Entry.capture("旧版未传记录", kind: .task, audioId: audioId)
        legacyEntry.id = entryId
        legacyEntry.reminder = Reminder(status: .scheduled, date: Date().addingTimeInterval(3600))
        var legacyLib = Library()
        legacyLib.entries = [legacyEntry]
        legacyLib.intents = [Intent(action: .upsert, entryId: entryId, entry: legacyEntry, previous: nil)]
        legacyLib.settings.server = "http://127.0.0.1:18741"
        legacyLib.settings.serverId = "legacy-single-server"
        legacyLib.settings.deviceId = deviceId
        legacyLib.settings.localNotifications = true
        try JSONEncoder().encode(legacyLib).write(to: root.appendingPathComponent("library.json"))

        // 旧格式 Credentials JSON（不含 accountId）
        let legacyAuth = #"{"server":"http://127.0.0.1:18741","token":"shy_legacy_single_token"}"#
        try Data(legacyAuth.utf8).write(to: root.appendingPathComponent("device-auth.json"))

        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(session.store.directory.standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(session.store.connectMode, .selfHosted)
        XCTAssertTrue(session.store.connected)
        XCTAssertNotNil(session.store.api)
        XCTAssertEqual(session.store.credentials?.token, "shy_legacy_single_token")
        XCTAssertNil(session.store.credentials?.accountId)
        XCTAssertEqual(session.store.entries.map(\.originalText), ["旧版未传记录"])
        XCTAssertEqual(session.store.library.intents.count, 1)
        XCTAssertEqual(session.store.current?.reminder?.status, .scheduled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.store.audioURL(audioId).path))
    }

    @MainActor
    func testSingleUserHealthOmitsLoginMethodAndClaimOmitsAccountIsolation() async throws {
        let root = try tempRoot()
        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            // 旧版单人服务端：health 没有 login_method 字段（probeServer + completeLogin 各查一次）
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": "single-srv-1"]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": "single-srv-1"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: [
                    "token": "shy_single_tok",
                    "server_id": "single-srv-1",
                    "device": ["is_primary_reminder": true],
                  ]),
        ])

        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        let health = try await session.probeServer(fixture.url)
        XCTAssertEqual(health.loginMethod, .pairing)

        let space = try await session.completeLogin(server: fixture.url, pairingCode: "ABCD-1234",
                                                    deviceName: "Test Mac")
        XCTAssertEqual(space, .default)
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(session.store.credentials?.token, "shy_single_tok")
        XCTAssertNil(session.store.credentials?.accountId)
        XCTAssertNil(session.store.library.settings.accountId)

        let claimReq = try XCTUnwrap(fixture.requests().first { $0.path == "/v1/pairing/claim" })
        let claimBody = try XCTUnwrap(claimReq.jsonBody)
        XCTAssertNil(claimBody["account_isolation"], "单人服务绝不能发送 account_isolation 字段")
    }

    // MARK: - 2. 账号甲切换到账号乙再换回甲：数据、队列、附件、草稿、通知、浮窗彻底隔离

    @MainActor
    func testSwitchAccountAIsolatesDataDraftsAttachmentsRemindersAndRestoresOnReturn() async throws {
        let root = try tempRoot()
        let serverId = "multi-srv-1"
        let accountA = UUID().wire
        let accountB = UUID().wire
        let tokenA1 = "shy_acctA_token_1"
        let tokenA2 = "shy_acctA_token_2"
        let tokenB = "shy_acctB_token_1"

        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            // 账号 A 登录（switchTo 会先刷新设备通知状态，随后 refreshAccount 拉取账号信息）
            .init(method: "POST", path: "/v1/auth/email/code", status: 202,
                  body: ["status": "accepted", "expires_in": 600]),
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "AAAA-1111", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=AAAA-1111", "account_id": accountA]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": serverId, "login_method": "email"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": tokenA1, "server_id": serverId, "account_id": accountA,
                         "device": ["is_primary_reminder": true]]),
            .init(method: "PATCH", path: "/v1/devices/me", status: 200,
                  body: ["is_primary_reminder": true]),
            .init(method: "GET", path: "/v1/devices", status: 200,
                  body: ["devices": [["is_current": true, "is_primary_reminder": true, "notification_permission": "granted"]]]),
            .init(method: "GET", path: "/v1/account", status: 200,
                  body: Self.accountJSON(id: accountA, email: "a@example.com", plan: "体验")),
            // 账号 A 登记系统通知回报
            .init(method: "POST", path: "/v1/reminders/", status: 200,
                  body: ["id": UUID().wire, "status": "scheduled"]),

            // 账号 B 登录（同一台服务器、相同 server_id）
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "BBBB-2222", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=BBBB-2222", "account_id": accountB]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": serverId, "login_method": "email"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": tokenB, "server_id": serverId, "account_id": accountB,
                         "device": ["is_primary_reminder": true]]),
            .init(method: "PATCH", path: "/v1/devices/me", status: 200,
                  body: ["is_primary_reminder": true]),
            .init(method: "GET", path: "/v1/devices", status: 200,
                  body: ["devices": [["is_current": true, "is_primary_reminder": true, "notification_permission": "granted"]]]),
            .init(method: "GET", path: "/v1/account", status: 200,
                  body: Self.accountJSON(id: accountB, email: "b@example.com", plan: "标准")),

            // 账号 B 同步：capabilities + 上传 B 条目 + 拉取空变更
            .init(method: "GET", path: "/v1/capabilities", status: 200,
                  body: ["ai": ["available": false], "knowledge": []]),
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "乙的记录", "raw_text": "乙的记录", "version": 1]]),
            .init(method: "GET", path: "/v1/sync/changes", status: 200,
                  body: ["next_cursor": "b.1", "changes": [], "has_more": false]),

            // 换回账号 A 登录
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "AAAA-3333", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=AAAA-3333", "account_id": accountA]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": serverId, "login_method": "email"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": tokenA2, "server_id": serverId, "account_id": accountA,
                         "device": ["is_primary_reminder": true]]),
            .init(method: "PATCH", path: "/v1/devices/me", status: 200,
                  body: ["is_primary_reminder": true]),
            .init(method: "GET", path: "/v1/devices", status: 200,
                  body: ["devices": [["is_current": true, "is_primary_reminder": true, "notification_permission": "granted"]]]),
            .init(method: "GET", path: "/v1/account", status: 200,
                  body: Self.accountJSON(id: accountA, email: "a@example.com", plan: "体验")),

            // 账号 A 同步上传之前保留的未传记录（2 条）
            .init(method: "GET", path: "/v1/capabilities", status: 200,
                  body: ["ai": ["available": false], "knowledge": []]),
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "甲的未传文本", "raw_text": "甲的未传文本", "version": 1]]),
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "甲带附件的笔记", "raw_text": "甲带附件的笔记", "version": 1]]),
            .init(method: "GET", path: "/v1/attachments/", status: 200,
                  body: ["state": "pending", "uploaded_bytes": 0]),
            .init(method: "PATCH", path: "/v1/attachments/", status: 200,
                  body: ["state": "ready", "uploaded_bytes": 5]),
            .init(method: "GET", path: "/v1/sync/changes", status: 200,
                  body: ["next_cursor": "a.2", "changes": [], "has_more": false]),
        ])

        let notifications = MultiUserNotificationCenter()
        notifications.shown = ["other-app-notice"]
        var panelClosedCount = 0

        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts(),
                                     notificationScheduler: notifications)
        session.onBeforeSpaceSwitch = { panelClosedCount += 1 }

        // 请求验证码 + 登录甲
        let codeReceipt = try await session.requestEmailCode(server: fixture.url, email: "a@example.com")
        XCTAssertEqual(codeReceipt.status, "accepted")
        let spaceA = try await session.loginWithEmail(server: fixture.url, email: "a@example.com",
                                                      code: "123456", deviceName: "Mac A")
        XCTAssertEqual(spaceA, .account(accountA))
        XCTAssertEqual(session.store.accountInfo?.plan, "体验")
        let deviceIdA = try XCTUnwrap(session.store.library.settings.deviceId)

        // 核对多用户 claim 带上了 account_isolation: true
        let firstClaim = try XCTUnwrap(fixture.requests().first { $0.path == "/v1/pairing/claim" })
        XCTAssertEqual(firstClaim.jsonBody?["account_isolation"] as? Bool, true)

        // 甲在本机留下：已同步待办+已登记系统通知、未传文本、带附件的未传笔记、未发送的浮窗草稿、详情追问/正文草稿、未入库录音草稿、快照缓存、临时打开目录
        session.store.updateSettings { $0.localNotifications = true }
        let syncedTaskId = UUID()
        let dueA = Date().addingTimeInterval(7200)
        var syncedTaskA = Entry(id: syncedTaskId, kind: .task, title: "甲的已同步提醒", originalText: "甲的已同步提醒", version: 1)
        syncedTaskA.reminder = Reminder(status: .scheduled, date: dueA, id: UUID(), version: 1, planVersion: 1)
        _ = session.store.transaction { db in
            db.entries.append(syncedTaskA)
            db.settings.readBackfilled = true
        }
        await session.store.refreshNotifications(using: notifications)
        let keyA = try XCTUnwrap(Store.notificationKey(syncedTaskA))
        XCTAssertTrue(notifications.requests.keys.contains(keyA))

        XCTAssertTrue(session.store.capture("甲的未传文本", kind: .note, audioId: nil, thoughtful: false))
        let attA = try MediaImport.saveBlob(data: Data([1, 2, 3, 4, 5]), kind: "file",
                                            filename: "secret-a.txt", mimeType: "text/plain", into: session.store)
        XCTAssertTrue(session.store.capture("甲带附件的笔记", kind: .note, audioId: nil, attachments: [attA], thoughtful: false))

        let draftAudioA = UUID()
        try Data([9, 8, 7]).write(to: session.store.audioURL(draftAudioA))
        session.voice.audioId = draftAudioA
        session.captureDraft.text = "甲还没发的浮窗草稿"
        session.detailDrafts.replies[syncedTaskId] = DetailDrafts.Reply(text: "甲的追问草稿")
        session.detailDrafts.edits[syncedTaskId] = "甲的正文草稿"
        session.store.hydratedSnapshots.insert("snap-a")
        let tempOpen = try Clipboard.namedCopy(of: session.store.attachmentURL(attA.id), for: attA,
                                               isolatedUnder: session.store.directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempOpen.path))

        // 切换到乙
        let spaceB = try await session.loginWithEmail(server: fixture.url, email: "b@example.com",
                                                      code: "654321", deviceName: "Mac B")
        XCTAssertEqual(spaceB, .account(accountB))
        XCTAssertEqual(session.activeSpace, .account(accountB))
        XCTAssertEqual(panelClosedCount, 2) // default->A, A->B

        // 核对乙的内存、界面状态、草稿、语音草稿、通知、临时文件里完全没有甲的东西
        XCTAssertTrue(session.store.entries.isEmpty)
        XCTAssertTrue(session.store.library.intents.isEmpty)
        XCTAssertTrue(session.captureDraft.text.isEmpty)
        XCTAssertTrue(session.detailDrafts.replies.isEmpty)
        XCTAssertTrue(session.detailDrafts.edits.isEmpty)
        XCTAssertNil(session.voice.audioId)
        XCTAssertTrue(session.store.hydratedSnapshots.isEmpty)
        XCTAssertFalse(notifications.requests.keys.contains(keyA))
        XCTAssertEqual(notifications.shown, ["other-app-notice"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempOpen.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.store.attachmentURL(attA.id).path))
        XCTAssertEqual(session.store.accountInfo?.plan, "标准")

        // 乙收录一条记录并同步：发给服务器的请求里绝无甲的内容
        XCTAssertTrue(session.store.capture("乙的记录", kind: .note, audioId: nil, thoughtful: false))
        _ = session.store.transaction { $0.settings.readBackfilled = true }
        await session.store.sync()
        XCTAssertTrue(session.store.library.intents.isEmpty)

        let requestsWithBToken = try fixture.requests().filter { $0.authorization == "Bearer \(tokenB)" }
        let bItemsPosts = requestsWithBToken.filter { $0.method == "POST" && $0.path == "/v1/items" }
        XCTAssertEqual(bItemsPosts.count, 1)
        XCTAssertEqual(bItemsPosts.first?.jsonBody?["text"] as? String, "乙的记录")
        XCTAssertFalse(requestsWithBToken.contains { ($0.rawBody ?? "").contains("甲") })

        // 换回甲：未传内容、附件、草稿、录音草稿、通知全部恢复，并且未传内容能上传上去
        let backToA = try await session.loginWithEmail(server: fixture.url, email: "a@example.com",
                                                       code: "999999", deviceName: "Mac A")
        XCTAssertEqual(backToA, .account(accountA))
        XCTAssertEqual(session.store.library.settings.deviceId, deviceIdA, "同一台 Mac 换回甲应沿用原 device_id")
        XCTAssertEqual(session.captureDraft.text, "甲还没发的浮窗草稿")
        XCTAssertEqual(session.detailDrafts.replies[syncedTaskId]?.text, "甲的追问草稿")
        XCTAssertEqual(session.detailDrafts.edits[syncedTaskId], "甲的正文草稿")
        XCTAssertEqual(session.voice.audioId, draftAudioA)
        XCTAssertTrue(notifications.requests.keys.contains(keyA))
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.store.attachmentURL(attA.id).path))
        XCTAssertEqual(session.store.entries.count, 3)
        XCTAssertEqual(session.store.library.intents.count, 2)

        await session.store.sync()
        XCTAssertTrue(session.store.library.intents.isEmpty, session.store.syncStatus ?? "sync failed")
        let requestsWithAToken = try fixture.requests().filter { $0.authorization == "Bearer \(tokenA2)" }
        let uploadedTexts = requestsWithAToken
            .filter { $0.method == "POST" && $0.path == "/v1/items" }
            .compactMap { $0.jsonBody?["text"] as? String }
        XCTAssertEqual(Set(uploadedTexts), ["甲的未传文本", "甲带附件的笔记"])
    }

    // MARK: - 3. 验证接口与认领接口 account_id 不一致时绝不写入任何数据

    @MainActor
    func testVerifyAndClaimAccountIdMismatchWritesNothing() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let accountB = UUID().wire
        let accountC = UUID().wire

        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "BBBB-1111", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=BBBB-1111", "account_id": accountB]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": "srv-1", "login_method": "email"]),
            // 认领返回的 account_id 与验证接口不一致！
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": "shy_mismatch_tok", "server_id": "srv-1", "account_id": accountC,
                         "device": ["is_primary_reminder": true]]),
        ])

        // 先在空间 A 落好数据
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        try await session.switchTo(.account(accountA))
        XCTAssertTrue(session.store.capture("甲的本地记录", kind: .note, audioId: nil, thoughtful: false))

        do {
            _ = try await session.loginWithEmail(server: fixture.url, email: "b@example.com",
                                                 code: "123456", deviceName: "Mac")
            XCTFail("account_id 不一致应当失败")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .accountMismatch)
        }

        // 核对空间指针、目录与内容完全没被动过
        XCTAssertEqual(session.activeSpace, .account(accountA))
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), .account(accountA))
        XCTAssertFalse(FileManager.default.fileExists(atPath: AccountSpaceID.account(accountB).directory(under: root).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: AccountSpaceID.account(accountC).directory(under: root).path))
        XCTAssertEqual(session.store.entries.map(\.originalText), ["甲的本地记录"])
    }

    // MARK: - 4. 空间绑定锁：绝不能用别的账号令牌同步已绑定空间

    @MainActor
    func testLateEmailVerificationCannotClaimAfterSwitchingSpaces() async throws {
        let root = try tempRoot()
        let account = UUID().wire
        let target = AccountSpaceID.account(UUID().wire)
        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201, delay: 0.5,
                  body: ["code": "DEMO-0000", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=DEMO-0000", "account_id": account]),
        ])
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        let login = Task {
            try await session.loginWithEmail(server: fixture.url, email: "receiver@example.invalid",
                                             code: "123456", deviceName: "Mac")
        }
        while !session.authenticating { await Task.yield() }
        do {
            _ = try await session.completeLogin(server: fixture.url, pairingCode: "OTHER-0000", deviceName: "Mac")
            XCTFail("已有验证码请求在途时不能再认领配对码")
        } catch is SpaceDeactivatedError {}

        try await session.switchTo(target)
        do {
            _ = try await login.value
            XCTFail("迟到的验证码响应不能切走新空间")
        } catch is SpaceDeactivatedError {}
        XCTAssertEqual(session.activeSpace, target)
        XCTAssertEqual(try fixture.requests().map(\.path), ["/v1/auth/email/verify"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: AccountSpaceID.account(account).directory(under: root).path))
    }

    @MainActor
    func testActiveSpacePointerPermissionsAndFailedReplacement() async throws {
        let root = try tempRoot()
        let target = AccountSpaceID.account(UUID().wire)
        let file = ActiveSpacePointer.fileURL(under: root)
        try ActiveSpacePointer.write(.default, under: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try ActiveSpacePointer.write(target, under: root)
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), target)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        do {
            try await session.switchTo(target)
            XCTFail("指针目标是目录时不能完成替换")
        } catch {
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
        }
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertTrue(session.store.isActiveSpace)
        XCTAssertTrue(session.store.capture("指针替换失败后还能保存", kind: .note, audioId: nil, thoughtful: false))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix(".active-space-") })
    }

    @MainActor
    func testSpaceBoundToAccountRejectsForeignToken() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let accountB = UUID().wire
        let dirA = AccountSpaceID.account(accountA).directory(under: root)
        let deviceId = UUID()

        let storeA = Store(directory: dirA, isolated: true, expectedAccountId: accountA)
        _ = storeA.transaction {
            $0.settings.server = "http://127.0.0.1:18741"
            $0.settings.serverId = "srv-1"
            $0.settings.accountId = accountA
            $0.settings.deviceId = deviceId
            $0.entries = [Entry.capture("只属于账号甲的记录", kind: .note, audioId: nil)]
        }
        // 强行写入账号 B 的令牌
        try CredentialStorage.save(Credentials(token: "shy_token_B", server: "http://127.0.0.1:18741", accountId: accountB),
                                   id: deviceId, directory: dirA)

        // 重开空间 A 时拒绝加载错配令牌，api 为 nil
        let reopenedA = Store(directory: dirA, isolated: true, expectedAccountId: accountA)
        XCTAssertNil(reopenedA.credentials)
        XCTAssertNil(reopenedA.api)
        XCTAssertTrue(reopenedA.authBlocked)

        // 即使在内存强塞 B 的凭证，Store.api 仍返回 nil
        reopenedA.authBlocked = false
        reopenedA.credentials = Credentials(token: "shy_token_B", server: "http://127.0.0.1:18741", accountId: accountB)
        XCTAssertNil(reopenedA.api)

        // 用错误的 expectedAccountId 打开空间 A，进入只读保护
        let wrongExpected = Store(directory: dirA, isolated: true, expectedAccountId: accountB)
        XCTAssertNotNil(wrongExpected.storageError)
        XCTAssertTrue(wrongExpected.entries.isEmpty)
        XCTAssertNil(wrongExpected.api)
        XCTAssertFalse(wrongExpected.capture("禁止写入", kind: .note, audioId: nil, thoughtful: false))
        XCTAssertEqual(reopenedA.entries.map(\.originalText), ["只属于账号甲的记录"])

        // 默认空间也绝不能使用带 accountId 的多用户令牌
        let defaultStore = Store(directory: root, isolated: true, expectedAccountId: nil)
        _ = defaultStore.transaction {
            $0.settings.server = "http://127.0.0.1:18741"
            $0.settings.deviceId = UUID()
        }
        defaultStore.credentials = Credentials(token: "shy_token_A", server: "http://127.0.0.1:18741", accountId: accountA)
        XCTAssertNil(defaultStore.api)
    }

    // MARK: - 5. 切换中途中断：重启后只处在旧空间或新空间，绝不混合

    @MainActor
    func testInterruptedSwitchLeavesCleanOldOrNewSpaceAfterRestart() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let accountB = UUID().wire

        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "BBBB-1111", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=BBBB-1111", "account_id": accountB]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": "srv-1", "login_method": "email"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": "shy_tok_b", "server_id": "srv-1", "account_id": accountB,
                         "device": ["is_primary_reminder": true]]),
            .init(method: "POST", path: "/v1/auth/email/verify", status: 201,
                  body: ["code": "BBBB-2222", "expires_at": "2027-01-01T00:00:00Z",
                         "pairing_uri": "shiye://pair?code=BBBB-2222", "account_id": accountB]),
            .init(method: "GET", path: "/v1/health", status: 200,
                  body: ["status": "ok", "service": "shiye", "server_id": "srv-1", "login_method": "email"]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 201,
                  body: ["token": "shy_tok_b2", "server_id": "srv-1", "account_id": accountB,
                         "device": ["is_primary_reminder": true]]),
            .init(method: "GET", path: "/v1/account", status: 200,
                  body: Self.accountJSON(id: accountB, email: "b@example.com", plan: "体验")),
        ])

        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        try await session.switchTo(.account(accountA))
        XCTAssertTrue(session.store.capture("甲的数据", kind: .note, audioId: nil, thoughtful: false))
        session.captureDraft.text = "甲的草稿"

        // 模拟在写 active-space.json 指针前进程中断
        do {
            _ = try await session.loginWithEmail(server: fixture.url, email: "b@example.com",
                                                 code: "111111", deviceName: "Mac",
                                                 interruptBeforePointerFlip: true)
            XCTFail("应触发中断")
        } catch SpaceTestInterrupt.beforePointerFlip {}

        // 重启后仍在空间 A，数据完整不混
        let restartedOld = AccountSession(rootDirectory: root, isolated: true,
                                          captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        XCTAssertEqual(restartedOld.activeSpace, .account(accountA))
        XCTAssertEqual(restartedOld.store.entries.map(\.originalText), ["甲的数据"])
        XCTAssertEqual(restartedOld.captureDraft.text, "甲的草稿")

        // 完整切到 B 后模拟立即重启：干净落在新空间 B，A 仍在独立目录完好保留
        _ = try await restartedOld.loginWithEmail(server: fixture.url, email: "b@example.com",
                                                  code: "222222", deviceName: "Mac")
        let restartedNew = AccountSession(rootDirectory: root, isolated: true,
                                          captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        XCTAssertEqual(restartedNew.activeSpace, .account(accountB))
        XCTAssertTrue(restartedNew.store.entries.isEmpty)
        XCTAssertEqual(restartedNew.store.credentials?.token, "shy_tok_b2")
        XCTAssertTrue(restartedNew.captureDraft.text.isEmpty)

        // 原空间 A 完好无损
        let checkA = Store(directory: AccountSpaceID.account(accountA).directory(under: root),
                           isolated: true, expectedAccountId: accountA)
        XCTAssertEqual(checkA.entries.map(\.originalText), ["甲的数据"])
    }

    // MARK: - 6. 切换时有在途请求：只写回原空间或安全留待下次，绝不写进新空间

    @MainActor
    func testInFlightSyncAndRetrieveDuringSwitchNeverWriteToNewSpaceOrLoseData() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let accountB = UUID().wire

        // 第一条 POST /items 延迟 0.6s 模拟网络在途；第二条绝不应在停用后发送
        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "GET", path: "/v1/capabilities", status: 200,
                  body: ["ai": ["available": false], "knowledge": []]),
            .init(method: "POST", path: "/v1/items", status: 201, delay: 0.6,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "在途条目1", "raw_text": "在途条目1", "version": 1]]),
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "后续条目2", "raw_text": "后续条目2", "version": 1]]),
        ])

        let notifications = MultiUserNotificationCenter()
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts(),
                                     notificationScheduler: notifications)
        try await session.switchTo(.account(accountA))
        let storeA = session.store
        let devA = UUID()
        _ = storeA.transaction {
            $0.settings.server = fixture.url
            $0.settings.serverId = "srv-1"
            $0.settings.accountId = accountA
            $0.settings.deviceId = devA
        }
        let credsA = Credentials(token: "shy_inflight_a", server: fixture.url, accountId: accountA)
        try CredentialStorage.save(credsA, id: devA, directory: storeA.directory)
        storeA.credentials = credsA

        XCTAssertTrue(storeA.capture("在途条目1", kind: .note, audioId: nil, thoughtful: false))
        XCTAssertTrue(storeA.capture("后续条目2", kind: .note, audioId: nil, thoughtful: false))

        // 启动 A 的同步，随即在请求在途时切换到 B
        let syncTask = Task { await storeA.sync() }
        try await Task.sleep(for: .milliseconds(150))
        try await session.switchTo(.account(accountB))
        let storeB = session.store

        await syncTask.value

        // 验证：B 空间干干净净，没有任何 A 的内容
        XCTAssertTrue(storeB.entries.isEmpty)
        XCTAssertTrue(storeB.library.intents.isEmpty)
        // 验证：A 的在途条目 1 写回了原空间 A（version==1），未发的条目 2 留在 A 的待传队列不丢，且没有继续发第二条请求
        let diskA = Store(directory: storeA.directory, isolated: true, expectedAccountId: accountA)
        XCTAssertEqual(diskA.entries.first { $0.originalText == "在途条目1" }?.version, 1)
        XCTAssertEqual(diskA.library.intents.count, 1)
        XCTAssertEqual(diskA.library.intents.first?.entry?.originalText, "后续条目2")
        let itemPosts = try fixture.requests().filter { $0.method == "POST" && $0.path == "/v1/items" }
        XCTAssertEqual(itemPosts.count, 1, "停用后不应再发出下一条待传请求")

        // 再测试快速切回 A 时，旧 StoreA 写盘权已被收回，无法覆盖新 StoreA
        let slowFixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "GET", path: "/v1/capabilities", status: 200,
                  body: ["ai": ["available": false], "knowledge": []]),
            .init(method: "POST", path: "/v1/items", status: 201, delay: 0.6,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "后续条目2", "raw_text": "后续条目2", "version": 1]]),
        ])
        try await session.switchTo(.account(accountA))
        let oldStoreA = session.store
        _ = oldStoreA.transaction { $0.settings.server = slowFixture.url }
        oldStoreA.credentials = Credentials(token: "shy_inflight_a", server: slowFixture.url, accountId: accountA)
        let secondSync = Task { await oldStoreA.sync() }
        try await Task.sleep(for: .milliseconds(150))
        try await session.switchTo(.account(accountB))
        try await session.switchTo(.account(accountA))
        XCTAssertTrue(oldStoreA.diskWriteRevoked)
        XCTAssertTrue(session.store.capture("新实例A写的记录", kind: .note, audioId: nil, thoughtful: false))
        await secondSync.value

        let finalA = Store(directory: session.store.directory, isolated: true, expectedAccountId: accountA)
        XCTAssertTrue(finalA.entries.contains { $0.originalText == "新实例A写的记录" },
                      "旧 StoreA 绝不能覆盖新 StoreA 的写入")

        // 测试模型回答轮询在途时切换账号：停止轮询且绝不写入新空间
        let qFixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "GET", path: "/v1/search", status: 200, body: ["hits": []]),
            .init(method: "POST", path: "/v1/questions", status: 201, delay: 0.3,
                  body: ["id": UUID().wire, "status": "running"]),
            .init(method: "GET", path: "/v1/questions/", status: 200,
                  body: ["id": UUID().wire, "status": "succeeded", "answer": "甲的模型回答"]),
        ])
        let askStoreA = session.store
        _ = askStoreA.transaction { $0.settings.server = qFixture.url }
        askStoreA.credentials = Credentials(token: "shy_inflight_a", server: qFixture.url, accountId: accountA)
        let askTask = Task { await askStoreA.retrieve("甲的问题", answer: true) }
        try await Task.sleep(for: .milliseconds(100))
        try await session.switchTo(.account(accountB))
        await askTask.value
        XCTAssertNil(session.store.searchAnswer, "甲的在途模型回答绝不能落到乙空间")
        XCTAssertTrue(try qFixture.requests().filter { $0.path.hasPrefix("/v1/questions/") }.isEmpty,
                      "切走后应立即停止轮询旧账号的问题状态")
    }

    // MARK: - 7. storage_full 不自动重试、保留原件、不堵后续条目、腾出空间后可手动重试

    @MainActor
    func testStorageFullKeepsFileDoesNotAutoRetryDoesNotBlockNextItemAndRetriesLater() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let dirA = AccountSpaceID.account(accountA).directory(under: root)

        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            // 第一轮同步：条目 1 创建成功，附件上传返回 413 storage_full；条目 2 照常成功上传
            .init(method: "GET", path: "/v1/capabilities", status: 200,
                  body: ["ai": ["available": false], "knowledge": []]),
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "带大图条目", "raw_text": "带大图条目", "version": 1]]),
            .init(method: "GET", path: "/v1/attachments/", status: 200,
                  body: ["state": "pending", "uploaded_bytes": 0]),
            .init(method: "PATCH", path: "/v1/attachments/", status: 413,
                  body: ["error": ["code": "storage_full",
                                   "message": "附件空间已用完，原件还在本机。释放空间后可重试。",
                                   "retryable": false]]),
            // 紧接着第二条正常上传，不得被堵住！
            .init(method: "POST", path: "/v1/items", status: 201,
                  body: ["result": "created", "item": ["id": "ECHO_ID", "type": "note",
                                                        "title": "后续纯文本", "raw_text": "后续纯文本", "version": 1]]),
            .init(method: "GET", path: "/v1/sync/changes", status: 200,
                  body: ["next_cursor": "c.1", "changes": [], "has_more": false]),

            // 第二轮自动同步：只拉变更，不自动重传条目 1
            .init(method: "GET", path: "/v1/sync/changes", status: 200,
                  body: ["next_cursor": "c.1", "changes": [], "has_more": false]),

            // 腾出空间后手动重试：条目 1 幂等重放 + 附件上传成功
            .init(method: "POST", path: "/v1/items", status: 200,
                  body: ["result": "exists", "item": ["id": "ECHO_ID", "type": "note",
                                                      "title": "带大图条目", "raw_text": "带大图条目", "version": 1]]),
            .init(method: "GET", path: "/v1/attachments/", status: 200,
                  body: ["state": "pending", "uploaded_bytes": 0]),
            .init(method: "PATCH", path: "/v1/attachments/", status: 200,
                  body: ["state": "ready", "uploaded_bytes": 8]),
            .init(method: "GET", path: "/v1/sync/changes", status: 200,
                  body: ["next_cursor": "c.2", "changes": [], "has_more": false]),
        ])

        let store = Store(directory: dirA, isolated: true, expectedAccountId: accountA)
        let devId = UUID()
        _ = store.transaction {
            $0.settings.server = fixture.url
            $0.settings.serverId = "srv-1"
            $0.settings.accountId = accountA
            $0.settings.deviceId = devId
            $0.settings.readBackfilled = true
        }
        let creds = Credentials(token: "shy_tok_full", server: fixture.url, accountId: accountA)
        try CredentialStorage.save(creds, id: devId, directory: dirA)
        store.credentials = creds

        let payload = Data([10, 20, 30, 40, 50, 60, 70, 80])
        let att = try MediaImport.saveBlob(data: payload, kind: "file", filename: "big.bin",
                                           mimeType: "application/octet-stream", into: store)
        XCTAssertTrue(store.capture("带大图条目", kind: .note, audioId: nil, attachments: [att], thoughtful: false))
        XCTAssertTrue(store.capture("后续纯文本", kind: .note, audioId: nil, thoughtful: false))

        await store.sync()

        // 条目 1 因 storage_full 暂停在 failedIntents，原文件仍在，条目 2 已成功上传
        XCTAssertEqual(store.storageFullIntents.count, 1)
        XCTAssertEqual(store.storageFullIntents.first?.errorCode, ServiceErrorCode.storageFull)
        XCTAssertTrue(store.library.intents.isEmpty)
        XCTAssertEqual(try Data(contentsOf: store.attachmentURL(att.id)), payload)
        XCTAssertEqual(store.entries.first { $0.originalText == "后续纯文本" }?.version, 1)

        // 自动同步不会反复重试 storage_full
        store.nextAutomaticSync = .distantPast
        await store.sync(automatic: true)
        let patchesBeforeManualRetry = try fixture.requests().filter { $0.method == "PATCH" && $0.path.contains("/attachments/") }
        XCTAssertEqual(patchesBeforeManualRetry.count, 1)
        XCTAssertEqual(store.storageFullIntents.count, 1)

        // 腾出空间后手动重试成功
        let failedId = try XCTUnwrap(store.storageFullIntents.first?.id)
        store.retryHeld(failedId)
        for _ in 0..<40 {
            if store.storageFullIntents.isEmpty && store.library.intents.isEmpty && !store.syncing { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(store.storageFullIntents.isEmpty)
        XCTAssertTrue(store.library.intents.isEmpty)
        XCTAssertEqual(store.entries.first { $0.originalText == "带大图条目" }?.version, 1)
        let patchesAfterRetry = try fixture.requests().filter { $0.method == "PATCH" && $0.path.contains("/attachments/") }
        XCTAssertEqual(patchesAfterRetry.count, 2)
    }

    // MARK: - 8. 新错误码映射与敏感信息脱敏

    func testNewErrorCodesAndSecretRedaction() async throws {
        let codes = [
            ServiceErrorCode.loginFailed,
            ServiceErrorCode.clientUpgradeRequired,
            ServiceErrorCode.storageFull,
            ServiceErrorCode.outputTruncated,
            ServiceErrorCode.aiBudgetExceeded,
            ServiceErrorCode.providerBudgetExceeded,
            ServiceErrorCode.transcriptionBudgetExceeded,
            ServiceErrorCode.servicePaused,
        ]
        for code in codes {
            XCTAssertTrue(ServiceErrorCode.isNonAutoRetryable(code), code)
            XCTAssertNotNil(ServiceErrorCode.fallbackMessage(for: code), code)
            let failure = ServerFailure(status: 409, code: code, message: "msg", retryable: true, retryAfter: nil, details: [:])
            XCTAssertFalse(failure.isAutoRetryable, "\(code) 不应自动重试")
        }

        // WireMapping 保留处理错误码、转写错误码、提取错误码和问答错误码
        let itemId = UUID()
        let entry = try XCTUnwrap(WireMapping.entry([
            "id": itemId.wire,
            "type": "article",
            "title": "测试文章",
            "raw_text": "https://example.com",
            "version": 1,
            "processing": ["state": "failed", "error": ["code": "output_truncated"]],
            "extraction": ["state": "failed", "error_code": "provider_budget_exceeded"],
            "transcription": ["state": "failed", "error": ["code": "transcription_budget_exceeded"]],
        ], existing: nil))
        XCTAssertEqual(entry.processingErrorCode, "output_truncated")
        XCTAssertEqual(entry.extractionErrorCode, "provider_budget_exceeded")
        XCTAssertEqual(entry.serverTranscription?.errorCode, "transcription_budget_exceeded")
        XCTAssertNotNil(entry.processingError)

        let answer = try XCTUnwrap(WireMapping.question([
            "id": UUID().wire,
            "status": "failed",
            "error": ["code": "service_paused"],
        ]))
        XCTAssertEqual(answer.errorCode, "service_paused")
        XCTAssertTrue(answer.text.contains("暂停"))

        // 服务端若意外回显邮箱、验证码、邀请码、令牌，客户端错误信息中绝不出现
        let root = try tempRoot()
        let secretEmail = "private.user@example.com"
        let secretCode = "748291"
        let secretInvite = "INVIT-99887-ABCDE-FGHIJ"
        let secretToken = "shy_superSecretToken98765"
        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "POST", path: "/v1/auth/email/verify", status: 403,
                  body: ["error": ["code": "login_failed",
                                   "message": "bad \(secretEmail) code=\(secretCode) invite=\(secretInvite) Bearer \(secretToken)",
                                   "retryable": false]]),
            .init(method: "POST", path: "/v1/pairing/claim", status: 409,
                  body: ["error": ["code": "client_upgrade_required",
                                   "message": "请先更新应用再登录。\(secretToken)",
                                   "retryable": false]]),
        ])

        let api = API(base: try API.endpoint(fixture.url), token: secretToken)
        do {
            _ = try await api.verifyEmailCode(email: secretEmail, code: secretCode, inviteCode: secretInvite)
            XCTFail("应返回 403 login_failed")
        } catch let failure as ServerFailure {
            XCTAssertEqual(failure.code, ServiceErrorCode.loginFailed)
            XCTAssertFalse(failure.message.contains(secretEmail))
            XCTAssertFalse(failure.message.contains(secretCode))
            XCTAssertFalse(failure.message.contains(secretInvite))
            XCTAssertFalse(failure.message.contains(secretToken))
        }

        do {
            _ = try await api.claimPairing(code: "ABCD-1234", deviceId: UUID(), deviceName: "Mac", includeAccountIsolation: false)
            XCTFail("应返回 409 client_upgrade_required")
        } catch let failure as ServerFailure {
            XCTAssertEqual(failure.code, ServiceErrorCode.clientUpgradeRequired)
            XCTAssertFalse(failure.message.contains(secretToken))
        }
    }

    // MARK: - 9. 退出登录三接口：统计未传数量、停用回默认空间、带确认删除

    @MainActor
    func testSignOutDeactivateAndDeleteSpaceSafety() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let notifications = MultiUserNotificationCenter()
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts(),
                                     notificationScheduler: notifications)
        try await session.switchTo(.account(accountA))
        let devId = UUID()
        _ = session.store.transaction {
            $0.settings.server = "http://127.0.0.1:18741"
            $0.settings.serverId = "srv-1"
            $0.settings.accountId = accountA
            $0.settings.deviceId = devId
        }
        let creds = Credentials(token: "shy_logout_tok", server: "http://127.0.0.1:18741", accountId: accountA)
        try CredentialStorage.save(creds, id: devId, directory: session.store.directory)
        session.store.credentials = creds

        XCTAssertTrue(session.store.capture("未传记录1", kind: .note, audioId: nil, thoughtful: false))
        XCTAssertTrue(session.store.capture("带空字符\0失败记录", kind: .note, audioId: nil, thoughtful: false))
        session.captureDraft.text = "甲的草稿保留"

        let summary = try session.pendingUploadSummary()
        XCTAssertEqual(summary.queuedIntents, 1)
        XCTAssertEqual(summary.failedIntents, 1)
        XCTAssertEqual(summary.totalPending, 2)
        XCTAssertEqual(try session.pendingUploadCount(), 2)

        // 停用当前空间：回到默认空间，清掉凭证，但甲的所有本地数据与草稿原样保留
        try await session.deactivateCurrentSpace()
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), .default)
        XCTAssertTrue(session.store.entries.isEmpty)
        XCTAssertTrue(session.captureDraft.text.isEmpty)

        // 甲的目录与未传计数都在，且凭证已清
        XCTAssertEqual(try session.pendingUploadCount(for: .account(accountA)), 2)
        let dirA = AccountSpaceID.account(accountA).directory(under: root)
        XCTAssertNil(try CredentialStorage.read(id: devId, directory: dirA))
        XCTAssertEqual(SpaceDrafts.read(in: dirA).capture.text, "甲的草稿保留")

        // 默认空间不能删
        do {
            try await session.deleteSpace(.default, confirmPendingUploads: true)
            XCTFail("默认空间不能删除")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .cannotDeleteDefaultSpace)
        }

        // 有未传内容时，未明确确认必须拒绝删除
        do {
            try await session.deleteSpace(.account(accountA), confirmPendingUploads: false)
            XCTFail("有未传内容时必须要求调用方明确确认")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .pendingUploadsRequireConfirmation(count: 2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirA.path))

        // 明确确认后删除成功
        try await session.deleteSpace(.account(accountA), confirmPendingUploads: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirA.path))
        XCTAssertTrue(session.listAccountSpaces().isEmpty)
    }

    @MainActor
    func testSignOutDraftWriteFailurePreservesSessionAndInput() async throws {
        try await assertSignOutFailurePreservesSessionAndInput { session in
            try replaceWithDirectory(SpaceDrafts.fileURL(in: session.store.directory))
        }
    }

    @MainActor
    func testSignOutPointerWriteFailurePreservesSessionAndInput() async throws {
        try await assertSignOutFailurePreservesSessionAndInput { session in
            try replaceWithDirectory(ActiveSpacePointer.fileURL(under: session.rootDirectory))
        }
    }

    @MainActor
    func testSignOutCredentialRemovalFailureRollsBackActivePointer() async throws {
        try await assertSignOutFailurePreservesSessionAndInput { session in
            try session.persistDrafts()
            let directory = session.store.directory
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            return { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        }
    }

    private func replaceWithDirectory(_ file: URL) throws -> () throws -> Void {
        let manager = FileManager.default
        let backup = file.appendingPathExtension("backup")
        let hadFile = manager.fileExists(atPath: file.path)
        if hadFile { try manager.moveItem(at: file, to: backup) }
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        return {
            try manager.removeItem(at: file)
            if hadFile { try manager.moveItem(at: backup, to: file) }
        }
    }

    @MainActor
    private func assertSignOutFailurePreservesSessionAndInput(
        blockSignOut: (AccountSession) throws -> () throws -> Void
    ) async throws {
        let root = try tempRoot()
        let account = AccountSpaceID.account(UUID().wire)
        let session = AccountSession(rootDirectory: root, isolated: true, detailDrafts: DetailDrafts())
        try await session.switchTo(account)
        let store = session.store
        let deviceId = UUID()
        let credentials = Credentials(token: "shy_logout_test", server: "http://127.0.0.1:18741",
                                      accountId: account.accountId)
        XCTAssertTrue(store.transaction {
            $0.settings.server = credentials.server
            $0.settings.serverId = "srv-1"
            $0.settings.deviceId = deviceId
        })
        try CredentialStorage.save(credentials, id: deviceId, directory: store.directory)
        store.credentials = credentials
        store.capabilities = ServerCapabilities([:])

        let draft = session.captureDraft
        let entryId = UUID()
        draft.updateText("随手记草稿")
        session.detailDrafts.replies[entryId] = .init(text: "追问草稿")
        session.detailDrafts.edits[entryId] = "正文修改"

        let restoreWrites = try blockSignOut(session)
        do {
            try await session.deactivateCurrentSpace()
            XCTFail("应中止退出并保留原账号会话")
        } catch {
            XCTAssertEqual(session.activeSpace, account)
            XCTAssertTrue(session.store === store)
            XCTAssertTrue(store.isActiveSpace)
            XCTAssertEqual(store.credentials, credentials)
            XCTAssertNotNil(store.capabilities)
            XCTAssertEqual(store.api?.token, credentials.token)
            XCTAssertEqual(try CredentialStorage.read(id: deviceId, directory: store.directory), credentials)
            XCTAssertTrue(session.captureDraft === draft)
            XCTAssertEqual(draft.text, "随手记草稿")
            XCTAssertEqual(session.detailDrafts.replies[entryId]?.text, "追问草稿")
            XCTAssertEqual(session.detailDrafts.edits[entryId], "正文修改")
        }

        try restoreWrites()
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), account)
        try await session.deactivateCurrentSpace()
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), .default)
        XCTAssertNil(store.credentials)
        XCTAssertNil(store.capabilities)
        XCTAssertNil(try CredentialStorage.read(id: deviceId, directory: store.directory))
        XCTAssertTrue(session.captureDraft.text.isEmpty)
        XCTAssertTrue(session.detailDrafts.replies.isEmpty)
        XCTAssertTrue(session.detailDrafts.edits.isEmpty)
        try await session.switchTo(account)
        XCTAssertEqual(session.captureDraft.text, "随手记草稿")
        XCTAssertEqual(session.detailDrafts.replies[entryId]?.text, "追问草稿")
        XCTAssertEqual(session.detailDrafts.edits[entryId], "正文修改")
    }

    @MainActor
    func testSignOutWithStorageErrorDoesNotReadOrOverwriteForeignDrafts() async throws {
        let root = try tempRoot()
        let account = AccountSpaceID.account(UUID().wire)
        let directory = account.directory(under: root)
        let foreignId = UUID()
        let foreign = Store(directory: directory, isolated: true, expectedAccountId: foreignId.wire)
        XCTAssertTrue(foreign.transaction { $0.settings.accountId = foreignId.wire })
        try SpaceDrafts.write(SpaceDrafts(capture: .init(text: "别的账号的草稿"),
                                         replies: [foreignId.wire: .init(text: "别的账号的追问")]),
                              in: directory)
        let draftFile = SpaceDrafts.fileURL(in: directory)
        let foreignDraftBytes = try Data(contentsOf: draftFile)

        let session = AccountSession(rootDirectory: root, isolated: true, detailDrafts: DetailDrafts())
        session.captureDraft.updateText("默认空间草稿")
        try await session.switchTo(account)
        XCTAssertNotNil(session.store.storageError)
        XCTAssertTrue(session.captureDraft.text.isEmpty)
        XCTAssertTrue(session.detailDrafts.replies.isEmpty)
        try session.persistDrafts()
        XCTAssertEqual(try Data(contentsOf: draftFile), foreignDraftBytes)

        let entryId = UUID()
        session.detailDrafts.edits[entryId] = "还在编辑的文字"
        do {
            try await session.deactivateCurrentSpace()
            XCTFail("无法安全保存新输入时应中止退出")
        } catch {
            XCTAssertEqual(session.activeSpace, account)
            XCTAssertEqual(try ActiveSpacePointer.read(under: root), account)
            XCTAssertEqual(session.detailDrafts.edits[entryId], "还在编辑的文字")
            XCTAssertEqual(try Data(contentsOf: draftFile), foreignDraftBytes)
        }

        session.detailDrafts.edits.removeValue(forKey: entryId)
        try await session.deactivateCurrentSpace()
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(session.captureDraft.text, "默认空间草稿")
        XCTAssertTrue(session.detailDrafts.edits.isEmpty)
        XCTAssertEqual(try Data(contentsOf: draftFile), foreignDraftBytes)
    }

    @MainActor
    func testDraftOnlySpaceIsPreservedWhenSigningOut() async throws {
        let root = try tempRoot()
        let space = AccountSpaceID.account(UUID().wire)
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())
        try await session.switchTo(space)
        session.captureDraft.text = "尚未保存到资料库的草稿"
        let summary = try session.pendingUploadSummary()
        XCTAssertEqual(summary.totalPending, 0)
        XCTAssertEqual(SignOutDialogState.resolve(summaryResult: .success(summary)), .confirmDrafts)

        do {
            try await session.deleteSpace(space)
            XCTFail("只有草稿的空间也不能走干净缓存的清除路径")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .unsavedDrafts)
        }
        try await session.deactivateCurrentSpace()
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertTrue(session.captureDraft.text.isEmpty)
        XCTAssertTrue(try session.pendingUploadSummary(for: space).hasDrafts)
        try await session.switchTo(space)
        XCTAssertEqual(session.captureDraft.text, "尚未保存到资料库的草稿")
    }

    // MARK: - 10. 账号导出与注销：失败绝不删本机，200 匹配后清空并回默认空间

    func testAccountExportReplacesDestinationOnlyAfterValidZIPResponse() async throws {
        let root = try tempRoot()
        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "GET", path: "/v1/export", status: 200, body: [:]),
            .init(method: "GET", path: "/v1/export", status: 200, body: [:], zipEntry: "synthetic.json"),
        ])
        let destination = root.appendingPathComponent("export.zip")
        let previous = Data("旧备份".utf8)
        try previous.write(to: destination)
        let api = API(base: try API.endpoint(fixture.url), token: "synthetic-export-token")
        do {
            try await api.export(to: destination)
            XCTFail("JSON 响应不能覆盖已保存的资料")
        } catch {
            XCTAssertEqual(try Data(contentsOf: destination), previous)
        }
        try await api.export(to: destination)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let archive = try Data(contentsOf: destination)
        XCTAssertEqual(Array(archive.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertNotNil(archive.range(of: Data("synthetic.json".utf8)))
        XCTAssertEqual(try fixture.requests().map(\.authorization),
                       ["Bearer synthetic-export-token", "Bearer synthetic-export-token"])
    }

    @MainActor
    func testDeleteCurrentAccountProtocolAndSafety() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let accountOther = UUID().wire
        let secretEmail = "delete.me@example.com"
        let secretToken = "delete_secret_token_xyz"
        let devId = UUID()

        let fixture = try MultiUserHTTPFixture(in: root, routes: [
            .init(method: "POST", path: "/v1/account/delete", status: 400,
                  body: ["error": ["code": "validation_error",
                                   "message": "bad \(secretEmail) token=\(secretToken)",
                                   "retryable": false]]),
            .init(method: "POST", path: "/v1/account/delete", status: 503,
                  body: ["error": ["code": "capability_unavailable",
                                   "message": "单人服务不支持注销",
                                   "retryable": false]]),
            .init(method: "POST", path: "/v1/account/delete", status: 200,
                  body: ["status": "deleted", "account_id": accountOther]),
            .init(method: "POST", path: "/v1/account/delete", status: 200,
                  body: ["status": "deleted", "account_id": accountA.uppercased()]),
        ])

        let notifications = MultiUserNotificationCenter()
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts(),
                                     notificationScheduler: notifications)

        // 默认空间禁止调用注销
        do {
            try await session.deleteCurrentAccount(confirm: "注销账号", email: nil)
            XCTFail("默认空间不得执行账号注销")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .cannotDeleteDefaultSpace)
        }

        // 切入账号空间 A 并写入一条待传记录和附件
        try await session.switchTo(.account(accountA))
        let dirA = AccountSpaceID.account(accountA).directory(under: root)
        _ = session.store.transaction {
            $0.settings.server = fixture.url
            $0.settings.serverId = "multi-srv"
            $0.settings.accountId = accountA
            $0.settings.deviceId = devId
        }
        let creds = Credentials(token: secretToken, server: fixture.url, accountId: accountA)
        try CredentialStorage.save(creds, id: devId, directory: dirA)
        session.store.credentials = creds
        XCTAssertTrue(session.store.capture("注销前保留的记录", kind: .note, audioId: nil, thoughtful: false))
        session.pendingDefaultImport = PendingDefaultImport(accountId: accountA, email: secretEmail, itemCount: 1, audioCount: 0)

        // 1) 服务端 400：脱敏报错，绝不删本机数据
        do {
            try await session.deleteCurrentAccount(confirm: "注销账号", email: "  \(secretEmail)  ")
            XCTFail("400 应当抛错")
        } catch let error as ServerFailure {
            XCTAssertEqual(error.status, 400)
            XCTAssertFalse(error.message.contains(secretEmail))
            XCTAssertFalse(error.message.contains(secretToken))
        }
        XCTAssertEqual(session.activeSpace, .account(accountA))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirA.path))
        XCTAssertEqual(session.store.entries.count, 1)
        XCTAssertNotNil(try CredentialStorage.read(id: devId, directory: dirA))

        // 2) 服务端 503：绝不删本机数据
        do {
            try await session.deleteCurrentAccount(confirm: "注销账号", email: secretEmail)
            XCTFail("503 应当抛错")
        } catch let error as ServerFailure {
            XCTAssertEqual(error.status, 503)
        }
        XCTAssertEqual(session.activeSpace, .account(accountA))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirA.path))

        // 3) 服务端 200 但返回的 account_id 与当前空间不一致：绝不删本机数据
        do {
            try await session.deleteCurrentAccount(confirm: "注销账号", email: secretEmail)
            XCTFail("account_id 不匹配应当中止")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .accountMismatch)
        }
        XCTAssertEqual(session.activeSpace, .account(accountA))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirA.path))

        // 4) 服务端 200 且 account_id 匹配（大小写归一化）：彻底删除本机账号目录、凭证并切回默认空间
        let deletedId = try await session.deleteCurrentAccount(confirm: "注销账号", email: secretEmail)
        XCTAssertEqual(deletedId, accountA)
        XCTAssertEqual(session.activeSpace, .default)
        XCTAssertEqual(try ActiveSpacePointer.read(under: root), .default)
        XCTAssertNil(session.pendingDefaultImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirA.path))
        XCTAssertNil(try CredentialStorage.read(id: devId, directory: dirA))
        XCTAssertTrue(session.listAccountSpaces().isEmpty)

        // 校验全部 /v1/account/delete 请求均不带 Idempotency-Key，且携带 Bearer 令牌和正确请求体
        let deleteRequests = try fixture.requests().filter { $0.method == "POST" && $0.path == "/v1/account/delete" }
        XCTAssertEqual(deleteRequests.count, 4)
        for req in deleteRequests {
            XCTAssertNil(req.idempotencyKey, "POST /v1/account/delete 不得发送 Idempotency-Key")
            XCTAssertEqual(req.authorization, "Bearer \(secretToken)")
            XCTAssertEqual(req.jsonBody?["confirm"] as? String, "注销账号")
            XCTAssertEqual(req.jsonBody?["email"] as? String, secretEmail)
        }
    }

    // MARK: - 11. 默认空间移入账号：绑定单人服拒绝、中断可恢复、重复不重复入库、不丢附件

    @MainActor
    func testDefaultSpaceImportRefusesBoundServerAndIsCrashResumableIdempotent() async throws {
        let root = try tempRoot()
        let accountA = UUID().wire
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts())

        // 先创建目标账号空间 A
        try await session.switchTo(.account(accountA))
        _ = session.store.transaction {
            $0.settings.accountId = accountA
            $0.settings.serverId = "multi-srv"
        }
        try await session.switchTo(.default)

        // 1) 默认空间已绑定单人服务器时拒绝移入
        _ = session.store.transaction { $0.settings.serverId = "single-user-srv" }
        XCTAssertTrue(session.store.capture("单人服记录", kind: .note, audioId: nil, thoughtful: false))
        do {
            _ = try session.importDefaultSpaceUnboundContent(into: accountA)
            XCTFail("默认空间已绑定单人服务器必须拒绝移入")
        } catch let error as AccountSpaceError {
            XCTAssertEqual(error, .defaultSpaceAlreadyBound)
        }

        // 2) 清空单人绑定，测试未绑定默认空间移入（含录音、图片附件与缩略图）
        _ = session.store.transaction { $0.settings.serverId = nil }
        let audioId = UUID()
        let audioBytes = Data([0x41, 0x55, 0x44, 0x49, 0x4F])
        try audioBytes.write(to: session.store.audioURL(audioId))
        let imgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let att = try MediaImport.saveBlob(data: imgBytes, kind: "image", filename: "photo.jpg",
                                           mimeType: "image/jpeg", into: session.store)
        let thumbBytes = Data([0xFF, 0xD8, 0x01])
        try FileManager.default.createDirectory(at: session.store.thumbnailURL(att.id).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try thumbBytes.write(to: session.store.thumbnailURL(att.id))
        XCTAssertTrue(session.store.capture("带语音和图片", kind: .note, audioId: audioId, attachments: [att], thoughtful: false))
        XCTAssertEqual(session.store.entries.count, 2)

        // 模拟阶段 1（拷贝文件后）中断
        do {
            _ = try session.importDefaultSpaceUnboundContent(into: accountA, interrupt: .afterImportFileCopy)
            XCTFail("应触发阶段 1 中断")
        } catch SpaceTestInterrupt.afterImportFileCopy {}
        XCTAssertEqual(session.store.entries.count, 2, "阶段 1 中断后默认空间条目不变")

        // 模拟阶段 2（写入目标 library.json 后、清理默认空间前）中断
        do {
            _ = try session.importDefaultSpaceUnboundContent(into: accountA, interrupt: .afterImportTargetCommit)
            XCTFail("应触发阶段 2 中断")
        } catch SpaceTestInterrupt.afterImportTargetCommit {}
        XCTAssertEqual(session.store.entries.count, 2, "阶段 2 中断后默认空间尚未清理")

        // 恢复执行：自动去重、不重复入库、完成默认空间清理
        let resumed = try session.importDefaultSpaceUnboundContent(into: accountA)
        XCTAssertEqual(resumed.importedEntryCount, 0)
        XCTAssertEqual(resumed.skippedDuplicateCount, 2)
        XCTAssertTrue(session.store.entries.isEmpty)
        XCTAssertTrue(session.store.library.intents.isEmpty)

        // 再次重复执行：完全幂等
        let repeatRun = try session.importDefaultSpaceUnboundContent(into: accountA)
        XCTAssertEqual(repeatRun.importedEntryCount, 0)
        XCTAssertEqual(repeatRun.skippedDuplicateCount, 0)

        // 切入账号空间 A 校验：恰好 2 条记录、意图完整、录音/附件/缩略图字节一致
        try await session.switchTo(.account(accountA))
        XCTAssertEqual(session.store.entries.count, 2)
        XCTAssertEqual(Set(session.store.entries.map(\.originalText)), ["单人服记录", "带语音和图片"])
        XCTAssertEqual(session.store.library.intents.count, 2)
        XCTAssertEqual(try Data(contentsOf: session.store.audioURL(audioId)), audioBytes)
        XCTAssertEqual(try Data(contentsOf: session.store.attachmentURL(att.id)), imgBytes)
        XCTAssertEqual(try Data(contentsOf: session.store.thumbnailURL(att.id)), thumbBytes)
    }

    // MARK: - 11. 真实本地多用户服务端联调（环境变量驱动，常规 swift test 跳过）

    @MainActor
    func testLiveMultiUserServerTwoAccountsFullFlow() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SHIYE_MULTI_LIVE_URL"],
              let mailboxFile = env["SHIYE_MULTI_LIVE_MAILBOX"],
              let inviteA = env["SHIYE_MULTI_LIVE_INVITE_A"],
              let inviteB = env["SHIYE_MULTI_LIVE_INVITE_B"] else {
            throw XCTSkip("Requires local multi-user server + smtpstub fixture.")
        }
        let emailA = env["SHIYE_MULTI_LIVE_EMAIL_A"] ?? "alice@example.com"
        let emailB = env["SHIYE_MULTI_LIVE_EMAIL_B"] ?? "bob@example.com"
        let mailboxURL = URL(fileURLWithPath: mailboxFile)

        func waitCode(after count: Int) async throws -> (code: String, total: Int) {
            for _ in 0..<100 {
                if let text = try? String(contentsOf: mailboxURL, encoding: .utf8) {
                    let lines = text.split(separator: "\n").filter { !$0.isEmpty }
                    if lines.count > count, let last = lines.last,
                       let obj = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? JSON,
                       let code = obj.string("code") {
                        return (code, lines.count)
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTFail("未在本地 smtpstub 中收到验证码邮件")
            throw ClientFailure(message: "timeout")
        }

        let root = try tempRoot()
        let notifications = MultiUserNotificationCenter()
        let session = AccountSession(rootDirectory: root, isolated: true,
                                     captureDraft: CaptureDraft(), detailDrafts: DetailDrafts(),
                                     notificationScheduler: notifications)

        // 1. 探测服务端登录方式为 email
        let health = try await session.probeServer(server)
        XCTAssertEqual(health.loginMethod, .email)

        // 2. 账号 A 申请验证码 -> 登录 -> 读取 /v1/account -> 收录一条已同步记录 + 一条离线未传记录
        _ = try await session.requestEmailCode(server: server, email: emailA, inviteCode: inviteA)
        let mail1 = try await waitCode(after: 0)
        let spaceA = try await session.loginWithEmail(server: server, email: emailA, code: mail1.code,
                                                      inviteCode: inviteA, deviceName: "Mac 联调 A")
        guard case .account(let accountIdA) = spaceA else {
            return XCTFail("账号 A 应进入独立账号空间")
        }
        XCTAssertEqual(session.store.accountInfo?.accountId, accountIdA)

        XCTAssertTrue(session.store.capture("联调甲已同步记录", kind: .note, audioId: nil, thoughtful: false))
        await session.store.sync()
        XCTAssertTrue(session.store.library.intents.isEmpty, session.store.syncStatus ?? "")
        XCTAssertEqual(session.store.entries.first { $0.originalText == "联调甲已同步记录" }?.version, 1)

        // 再收一条离线未传记录（不同步）+ 写一条草稿
        XCTAssertTrue(session.store.capture("联调甲未传记录", kind: .note, audioId: nil, thoughtful: false))
        session.captureDraft.text = "联调甲草稿"
        XCTAssertEqual(try session.pendingUploadCount(), 1)

        // 3. 同一客户端换登录账号 B：核对 B 的本机与服务端都没有甲的任何内容
        _ = try await session.requestEmailCode(server: server, email: emailB, inviteCode: inviteB)
        let mail2 = try await waitCode(after: mail1.total)
        let spaceB = try await session.loginWithEmail(server: server, email: emailB, code: mail2.code,
                                                      inviteCode: inviteB, deviceName: "Mac 联调 B")
        guard case .account(let accountIdB) = spaceB else {
            return XCTFail("账号 B 应进入独立账号空间")
        }
        XCTAssertNotEqual(accountIdA, accountIdB)
        XCTAssertTrue(session.store.entries.isEmpty)
        XCTAssertTrue(session.store.library.intents.isEmpty)
        XCTAssertTrue(session.captureDraft.text.isEmpty)

        XCTAssertTrue(session.store.capture("联调乙记录", kind: .note, audioId: nil, thoughtful: false))
        await session.store.sync()
        XCTAssertTrue(session.store.library.intents.isEmpty, session.store.syncStatus ?? "")

        let apiB = try XCTUnwrap(session.store.api)
        let remoteItemsB = try await apiB.request("GET", "/items").objects("items").compactMap { $0.string("raw_text") }
        XCTAssertEqual(remoteItemsB, ["联调乙记录"])

        // 4. 换回账号 A（老用户不再需要邀请码）：未传记录和草稿还在，且能传到服务器 A
        try await Task.sleep(for: .milliseconds(1200))
        _ = try await session.requestEmailCode(server: server, email: emailA, inviteCode: nil)
        let mail3 = try await waitCode(after: mail2.total)
        let backA = try await session.loginWithEmail(server: server, email: emailA, code: mail3.code,
                                                     inviteCode: nil, deviceName: "Mac 联调 A")
        XCTAssertEqual(backA, spaceA)
        XCTAssertEqual(session.captureDraft.text, "联调甲草稿")
        XCTAssertEqual(try session.pendingUploadCount(), 1)

        await session.store.sync()
        XCTAssertTrue(session.store.library.intents.isEmpty, session.store.syncStatus ?? "")

        let apiA = try XCTUnwrap(session.store.api)
        let remoteItemsA = try await apiA.request("GET", "/items").objects("items").compactMap { $0.string("raw_text") }
        XCTAssertEqual(Set(remoteItemsA), ["联调甲已同步记录", "联调甲未传记录"])
    }

    private static func accountJSON(id: String, email: String, plan: String) -> JSON {
        [
            "account_id": id,
            "email": email,
            "plan": plan,
            "limits": ["daily_model_calls": 100, "daily_social_calls": 5,
                       "monthly_transcribe_minutes": 60, "storage_bytes": 1_073_741_824],
            "used": ["daily_model_calls": 1, "daily_social_calls": 0,
                     "monthly_transcribe_minutes": 0, "storage_bytes": 1024],
            "daily_resets_at": "2026-12-27T16:00:00Z",
            "monthly_resets_at": "2026-12-31T16:00:00Z",
            "monthly_allowance_used_up": false,
            "service_paused": false,
        ]
    }
}

@MainActor
private final class MultiUserNotificationCenter: NotificationScheduling {
    var permission: UNAuthorizationStatus = .authorized
    var requests: [String: UNNotificationRequest] = [:]
    var shown: [String] = []

    func authorization() async -> UNAuthorizationStatus { permission }
    func pending() async -> [String] { Array(requests.keys) }
    func delivered() async -> [String] { shown }
    func add(_ request: UNNotificationRequest) async throws { requests[request.identifier] = request }
    func remove(_ identifiers: [String]) {
        for id in identifiers { requests.removeValue(forKey: id) }
        shown.removeAll { identifiers.contains($0) }
    }
}

private final class MultiUserHTTPFixture {
    struct Route {
        let method: String
        let path: String
        let status: Int
        let delay: Double
        let body: JSON
        let zipEntry: String?

        init(method: String, path: String, status: Int, delay: Double = 0, body: JSON, zipEntry: String? = nil) {
            self.method = method
            self.path = path
            self.status = status
            self.delay = delay
            self.body = body
            self.zipEntry = zipEntry
        }
    }

    struct LoggedRequest: Decodable {
        let method: String
        let path: String
        let authorization: String?
        let idempotencyKey: String?
        let rawBody: String?

        var jsonBody: JSON? {
            guard let rawBody, let data = rawBody.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? JSON
        }
    }

    let url: String
    private let log: URL
    private let process: Process

    init(in directory: URL, routes: [Route]) throws {
        let spec: [[String: Any]] = routes.map { route in
            var response: JSON = ["method": route.method, "path": route.path, "status": route.status,
                                  "delay": route.delay, "body": route.body]
            response["zip_entry"] = route.zipEntry
            return response
        }
        let config = directory.appendingPathComponent("mu-routes-\(UUID().wire).json")
        try JSONSerialization.data(withJSONObject: spec).write(to: config)
        log = directory.appendingPathComponent("mu-log-\(UUID().wire).jsonl")
        try Data().write(to: log)

        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", Self.script, config.path, log.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard UInt16(port) != nil else {
            if process.isRunning { process.terminate() }
            throw ClientFailure(message: "Could not start MultiUserHTTPFixture.")
        }
        url = "http://127.0.0.1:\(port)"
    }

    deinit {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    func requests() throws -> [LoggedRequest] {
        try String(contentsOf: log, encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONDecoder().decode(LoggedRequest.self, from: Data($0.utf8)) }
    }

    private static let script = """
    import copy, io, json, sys, time, zipfile
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from pathlib import Path
    from threading import Lock

    routes = json.loads(Path(sys.argv[1]).read_text())
    log = Path(sys.argv[2])
    lock = Lock()
    idx = 0

    def fill_echo(obj, req_id, path_id):
        if isinstance(obj, dict):
            return {k: fill_echo(v, req_id, path_id) for k, v in obj.items()}
        if isinstance(obj, list):
            return [fill_echo(v, req_id, path_id) for v in obj]
        if obj == "ECHO_ID" and req_id:
            return req_id
        if obj == "ECHO_PATH_ID" and path_id:
            return path_id
        return obj

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def handle_any(self):
            global idx
            length = int(self.headers.get("Content-Length", 0))
            raw = self.rfile.read(length) if length else b""
            raw_text = None
            req_id = None
            try:
                raw_text = raw.decode("utf-8")
                parsed = json.loads(raw_text) if raw_text else {}
                if isinstance(parsed, dict):
                    req_id = parsed.get("id")
            except Exception:
                raw_text = None
            path_no_query = self.path.split("?", 1)[0]
            parts = [p for p in path_no_query.split("/") if p]
            path_id = parts[2] if len(parts) >= 3 else None

            with lock:
                with log.open("a") as out:
                    out.write(json.dumps({
                        "method": self.command,
                        "path": path_no_query,
                        "authorization": self.headers.get("Authorization"),
                        "idempotencyKey": self.headers.get("Idempotency-Key"),
                        "rawBody": raw_text,
                    }) + "\\n")
                picked = None
                for i in range(idx, len(routes)):
                    r = routes[i]
                    if r["method"] == self.command and (path_no_query == r["path"] or path_no_query.startswith(r["path"])):
                        picked = r
                        idx = i + 1
                        break
                if picked is None:
                    picked = {"status": 500, "delay": 0, "body": {"error": {"code": "unexpected", "message": f"No route for {self.command} {path_no_query}"}}}

            if picked.get("delay", 0) > 0:
                time.sleep(picked["delay"])
            body = json.dumps(fill_echo(copy.deepcopy(picked["body"]), req_id, path_id)).encode("utf-8")
            content_type = "application/json"
            if picked.get("zip_entry"):
                archive = io.BytesIO()
                with zipfile.ZipFile(archive, "w") as zipped:
                    zipped.writestr(picked["zip_entry"], body)
                body = archive.getvalue()
                content_type = "application/zip"
            self.send_response(picked["status"])
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = handle_any

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()
    """
}
