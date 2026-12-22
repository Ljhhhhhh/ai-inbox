import Foundation
import XCTest
@testable import Shiye

final class NewcomerTests: XCTestCase {
    private func profile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    // MARK: 类型归属

    @MainActor
    func testKindFollowsLinksUntilTheUserChooses() {
        let draft = CaptureDraft()
        XCTAssertEqual(draft.kind, .idea)
        for (text, kind) in [
            ("https://example.com/a", Kind.article), ("看看 HTTP://Example.com/x 这篇", .article),
            ("【标题】https://v.douyin.com/abc/ 复制此链接", .article),
            ("一个普通想法", .idea), ("提醒我明天下午交清单", .idea), ("记得发给老王 example.com", .idea),
            ("联系 a@b.com", .idea), ("学一下 http 协议", .idea),
        ] {
            draft.updateText(text)
            XCTAssertEqual(draft.kind, kind, text)
        }

        draft.updateText("https://example.com/a")
        XCTAssertTrue(draft.isAutoReading)
        XCTAssertFalse(draft.offersThinking)
        draft.chosenKind = .idea
        XCTAssertEqual(draft.kind, .idea)
        XCTAssertFalse(draft.isAutoReading)
        draft.chosenKind = .task
        XCTAssertEqual(draft.kind, .task)
        draft.reset()
        XCTAssertNil(draft.chosenKind)
        XCTAssertEqual(draft.kind, .idea)
    }

    @MainActor
    func testAutomaticKindIsSavedAndSentAsShown() throws {
        let store = Store(directory: try profile())
        let draft = CaptureDraft()
        func send(_ text: String, chosen: Kind? = nil) throws -> (Entry, JSON) {
            draft.reset()
            draft.updateText(text)
            draft.chosenKind = chosen
            XCTAssertTrue(store.capture(draft.text, kind: draft.kind, audioId: nil, thoughtful: false))
            let entry = try XCTUnwrap(store.current)
            let intent = try XCTUnwrap(store.library.intents.first { $0.entryId == entry.id && $0.previous == nil })
            let body = try XCTUnwrap(try store.wire(for: intent)?.body)
            return (entry, try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? JSON))
        }
        let (link, linkWire) = try send("https://example.com/a")
        XCTAssertEqual(link.kind, .article)
        XCTAssertTrue(link.processingPending)
        XCTAssertEqual(linkWire.string("type"), "article")
        let (plain, plainWire) = try send("提醒我明天下午交清单")
        XCTAssertEqual(plain.kind, .idea)
        XCTAssertNil(plain.reminder)
        XCTAssertEqual(plainWire.string("type"), "idea")
        let (kept, keptWire) = try send("https://example.com/b", chosen: .idea)
        XCTAssertEqual(kept.kind, .idea)
        XCTAssertEqual(kept.sourceUrl?.absoluteString, "https://example.com/b")
        XCTAssertEqual(keptWire.string("type"), "idea")

        // 重复链接仍然回到原来那条。
        let count = store.entries.count
        draft.reset()
        draft.updateText("https://example.com/a")
        XCTAssertTrue(store.capture(draft.text, kind: draft.kind, audioId: nil, thoughtful: false))
        XCTAssertEqual(store.entries.count, count)
        XCTAssertEqual(store.current?.id, link.id)
    }

    // MARK: 顶部状态

    func testSyncStateTreatsLocalOnlyAsNormal() {
        func state(failed: Int = 0, problem: Bool = false, pending: Int = 0, syncing: Bool = false,
                   everPaired: Bool, connected: Bool) -> SyncState {
            .resolve(failed: failed, problem: problem, pending: pending, syncing: syncing, everPaired: everPaired, connected: connected)
        }
        XCTAssertEqual(state(everPaired: false, connected: false), .localOnly)
        XCTAssertEqual(state(pending: 3, everPaired: false, connected: false), .localOnly)
        XCTAssertEqual(state(pending: 3, syncing: true, everPaired: false, connected: false), .localOnly)
        XCTAssertEqual(state(pending: 3, everPaired: true, connected: true), .pending(count: 3))
        XCTAssertEqual(state(pending: 3, everPaired: true, connected: false), .pending(count: 3))
        XCTAssertEqual(state(everPaired: true, connected: true), .synced)
        XCTAssertEqual(state(syncing: true, everPaired: true, connected: true), .syncing)
        XCTAssertEqual(state(everPaired: true, connected: false), .localOnly)
        XCTAssertEqual(state(problem: true, pending: 1, everPaired: true, connected: true), .attention(count: 1))
        XCTAssertEqual(state(failed: 2, pending: 1, everPaired: true, connected: true), .attention(count: 2))
        XCTAssertEqual(state(failed: 1, everPaired: false, connected: false), .attention(count: 1))
    }

    @MainActor
    func testSavingBeforePairingNeverSaysWaitingForSync() async throws {
        let store = Store(directory: try profile())
        XCTAssertTrue(store.capture("https://example.com/a", kind: .article, audioId: nil, thoughtful: false))
        XCTAssertEqual(store.syncState, .localOnly)
        XCTAssertEqual(store.notice, "已存本机。")
        XCTAssertEqual(store.current?.statusLabel(connected: store.connected), "连接后可提炼")
        XCTAssertEqual(store.current?.statusLabel(connected: true), "待提炼")

        // 配对没成功：原因留在连接卡片里，顶部仍是「仅本机」。
        await store.pair(server: "http://example.com", code: "X", deviceName: "Mac")
        XCTAssertNotNil(store.pairingError)
        XCTAssertNil(store.syncStatus)
        XCTAssertEqual(store.syncState, .localOnly)

        store.updateSettings { $0.serverId = "synthetic" }
        XCTAssertTrue(store.capture("配对之后", kind: .idea, audioId: nil, thoughtful: false))
        XCTAssertEqual(store.notice, "已存本机，等待同步。")
        XCTAssertEqual(store.syncState, .pending(count: 2))
        store.syncStatus = "同步中断。"
        XCTAssertEqual(store.syncState, .attention(count: 1))
    }

    @MainActor
    func testConnectCardStartsBlankOnlyForNeverPaired() {
        var settings = Settings()
        XCTAssertEqual(ConnectServerCard.initialServer(settings), "")
        settings.serverId = "synthetic"
        XCTAssertEqual(ConnectServerCard.initialServer(settings), Settings.localServer)
        settings = Settings()
        settings.server = "https://inbox.example.com"
        XCTAssertEqual(ConnectServerCard.initialServer(settings), "https://inbox.example.com")
    }
}
