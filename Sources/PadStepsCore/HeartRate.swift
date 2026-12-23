import Foundation

public struct HeartObservation: Equatable, Sendable {
    public var at: Date
    public var bpm: Int
    public init(at: Date, bpm: Int) { self.at = at; self.bpm = bpm }
}

public enum HeartRate {
    /// Time-weighted average, or nil while Fitbit's data is incomplete. Needs readings within five
    /// seconds of both ends. Gaps over 15 seconds are left out of the average; they may be at most
    /// 30 seconds each and 5% of the time in total.
    public static func average(_ observations: [HeartObservation], in range: TimeRange) -> Int? {
        let points = observations.filter { $0.at >= range.start && $0.at <= range.end && (25...240).contains($0.bpm) }
            .sorted { $0.at < $1.at }
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let head = first.at.timeIntervalSince(range.start), tail = range.end.timeIntervalSince(last.at)
        let gaps = zip(points, points.dropFirst()).map { $1.at.timeIntervalSince($0.at) }
        let missing = gaps.filter { $0 > 15 }
        guard head <= 5, tail <= 5, missing.allSatisfy({ $0 <= 30 }),
              missing.reduce(0, +) <= range.seconds * 0.05 else { return nil }
        // Each reading stands for half the time to its neighbours.
        let sides = [head] + gaps.map { $0 > 15 ? 0 : $0 / 2 } + [tail]
        let weights = points.indices.map { sides[$0] + sides[$0 + 1] }
        let total = weights.reduce(0, +)
        guard total > 0 else { return nil }
        return Int((zip(points, weights).reduce(0) { $0 + Double($1.0.bpm) * $1.1 } / total).rounded())
    }
}
