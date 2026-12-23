import XCTest
@testable import PadStepsCore

final class StepFeedTests: XCTestCase {
    private let end = Date(timeIntervalSince1970: 1_800_000_600)
    private func entry(pad: Int = 900, google: Int) throws -> StepFeed.Entry {
        var walk = makeWalk(end: end, steps: pad); walk.googleSteps = google
        return try XCTUnwrap(StepFeed(walks: [walk], account: "111", now: end).entries.first)
    }
    func testIdentifiersMatchTheRecordsAlreadyInAppleHealth() {
        // Changing either format would add every past walk to Apple Health a second time.
        var new = makeWalk(end: end); new.googleSteps = 0
        new.id = UUID(uuidString: "ABCDEF00-1111-2222-3333-444444444444")!
        var early = makeWalk(end: end.addingTimeInterval(-3600)); early.googleSteps = 0
        early.stepIdentityResource = "users/111/dataTypes/exercise/dataPoints/222"
        XCTAssertEqual(StepFeed(walks: [early, new], account: "111", now: end).entries.map(\.id),
                       ["padsteps.pad_session_111_abcdef00-1111-2222-3333-444444444444.steps", "padsteps.google_111_222.steps"])
    }
    func testOnlyFinishedRecentWalksWithAGoogleCountAreSent() {
        var ready = makeWalk(end: end); ready.googleSteps = 17
        let uncounted = makeWalk(end: end)
        var empty = ready; empty.id = UUID(); empty.status = .empty
        var old = makeWalk(end: end.addingTimeInterval(-31 * 86400)); old.googleSteps = 17
        XCTAssertEqual(StepFeed(walks: [ready, uncounted, empty, old], account: "111", now: end).entries.map(\.padSteps), [900])
    }
    func testAppleHealthGetsOnlyTheMissingStepsAndOnlyWhenTheyChange() throws {
        XCTAssertEqual(try entry(google: 17).missing, 883)
        XCTAssertEqual(try entry(google: 17).change(saved: []), .save)
        XCTAssertEqual(try entry(google: 17).change(saved: [883]), .none)
        XCTAssertEqual(try entry(google: 17).change(saved: [900]), .save)
        XCTAssertEqual(try entry(google: 950).missing, 0)
        XCTAssertEqual(try entry(google: 950).change(saved: [883]), .remove)
        XCTAssertEqual(try entry(google: 950).change(saved: []), .none)
    }
}
