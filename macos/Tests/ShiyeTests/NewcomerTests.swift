import AppKit
import SwiftUI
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

    // MARK: 欢迎页与三步卡片

    @MainActor
    func testStarterStepsForAFreshInstall() throws {
        let directory = try profile()
        let store = Store(directory: directory)
        XCTAssertEqual(store.library.settings.onboarding, Onboarding())
        XCTAssertNil(store.starterSteps)
        store.markWelcomeSeen()
        XCTAssertNil(store.starterSteps, "收下第一条之前不出现")

        XCTAssertTrue(store.capture("https://example.com/a", kind: .article, audioId: nil, thoughtful: false))
        XCTAssertEqual(store.starterSteps, StarterSteps(panelDone: false, connectDone: false))
        XCTAssertEqual(Store(directory: directory).starterSteps, StarterSteps(panelDone: false, connectDone: false))

        // 浮窗里重复的链接没有收下新内容，不算完成。
        XCTAssertTrue(store.capture("https://example.com/a", kind: .article, audioId: nil, thoughtful: false, fromPanel: true))
        XCTAssertEqual(store.starterSteps?.panelDone, false)
        XCTAssertEqual(store.captureCount, 1)
        XCTAssertTrue(store.capture("浮窗里的一句话", kind: .idea, audioId: nil, thoughtful: false, fromPanel: true))
        XCTAssertEqual(store.starterSteps, StarterSteps(panelDone: true, connectDone: false))

        store.updateSettings { $0.serverId = "synthetic" }
        XCTAssertNil(store.starterSteps, "三步都完成后消失")
        XCTAssertNil(Store(directory: directory).starterSteps)
    }

    @MainActor
    func testDismissedStarterStepsNeverComeBack() throws {
        let directory = try profile()
        let store = Store(directory: directory)
        store.markWelcomeSeen()
        XCTAssertTrue(store.capture("第一条", kind: .idea, audioId: nil, thoughtful: false))
        XCTAssertNotNil(store.starterSteps)
        store.dismissStarterSteps()
        XCTAssertNil(store.starterSteps)
        let reopened = Store(directory: directory)
        XCTAssertTrue(reopened.capture("第二条", kind: .idea, audioId: nil, thoughtful: false, fromPanel: true))
        XCTAssertNil(reopened.starterSteps)
        reopened.entries.forEach(reopened.delete)
        reopened.markWelcomeSeen()
        XCTAssertTrue(reopened.capture("清空后再记", kind: .idea, audioId: nil, thoughtful: false))
        XCTAssertNil(reopened.starterSteps)
    }

    /// 旧版本写下的 library.json 没有 onboarding：能读取，且怎么用都不出现三步卡片。
    @MainActor
    func testUpgradedLibraryNeverShowsStarterSteps() throws {
        for keepsRecords in [true, false] {
            let directory = try profile()
            var old = Library()
            if keepsRecords { old.entries = Fixtures.entries() }
            let file = directory.appendingPathComponent("library.json")
            try JSONEncoder().encode(old).write(to: file)
            let raw = try XCTUnwrap(String(data: Data(contentsOf: file), encoding: .utf8))
            XCTAssertFalse(raw.contains("onboarding"), "与旧格式一致")

            let store = Store(directory: directory)
            XCTAssertNil(store.storageError)
            XCTAssertEqual(store.library.entries, old.entries)
            store.markWelcomeSeen()
            XCTAssertTrue(store.capture("升级后的新记录", kind: .idea, audioId: nil, thoughtful: false, fromPanel: true))
            XCTAssertNil(store.starterSteps)
            XCTAssertNil(Store(directory: directory).library.settings.onboarding)
        }
    }

    /// 新装但先连了已有服务器：记录是同步来的，不算新用户。
    @MainActor
    func testRecordsFromAnotherDeviceDoNotStartTheSteps() throws {
        let store = Store(directory: try profile())
        store.markWelcomeSeen()
        XCTAssertTrue(store.transaction { $0.settings.serverId = "synthetic"; $0.entries = Fixtures.entries() })
        XCTAssertTrue(store.capture("在这台 Mac 上记的", kind: .idea, audioId: nil, thoughtful: false))
        XCTAssertNil(store.starterSteps)
    }

    @MainActor
    func testTypedEntryPointsKeepAnExistingDraft() {
        let draft = CaptureDraft()
        draft.begin(.article, link: "https://example.com/a", hasAudio: false)
        XCTAssertEqual(draft.text, "https://example.com/a")
        XCTAssertEqual(draft.chosenKind, .article)
        draft.begin(.article, link: "https://example.com/b", hasAudio: false)
        XCTAssertEqual(draft.text, "https://example.com/a")
        draft.reset()
        draft.updateText("写到一半")
        draft.begin(.article, link: "https://example.com/b", hasAudio: false)
        XCTAssertEqual(draft.text, "写到一半")
        XCTAssertEqual(draft.kind, .idea)
        draft.begin(.task, link: nil, hasAudio: false)
        XCTAssertEqual(draft.text, "写到一半")
        XCTAssertEqual(draft.kind, .task)
        draft.reset()
        draft.begin(.article, link: nil, hasAudio: false)
        XCTAssertEqual(draft.text, "")
        XCTAssertEqual(draft.kind, .article)
    }

    @MainActor
    func testShortcutHintFollowsTheRealShortcut() throws {
        let store = Store(directory: try profile())
        XCTAssertNil(store.hotKeyLabel)
        store.hotKeyReady = true
        XCTAssertEqual(store.hotKeyLabel, "⌥ 空格")
        store.updateSettings { $0.hotKeyModifiers = 6144; $0.hotKeyCode = 40 }
        XCTAssertEqual(store.hotKeyLabel, "⌃⌥ K")
    }

    func testSeekPromptsMatchWhatWasSaved() {
        XCTAssertEqual(SeekPrompts.questions(for: Fixtures.entries()).count, 3)
        let notes = [Entry(kind: .note, title: "a", originalText: "a")]
        XCTAssertEqual(SeekPrompts.questions(for: notes).count, 2)
        XCTAssertFalse(SeekPrompts.questions(for: notes).contains { $0.contains("待办") })
    }

    // MARK: 颜色

    func testWarningTextMeetsContrastInBothAppearances() throws {
        func luminance(_ color: Color, _ name: NSAppearance.Name) throws -> CGFloat {
            var resolved: NSColor?
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                resolved = NSColor(cgColor: NSColor(color).cgColor)?.usingColorSpace(.sRGB)
            }
            let c = try XCTUnwrap(resolved)
            let parts = [c.redComponent, c.greenComponent, c.blueComponent].map {
                $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let pairs: [(Color, [Color])] = [
                (Palette.badgeOrange, [Palette.paper, Palette.index, Palette.elevated, Palette.card]),
                (Palette.rust, [Palette.paper, Palette.index, Palette.elevated, Palette.card, Palette.warm, Palette.selected]),
            ]
            for (text, grounds) in pairs {
                for ground in grounds {
                    let a = try luminance(text, name), b = try luminance(ground, name)
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, "\(name.rawValue) \(text) on \(ground)")
                }
            }
        }
    }
}
