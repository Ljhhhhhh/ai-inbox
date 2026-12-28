import XCTest
@testable import Fubiao

@MainActor
final class AppRouterTests: XCTestCase {
    private let appID = "app.fubiao.ios.acceptance"

    func testThreeFixedAddressesBecomeRequests() {
        let router = AppRouter()
        for action in WidgetAction.allCases {
            router.open(URL(string: "\(appID)://widget/\(action.rawValue)")!, appID: appID)
            XCTAssertEqual(router.widget?.action, action)
        }
    }

    func testOnlyTheWidgetButtonStartsRecording() {
        let router = AppRouter()
        router.open(WidgetAction.record.url(appID: appID), appID: appID)
        XCTAssertEqual(router.widget?.startsNow, false)
        router.startRecording()
        XCTAssertEqual(router.widget?.action, .record)
        XCTAssertEqual(router.widget?.startsNow, true)

        var blocked = true
        router.mustWait = { blocked }
        router.startRecording()
        blocked = false
        router.release()
        XCTAssertEqual(router.widget?.startsNow, false, "挡着时点的，放行后不能突然开麦")
    }

    func testEveryTapIsItsOwnRequest() {
        let router = AppRouter()
        router.open(WidgetAction.write.url(appID: appID), appID: appID)
        let first = router.widget
        router.open(WidgetAction.write.url(appID: appID), appID: appID)
        XCTAssertNotEqual(router.widget?.id, first?.id)
    }

    func testSnoozeOutsideTheAppOffersUndoOnlyWhileItLasts() {
        let router = AppRouter()
        let now = Date()
        let offer = UndoOffer(itemID: UUID(), undoID: UUID(), until: now.addingTimeInterval(20))
        router.handle(ReminderResponse(offer: offer, changed: true), active: false)
        XCTAssertNil(router.notification, "人不在应用里，不挪动界面")
        XCTAssertEqual(router.recordsChanged, 1)
        router.becameActive(now: now.addingTimeInterval(5))
        XCTAssertEqual(router.notification?.action, .snoozed(undoID: offer.undoID, until: offer.until))

        let late = AppRouter()
        late.handle(ReminderResponse(offer: offer), active: false)
        late.becameActive(now: now.addingTimeInterval(30))
        XCTAssertNil(late.notification)
    }

    /// 别的应用也能打开自定义地址：多一点少一点都不认，也不覆盖已经等着的请求。
    func testForgedAddressesAreIgnored() {
        let router = AppRouter()
        router.open(WidgetAction.write.url(appID: appID), appID: appID)
        let waiting = router.widget
        for text in ["app.fubiao.ios://widget/record", "app.fubiao.ios.dev://widget/record", "https://widget/record",
                     "\(appID)://widget/record?autostart=1", "\(appID)://widget/write?text=x", "\(appID)://widget/record#now",
                     "\(appID)://widget/record/", "\(appID)://widget/record/extra", "\(appID)://widget/RECORD",
                     "\(appID)://user@widget/record", "\(appID)://widget:1/record", "\(appID)://item/\(UUID().uuidString)",
                     "\(appID)://widget/delete", "\(appID)://"] {
            router.open(URL(string: text)!, appID: appID)
            XCTAssertEqual(router.widget, waiting, text)
        }
    }
}
