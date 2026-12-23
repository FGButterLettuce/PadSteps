import XCTest
@testable import PadStepsCore

/// A stand-in for Google Health that can fail the ways the real one does.
@MainActor
private final class FakeGoogle: WorkoutStore {
    enum Failure: Error { case timeout, rejected }
    var saved: [ExistingWorkout] = []
    var unlisted: [ExistingWorkout] = []
    var heart = true
    var savesThenTimesOut = false, rejects = false, listsSlowly = false
    private(set) var created: [(range: TimeRange, steps: Int?, bpm: Int?)] = []
    private(set) var deleted: [String] = []

    func workouts(overlapping range: TimeRange) async throws -> [ExistingWorkout] {
        saved.filter { $0.range.end > range.start && $0.range.start < range.end }
    }
    func heartRate(in range: TimeRange) async throws -> [HeartObservation] {
        heart ? stride(from: 0, through: range.seconds, by: 1).map { HeartObservation(at: range.start.addingTimeInterval($0), bpm: 110) } : []
    }
    func createWorkout(_ range: TimeRange, steps: Int?, metres: Int?, bpm: Int?) async throws {
        if rejects { throw Failure.rejected }
        created.append((range, steps, bpm))
        // The real Google silently ignores a workout that starts when one of ours already does.
        if saved.contains(where: { $0.ours && $0.range.start == range.start }) { return }
        let workout = ExistingWorkout(name: "ours-\(created.count)", range: range, ours: true)
        if listsSlowly { unlisted.append(workout) } else { saved.append(workout) }
        if savesThenTimesOut { throw Failure.timeout }
    }
    func deleteWorkouts(_ names: [String]) async throws {
        deleted += names; saved.removeAll { names.contains($0.name) }
    }
    func catchUp() { saved += unlisted; unlisted = []; listsSlowly = false }
}

@MainActor
final class WorkoutSyncTests: XCTestCase {
    private let end = Date(timeIntervalSince1970: 1_800_000_600)
    private var start: Date { end.addingTimeInterval(-600) }
    private func range(_ from: Double, _ to: Double) -> TimeRange { .init(start: start.addingTimeInterval(from), end: start.addingTimeInterval(to)) }
    private func fitbit(_ from: Double, _ to: Double) -> ExistingWorkout { .init(name: "fitbit-\(from)", range: range(from, to), ours: false) }
    private func after(_ seconds: Double) -> Date { end.addingTimeInterval(seconds) }

    func testAWalkGoogleMissedIsSavedOnceInFull() async throws {
        let google = FakeGoogle(); var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        XCTAssertEqual(walk.status, .saved)
        XCTAssertEqual(google.created.count, 1); XCTAssertEqual(google.created[0].steps, 900); XCTAssertEqual(google.created[0].bpm, 110)
        try await WorkoutSync.run(&walk, store: google, now: after(1000))
        XCTAssertEqual(google.created.count, 1); XCTAssertTrue(google.deleted.isEmpty)
    }
    func testAWalkGoogleAlreadyHasAddsNothing() async throws {
        let google = FakeGoogle(); google.saved = [fitbit(-30, 620)]
        var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        XCTAssertEqual(walk.status, .saved); XCTAssertTrue(google.created.isEmpty); XCTAssertTrue(google.deleted.isEmpty)
    }
    func testOnlyTheUncoveredPartsAreAddedWithoutInventedSteps() async throws {
        let google = FakeGoogle(); google.saved = [fitbit(100, 500)]
        var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        XCTAssertEqual(google.created.map(\.range), [range(0, 100), range(500, 600)])
        XCTAssertTrue(google.created.allSatisfy { $0.steps == nil && $0.bpm == 110 })
    }
    func testLateFitbitDetectionReplacesOnlyOurOwnWorkout() async throws {
        let google = FakeGoogle(); var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        google.saved.append(fitbit(100, 600))
        try await WorkoutSync.run(&walk, store: google, now: after(7200))
        XCTAssertEqual(google.deleted, ["ours-1"])
        XCTAssertEqual(Set(google.saved.map(\.name)), ["fitbit-100.0", "ours-2"])
        XCTAssertEqual(google.saved.last?.range, range(0, 100))
    }
    func testAFullWorkoutFromTheOldAppIsReplacedByTheMissingParts() async throws {
        let google = FakeGoogle()
        google.saved = [.init(name: "old", range: range(0, 600), ours: true), fitbit(100, 500), .init(name: "tail", range: range(500, 600), ours: true)]
        var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(9 * 86400))
        XCTAssertEqual(walk.status, .saved)
        XCTAssertEqual(google.deleted, ["old"])
        XCTAssertEqual(google.saved.map(\.range), [range(100, 500), range(500, 600), range(0, 100)])
        try await WorkoutSync.run(&walk, store: google, now: after(9 * 86400 + 900))
        XCTAssertEqual(google.created.count, 1); XCTAssertEqual(google.deleted.count, 1)
    }
    func testTheOldWorkoutStaysUntilItsReplacementIsReady() async throws {
        let google = FakeGoogle(); google.heart = false
        google.saved = [.init(name: "old", range: range(0, 600), ours: true), fitbit(100, 600)]
        var walk = makeWalk(end: end)
        do { try await WorkoutSync.run(&walk, store: google, now: after(3600)); XCTFail("Should wait") } catch {}
        XCTAssertTrue(google.deleted.isEmpty)
        google.heart = true
        google.rejects = true
        do { try await WorkoutSync.run(&walk, store: google, now: after(3600)); XCTFail("Expected rejection") } catch {}
        google.rejects = false
        try await WorkoutSync.run(&walk, store: google, now: after(4500))
        XCTAssertEqual(walk.status, .saved); XCTAssertEqual(google.saved.last?.range, range(0, 100))
    }
    func testATimeoutThatActuallySavedIsNotSavedAgain() async throws {
        let google = FakeGoogle(); google.savesThenTimesOut = true
        var walk = makeWalk(end: end)
        do { try await WorkoutSync.run(&walk, store: google, now: after(60)); XCTFail("Expected a timeout") } catch {}
        XCTAssertEqual(walk.status, .pending)
        try await WorkoutSync.run(&walk, store: google, now: after(120))
        XCTAssertEqual(walk.status, .saved); XCTAssertEqual(google.created.count, 1)
    }
    func testASlowListingWaitsInsteadOfSavingTwice() async throws {
        let google = FakeGoogle(); google.listsSlowly = true
        var walk = makeWalk(end: end)
        for minute in 1...5 { do { try await WorkoutSync.run(&walk, store: google, now: after(Double(minute) * 60)); XCTFail("Not listed yet") } catch {} }
        XCTAssertEqual(google.created.count, 1)
        google.catchUp()
        try await WorkoutSync.run(&walk, store: google, now: after(400))
        XCTAssertEqual(walk.status, .saved); XCTAssertEqual(google.created.count, 1)
    }
    func testADuplicateFromAVerySlowListingCleansItselfUp() async throws {
        let google = FakeGoogle(); google.listsSlowly = true
        var walk = makeWalk(end: end)
        for time in [60.0, 700] { do { try await WorkoutSync.run(&walk, store: google, now: after(time)); XCTFail("Not listed yet") } catch {} }
        XCTAssertEqual(google.created.count, 2)
        google.catchUp()
        try await WorkoutSync.run(&walk, store: google, now: after(800))
        XCTAssertEqual(google.saved.count, 1); XCTAssertEqual(google.deleted.count, 1)
    }
    func testARejectedSaveRetriesByItself() async throws {
        let google = FakeGoogle(); google.rejects = true
        var walk = makeWalk(end: end)
        do { try await WorkoutSync.run(&walk, store: google, now: after(60)); XCTFail("Expected rejection") } catch {}
        google.rejects = false
        try await WorkoutSync.run(&walk, store: google, now: after(700))
        XCTAssertEqual(walk.status, .saved); XCTAssertEqual(google.saved.count, 1)
    }
    func testAWorkoutDeletedByHandStaysDeleted() async throws {
        let google = FakeGoogle(); var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        google.saved = []
        try await WorkoutSync.run(&walk, store: google, now: after(7200))
        XCTAssertEqual(google.created.count, 1); XCTAssertEqual(walk.status, .saved)
    }
    func testMissingHeartRateWaitsADayThenSavesWithoutIt() async throws {
        let google = FakeGoogle(); google.heart = false
        var walk = makeWalk(end: end)
        do { try await WorkoutSync.run(&walk, store: google, now: after(3600)); XCTFail("Should wait") }
        catch { XCTAssertEqual(error as? WorkoutSyncError, .waitingForHeartRate) }
        XCTAssertTrue(google.created.isEmpty)
        try await WorkoutSync.run(&walk, store: google, now: after(86401))
        XCTAssertEqual(google.created.count, 1); XCTAssertNil(google.created[0].bpm)
    }
    func testNeighbouringPadWalksAreNeverTouched() async throws {
        let google = FakeGoogle()
        google.saved = [.init(name: "earlier", range: range(-600, 2), ours: true)]
        var walk = makeWalk(end: end)
        try await WorkoutSync.run(&walk, store: google, now: after(60))
        XCTAssertTrue(google.deleted.isEmpty)
    }
    func testMissingTimeNeverOverlapsWhatIsCovered() {
        for seed in 0..<100 {
            let covered = (0..<8).map { index -> TimeRange in
                let left = Double((seed * 37 + index * 71) % 700 - 50)
                return range(left, left + Double(6 + (seed * 13 + index * 17) % 120))
            }
            let gaps = range(0, 600).missing(covered: covered)
            var run = 0, expected = 0
            for second in 0...600 {
                let moment = start.addingTimeInterval(Double(second) + 0.5)
                if second < 600, !covered.contains(where: { moment >= $0.start && moment < $0.end }) { run += 1 }
                else { if run > 5 { expected += run }; run = 0 }
            }
            XCTAssertEqual(gaps.reduce(0) { $0 + Int($1.seconds.rounded()) }, expected)
            for gap in gaps { XCTAssertFalse(covered.contains { gap.start < $0.end && gap.end > $0.start }) }
        }
        XCTAssertEqual(range(0, 4).missing(covered: []), [range(0, 4)])
        XCTAssertTrue(range(0, 600).missing(covered: [range(3, 596)]).isEmpty)
    }
}
