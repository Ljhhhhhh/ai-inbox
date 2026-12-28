import SwiftUI
import XCTest
@testable import Shiye

@MainActor
final class HomeSeaCacheTests: XCTestCase {
    func testStaticImagesAreReusedAcrossAllDividerPositions() throws {
        for displayScale in [1.0, 2.0] {
            for night in [0.0, 1.0] {
                let cache = SeaCache()
                var config = SeaConfig(width: 1280, height: 272, anchor: 300, night: night)
                let first = try XCTUnwrap(cache.layers(for: config, displayScale: displayScale, followsDivider: true))
                for anchor in 300...430 {
                    config.anchor = CGFloat(anchor)
                    let frame = try XCTUnwrap(cache.layers(for: config, displayScale: displayScale, followsDivider: true))
                    XCTAssertTrue(first.back === frame.back)
                    XCTAssertTrue(first.front === frame.front)
                    XCTAssertEqual(frame.offsetX - first.offsetX, CGFloat(anchor - 300))
                    XCTAssertLessThanOrEqual(frame.offsetX, -1)
                    XCTAssertGreaterThanOrEqual(frame.offsetX + CGFloat(frame.back.width) / displayScale, config.width + 1)
                    XCTAssertEqual(frame.back.width, frame.front.width)
                }
                XCTAssertEqual(cache.renderCount, 1, "\(displayScale)x, night=\(night)")
            }
        }
    }

    func testSplitReservingStillKeysOnWindowSizeHeightSkyAndDisplay() {
        let cache = SeaCache()
        var config = SeaConfig(width: 1140, height: 272)
        var displayScale = 1.0
        func render() { _ = cache.layers(for: config, displayScale: displayScale, followsDivider: true) }
        render()
        config.width = 1280
        config.anchor = 429.5
        render()
        XCTAssertEqual(cache.renderCount, 1)
        config.width += 1
        render()
        config.height = 164
        render()
        config.scale = 0.60
        render()
        config.night = 1
        render()
        config.sky = .deep
        render()
        displayScale = 2
        render()
        XCTAssertEqual(cache.renderCount, 7)
    }

    func testDefaultCacheKeepsItsOriginalDimensionsAndAnchorInvalidation() throws {
        let cache = SeaCache()
        var config = SeaConfig(width: 1280, height: 272, anchor: 300)
        let start = Date()
        for anchor in 300...430 {
            config.anchor = CGFloat(anchor)
            let frame = try XCTUnwrap(cache.layers(for: config, displayScale: 2))
            XCTAssertEqual(frame.offsetX, 0)
            XCTAssertEqual(frame.back.width, 2560)
        }
        let defaultTime = Date().timeIntervalSince(start)
        XCTAssertEqual(cache.renderCount, 131)
        let dividerCache = SeaCache()
        let dividerStart = Date()
        for anchor in 300...430 {
            config.anchor = CGFloat(anchor)
            _ = dividerCache.layers(for: config, displayScale: 2, followsDivider: true)
        }
        let dividerTime = Date().timeIntervalSince(dividerStart)
        XCTAssertEqual(dividerCache.renderCount, 1)
        print(String(format: "Sea cache 1280 pt @2x, 131 positions: default %.1f ms, divider %.1f ms",
                     defaultTime * 1000, dividerTime * 1000))
    }

    func testRenderedDividerSceneCoversEdgesAndKeepsWindowLightingAndAnchoredDetails() throws {
        for scale in [1.0, 2.0] {
            for night in [0.0, 1.0] {
                var skySample: NSColor?
                for anchor in [300.0, 352.5, 430.0] {
                    var config = SeaConfig(width: 960, height: 272, anchor: anchor, night: night, lampOn: true, boat: 830)
                    let buoy = SeaBuoy.tall(anchor: anchor)
                    config.buoy = buoy
                    let shifted = try render(config, scale: scale, followsDivider: true)
                    let original = try render(config, scale: scale, followsDivider: false)
                    XCTAssertEqual(shifted.pixelsWide, original.pixelsWide)
                    XCTAssertEqual(shifted.pixelsHigh, original.pixelsHigh)

                    for y in [5.0, config.horizon - 2, config.horizon + 2, config.totalHeight - 2] {
                        for x in [0.0, config.width - 1 / scale] {
                            XCTAssertEqual(try pixel(shifted, scale: scale, x: x, y: y).alphaComponent, 1, accuracy: 0.004)
                        }
                    }
                    let light = try pixel(shifted, scale: scale, x: 700, y: 95)
                    try assertColor(light, equals: pixel(original, scale: scale, x: 700, y: 95))
                    if night == 0, let skySample { assertColor(light, equals: skySample, tolerance: 0.004) }
                    skySample = light

                    let k = config.scale, origin = config.origin
                    let orb = (x: origin.x + (night == 0 ? 281 : 288) * k, y: origin.y + (night == 0 ? 209 : 197) * k)
                    for point in [
                        orb,
                        (origin.x + 336 * k, origin.y + 166 * k), // 灯塔上的灯
                        (origin.x + 335 * k, origin.y + 202 * k), // 灯塔身
                        (buoy.x, config.height - buoy.up - 14),
                        (830, origin.y + 297 * k) // 帆船固定在窗口右侧
                    ] {
                        try assertColor(pixel(shifted, scale: scale, x: point.0, y: point.1),
                                        equals: pixel(original, scale: scale, x: point.0, y: point.1))
                    }
                }
            }
        }
    }

    private func render(_ config: SeaConfig, scale: CGFloat, followsDivider: Bool) throws -> NSBitmapImageRep {
        let content = SeaArtwork(config: config, followsDivider: followsDivider)
            .environment(\.displayScale, scale)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    private func pixel(_ bitmap: NSBitmapImageRep, scale: CGFloat, x: CGFloat, y: CGFloat) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }

    private func assertColor(_ color: NSColor, equals expected: NSColor, tolerance: CGFloat = 0.035,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(color.redComponent, expected.redComponent, accuracy: tolerance, file: file, line: line)
        XCTAssertEqual(color.greenComponent, expected.greenComponent, accuracy: tolerance, file: file, line: line)
        XCTAssertEqual(color.blueComponent, expected.blueComponent, accuracy: tolerance, file: file, line: line)
    }
}
