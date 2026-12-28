import AppKit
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

    /// 夜间也要深色码配浅底，多数手机扫不出反色码。
    func testQRCodeIsDarkOnLightWithQuietZone() throws {
        let image = try XCTUnwrap(PairingInvite.qrImage("shiye://pair?code=A"))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        // 左上角是静区，往里一个模块（8 像素）是定位图形的外框。
        XCTAssertGreaterThan(try brightness(1, 1), 0.9)
        XCTAssertLessThan(try brightness(12, 12), 0.3)
    }
}
