import XCTest
@testable import PadStepsCore

final class HeartRateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100_000)
    private func average(_ duration: Int, without: [ClosedRange<Int>] = [], bpm: (Int) -> Int = { _ in 110 }) -> Int? {
        let points = (0...duration).filter { second in !without.contains { $0.contains(second) } }
            .map { HeartObservation(at: start.addingTimeInterval(Double($0)), bpm: bpm($0)) }
        return HeartRate.average(points, in: TimeRange(start: start, end: start.addingTimeInterval(Double(duration))))
    }
    func testCompleteDataAndOneShortDropout() {
        XCTAssertEqual(average(60), 110)
        XCTAssertEqual(average(2700, without: [1001...1027]), 110)
    }
    func testIncompleteDataWaits() {
        XCTAssertNil(average(600, without: [0...5]), "start missing")
        XCTAssertNil(average(600, without: [595...600]), "end missing")
        XCTAssertNil(average(2700, without: [1001...1030]), "gap too long")
        XCTAssertNil(average(600, without: [101...127, 201...227]), "too many gaps")
        XCTAssertNil(HeartRate.average([], in: TimeRange(start: start, end: start.addingTimeInterval(60))))
    }
    func testDropoutsAreLeftOutOfTheAverage() {
        // 80 seconds seen at 100 bpm and 492 at 140 bpm.
        XCTAssertEqual(average(600, without: [81...108], bpm: { $0 <= 80 ? 100 : 140 }), Int(((80.0 * 100 + 492.0 * 140) / 572).rounded()))
    }
    func testUnevenReadingsDoNotSkewTheAverage() {
        let points = [(0, 100), (1, 100), (2, 100), (12, 140)].map { HeartObservation(at: start.addingTimeInterval($0.0), bpm: $0.1) }
        XCTAssertEqual(HeartRate.average(points, in: TimeRange(start: start, end: start.addingTimeInterval(12))), 117)
    }
}
