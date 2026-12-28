import XCTest
@testable import Shiye

final class ReviewSearchTests: XCTestCase {
    private func article(_ title: String) -> Entry {
        Entry(kind: .article, title: title, originalText: "")
    }

    private func task(_ title: String, _ status: Reminder.Status, _ date: Date? = nil) -> Entry {
        var entry = Entry(kind: .task, title: title, originalText: title)
        entry.reminder = Reminder(status: status, date: date)
        return entry
    }

    func testSearchCoversTitleNotesAndReading() {
        let titled = article("工位看板的五种布局")
        var noted = article("甲")
        noted.captureNotes = ["给班长参考的排产表"]
        var read = article("乙")
        read.reading = Reading(judgment: "值得读", reason: "", summary: "只交接未闭环事项", recommendations: [],
                               category: "车间管理", keyPoints: ["离开前复述一次"])
        let entries = [titled, noted, read]
        func hits(_ query: String) -> [UUID] { LocalSearch.citations(for: query, entries: entries).map(\.entryId) }

        XCTAssertEqual(hits("看板"), [titled.id])
        XCTAssertEqual(hits("排产表"), [noted.id])
        XCTAssertEqual(hits("未闭环"), [read.id])
        XCTAssertEqual(hits("复述"), [read.id])
        XCTAssertEqual(hits("车间管理"), [read.id])
        XCTAssertEqual(hits("火星基地"), [])
        XCTAssertEqual(hits("  "), [])
    }

    func testSearchPointsAtTheMatchingParagraphAndRanksTitleFirst() {
        var body = article("交接记录")
        body.paragraphs = [Paragraph(id: "1", title: "", text: "开头"), Paragraph(id: "2", title: "", text: "这里讲看板")]
        let titled = article("看板")
        let hits = LocalSearch.citations(for: "看板", entries: [body, titled])
        XCTAssertEqual(hits.map(\.entryId), [titled.id, body.id])
        XCTAssertNil(hits[0].paragraphId)
        XCTAssertEqual(hits[1].paragraphId, "2")

        var deleted = titled
        deleted.deleted = true
        XCTAssertTrue(LocalSearch.citations(for: "看板", entries: [deleted]).isEmpty)
    }

    func testTitleIsNotRepeatedBelowItself() {
        XCTAssertNil(TitleEcho.distinct("核对试产清单", from: "核对试产清单"))
        XCTAssertNil(TitleEcho.distinct(" 核对试产清单\n", from: "核对试产清单"))
        XCTAssertNil(TitleEcho.distinct("", from: "核对试产清单"))
        XCTAssertNil(TitleEcho.distinct(nil, from: "核对试产清单"))
        XCTAssertEqual(TitleEcho.distinct("整理供应商打样反馈\n尺寸再确认", from: "整理供应商打样反馈"), "尺寸再确认")
        XCTAssertNil(TitleEcho.distinct("整理供应商打样反馈。", from: "整理供应商打样反馈"))
        // 截断过的标题：下面给完整的一段，而不是半句尾巴。
        XCTAssertEqual(TitleEcho.distinct("夜班交接只保留还没闭环的事项", from: "夜班交接只保留还没…"), "夜班交接只保留还没闭环的事项")
        XCTAssertEqual(TitleEcho.distinct("看看尺寸", from: "整理反馈"), "看看尺寸")
    }

    func testReviewSections() {
        let due = task("到期", .scheduled, Date(timeIntervalSinceNow: -60))
        let proposed = task("待确认", .proposed, Date(timeIntervalSinceNow: 3600))
        let undated = [task("无日期一", .undated), task("无日期二", .undated), task("无日期三", .undated)]
        let sections = ReviewSection.build(entries: [due, proposed] + undated, local: [proposed] + undated,
                                           remote: [], association: nil)
        XCTAssertEqual(sections.map(\.group), [.due, .proposed, .undated])
        XCTAssertEqual(sections.map(\.items.count), [1, 1, 2])

        let idea = Entry(kind: .idea, title: "想法", originalText: "")
        let evidence = Citation(entryId: UUID(), paragraphId: "1", title: "文", source: "网页", quote: "引文")
        let related = ReviewSection.build(entries: undated, local: undated, remote: [],
                                          association: (idea, article("文"), evidence))
        XCTAssertEqual(related.map(\.group), [.undated, .relation])
        XCTAssertEqual(related.map(\.items.count), [2, 1])

        let cards = ["unconfirmed_task", "undated_task", "relation", "reread"].compactMap {
            ReviewCard(["id": UUID().uuidString, "kind": $0, "items": [JSON]()])
        }
        XCTAssertEqual(ReviewSection.build(entries: [], local: [], remote: cards, association: nil).map(\.group),
                       [.proposed, .undated, .reread, .relation])
        XCTAssertTrue(ReviewSection.build(entries: [], local: [], remote: [], association: nil).isEmpty)
    }

    @MainActor
    func testCompletionWaitsForUndoWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, fixture: true)
        let id = try XCTUnwrap(store.entries.first { $0.kind == .task }?.id)
        func status() -> Reminder.Status? { store.entries.first { $0.id == id }?.reminder?.status }

        let completion = ReviewCompletion(delay: .milliseconds(30))
        completion.complete(id, in: store)
        XCTAssertNotEqual(status(), .completed)
        completion.undo(id)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNotEqual(status(), .completed)

        completion.complete(id, in: store)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(status(), .completed)
        XCTAssertTrue(completion.pending.isEmpty)

        let other = try XCTUnwrap(store.entries.first { $0.kind == .task && $0.id != id }?.id)
        let slow = ReviewCompletion(delay: .seconds(60))
        slow.complete(other, in: store)
        slow.flush(in: store)
        XCTAssertEqual(store.entries.first { $0.id == other }?.reminder?.status, .completed)
    }
}

final class SeekTextTests: XCTestCase {
    func testHighlightMarksOnlyWhatMatched() {
        let marked = SeekHighlight.text("下次拍瀑布用慢门", query: "慢门")
        XCTAssertEqual(marked.runs.filter { $0.foregroundColor != nil }.map { String(marked[$0.range].characters) }, ["慢门"])
        XCTAssertTrue(SeekHighlight.text("下次拍瀑布", query: "  ").runs.allSatisfy { $0.foregroundColor == nil })
    }

    func testTimeLabels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = ISO8601DateFormatter().date(from: "2026-12-26T12:00:00+08:00")!
        func label(_ value: String, withDay: Bool = false) -> String {
            SeekTime.label(ISO8601DateFormatter().date(from: value)!, now: now, calendar: calendar, withDay: withDay)
        }
        XCTAssertEqual(label("2026-12-26T10:42:00+08:00"), "10:42")
        XCTAssertEqual(label("2026-12-26T10:42:00+08:00", withDay: true), "今天 10:42")
        XCTAssertEqual(label("2026-12-25T19:30:00+08:00"), "昨天")
        XCTAssertEqual(label("2026-11-02T08:00:00+08:00"), "11 月 2 日")
        XCTAssertEqual(label("2025-09-18T08:00:00+08:00"), "2025 年 9 月 18 日")
    }

    /// 正文里写的 [3] 要对上编号 3 的依据，不能按行号数。
    func testCitationKeepsTheNumberUsedInTheAnswer() {
        let answer = WireMapping.question(["id": UUID().uuidString, "status": "succeeded", "answer": "见 [3]", "citations": [
            ["n": 1, "origin": "knowledge", "external_ref": "a.md", "quote": "甲"],
            ["n": 3, "item_id": UUID().uuidString, "title": "乙", "quote": "乙"]
        ]])
        XCTAssertEqual(answer?.citations.map(\.n), [3])
        XCTAssertEqual(answer?.knowledge?.map(\.id), [1])
    }

    /// 没答成和答不上来是两回事。
    func testFailedQuestionIsNotTreatedAsNoEvidence() {
        func answer(_ status: String) -> StandingAnswer? {
            WireMapping.question(["id": UUID().uuidString, "status": status, "gap": "缺档位"])
        }
        XCTAssertNil(answer("succeeded")?.failed)
        XCTAssertEqual(answer("failed")?.failed, true)
        XCTAssertEqual(answer("invalidated")?.failed, true)
        XCTAssertNil(answer("running"))
    }
}

final class ExcerptProgressTests: XCTestCase {
    /// 预览里不出现差异格式自带的文件名和行号。
    func testPreviewShowsOnlyContent() {
        XCTAssertEqual(ExcerptView.changedLines("--- /dev/null\n+++ 拾页/甲.md\n@@ -0,0 +1,2 @@\n+---\n+甲\n"), ["+---", "+甲"])
        XCTAssertEqual(ExcerptView.changedLines("--- a\n+++ a\n@@ -1 +1 @@\n 甲\n@@ -9 +9 @@\n+乙"), [" 甲", "…", "+乙"])
        XCTAssertEqual(ExcerptView.changedLines(" 甲\n+乙"), [" 甲", "+乙"])
    }

    func testStatusOnlySaysWhatIsKnown() {
        var excerpt = Excerpt(text: "摘录", citations: [], target: .obsidian)
        XCTAssertEqual(ExcerptProgress.of(nil, pending: true), .queued)
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: true), .queued)
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: false), .writing)
        excerpt.writeStatus = "written"
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: false), .written)
        excerpt.writeStatus = "failed"
        excerpt.error = "磁盘满了"
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: false), .failed("磁盘满了"))
        excerpt.writeStatus = "conflict"
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: false), .conflict)
        excerpt.writeStatus = nil
        excerpt.status = "needs_preview"
        XCTAssertEqual(ExcerptProgress.of(excerpt, pending: false), .rejected("磁盘满了"))
    }
}
