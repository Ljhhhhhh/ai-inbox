import XCTest
@testable import Fubiao

final class ReadingPositionTests: XCTestCase {
    private func snapshot(_ id: UUID = UUID(), paragraphs: Int = 5) -> RecordSnapshot {
        RecordSnapshot(id: id, paragraphs: (1...paragraphs).map {
            RecordSnapshot.Paragraph(id: "p\($0)", index: $0, section: $0, kind: "text", text: "第 \($0) 段")
        })
    }

    func testRemembersWhereReadingStoppedInTheSameVersion() {
        let original = snapshot()
        let saved = ReadingPosition.value("p4", in: original)
        XCTAssertEqual(ReadingPosition.resume(saved, in: original), "p4")
    }

    func testTheTopIsNotWorthRemembering() {
        let original = snapshot()
        XCTAssertNil(ReadingPosition.value("p1", in: original))
        XCTAssertNil(ReadingPosition.value("snapshot.head", in: original))
        XCTAssertNil(ReadingPosition.value(nil, in: original))
    }

    func testAnUpdatedOriginalIsReadFromTheStart() {
        let saved = ReadingPosition.value("p4", in: snapshot())
        // 段落号一样，版本不同：内容可能整个挪了位置。
        XCTAssertNil(ReadingPosition.resume(saved, in: snapshot()))
    }

    func testAMissingParagraphIsNotGuessed() {
        let id = UUID()
        let saved = ReadingPosition.value("p4", in: snapshot(id))
        XCTAssertNil(ReadingPosition.resume(saved, in: snapshot(id, paragraphs: 3)))
        XCTAssertNil(ReadingPosition.resume("乱写的", in: snapshot(id)))
        XCTAssertNil(ReadingPosition.resume(nil, in: snapshot(id)))
    }

    func testMissingOriginalSaysWhy() {
        func words(_ gate: ServerGate, storedOnly: Bool = false, hasLink: Bool = true) -> String {
            ReadingPosition.missing(gate, storedOnly: storedOnly, failure: nil, hasLink: hasLink)
        }
        XCTAssertEqual(words(.unpaired, storedOnly: true), "手机上没有保存这份原文，现在没连服务器。")
        XCTAssertTrue(words(.reconnect).contains("重新连接"))
        XCTAssertTrue(words(.notAuthorized).contains("还没允许"))
        XCTAssertTrue(words(.noConsent, storedOnly: true).contains("只存着"))
        XCTAssertTrue(words(.offline, storedOnly: true).contains("只存着"))
        XCTAssertEqual(words(.offline), "离线时只能看手机上已保存的原文。")
        XCTAssertEqual(words(.ready, hasLink: false), "这里没存下正文。")
    }
}
