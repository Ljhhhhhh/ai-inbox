import SwiftUI
import XCTest
@testable import Shiye

/// 出图自查：`SEA_RENDER_DIR=<目录> swift test --package-path macos --filter SeaRenderTests`。平时跳过。
@MainActor
final class SeaRenderTests: XCTestCase {
    private struct Case: Encodable {
        let name: String
        var w: CGFloat = 1280, h: CGFloat = 272, ax: CGFloat = 352, k: CGFloat = 0.854
        var night = false
        var sky: String?
        var boat: CGFloat?
        var sun: CGFloat = 0
        var vh: CGFloat?
        var bx: CGFloat = 234, bh: CGFloat = 54, up: CGFloat = 19
    }

    private func config(_ c: Case) -> SeaConfig {
        let skies = ["golden": SeaSky.golden, "early": .early, "deep": .deep]
        return SeaConfig(width: c.w, height: c.h, scale: c.k, anchor: c.ax, fullHeight: c.vh, night: c.night ? 1 : 0,
                         sky: c.sky.flatMap { skies[$0] }, sunDrop: c.sun, boat: c.boat,
                         buoy: SeaBuoy(x: c.bx, height: c.bh, up: c.up))
    }

    private func write(_ view: some View, _ url: URL) throws {
        let renderer = ImageRenderer(content: view.environment(\.displayScale, 2))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    func testRender() throws {
        guard let path = ProcessInfo.processInfo.environment["SEA_RENDER_DIR"] else { throw XCTSkip("只在出图时跑") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var cases: [Case] = []
        for night in [false, true] {
            let s = night ? "night" : "day"
            let tall = SeaBuoy.tall(anchor: 300), wide = SeaBuoy.tall(anchor: 430)
            cases += [
                Case(name: "1280x272-\(s)", night: night, boat: 1150),
                Case(name: "960x200-\(s)", w: 960, h: 200, ax: 300, night: night, bx: tall.x),
                Case(name: "2560x272-\(s)", w: 2560, ax: 430, night: night, boat: 1150, bx: wide.x),
                Case(name: "1280x164-\(s)", h: 164, k: 0.6, night: night, bx: 248, bh: 44, up: 11),
                Case(name: "720x190-\(s)", w: 720, h: 190, ax: 250, k: 0.6, night: night, bx: 168, bh: 40, up: 13),
            ]
        }
        cases += ["golden", "early", "deep"].map { (sky: String) in Case(name: "1280x272-\(sky)", sky: sky, boat: 1150) }
        cases.append(Case(name: "1280x272-done", boat: 560, sun: 26))
        // 纸面以下海还在继续（选时间、首次使用）。
        cases += [false, true].map { Case(name: "1080x236-full-\($0 ? "night" : "day")", w: 1080, h: 236, ax: 340, night: $0, boat: 960, vh: 640, bx: 228) }

        for c in cases {
            try write(SeaArtwork(config: config(c)), dir.appendingPathComponent("\(c.name).png"))
        }
        try JSONEncoder().encode(cases).write(to: dir.appendingPathComponent("cases.json"))

        // 沉一下的六帧。
        let driver = BuoyDriver()
        driver.windowKey = true
        driver.windowVisible = true
        driver.dip(side: 1)
        var at = 0.0
        for (i, ms) in [0.0, 100, 200, 350, 550, 900].enumerated() {
            while at < ms { driver.tick(0.004); at += 4 }
            let crop = SeaArtwork(config: config(Case(name: "dip")), driver: driver)
                .offset(x: -154, y: -176).frame(width: 160, height: 122, alignment: .topLeading).clipped()
            try write(crop, dir.appendingPathComponent("dip-\(i)-\(Int(ms))ms.png"))
        }

        // 静态层重画一次要多久（拖动窗口时每 256 pt 一次）。
        for width in [1280.0, 2560] {
            let start = Date()
            _ = SeaCache().layers(for: SeaConfig(width: width, height: 272), displayScale: 2)
            print("静态层 \(Int(width))x272 @2x: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }
    }
}
