import XCTest
@testable import Shiye

@MainActor
final class ReadingTests: XCTestCase {
    private func makeStore() throws -> (Store, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-read-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (Store(directory: dir), dir)
    }

    func testSaveContentKeepsOriginalAndFollowsDerivedTitle() throws {
        let (store, dir) = try makeStore()
        XCTAssertTrue(store.capture("滤芯半年一换\n上次六月", kind: .note, audioId: nil, thoughtful: false))
        let id = store.entries[0].id

        XCTAssertTrue(store.saveContent("滤芯一年一换\n上次六月", of: id))

        let saved = try XCTUnwrap(Store(directory: dir).entries.first { $0.id == id })
        XCTAssertEqual(saved.originalText, "滤芯半年一换\n上次六月")
        XCTAssertEqual(saved.content, "滤芯一年一换\n上次六月")
        XCTAssertEqual(saved.title, "滤芯一年一换")
        XCTAssertTrue(saved.copyText.contains("一年一换"))
        XCTAssertFalse(saved.copyText.contains("半年一换"))
        XCTAssertEqual(saved.listPreview, "上次六月")
    }

    func testSaveContentKeepsCustomTitle() throws {
        let (store, _) = try makeStore()
        XCTAssertTrue(store.capture("原来的内容", kind: .idea, audioId: nil, thoughtful: false))
        var entry = store.entries[0]
        entry.title = "自己起的标题"
        XCTAssertTrue(store.put(entry))

        XCTAssertTrue(store.saveContent("新的内容", of: entry.id))

        XCTAssertEqual(store.entries[0].title, "自己起的标题")
    }

    func testSaveContentRejectsNulAndChangesNothing() throws {
        let (store, _) = try makeStore()
        XCTAssertTrue(store.capture("原来的内容", kind: .note, audioId: nil, thoughtful: false))
        let intents = store.library.intents.count

        XCTAssertFalse(store.saveContent("坏\u{0}内容", of: store.entries[0].id))

        XCTAssertEqual(store.entries[0].content, "原来的内容")
        XCTAssertEqual(store.library.intents.count, intents)
        XCTAssertNotNil(store.notice)
    }

    func testBlankBodyFallsBackToOriginalText() {
        var entry = Entry.capture("原话", kind: .note, audioId: nil)
        entry.bodyText = "  \n"
        XCTAssertEqual(entry.content, "原话")
    }

    func testCitationOpensArticleParagraphAndPreservesReturnContext() throws {
        let (store, _) = try makeStore()
        var entry = Entry(kind: .article, title: "灯塔", originalText: "")
        entry.paragraphs = [Paragraph(id: "p5", title: "图 1", text: "画面描述：傍晚的灯塔。")]
        XCTAssertTrue(store.put(entry))
        let citation = Citation(entryId: entry.id, paragraphId: "p5", title: entry.title, source: "网页", quote: "")

        XCTAssertTrue(store.openDetailCitation(citation, returnTo: .review))
        XCTAssertEqual(store.current?.id, entry.id)
        XCTAssertEqual(store.tab, .snapshot)
        XCTAssertEqual(store.anchor, "p5")
        XCTAssertEqual(store.returnContext, .review)

        var titleMatch = citation
        titleMatch.paragraphId = ""
        XCTAssertTrue(store.openDetailCitation(titleMatch))
        XCTAssertEqual(store.tab, .reading)
        XCTAssertNil(store.anchor)
    }

    func testCitationOpensNoteAndNormalizesConversationMessageID() throws {
        let (store, _) = try makeStore()
        var entry = Entry(kind: .note, title: "手记", originalText: "灯塔")
        let message = Message(role: .assistant, text: "试试慢门", skill: .general)
        entry.messages = [message]
        XCTAssertTrue(store.put(entry))
        var citation = Citation(entryId: entry.id, paragraphId: "p1", title: entry.title, source: "手记", quote: "")
        XCTAssertTrue(store.openDetailCitation(citation, returnTo: .seek))
        XCTAssertEqual(store.tab, .reading)
        XCTAssertNil(store.anchor)

        citation.paragraphId = "message-\(message.id.wire)"
        XCTAssertTrue(store.openDetailCitation(citation, returnTo: .seek))
        XCTAssertEqual(store.tab, .discussion)
        XCTAssertEqual(store.anchor, "message-\(message.id.uuidString)")

        citation.entryId = UUID()
        XCTAssertFalse(store.openDetailCitation(citation))
        XCTAssertEqual(store.current?.id, entry.id)
        XCTAssertEqual(store.returnContext, .seek)
    }
}
