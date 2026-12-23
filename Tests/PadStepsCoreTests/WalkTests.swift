import XCTest
@testable import PadStepsCore

final class WalkTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func sample(_ steps: Int, _ seconds: Int, moving: Bool = true) -> PadTelemetry {
        PadTelemetry(steps: steps, elapsedSeconds: seconds, speedKmh: moving ? 4.5 : 0,
                     distanceMetres: steps / 10 * 10, motion: moving ? .running : .idle)
    }
    private func at(_ seconds: Double) -> Date { epoch.addingTimeInterval(seconds) }

    func testReconnectAndRestartKeepTheWalkAndFiveIdleReadingsEndIt() throws {
        var recorder = WalkRecorder()
        XCTAssertNil(recorder.observe(sample(0, 0, moving: false), at: epoch))
        XCTAssertNil(recorder.observe(sample(1, 1), at: at(1)))
        XCTAssertNil(recorder.observe(sample(990, 668), at: at(668)))
        recorder.disconnected()
        XCTAssertNil(recorder.observe(sample(4500, 3000), at: at(3000)))
        var restored = try JSONDecoder().decode(WalkRecorder.self, from: JSONEncoder().encode(recorder))
        for i in 0..<4 { XCTAssertNil(restored.observe(sample(6000, 4000, moving: false), at: at(Double(4000 + i)))) }
        let walk = try XCTUnwrap(restored.observe(sample(6000, 4000, moving: false), at: at(4004)))
        XCTAssertEqual(walk.steps, 6000); XCTAssertEqual(walk.seconds, 4000)
        XCTAssertEqual(walk.start, epoch); XCTAssertEqual(walk.status, .pending)
        XCTAssertNil(restored.active)
    }
    func testSecondWalkCountsOnlyItsOwnSteps() {
        var recorder = WalkRecorder()
        _ = recorder.observe(sample(6000, 4000, moving: false), at: epoch)
        _ = recorder.observe(sample(6010, 4006), at: at(10))
        XCTAssertEqual(recorder.active?.steps, 10); XCTAssertEqual(recorder.active?.seconds, 6)
    }
    func testSwitchingThePadOffKeepsTheLastReadingsWithoutAskingAnything() throws {
        var recorder = WalkRecorder()
        _ = recorder.observe(sample(100, 60), at: epoch)
        recorder.disconnected()
        let walk = try XCTUnwrap(recorder.observe(sample(0, 0, moving: false), at: at(30)))
        XCTAssertEqual(walk.steps, 100); XCTAssertEqual(walk.status, .pending); XCTAssertEqual(walk.end, epoch)
        _ = recorder.observe(sample(5, 3), at: at(60))
        XCTAssertEqual(recorder.active?.steps, 5)
    }
    func testAWalkFinishedByTimeoutIsNotCountedAgainWhenThePadReturns() throws {
        var recorder = WalkRecorder()
        _ = recorder.observe(sample(100, 60), at: epoch)
        XCTAssertEqual(try XCTUnwrap(recorder.finish()).steps, 100)
        _ = recorder.observe(sample(110, 66), at: at(700))
        XCTAssertEqual(recorder.active?.steps, 10)
    }
    func testImpossibleJumpsAreIgnoredAndCounterWrapsAreHandled() {
        var recorder = WalkRecorder()
        _ = recorder.observe(sample(1, 1), at: epoch)
        _ = recorder.observe(sample(4000, 2), at: at(1))
        XCTAssertEqual(recorder.active?.steps, 1)

        recorder = WalkRecorder()
        _ = recorder.observe(PadTelemetry(steps: 65530, elapsedSeconds: 40000, motion: .idle), at: epoch)
        _ = recorder.observe(PadTelemetry(steps: 65534, elapsedSeconds: 40002, speedKmh: 4), at: at(2))
        _ = recorder.observe(PadTelemetry(steps: 1, elapsedSeconds: 40004, speedKmh: 4), at: at(4))
        XCTAssertEqual(recorder.active?.steps, 7)
    }
    func testWalksSavedByTheOldAppStillOpen() throws {
        func old(_ status: String, _ extra: String) -> String {
            """
            {"id":"11111111-1111-1111-1111-111111111111","observedStart":1000,"stop":1700,"baselineSteps":0,"baselineSeconds":0,"baselineMetres":0,"last":{"at":1700,"steps":900,"seconds":600,"metres":700,"moving":false},"stepWraps":0,"clockWraps":0,"status":"\(status)","detail":"x","uploadAttempted":true,"stepIdentityAssigned":true,"gapExport":{"gaps":[],"resources":["a"],"retiredResources":[]}\(extra)}
            """
        }
        func decode(_ json: String) throws -> Walk { try JSONDecoder().decode(Walk.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(old("saved", "")).status, .saved)
        XCTAssertEqual(try decode(old("saved", "")).steps, 900)
        for waiting in ["review", "waitingHeartRate", "ready", "attempted", "verifying"] {
            XCTAssertEqual(try decode(old(waiting, "")).status, .pending, waiting)
        }
        XCTAssertEqual(try decode(old("saved", ",\"stepIdentityResource\":\"users/1/dataTypes/exercise/dataPoints/2\"")).stepIdentityResource,
                       "users/1/dataTypes/exercise/dataPoints/2")
    }
    func testChecksSlowDownAndThenStop() {
        var walk = makeWalk(end: epoch)
        XCTAssertTrue(walk.isDue(at: at(1)))
        walk.checkedAt = at(1)
        XCTAssertFalse(walk.isDue(at: at(30))); XCTAssertTrue(walk.isDue(at: at(61)))
        walk.checkedAt = at(7200)
        XCTAssertFalse(walk.isDue(at: at(7800))); XCTAssertTrue(walk.isDue(at: at(8100)))
        walk.status = .saved; walk.googleSteps = 0
        XCTAssertTrue(walk.isDue(at: at(2 * 86400))); XCTAssertFalse(walk.isDue(at: at(4 * 86400)))
        walk.googleSteps = nil
        XCTAssertTrue(walk.isDue(at: at(4 * 86400)), "The phone still needs Google's count")
        XCTAssertFalse(walk.needsWorkoutCheck(at: at(4 * 86400)), "but settled workouts are left alone")
        walk.status = .pending
        XCTAssertFalse(walk.isDue(at: at(31 * 86400)))
    }
}

func makeWalk(end: Date, steps: Int = 900, seconds: Int = 600) -> Walk {
    var walk = Walk(baselineSteps: 0, baselineSeconds: 0, baselineMetres: 0,
                    last: PadObservation(PadTelemetry(steps: steps, elapsedSeconds: seconds, distanceMetres: 700), at: end))
    walk.stop = end; walk.status = .pending
    return walk
}
