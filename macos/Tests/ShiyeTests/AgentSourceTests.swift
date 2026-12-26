import Foundation
import XCTest
@testable import Shiye

/// Agent 存入的记录只多一处来源说明；旧服务端和旧缓存没有这个字段也照常工作。
final class AgentSourceTests: XCTestCase {
    private let id = UUID().wire

    private func wire(_ agent: Any?) -> JSON {
        var json: JSON = ["id": id, "type": "note", "title": "结论", "raw_text": "结论", "body_text": "结论"]
        json["created_by_agent"] = agent
        return json
    }

    func testDecodesAgentName() throws {
        let entry = try XCTUnwrap(WireMapping.entry(wire(["id": UUID().wire, "name": "Claude Code"]), existing: nil))
        XCTAssertEqual(entry.agentName, "Claude Code")
        XCTAssertEqual(entry.agentLabel, "Claude Code 整理")
    }

    func testDecodesSharedFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../contracts/fixtures/19_agent_record.json").standardized
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSON)
        let body = fixture.objects("steps")[0].object("response").object("body")
        XCTAssertEqual(WireMapping.entry(body, existing: nil)?.agentName, "Claude Code")
    }

    func testMissingOrNullFieldMeansNoAgent() throws {
        for agent in [nil, NSNull()] as [Any?] {
            let entry = try XCTUnwrap(WireMapping.entry(wire(agent), existing: nil))
            XCTAssertNil(entry.agentName)
            XCTAssertNil(entry.agentLabel)
        }
    }

    func testOldLibraryStillDecodes() throws {
        var entry = Entry(kind: .note, title: "旧记录", originalText: "旧记录")
        entry.agentName = "Codex"
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(Entry.self, from: data).agentName, "Codex")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
        old.removeValue(forKey: "agentName")
        let decoded = try JSONDecoder().decode(Entry.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.agentName)
        XCTAssertEqual(decoded.title, "旧记录")
    }

    func testRowShowsAgentAfterStatus() {
        var entry = Entry(kind: .idea, title: "想法", originalText: "想法")
        let text = { (failed: Bool) in
            RowMeta.make(entry, connected: true, syncFailed: failed, now: Date()).parts.map(\.text)
        }
        XCTAssertEqual(text(false), ["想法"])
        entry.agentName = "Claude Code"
        XCTAssertEqual(text(false), ["想法", "Claude Code 整理"])
        XCTAssertEqual(text(true), ["想法", "同步失败", "Claude Code 整理"])
        XCTAssertTrue(RowMeta.make(entry, connected: true, syncFailed: true, now: Date()).failed)
        entry.kind = .task
        XCTAssertEqual(text(true), ["同步失败", "Claude Code 整理"])
        XCTAssertEqual(text(false), ["无日期", "Claude Code 整理"])
    }

    func testLongNameIsTruncated() {
        var entry = Entry(kind: .note, title: "t", originalText: "t")
        entry.agentName = String(repeating: "长", count: 60)
        XCTAssertEqual(entry.agentLabel, String(repeating: "长", count: 19) + "… 整理")
        entry.agentName = "  "
        XCTAssertNil(entry.agentLabel)
    }
}
