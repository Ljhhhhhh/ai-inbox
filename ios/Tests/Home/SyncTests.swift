import XCTest
@testable import Fubiao

/// 只在测试里用的同步服务：记下调用，状态由测试摆。
actor FakePairingSync: PairingSync {
    struct Refused: LocalizedError {
        var errorDescription: String? = "配对码过期了。"
    }

    private(set) var current: SyncStatus
    private(set) var calls: [String] = []
    var failure: Error?
    /// 下一次 `status()` 拖这么久才回，模拟晚到的旧回应。
    private var statusDelay: Duration?
    private var previewDelay: Duration?

    init(_ status: SyncStatus = SyncStatus()) {
        current = status
    }

    func set(_ status: SyncStatus) { current = status }
    func fail(_ error: Error?) { failure = error }
    func delayNextStatus(_ delay: Duration) { statusDelay = delay }
    func delayPreview(_ delay: Duration) { previewDelay = delay }

    private func record(_ name: String) throws {
        calls.append(name)
        if let failure { throw failure }
    }

    private func makePreview() async throws -> PairingPreview {
        try record("preview")
        if let previewDelay { try await Task.sleep(for: previewDelay) }
        return PairingPreview(id: UUID(), address: URL(string: "https://inbox.example")!, serverID: UUID(),
                              platform: "ios", waitingCount: 2)
    }

    func previewPairing(address: String, code: String) async throws -> PairingPreview { try await makePreview() }
    func previewPairing(uri: URL) async throws -> PairingPreview { try await makePreview() }

    func confirmPairing(_ preview: PairingPreview, deviceName: String, enableReminders: Bool) async throws -> SyncStatus {
        try record("confirm:\(deviceName):\(enableReminders)")
        current.connection = SyncFixture.connection
        current.block = .needsApproval
        return current
    }

    func status() async throws -> SyncStatus {
        let answer = current
        if let delay = statusDelay {
            statusDelay = nil
            try await Task.sleep(for: delay)
        }
        return answer
    }

    func setAuthorization(_ choice: SyncAuthorization) async throws -> SyncStatus {
        try record("authorize")
        current.authorization = choice
        current.block = choice == .allowStorageOnly ? nil : .declined
        return current
    }

    func syncNow() async throws -> SyncStatus {
        try record("sync")
        return current
    }

    func attachmentFile(_ attachment: InboxAttachment) async throws -> URL {
        try record("download")
        return URL(fileURLWithPath: "/dev/null")
    }

    func retryTranscription(itemID: UUID) async throws { try record("transcribe") }

    func resolve(_ conflict: SyncConflict, choosing choice: SyncConflictChoice) async throws -> SyncStatus {
        try record("resolve")
        current.conflicts.removeAll { $0.id == conflict.id }
        return current
    }

    func invite() async throws -> PairingInvitation {
        try record("invite")
        return PairingInvitation(code: "ABCD", uri: URL(string: "shiye://pair?base_url=https%3A%2F%2Finbox.example&code=ABCD")!,
                                 expiresAt: Date().addingTimeInterval(600))
    }
}

enum SyncFixture {
    static let connection = SyncConnection(address: URL(string: "https://inbox.example")!, serverID: UUID(), deviceID: UUID(),
                                           platform: "ios", enablesReminders: true)

    static func connected(_ authorization: SyncAuthorization = .allowStorageOnly, block: SyncBlock? = nil) -> SyncStatus {
        SyncStatus(connection: connection, authorization: authorization, block: block)
    }

    static func pending(_ state: SyncPendingItem.State = .queued, intent: String = "capture",
                        item: UUID = UUID()) -> SyncPendingItem {
        SyncPendingItem(id: UUID(), itemID: item, intent: intent, state: state)
    }

    static func conflict(_ local: String = "手机版", server: String? = "服务器版") -> SyncConflict {
        SyncConflict(id: UUID(), itemID: UUID(), localText: local, serverText: server, serverDeleted: false)
    }
}

@MainActor
final class SyncModelTests: XCTestCase {
    func testNothingIsSentBeforePairingAndConsent() async {
        for status in [SyncStatus(), SyncFixture.connected(.awaitingDecision), SyncFixture.connected(.declined),
                       SyncFixture.connected(block: .differentLibrary), SyncFixture.connected(block: .unsupportedProtection),
                       SyncFixture.connected(block: .needsPairing)] {
            let service = FakePairingSync(status)
            let model = SyncModel(service: service)
            await model.refresh()
            XCTAssertFalse(model.canSend)
            await model.syncQuietly()
            let calls = await service.calls
            XCTAssertFalse(calls.contains("sync"))
        }
    }

    func testConsentStartsASyncAndDeclineDoesNot() async {
        let service = FakePairingSync(SyncFixture.connected(.awaitingDecision))
        let model = SyncModel(service: service)
        _ = await model.authorize(.declined)
        var calls = await service.calls
        XCTAssertEqual(calls, ["authorize"])
        _ = await model.authorize(.allowStorageOnly)
        calls = await service.calls
        XCTAssertEqual(calls, ["authorize", "authorize", "sync"])
        XCTAssertTrue(model.canSend)
    }

    func testLateStatusDoesNotOverwriteANewerOne() async {
        let service = FakePairingSync(SyncFixture.connected(.awaitingDecision))
        let model = SyncModel(service: service)
        await service.delayNextStatus(.milliseconds(200))
        let slow = Task { await model.refresh() }
        try? await Task.sleep(for: .milliseconds(30))
        await service.set(SyncFixture.connected())
        await model.refresh()
        await slow.value
        XCTAssertEqual(model.status?.authorization, .allowStorageOnly)
    }

    func testCancelledPreviewIsDropped() async {
        let service = FakePairingSync()
        await service.delayPreview(.milliseconds(150))
        let model = SyncModel(service: service)
        let waiting = Task { await model.preview(address: "https://inbox.example", code: "ABCD") }
        try? await Task.sleep(for: .milliseconds(30))
        model.cancelPreview()
        let result = await waiting.value
        XCTAssertNil(result)
        XCTAssertNil(model.problem)
    }

    func testOnlyFubiaoPairingCodesAreAccepted() async {
        let service = FakePairingSync()
        let model = SyncModel(service: service)
        let result = await model.preview(scanned: "https://example.org/pair")
        XCTAssertNil(result)
        XCTAssertEqual(model.problem, "这不是浮标的配对二维码。")
        let calls = await service.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertNotNil(SyncModel.pairingURL("shiye://pair?base_url=https%3A%2F%2Fa&code=b"))
    }

    func testServiceMessagesPassThroughAndOthersGetAFallback() async {
        let service = FakePairingSync()
        await service.fail(FakePairingSync.Refused())
        let model = SyncModel(service: service)
        _ = await model.preview(address: "a", code: "b")
        XCTAssertEqual(model.problem, "配对码过期了。")
        await service.fail(URLError(.cannotConnectToHost))
        _ = await model.preview(address: "a", code: "b")
        XCTAssertEqual(model.problem, "连不上这台服务器。检查地址、配对码和网络。")
    }

    func testResolveActsOnlyOnTheVersionSeen() async {
        var status = SyncFixture.connected()
        let seen = SyncFixture.conflict()
        status.conflicts = [SyncConflict(id: seen.id, itemID: seen.itemID, localText: seen.localText,
                                         serverText: "又改过", serverDeleted: false)]
        let service = FakePairingSync(status)
        let model = SyncModel(service: service)
        var refreshed = 0
        model.onRecordsChanged = { refreshed += 1 }
        let stale = await model.resolve(seen, choosing: .keepLocal)
        XCTAssertFalse(stale)
        var calls = await service.calls
        XCTAssertFalse(calls.contains("resolve"))

        let done = await model.resolve(status.conflicts[0], choosing: .keepServer)
        XCTAssertTrue(done)
        XCTAssertEqual(refreshed, 1)
        calls = await service.calls
        XCTAssertTrue(calls.contains("resolve"))
    }

    func testResolvingSendsWhatItLeftBehind() async throws {
        var status = SyncFixture.connected()
        status.conflicts = [SyncFixture.conflict(server: nil)]
        let service = FakePairingSync(status)
        let model = SyncModel(service: service)
        let done = await model.resolve(status.conflicts[0], choosing: .keepLocal)
        XCTAssertTrue(done)
        for _ in 0..<100 where !(await service.calls).contains("sync") {
            try await Task.sleep(for: .milliseconds(10))
        }
        let calls = await service.calls
        XCTAssertEqual(calls, ["resolve", "sync"])
    }

    func testRefreshingRecordsKeepsTheDraftAndSurfacesEditClashes() async throws {
        let store = MemoryInboxStore(items: [HomeFixture.item("原文")])
        let model = HomeModel(store: store, calendar: HomeFixture.calendar, clock: { HomeFixture.now })
        await model.load()
        let id = model.items[0].id
        model.setText("正在写的草稿")
        model.beginEdit(id)
        model.setEditingText(id, "手机上改的")

        _ = try await store.apply(.edit(item: model.items[0], text: "别处改的"))
        await model.refreshItems()
        XCTAssertEqual(model.draft.text, "正在写的草稿")
        XCTAssertEqual(model.editingText(id), "手机上改的")
        XCTAssertTrue(model.hasEditClash(id))
        let refused = await model.commitEdit(id)
        XCTAssertFalse(refused)

        await model.resolveEditClash(id, keepMine: true)
        XCTAssertEqual(model.items[0].text, "手机上改的")
    }
}

final class SyncTextTests: XCTestCase {
    private let dates = HomeFixture.dates

    func testSummaryNeverClaimsDoneWhileThingsWait() {
        var status = SyncFixture.connected()
        status.lastSyncedAt = HomeFixture.now.addingTimeInterval(-120)
        XCTAssertEqual(SyncText.summary(status, dates: dates).title, "都传完了")
        status.pending = [SyncFixture.pending()]
        XCTAssertEqual(SyncText.summary(status, dates: dates).title, "还有 1 条没传完")
        status.pending = [SyncFixture.pending(.rejected("太长了"))]
        XCTAssertEqual(SyncText.summary(status, dates: dates).detail, "太长了")
        status.block = .offline
        XCTAssertEqual(SyncText.summary(status, dates: dates).detail, "2 分钟前同步过，新记的先存在手机里")
        XCTAssertEqual(SyncText.summary(SyncStatus(), dates: dates).title, "只在这台手机上")
    }

    func testUnsentRowNeedsAServerThatWasConnected() {
        var never = SyncStatus()
        never.pending = [SyncFixture.pending()]
        XCTAssertFalse(SyncText.showsUnsent(never), "从没连过，没有在传")
        var dropped = SyncFixture.connected(block: .offline)
        XCTAssertFalse(SyncText.showsUnsent(dropped))
        dropped.pending = [SyncFixture.pending()]
        XCTAssertTrue(SyncText.showsUnsent(dropped), "连过、暂时断开时才说待传")
        dropped.block = .needsPairing
        XCTAssertTrue(SyncText.showsUnsent(dropped))
    }

    func testHomeNoticeStaysQuietWhenThereIsNothingToSay() {
        XCTAssertNil(SyncText.homeNotice(nil))
        XCTAssertNil(SyncText.homeNotice(SyncStatus()))
        XCTAssertNil(SyncText.homeNotice(SyncFixture.connected()))
        XCTAssertNil(SyncText.homeNotice(SyncFixture.connected(.declined, block: .declined)))
        var offline = SyncFixture.connected(block: .offline)
        let item = UUID()
        offline.pending = [SyncFixture.pending(item: item), SyncFixture.pending(intent: "edit", item: item)]
        XCTAssertEqual(SyncText.homeNotice(offline)?.title, "离线，1 页在等网络")
        offline.conflicts = [SyncFixture.conflict()]
        XCTAssertEqual(SyncText.homeNotice(offline)?.title, "有 1 页两边改得不一样")
    }

    func testAddressesAndMergeText() {
        XCTAssertEqual(SyncText.shownAddress(URL(string: "https://inbox.example/")!), "inbox.example")
        XCTAssertEqual(SyncText.shownAddress(URL(string: "http://10.0.0.2:8000")!), "http://10.0.0.2:8000")
        XCTAssertTrue(SyncText.isLoopback(URL(string: "shiye://pair?base_url=http%3A%2F%2F127.0.0.1%3A8000&code=a")!))
        XCTAssertFalse(SyncText.isLoopback(URL(string: "shiye://pair?base_url=https%3A%2F%2Finbox.example&code=a")!))
        XCTAssertEqual(SyncText.merged(SyncFixture.conflict("甲", server: "乙")), "甲\n乙")
        XCTAssertEqual(SyncText.merged(SyncFixture.conflict("甲", server: "甲")), "甲")
        XCTAssertNotNil(SyncText.staleAlarmWarning(["reschedule"]))
        XCTAssertNil(SyncText.staleAlarmWarning(["edit"]))
    }
}
