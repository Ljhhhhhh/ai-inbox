import XCTest
@testable import Shiye

final class AddPhoneTests: XCTestCase {
    private let loopback = "shiye://pair?base_url=http%3A%2F%2F127.0.0.1%3A8000&code=A"

    func testServerAddressIsUsedWhenPhonesCanReachIt() {
        let uri = "shiye://pair?base_url=https%3A%2F%2Fexample.com&code=A"
        XCTAssertEqual(PairingInvite.make(serverURI: uri, code: "A", ownBase: "https://other.example"), .code(uri))
    }

    func testLoopbackServerAddressFallsBackToTheMacAddress() {
        XCTAssertEqual(
            PairingInvite.make(serverURI: loopback, code: "A", ownBase: "https://phone.example:8443"),
            .code("shiye://pair?base_url=https%3A%2F%2Fphone.example%3A8443&code=A"))
    }

    func testAddressesPhonesCannotUseAreReported() {
        for base in ["http://localhost:8000", "http://192.168.1.2:8000"] {
            guard case .unreachable = PairingInvite.make(serverURI: loopback, code: "A", ownBase: base) else {
                return XCTFail("手机连不上 \(base)")
            }
        }
    }

    func testQRCodeIsGenerated() {
        XCTAssertNotNil(PairingInvite.qrImage("shiye://pair?code=A"))
    }
}
