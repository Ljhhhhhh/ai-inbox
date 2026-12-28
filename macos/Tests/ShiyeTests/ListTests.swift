import AppKit
import SwiftUI
import XCTest
@testable import Shiye

final class ListTests: XCTestCase {
    private var calendar: Calendar { TodoTime.calendar(TimeZone.current.identifier) }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var now: Date { at(2026, 12, 22, 18) }

    private func todo(_ title: String, _ status: Reminder.Status, _ date: Date? = nil, created: Date? = nil) -> Entry {
        var entry = Entry(kind: .task, title: title, originalText: title)
        entry.reminder = Reminder(status: status, date: date)
        entry.createdAt = created ?? now
        return entry
    }

    private func article(read: Bool?) -> Entry {
        var entry = Entry(kind: .article, title: "文章", originalText: "https://example.com/a")
        entry.reading = Reading(judgment: "值得选读", reason: "", summary: "摘要", recommendations: [])
        entry.read = read
        entry.version = 1
        return entry
    }

    @MainActor
    private func store(_ entries: [Entry]) throws -> Store {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-list-\(UUID().wire)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        XCTAssertTrue(store.transaction { $0.entries = entries })
        return store
    }

    func testDayTitles() {
        let title = { ListSection.dayTitle($0, now: self.now, calendar: self.calendar) }
        XCTAssertEqual(title(at(2026, 12, 22, 0, 1)), "今天")
        XCTAssertEqual(title(at(2026, 12, 21, 23, 59)), "昨天")
        XCTAssertEqual(title(at(2026, 12, 19)), "12 月 19 日")
        XCTAssertEqual(title(at(2025, 12, 19)), "2025 年 12 月 19 日")
    }

    /// 原来「需要处理」里的每一条都还找得到：海面、待办页分组、最近收下的行。
    func testNothingFromTheOldAttentionSectionBecomesUnreachable() {
        let proposed = todo("待确认", .proposed, at(2026, 12, 24, 15))
        let late = todo("晚到期", .scheduled, at(2026, 12, 22, 9))
        let early = todo("早到期", .scheduled, at(2026, 12, 20, 10))
        let fourth = todo("第四件", .proposed, at(2026, 12, 25, 9))
        let future = todo("今晚", .scheduled, at(2026, 12, 22, 23))
        var old = Entry(kind: .note, title: "旧笔记", originalText: "旧")
        old.createdAt = at(2026, 12, 19)
        let all = [proposed, late, early, fourth, future, old]
        let sections = ListSection.make(all, inbox: true, filter: nil, expanded: [], now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.title), ["今天", "12 月 19 日"])
        let recent = sections.flatMap(\.entries).map(\.id)
        XCTAssertEqual(Set(recent).count, recent.count)
        // 只有海面上写着的那条不重复出现
        let onSea = SeaPlan.due(all, now: now).first
        XCTAssertEqual(onSea?.id, early.id)
        XCTAssertEqual(Set(recent), Set(all.map(\.id)).subtracting([early.id]))
        // 待办页里到期和待确认各成一组，数目不少
        let todos = ListSection.make(all, inbox: true, filter: .task, expanded: [], now: now, calendar: calendar)
        XCTAssertEqual(todos.first { $0.style == .todo(.overdue) }?.entries.map(\.title), ["早到期", "晚到期"])
        XCTAssertEqual(todos.first { $0.style == .todo(.proposed) }?.total, 2)
        XCTAssertEqual(Set(todos.flatMap(\.entries).map(\.id)), Set(all.filter { $0.kind == .task }.map(\.id)))
        let rows = ListRow.make(sections)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        // 归档页只按日期分
        XCTAssertEqual(ListSection.make([early], inbox: false, filter: nil, expanded: [], now: now, calendar: calendar)
            .map(\.style), [.day])
    }

    func testTodoTabGroupsSortsAndCollapses() {
        var dropped = todo("放弃", .undated)
        dropped.taskStatus = "dropped"
        let entries = [
            todo("无日期", .undated), todo("以后晚", .scheduled, at(2026, 12, 30)),
            todo("以后早", .scheduled, at(2026, 12, 24, 9)), todo("明早", .scheduled, at(2026, 12, 23, 9)), todo("今天", .scheduled, at(2026, 12, 22, 23)),
            todo("到期", .scheduled, at(2026, 12, 20)), todo("待确认", .proposed, at(2026, 12, 24)),
            todo("完成", .completed), dropped, Entry(kind: .note, title: "不是待办", originalText: "")
        ]
        var sections = ListSection.make(entries, inbox: true, filter: .task, expanded: [], now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.title), ["已到期", "待确认", "今天", "明天", "以后", "无日期", "已完成", "已取消"])
        XCTAssertEqual(sections[3].entries.map(\.title), ["明早"])
        XCTAssertEqual(sections[4].entries.map(\.title), ["以后早", "以后晚"])
        XCTAssertTrue(sections[6].entries.isEmpty)
        XCTAssertEqual(sections[6].total, 1)
        sections = ListSection.make(entries, inbox: true, filter: .task, expanded: [.done], now: now, calendar: calendar)
        XCTAssertEqual(sections[6].entries.map(\.title), ["完成"])
        XCTAssertTrue(sections[7].entries.isEmpty)
    }

    func testRowText() {
        func text(_ entry: Entry, failed: Bool = false) -> String {
            RowMeta.make(entry, connected: true, syncFailed: failed, now: now).parts.map(\.text).joined(separator: " · ")
        }
        XCTAssertEqual(text(todo("", .scheduled, at(2026, 12, 20, 10))), "20 日 10:00，已过 2 天")
        XCTAssertEqual(text(todo("", .scheduled, at(2026, 12, 21, 15))), "昨天 15:00，已过 1 天")
        XCTAssertEqual(text(todo("", .scheduled, at(2026, 12, 21, 23))), "昨天 23:00，已过 1 天")
        XCTAssertEqual(text(todo("", .proposed, at(2026, 12, 24, 15))), "按 24 日 15:00 提醒？")
        XCTAssertEqual(text(todo("", .proposed, at(2026, 12, 23, 15))), "按明天 15:00 提醒？")
        XCTAssertEqual(text(todo("", .scheduled, at(2026, 12, 22, 23))), "今天 23:00 提醒")
        XCTAssertEqual(text(todo("", .scheduled, at(2027, 1, 3, 9))), "2027 年 1 月 3 日 09:00 提醒")
        XCTAssertEqual(text(todo("", .undated)), "无日期")
        XCTAssertEqual(text(todo("", .completed)), "已完成")

        var read = article(read: nil)
        XCTAssertEqual(text(read), read.source.label)
        read.reading?.category = "技术"
        read.reading?.assessments = [
            Assessment(dimension: "clickbait", label: "标题党", level: "low", levelLabel: "标题相符", reason: ""),
            Assessment(dimension: "knowledge", label: "干货", level: "high", levelLabel: "干货多", reason: ""),
            Assessment(dimension: "credibility", label: "可信", level: "low", levelLabel: "依据不足", reason: "")
        ]
        XCTAssertEqual(text(read), "技术 · 依据不足 · 干货多")

        var note = Entry(kind: .idea, title: "", originalText: "")
        XCTAssertEqual(text(note), "想法")
        note.messages = [Message(role: .user, text: "a", skill: .general), Message(role: .assistant, text: "b", skill: .general),
                         Message(role: .user, text: "c", skill: .general)]
        XCTAssertEqual(text(note), "想法 · 聊过 2 轮")

        var failed = Entry(kind: .article, title: "", originalText: "")
        failed.processingError = "读不到"
        let meta = RowMeta.make(failed, connected: true, syncFailed: false, now: now)
        XCTAssertTrue(meta.failed)
        XCTAssertEqual(meta.parts.last, RowMeta.Part(text: "提取失败", tone: .rust))
        failed.processingError = nil
        failed.processingPending = true
        XCTAssertEqual(text(failed), "文字 · 待提炼")
    }

    func testUnreadNeedsServerValueAndResult() {
        XCTAssertTrue(article(read: false).isUnread)
        XCTAssertFalse(article(read: true).isUnread)
        XCTAssertFalse(article(read: nil).isUnread)
        var pending = article(read: false)
        pending.processingPending = true
        XCTAssertFalse(pending.isUnread)
        var archived = article(read: false)
        archived.archived = true
        XCTAssertFalse(archived.isUnread)
    }

    @MainActor
    func testReadIsSentOnlyWhenServerKnowsIt() throws {
        let store = try store([])
        let previous = article(read: false)
        var edited = previous
        edited.read = true
        func body(_ entry: Entry, _ previous: Entry) throws -> JSON? {
            let wire = try store.wire(for: Intent(action: .upsert, entryId: entry.id, entry: entry, previous: previous))
            return try wire?.body.map { try JSONSerialization.jsonObject(with: $0) as! JSON }
        }
        let sent = try XCTUnwrap(body(edited, previous))
        XCTAssertEqual(sent["read"] as? Bool, true)
        XCTAssertEqual(sent["base_version"] as? Int, 1)
        // 旧服务端没给过 read：任何修改都不带它
        var old = article(read: nil)
        var changed = old
        changed.read = true
        XCTAssertNil(try body(changed, old))
        changed.bookmarked = true
        old.bookmarked = false
        XCTAssertNil(try XCTUnwrap(body(changed, old))["read"])
    }

    @MainActor
    func testMergeKeepsPendingReadAndFollowsServerSupport() throws {
        var db = Library()
        let id = UUID()
        func item(_ read: Bool?) -> JSON {
            var json: JSON = ["id": id.wire, "type": "article", "title": "t", "version": 1]
            if let read { json["read"] = read }
            return json
        }
        Store.merge(item(false), into: &db)
        XCTAssertEqual(db.entries[0].read, false)
        var edited = db.entries[0]
        edited.read = true
        db.intents = [Intent(action: .upsert, entryId: id, entry: edited, previous: db.entries[0])]
        db.entries[0] = edited
        Store.merge(item(false), into: &db)
        XCTAssertEqual(db.entries[0].read, true)
        // 服务端不再返回时回到「当作已读、不发送」
        Store.merge(item(nil), into: &db)
        XCTAssertNil(db.entries[0].read)
    }

    /// 服务端升级前已同步的条目：增量或从头拉取带回 read 后即可标为未读。
    @MainActor
    func testReadRecoversWhenServerSendsItLater() throws {
        var synced = article(read: nil)
        synced.version = 3
        let store = try store([synced])
        XCTAssertTrue(store.transaction { $0.remoteEntries = [synced]; $0.settings.cursor = "e.42" })
        XCTAssertFalse(store.entries[0].canToggleRead)
        XCTAssertTrue(store.transaction {
            XCTAssertTrue(Store.apply(["entity_type": "item", "op": "upsert", "data": [
                "id": synced.id.wire, "type": "article", "title": "文章", "version": 3, "read": true,
                "analysis": ["summary": "摘要"]
            ] as JSON], to: &$0))
        })
        XCTAssertTrue(store.entries[0].canToggleRead)
        store.setRead(store.entries[0], false)
        XCTAssertTrue(store.entries[0].isUnread)
    }

    @MainActor
    func testReviewIsOnlyUrgentWhenSomethingIsDue() throws {
        let store = try store([todo("无日期", .undated)])
        XCTAssertGreaterThan(store.reviewCount, 0)
        XCTAssertEqual(store.reviewDueCount, 0)
        XCTAssertTrue(store.transaction { $0.entries.append(self.todo("到期", .scheduled, Date().addingTimeInterval(-60))) })
        XCTAssertEqual(store.reviewDueCount, 1)
    }

    func testOldLocalDataStillDecodes() throws {
        var library = Library()
        library.entries = [article(read: nil)]
        let data = try JSONEncoder().encode(library)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("\"read\""))
        XCTAssertNil(try JSONDecoder().decode(Library.self, from: data).entries[0].read)
    }

    @MainActor
    func testOpeningMarksOnlyWhatTheUserOpened() throws {
        var first = article(read: false), second = article(read: false)
        first.createdAt = Date()
        second.createdAt = Date().addingTimeInterval(-60)
        let store = try store([first, second])
        XCTAssertFalse(store.awaitsRead(first.id), "自动选中的不算")
        store.select(second.id)
        XCTAssertTrue(store.awaitsRead(second.id))
        store.showSettingsOverlay = true
        XCTAssertFalse(store.awaitsRead(second.id))
        store.showSettingsOverlay = false

        store.setRead(try XCTUnwrap(store.current), true)
        XCTAssertEqual(store.current?.read, true)
        store.setRead(try XCTUnwrap(store.current), false)
        store.select(second.id)
        XCTAssertFalse(store.awaitsRead(second.id), "停在当前页不会又变回已读")
        store.select(first.id)
        store.select(second.id)
        XCTAssertTrue(store.awaitsRead(second.id), "离开再打开才算")
        store.open(first.id, returnTo: .seek)
        XCTAssertTrue(store.awaitsRead(first.id))
    }

    @MainActor
    func testCaptureDoesNotCountAsOpening() throws {
        let store = try store([])
        XCTAssertTrue(store.capture("https://example.com/new", kind: nil, audioId: nil, thoughtful: false))
        XCTAssertNotNil(store.current)
        XCTAssertNil(store.openedByUser)
    }

    @MainActor
    func testBookmarksPageListsInboxAndArchive() throws {
        var kept = article(read: nil), archived = article(read: nil), plain = article(read: nil)
        kept.bookmarked = true
        archived.bookmarked = true
        archived.archived = true
        plain.bookmarked = false
        let store = try store([kept, archived, plain])
        store.navigate(.bookmarks)
        XCTAssertEqual(Set(store.visibleEntries.map(\.id)), [kept.id, archived.id])
        store.select(kept.id)
        XCTAssertEqual(store.route, .bookmarks)
        store.toggleBookmark(kept)
        XCTAssertEqual(store.current?.id, archived.id)
    }

    @MainActor
    func testSelectionFollowsDisplayOrderAndArchiveCanBeUndone() throws {
        var note = Entry(kind: .note, title: "新笔记", originalText: "n")
        note.createdAt = Date()
        let due = todo("到期", .scheduled, Date().addingTimeInterval(-3600), created: Date().addingTimeInterval(-86400 * 3))
        // 最早到期的那条写在海面上，不在「最近收下」里
        let onSea = todo("更早到期", .scheduled, Date().addingTimeInterval(-7200), created: Date().addingTimeInterval(-86400 * 4))
        let store = try store([note, due, onSea])
        store.selection = nil
        XCTAssertEqual(store.current?.id, note.id)
        XCTAssertTrue(store.moveSelection(1))
        XCTAssertEqual(store.selection, due.id)
        store.moveSelection(1)
        XCTAssertEqual(store.selection, due.id)
        store.moveSelection(-1)
        XCTAssertEqual(store.selection, note.id)
        store.moveSelection(1)
        XCTAssertEqual(store.dueTaskCount(), 2)

        store.archive(due)
        XCTAssertEqual(store.archivedUndo, due.id)
        XCTAssertEqual(store.dueTaskCount(), 1)
        store.undoArchive()
        XCTAssertNil(store.archivedUndo)
        XCTAssertEqual(store.selection, due.id)
    }

    @MainActor
    func testTileCompletesOnlyOpenTodos() {
        XCTAssertEqual(TileAction.of(todo("", .scheduled, now)), .complete)
        XCTAssertEqual(TileAction.of(todo("", .proposed, now)), .complete)
        XCTAssertEqual(TileAction.of(todo("", .completed)), .reopen)
        XCTAssertEqual(TileAction.of(article(read: false)), .open)
        XCTAssertEqual(TileAction.of(Entry(kind: .idea, title: "", originalText: "")), .open)
        XCTAssertEqual(TileAction.of(Entry(kind: .note, title: "", originalText: "")), .open)
    }

    @MainActor
    func testReopenSendsOpenStatus() throws {
        var done = todo("完成了", .completed)
        done.version = 2
        let store = try store([done])
        store.reopen(done)
        XCTAssertEqual(store.entries[0].reminder?.status, .undated)
        let wire = try XCTUnwrap(store.library.intents.last?.wire)
        XCTAssertEqual(wire.path, "/items/\(done.id.wire)/task-status")
        XCTAssertEqual(wire.body.flatMap { String(data: $0, encoding: .utf8) }, "{\"status\":\"open\"}")
    }

    @MainActor
    func testReviewReloadsOnlyWhenStaleAndNotTooOften() {
        let today = DailyReview(date: at(2026, 12, 22, 1), timezone: calendar.timeZone.identifier, cards: [])
        let yesterday = DailyReview(date: at(2026, 12, 21, 23), timezone: calendar.timeZone.identifier, cards: [])
        func should(_ review: DailyReview?, _ since: TimeInterval) -> Bool {
            Store.shouldReloadReview(review, lastAttempt: now.addingTimeInterval(-since), minimumGap: 600,
                                     now: now, calendar: calendar)
        }
        XCTAssertFalse(should(today, 86400))
        XCTAssertTrue(should(yesterday, 86400))
        XCTAssertTrue(should(nil, 601))
        XCTAssertFalse(should(yesterday, 4))
    }

    @MainActor
    func testArrowKeysIgnoreTextEditingAndModifiers() {
        XCTAssertEqual(ListArrowKeys.step(keyCode: 125, modifiers: [.numericPad, .function], editingText: false), 1)
        XCTAssertEqual(ListArrowKeys.step(keyCode: 126, modifiers: [], editingText: false), -1)
        XCTAssertNil(ListArrowKeys.step(keyCode: 125, modifiers: [], editingText: true))
        XCTAssertNil(ListArrowKeys.step(keyCode: 125, modifiers: .command, editingText: false))
        XCTAssertNil(ListArrowKeys.step(keyCode: 36, modifiers: [], editingText: false))
    }

    @MainActor
    func testNativeLongListRevealsKeyboardSelectionAfterResizing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-list-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory)
        let store = session.store
        let controller = NSHostingController(rootView: MainView(session: session, store: store, draft: session.captureDraft,
            voice: session.voice, capture: {}, tryPanel: {}, saveShortcut: { _, _, _ in }))
        controller.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 780),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1280, height: 780))
        defer { window.contentViewController = nil }
        let host = controller.view
        XCTAssertTrue(store.transaction { $0.entries = Fixtures.board("many") })
        XCTAssertGreaterThanOrEqual(store.shownEntries.count, 2000)

        func firstSubview<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
            if let match = view as? T { return match }
            return view.subviews.lazy.compactMap { firstSubview($0, type) }.first
        }
        func layout() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        layout()
        let outline = try XCTUnwrap(firstSubview(host, NSOutlineView.self))
        let scroll = try XCTUnwrap(outline.enclosingScrollView)
        XCTAssertGreaterThan(outline.numberOfRows, 2000)
        let installDeadline = Date().addingTimeInterval(2)
        while !(scroll.verticalScroller is PaperScroller) && Date() < installDeadline {
            layout()
        }
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertTrue(scroll.verticalScroller is PaperScroller)
        let keys = try XCTUnwrap(firstSubview(host, ListArrowKeys.KeyView.self))
        let last = Array(store.shownEntries.suffix(2))

        func assertVisible(rowsFromEnd: Int, line: UInt = #line) {
            let deadline = Date().addingTimeInterval(2)
            repeat {
                layout()
                // 最后一行是输入条留白，倒数第二行才是最后一条记录。
                let frame = outline.rect(ofRow: outline.numberOfRows - rowsFromEnd)
                var unobscured = outline.visibleRect
                unobscured.origin.y += Fold.tabsHeight
                unobscured.size.height -= Fold.tabsHeight + 72
                if unobscured.contains(frame) { return }
            } while Date() < deadline
            let frame = outline.rect(ofRow: outline.numberOfRows - rowsFromEnd)
            XCTFail("Selected row \(frame) is outside the unobscured viewport \(outline.visibleRect); clip \(scroll.contentView.bounds)", line: line)
        }

        store.select(last[0].id)
        assertVisible(rowsFromEnd: 3)
        XCTAssertNil(keys.handle(try key(125)))
        XCTAssertEqual(store.selection, last[1].id)
        assertVisible(rowsFromEnd: 2)
        XCTAssertNil(keys.handle(try key(125)))
        XCTAssertEqual(store.selection, last[1].id)
        XCTAssertNotNil(keys.handle(try key(126, flags: .command)))
        XCTAssertEqual(store.selection, last[1].id)

        // 模拟窗口过渡时 AppKit 换回系统滚动条，首行已回收也要复原纸面样式。
        scroll.verticalScroller = NSScroller()
        scroll.scrollerStyle = .legacy
        window.setContentSize(NSSize(width: 960, height: 560))
        layout()
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, NSSize(width: 960, height: 560))
        XCTAssertNil(keys.handle(try key(126)))
        XCTAssertEqual(store.selection, last[0].id)
        assertVisible(rowsFromEnd: 3)
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertTrue(scroll.verticalScroller is PaperScroller)

        let tabsY = Fold.barHeight + Fold.tabsHeight / 2
        let tabPoint = NSPoint(x: 70, y: host.isFlipped ? tabsY : host.bounds.maxY - tabsY)
        let hit = try XCTUnwrap(host.hitTest(host.convert(tabPoint, to: host.superview)))
        XCTAssertFalse(hit.isDescendant(of: scroll), "The native rows must not receive clicks through the pinned tabs")
        XCTAssertFalse(window.isVisible)
    }

    func testExtractionInfoMessagesAreNotErrorsAndPartialUsesActualReason() throws {
        let id = UUID().wire
        // 1. 确定无音轨视频：succeeded + full + message，绝不当成错误，列表不报失败且保留未读状态
        let silentPending = try XCTUnwrap(WireMapping.entry([
            "id": id, "type": "article", "title": "演示视频", "read": false, "version": 1,
            "source": ["kind": "x", "url": "https://x.com/u/status/1"],
            "extraction": ["state": "succeeded", "coverage": "full", "snapshot_id": "s1",
                           "message": "视频无音轨，以下依据画面提炼。"],
            "processing": ["state": "running", "error": NSNull()]
        ], existing: nil))
        XCTAssertNil(silentPending.processingError)
        XCTAssertFalse(silentPending.hasProcessingFailure)
        XCTAssertEqual(silentPending.extractionNote, "视频无音轨，以下依据画面提炼。")
        let pendingMeta = RowMeta.make(silentPending, connected: true, syncFailed: false, now: now)
        XCTAssertFalse(pendingMeta.failed)
        XCTAssertEqual(pendingMeta.parts.last?.text, "待提炼")

        let silentDone = try XCTUnwrap(WireMapping.entry([
            "id": id, "type": "article", "title": "演示视频", "read": false, "version": 1,
            "source": ["kind": "x", "url": "https://x.com/u/status/1"],
            "extraction": ["state": "succeeded", "coverage": "full", "snapshot_id": "s1",
                           "message": "视频无音轨，以下依据画面提炼。"],
            "processing": ["state": "idle", "error": NSNull()],
            "analysis": ["summary": "演示画面提炼", "reason": "", "category": "技术"]
        ], existing: nil))
        XCTAssertNil(silentDone.processingError)
        XCTAssertFalse(silentDone.hasProcessingFailure)
        XCTAssertTrue(silentDone.isUnread)

        // 2. partial 记录（含历史 X 记录）使用实际原因，且不标成失败、不影响未读
        let partialEntry = try XCTUnwrap(WireMapping.entry([
            "id": id, "type": "article", "title": "历史 X 视频", "read": false, "version": 1,
            "source": ["kind": "x", "url": "https://x.com/u/status/2"],
            "extraction": ["state": "partial", "coverage": "partial", "snapshot_id": "s2",
                           "message": "没有识别到口播，以下依据画面提炼。"],
            "processing": ["state": "idle", "error": NSNull()],
            "analysis": ["summary": "画面摘要", "reason": "没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分。"]
        ], existing: nil))
        XCTAssertNil(partialEntry.processingError)
        XCTAssertFalse(partialEntry.hasProcessingFailure)
        XCTAssertTrue(partialEntry.isUnread)
        XCTAssertEqual(partialEntry.partialCoverageNotice, "没有识别到口播，以下依据画面提炼。")

        // 3. 兼容升级前本地缓存的旧记录（extractionState/extractionMessage 缺失，processingError 被误填入说明）
        var legacyCached = article(read: false)
        legacyCached.coverage = "partial"
        legacyCached.processingError = "没有识别到口播，以下依据画面提炼。"
        legacyCached.reading?.reason = "没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分。"
        XCTAssertFalse(legacyCached.hasProcessingFailure)
        XCTAssertTrue(legacyCached.isUnread)
        XCTAssertEqual(legacyCached.partialCoverageNotice, "没有识别到口播，以下依据画面提炼。")

        // 4. 缺少原因时回退默认文案
        var noReason = article(read: false)
        noReason.coverage = "partial"
        XCTAssertEqual(noReason.partialCoverageNotice, Entry.defaultPartialNotice)

        // 5. 真正失败仍保持失败态与红标
        let failedEntry = try XCTUnwrap(WireMapping.entry([
            "id": id, "type": "article", "title": "失败文章", "read": false, "version": 1,
            "source": ["kind": "web", "url": "https://example.com/404"],
            "extraction": ["state": "failed", "coverage": "none", "snapshot_id": NSNull(),
                           "message": "页面不存在。"],
            "processing": ["state": "failed", "error": ["code": "not_found", "message": "页面不存在。"]]
        ], existing: nil))
        XCTAssertEqual(failedEntry.processingError, "页面不存在。")
        XCTAssertTrue(failedEntry.hasProcessingFailure)
        XCTAssertNil(failedEntry.extractionNote)
        let failedMeta = RowMeta.make(failedEntry, connected: true, syncFailed: false, now: now)
        XCTAssertTrue(failedMeta.failed)
        XCTAssertEqual(failedMeta.parts.last, RowMeta.Part(text: "提取失败", tone: .rust))
    }

    @MainActor
    func testToastDropsOnlyASingleTrailingFullStop() {
        XCTAssertEqual(MainView.toastText("已存本机。"), "已存本机")
        XCTAssertEqual(MainView.toastText("没有保存。请再试一次。"), "没有保存。请再试一次。")
        XCTAssertEqual(MainView.toastText("归档了"), "归档了")
    }
}
