import XCTest
@testable import Shiye

final class HighlightsTests: XCTestCase {
    private func mark(_ dimension: String, _ level: String, better: Bool) -> Assessment {
        Assessment(dimension: dimension, label: dimension, level: level, levelLabel: "\(dimension)-\(level)", reason: "", higherIsBetter: better)
    }
    private func reading(_ marks: [Assessment]?) -> Reading {
        Reading(judgment: "", reason: "", summary: "", recommendations: [], assessments: marks)
    }

    func testProblemsComeBeforeStrengths() {
        let value = reading([mark("knowledge", "high", better: true), mark("clickbait", "high", better: false),
                             mark("credibility", "low", better: true)])
        XCTAssertEqual(value.highlights(2).map(\.dimension), ["clickbait", "credibility"])
        XCTAssertEqual(value.highlights(3).map(\.dimension), ["clickbait", "credibility", "knowledge"])
    }

    func testAbsenceOfProblemsIsNotAHighlight() {
        XCTAssertTrue(reading([mark("clickbait", "low", better: false), mark("knowledge", "medium", better: true)]).highlights(3).isEmpty)
        XCTAssertTrue(reading(nil).highlights(3).isEmpty)
    }
}
