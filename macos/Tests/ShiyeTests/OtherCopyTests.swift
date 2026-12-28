import XCTest
@testable import Shiye

final class OtherCopyTests: XCTestCase {
    func testNormalLaunchWaitsForOtherProcesses() {
        XCTAssertEqual(OtherCopy.blocking(running: [10, 11, 12], own: 11, environment: [:]), [10, 12])
        XCTAssertEqual(OtherCopy.blocking(running: [11], own: 11, environment: [:]), [])
        XCTAssertEqual(OtherCopy.blocking(running: [], own: 11, environment: [:]), [])
    }

    func testAcceptanceBuildRefusesTheRealLibrary() {
        let test = "com.shiye.macos.localtest"
        XCTAssertTrue(OtherCopy.wouldTouchRealLibrary(bundle: test, environment: [:]))
        XCTAssertFalse(OtherCopy.wouldTouchRealLibrary(bundle: test, environment: ["SHIYE_DATA_DIR": "/tmp/x"]))
        XCTAssertFalse(OtherCopy.wouldTouchRealLibrary(bundle: "com.shiye.macos", environment: [:]))
    }

    func testIsolatedRunNeverLooksAtOthers() {
        XCTAssertEqual(OtherCopy.blocking(running: [10, 11], own: 11, environment: ["SHIYE_DATA_DIR": "/tmp/x"]), [])
    }
}
