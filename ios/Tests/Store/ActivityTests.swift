import XCTest
@testable import Fubiao

/// 列表上的处理状态只照服务端报的说。
final class ActivityTests: XCTestCase {
    private func activity(_ state: String, stage: String, policy: String? = nil) throws -> InboxActivity? {
        let item = RemoteItem(id: UUID(), version: 1, type: "idea", bodyText: "", capturedAt: Date(), deletedAt: nil,
                              archived: false, processingPolicy: policy,
                              processing: .init(error: nil, stage: stage, state: state))
        return item.details.activity
    }

    func testRunningFailedAndIdle() throws {
        XCTAssertEqual(try activity("queued", stage: "transcribe"), InboxActivity(text: "正在听写和整理"))
        XCTAssertEqual(try activity("running", stage: "analyze"), InboxActivity(text: "正在提炼"))
        XCTAssertEqual(try activity("failed", stage: "transcribe")?.running, false)
        XCTAssertEqual(try activity("failed", stage: "transcribe")?.retryStage, "transcribe")
        XCTAssertNil(try activity("idle", stage: "transcribe"))
        XCTAssertNil(try activity("running", stage: "analyze", policy: "storage_only_v1"))
    }
}
