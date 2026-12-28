#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Fubiao

@MainActor
final class WidgetFaceTests: XCTestCase {
    /// iPhone 上小、中两种小组件常见的两档尺寸。
    private let sizes: [(small: Bool, size: CGSize)] = [
        (true, CGSize(width: 158, height: 158)), (false, CGSize(width: 338, height: 158)),
        (true, CGSize(width: 170, height: 170)), (false, CGSize(width: 364, height: 170)),
    ]

    private func image(small: Bool, size: CGSize, night: Bool, fullColor: Bool,
                       tap: WidgetAction = .write) throws -> UIImage {
        let face = WidgetFace(small: small, night: night, fullColor: fullColor, tap: tap)
            .frame(width: size.width, height: size.height)
            .background(fullColor ? Tide.raised : Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, night || !fullColor ? .dark : .light)
        let renderer = ImageRenderer(content: face)
        renderer.scale = 3
        return try XCTUnwrap(renderer.uiImage)
    }

    func testBothFamiliesRenderDayNightAndTinted() throws {
        for (small, size) in sizes {
            for (name, night, fullColor) in [("day", false, true), ("night", true, true), ("tinted", false, false)] {
                let picture = try image(small: small, size: size, night: night, fullColor: fullColor)
                XCTAssertEqual(picture.size.width, size.width, accuracy: 1)
                let attachment = XCTAttachment(image: picture)
                attachment.name = "widget-\(small ? "small" : "medium")-\(Int(size.height))-\(name)"
                attachment.lifetime = .keepAlways
                add(attachment)
                if let directory = ProcessInfo.processInfo.environment["FUBIAO_SHOTS"] {
                    try picture.pngData()?.write(to: URL(fileURLWithPath: directory)
                        .appendingPathComponent((attachment.name ?? "widget") + ".png"))
                }
            }
        }
    }

    /// 小尺寸画的和点了会做的是同一件事。
    func testSmallFaceFollowsTheChosenTap() throws {
        let size = CGSize(width: 158, height: 158)
        var pictures: [Data] = []
        for tap in WidgetAction.allCases {
            let picture = try image(small: true, size: size, night: false, fullColor: true, tap: tap)
            pictures.append(try XCTUnwrap(picture.pngData()))
            if let directory = ProcessInfo.processInfo.environment["FUBIAO_SHOTS"] {
                try picture.pngData()?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("widget-small-tap-\(tap.rawValue).png"))
            }
        }
        XCTAssertEqual(Set(pictures).count, WidgetAction.allCases.count)
    }

    func testKeyStaysOnThePaperAndInsideTheWidget() {
        for (small, size) in sizes {
            let metrics = WidgetMetrics(size: size, small: small)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(metrics.keyFrame))
            XCTAssertLessThan(metrics.keyFrame.minY, size.height)
            XCTAssertGreaterThan(metrics.keyFrame.maxY, metrics.paperTop)
            XCTAssertGreaterThan(metrics.horizon, 0)
        }
    }
}
#endif
