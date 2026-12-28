import XCTest
@testable import Fubiao

/// The shared samples are real server responses; every item and voice proposal in them must decode.
final class ContractSampleTests: XCTestCase {
    func testItemsAndProposalsInSharedSamplesDecode() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../contracts/fixtures").standardizedFileURL
        var items = [RemoteItem](), proposals = [RemoteItem.Proposal]()
        func walk(_ value: Any) throws {
            if let object = value as? [String: Any] {
                let decode = { try JSONSerialization.data(withJSONObject: object) }
                if object["body_text"] != nil, object["version"] != nil, object["captured_at"] != nil {
                    items.append(try SyncWire.decoder().decode(RemoteItem.self, from: decode()))
                }
                if object["after_state"] != nil, object["source_item_id"] != nil {
                    proposals.append(try SyncWire.decoder().decode(RemoteItem.Proposal.self, from: decode()))
                }
                for child in object.values { try walk(child) }
            } else if let list = value as? [Any] {
                for child in list { try walk(child) }
            }
        }
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
            try walk(JSONSerialization.jsonObject(with: Data(contentsOf: file)))
        }
        XCTAssertGreaterThan(items.count, 10)
        XCTAssertFalse(proposals.isEmpty)
        let move = try XCTUnwrap(proposals.first { $0.action == "reschedule" }).local
        XCTAssertNotNil(move.currentReminderAt)
        XCTAssertNotNil(move.proposedReminderAt)
        XCTAssertTrue(items.contains { $0.details.transcript?.state == .succeeded })
        XCTAssertTrue(items.contains { $0.details.suggestion != nil })
    }
}
