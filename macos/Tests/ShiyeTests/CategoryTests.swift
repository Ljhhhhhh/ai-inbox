import Foundation
import XCTest
@testable import Shiye

/// 点文章分类，在左侧列出同类文章。
@MainActor
final class CategoryTests: XCTestCase {
    private func article(_ title: String, _ category: String?, age: TimeInterval = 0) -> Entry {
        var entry = Entry(kind: .article, title: title, originalText: "https://example.com/\(title)")
        entry.reading = Reading(judgment: "值得选读", reason: "", summary: "摘要", recommendations: [], category: category)
        entry.createdAt = Date().addingTimeInterval(-age)
        return entry
    }

    private func store(_ entries: [Entry]) throws -> Store {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-category-\(UUID().wire)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        XCTAssertTrue(store.transaction { $0.entries = entries })
        return store
    }

    func testListsInboxAndArchiveOfSameCategoryOnly() throws {
        let first = article("甲", "技术")
        var archived = article("乙", " 技术 ", age: 60)
        archived.archived = true
        var deleted = article("丙", "技术", age: 120)
        deleted.deleted = true
        var task = article("丁", "技术", age: 180)
        task.kind = .task
        let store = try store([first, archived, deleted, task, article("戊", "健康"), article("己", nil), article("庚", " ")])
        store.select(first.id)
        XCTAssertEqual(store.categoryCount("技术"), 2)
        XCTAssertNil(article("庚", " ").categoryName)

        store.openCategory("技术")
        XCTAssertEqual(store.shownEntries.map(\.title), ["甲", "乙"])
        XCTAssertEqual(store.current?.id, first.id)
        XCTAssertTrue(store.moveSelection(1))
        XCTAssertEqual(store.current?.id, archived.id)
        XCTAssertNotNil(store.categoryScope)

        store.openCategory("没有这个分类")
        XCTAssertEqual(store.categoryScope?.name, "技术")
    }

    /// 正在看、正在写或开着浮层时，每日回顾不能把右边换走。
    func testIdleOnlyWhenNothingIsOpen() throws {
        let entry = article("甲", "技术")
        let store = try store([entry])
        XCTAssertTrue(store.idleOnInbox)
        store.select(entry.id)
        XCTAssertFalse(store.idleOnInbox)
        store.paneClosed = true
        XCTAssertTrue(store.idleOnInbox)
        store.compose()
        XCTAssertFalse(store.idleOnInbox)
        store.endComposing()
        store.showSeekOverlay = true
        XCTAssertFalse(store.idleOnInbox)
    }

    func testReturningRestoresListFilterArticleAndContext() throws {
        let origin = article("甲", "技术")
        let other = article("乙", "技术", age: 60)
        let store = try store([origin, other, article("丙", "健康", age: 90), Entry(kind: .note, title: "笔记", originalText: "笔记")])
        store.open(origin.id, returnTo: .seek)
        store.filter = .article
        store.tab = .snapshot
        store.openCategory("技术")
        XCTAssertEqual(store.returnContext, .seek)
        store.select(other.id)
        XCTAssertNil(store.returnContext)

        store.closeCategory()
        XCTAssertNil(store.categoryScope)
        XCTAssertEqual(store.route, .inbox)
        XCTAssertEqual(store.filter, .article)
        XCTAssertEqual(store.current?.id, origin.id)
        XCTAssertEqual(store.tab, .snapshot)
        XCTAssertEqual(store.returnContext, .seek)
        XCTAssertEqual(store.shownEntries.count, 3)
    }

    func testReturningToArchiveAndBookmarks() throws {
        var archived = article("甲", "技术")
        archived.archived = true
        archived.bookmarked = true
        let store = try store([archived, article("乙", "技术", age: 60)])
        for route in [Store.Route.archive, .bookmarks] {
            store.navigate(route)
            store.openCategory("技术")
            store.moveSelection(1)
            XCTAssertEqual(store.current?.title, "乙")
            store.closeCategory()
            XCTAssertEqual(store.route, route)
            XCTAssertEqual(store.shownEntries.map(\.id), [archived.id])
            XCTAssertEqual(store.current?.id, archived.id)
        }
    }

    func testArchivingKeepsRowAndMissingOriginFallsBack() throws {
        let origin = article("甲", "技术")
        let other = article("乙", "技术", age: 60)
        let rest = article("丙", "健康", age: 90)
        let store = try store([origin, other, rest])
        store.select(origin.id)
        store.openCategory("技术")
        store.archive(origin)
        XCTAssertEqual(store.shownEntries.count, 2)
        XCTAssertEqual(store.current?.id, origin.id)
        store.closeCategory()
        XCTAssertEqual(store.current?.id, other.id)
        XCTAssertEqual(store.selection, other.id)
    }

    func testEmptiedCategoryReturnsToList() throws {
        let one = article("甲", "技术")
        let two = article("乙", "技术", age: 60)
        let rest = article("丙", "健康", age: 90)
        let store = try store([one, two, rest])
        store.select(one.id)
        store.openCategory("技术")
        store.correctKind(one, .note, reveal: false)
        XCTAssertEqual(store.shownEntries.map(\.id), [two.id])
        XCTAssertEqual(store.current?.id, two.id)
        store.delete(two)
        XCTAssertNil(store.categoryScope)
        XCTAssertEqual(store.current?.id, one.id)
    }

    func testArticleBeingReprocessedStaysWhileOpen() throws {
        let one = article("甲", "技术")
        let store = try store([one, article("乙", "技术", age: 60)])
        store.select(one.id)
        store.openCategory("技术")
        XCTAssertTrue(store.transaction { library in
            library.entries = library.entries.map { var entry = $0; if entry.id == one.id { entry.reading = nil }; return entry }
        })
        store.selectIfMissing()
        XCTAssertEqual(store.current?.id, one.id)
        XCTAssertEqual(store.shownEntries.count, 2)
    }

    func testLeavingByOtherRoutesEndsCategory() throws {
        let one = article("甲", "技术")
        let store = try store([one, article("乙", "技术", age: 60)])
        for leave in [{ store.navigate(.inbox) }, { store.navigate(.archive) }, { store.navigate(.review) }, { store.open(one.id) }] {
            store.open(one.id)
            store.openCategory("技术")
            XCTAssertNotNil(store.categoryScope)
            leave()
            XCTAssertNil(store.categoryScope)
        }
        // 索问只是盖在上面，关掉后仍在同类文章里
        store.openCategory("技术")
        store.navigate(.search)
        XCTAssertNotNil(store.categoryScope)
    }

    func testRowShowsSourceAndArchivedInsteadOfCategory() {
        var entry = article("甲", "技术")
        entry.archived = true
        let text = { (inCategory: Bool) in
            RowMeta.make(entry, connected: true, syncFailed: false, now: Date(), inCategory: inCategory).parts.map(\.text)
        }
        XCTAssertEqual(text(false), ["技术"])
        XCTAssertEqual(text(true), [entry.source.label, "已归档"])
        entry.archived = false
        XCTAssertEqual(text(true), [entry.source.label])
    }
}
