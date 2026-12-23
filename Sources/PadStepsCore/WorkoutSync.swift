import Foundation

public struct TimeRange: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public init(start: Date, end: Date) { self.start = start; self.end = end }
    public var seconds: TimeInterval { end.timeIntervalSince(start) }

    func matches(_ other: TimeRange) -> Bool {
        abs(start.timeIntervalSince(other.start)) < 1 && abs(end.timeIntervalSince(other.end)) < 1
    }
    func contains(_ other: TimeRange) -> Bool {
        other.start.timeIntervalSince(start) > -1 && end.timeIntervalSince(other.end) > -1
    }

    /// The parts of this range that nothing covers. Slivers of five seconds or less are ignored.
    public func missing(covered: [TimeRange]) -> [TimeRange] {
        let covered = covered.filter { $0.end > start && $0.start < end }.sorted { $0.start < $1.start }
        guard !covered.isEmpty else { return [self] }
        var cursor = start, gaps: [TimeRange] = []
        for next in covered {
            gaps.append(TimeRange(start: cursor, end: next.start))
            cursor = max(cursor, next.end)
        }
        gaps.append(TimeRange(start: cursor, end: end))
        return gaps.filter { $0.seconds > 5 }
    }
}

public struct ExistingWorkout: Equatable, Sendable {
    public let name: String
    public let range: TimeRange
    /// Google records which app wrote each workout. Only our own are ever deleted.
    public let ours: Bool
    public init(name: String, range: TimeRange, ours: Bool) { self.name = name; self.range = range; self.ours = ours }
}

@MainActor
public protocol WorkoutStore {
    func workouts(overlapping range: TimeRange) async throws -> [ExistingWorkout]
    func heartRate(in range: TimeRange) async throws -> [HeartObservation]
    func createWorkout(_ range: TimeRange, steps: Int?, metres: Int?, bpm: Int?) async throws
    func deleteWorkouts(_ names: [String]) async throws
}

public enum WorkoutSyncError: LocalizedError {
    case waitingForHeartRate, unconfirmed
    public var errorDescription: String? {
        switch self {
        case .waitingForHeartRate: return "Waiting for Fitbit heart rate. Open Google Health on your phone to sync it."
        case .unconfirmed: return "Waiting for Google to confirm the workout."
        }
    }
}

/// Makes Google's workouts cover the walk: keep everyone else's, and fill only the time they miss.
/// It compares against what Google has now, so an interrupted run is fixed by simply running again.
@MainActor
public enum WorkoutSync {
    static let retryCreateAfter: TimeInterval = 600
    static let heartRatePatience: TimeInterval = 86400

    struct Plan: Equatable { var gaps: [TimeRange], create: [TimeRange], delete: [String] }

    static func plan(_ walk: TimeRange, existing: [ExistingWorkout]) -> Plan {
        var spare = existing.filter { $0.ours && walk.contains($0.range) }
        let others = existing.filter { workout in !spare.contains(workout) }
        let gaps = walk.missing(covered: others.map(\.range))
        var create: [TimeRange] = []
        for gap in gaps {
            if let index = spare.firstIndex(where: { $0.range.matches(gap) }) { spare.remove(at: index) } else { create.append(gap) }
        }
        return Plan(gaps: gaps, create: create, delete: spare.map(\.name))
    }

    public static func run(_ walk: inout Walk, store: WorkoutStore, now: Date) async throws {
        var plan = plan(walk.range, existing: try await store.workouts(overlapping: walk.range))
        if plan.gaps == walk.savedGaps { plan.create = [] }
        if !plan.create.isEmpty {
            // Google can take a while to list a new workout. Give it time before trying again.
            if let last = walk.lastCreate, now.timeIntervalSince(last) < retryCreateAfter { throw WorkoutSyncError.unconfirmed }
            let heart = try await store.heartRate(in: walk.range)
            let averages = plan.create.map { HeartRate.average(heart, in: $0) }
            if averages.contains(nil), now.timeIntervalSince(walk.end) < heartRatePatience { throw WorkoutSyncError.waitingForHeartRate }
            walk.lastCreate = now
            // Google ignores a new workout that starts when an old one of ours does, so clear those first.
            if !plan.delete.isEmpty { try await store.deleteWorkouts(plan.delete) }
            for (gap, bpm) in zip(plan.create, averages) {
                // The pad measures whole walks, so steps and distance are only known for a full one.
                let whole = gap.matches(walk.range)
                try await store.createWorkout(gap, steps: whole ? walk.steps : nil, metres: whole ? walk.metres : nil, bpm: bpm)
            }
            plan = Self.plan(walk.range, existing: try await store.workouts(overlapping: walk.range))
            guard plan.create.isEmpty else { throw WorkoutSyncError.unconfirmed }
        }
        if !plan.delete.isEmpty { try await store.deleteWorkouts(plan.delete) }
        walk.savedGaps = plan.gaps; walk.lastCreate = nil; walk.status = .saved
        walk.detail = plan.gaps.isEmpty ? "Google already had this walk." : "Saved to Google Health."
    }
}
