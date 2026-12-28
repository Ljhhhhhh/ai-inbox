#if os(iOS) && !SWIFT_PACKAGE
import XCTest
@testable import Fubiao

// Run on the isolated app after granting its own notification permission. An unattended
// test must never display a consent prompt or remove another test's notifications.
final class SystemReminderTests: XCTestCase {
    func testReplaceAndRemoveActualPendingRequests() async throws {
        guard Bundle.main.bundleIdentifier == "app.fubiao.ios.acceptance" else {
            throw XCTSkip("仅在隔离验收应用运行")
        }
        let center = AppleReminderCenter()
        guard try await center.access(request: false) == .allowed else {
            throw XCTSkip("需要先在隔离验收应用为一条待办允许本机提醒")
        }
        let prefix = "app.fubiao.ios.acceptance.system-test." + UUID().uuidString + "."
        let first = prefix + "1", second = prefix + "2"
        let date = Date().addingTimeInterval(600)
        do {
            try await center.schedule(id: first, at: date)
            var inventory = await center.inventory()
            XCTAssertTrue(inventory.pending.contains(first))
            await center.remove(pending: [first], delivered: [first])
            try await center.schedule(id: second, at: date.addingTimeInterval(60))
            inventory = await center.inventory()
            XCTAssertFalse(inventory.pending.contains(first))
            XCTAssertTrue(inventory.pending.contains(second))
        } catch {
            await center.remove(pending: [first, second], delivered: [first, second])
            throw error
        }
        await center.remove(pending: [first, second], delivered: [first, second])
        let final = await center.inventory()
        XCTAssertTrue(final.pending.isDisjoint(with: [first, second]))
    }
}
#endif
