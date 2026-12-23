import Foundation

public struct PadObservation: Codable, Equatable, Sendable {
    public var at: Date
    public var steps: Int
    public var seconds: Int
    public var metres: Int
    public var moving: Bool
    public init(_ value: PadTelemetry, at: Date) {
        self.at = at; steps = value.steps; seconds = value.elapsedSeconds
        metres = value.distanceMetres; moving = value.motion == .running && value.speedKmh > 0
    }
}

public struct Walk: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case recording, pending, saved, empty
        /// Older versions had many more waiting and review states. They all mean "not saved yet".
        public init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .pending
        }
    }
    /// Walks older than this are history: no longer checked, saved or sent to the phone.
    public static let window: TimeInterval = 30 * 86400
    /// Fitbit data can arrive late, so saved walks are rechecked for this long.
    static let settling: TimeInterval = 3 * 86400

    public var id = UUID()
    public var stop: Date?
    public var baselineSteps: Int
    public var baselineSeconds: Int
    public var baselineMetres: Int
    public var last: PadObservation
    public var stepWraps = 0
    public var clockWraps = 0
    public var status = Status.recording
    public var detail = ""
    /// Steps Google counted during this walk. The phone adds only the difference.
    public var googleSteps: Int?
    /// The gaps last saved to Google. A saved workout deleted by hand is not created again.
    public var savedGaps: [TimeRange]?
    public var lastCreate: Date?
    public var checkedAt: Date?
    /// Set only on early walks, whose Apple Health record is named after a Google workout.
    public var stepIdentityResource: String?

    public var steps: Int { max(0, last.steps + stepWraps * 65536 - baselineSteps) }
    public var seconds: Int { max(0, last.seconds + clockWraps * 65536 - baselineSeconds) }
    public var metres: Int { max(0, last.metres - baselineMetres) }
    public var end: Date { stop ?? last.at }
    /// The pad's clock gives the duration; the observed stop anchors it.
    public var start: Date { end.addingTimeInterval(-Double(seconds)) }
    public var range: TimeRange { TimeRange(start: start, end: end) }

    public func isRecent(at now: Date) -> Bool {
        (status == .pending || status == .saved) && now.timeIntervalSince(end) < Self.window
    }
    public func needsWorkoutCheck(at now: Date) -> Bool {
        isRecent(at: now) && (status == .pending || now.timeIntervalSince(end) < Self.settling)
    }
    public func isDue(at now: Date) -> Bool {
        guard needsWorkoutCheck(at: now) || (isRecent(at: now) && googleSteps == nil) else { return false }
        guard let checkedAt else { return true }
        return now.timeIntervalSince(checkedAt) >= (now.timeIntervalSince(end) < 3600 ? 60 : 900)
    }
}

/// One pad, any number of walks. A short disconnect is never treated as a stop.
public struct WalkRecorder: Codable, Sendable {
    public private(set) var active: Walk?
    private var lastIdle: PadObservation?
    private var stopped: [PadObservation] = []
    public init() {}

    public mutating func disconnected() { stopped = [] }

    /// Ends the walk at its last reading. If the pad returns with higher counters, only the new part is counted.
    public mutating func finish() -> Walk? {
        guard var walk = active else { return nil }
        walk.stop = walk.last.at
        walk.status = walk.steps > 0 && walk.seconds > 0 ? .pending : .empty
        active = nil; stopped = []; lastIdle = walk.last
        return walk
    }

    public mutating func observe(_ value: PadTelemetry, at now: Date) -> Walk? {
        guard [.running, .idle, .paused, .countdown, .stopping].contains(value.motion) else { return nil }
        let sample = PadObservation(value, at: now)
        guard var walk = active else {
            guard sample.moving else { lastIdle = sample; return nil }
            // Counters lower than the last idle reading mean the pad was reset.
            let origin = lastIdle.flatMap {
                $0.seconds <= sample.seconds && $0.steps <= sample.steps && $0.metres <= sample.metres ? $0 : nil
            }
            active = Walk(baselineSteps: origin?.steps ?? 0, baselineSeconds: origin?.seconds ?? 0,
                          baselineMetres: origin?.metres ?? 0, last: sample)
            stopped = []
            return nil
        }
        guard now > walk.last.at else { return nil }
        let stepWrap = walk.last.steps > 65000 && sample.steps < 1000
        let clockWrap = walk.last.seconds > 65000 && sample.seconds < 1000
        if (sample.steps < walk.last.steps && !stepWrap) || (sample.seconds < walk.last.seconds && !clockWrap)
            || sample.metres < walk.last.metres {
            // The pad was switched off or reset. Keep what it last reported.
            let finished = finish()
            lastIdle = nil
            return finished
        }
        let delta = sample.steps - walk.last.steps + (stepWrap ? 65536 : 0)
        guard Double(delta) <= max(12, now.timeIntervalSince(walk.last.at) * 5) else { return nil }
        if stepWrap { walk.stepWraps += 1 }
        if clockWrap { walk.clockWraps += 1 }
        walk.last = sample; active = walk
        if sample.moving || value.motion == .stopping || value.motion == .countdown {
            stopped = []; return nil
        }
        // Five unchanged idle readings over at least four seconds end the walk.
        if let first = stopped.first, first.steps != sample.steps || first.seconds != sample.seconds { stopped = [] }
        stopped.append(sample)
        guard stopped.count >= 5, let first = stopped.first, now.timeIntervalSince(first.at) >= 4 else { return nil }
        active?.last = first
        return finish()
    }
}

extension Date {
    /// "Today at 9:40 AM", "Yesterday at 3:02 PM", "Dec 21, 2026 at 2:10 PM".
    public var friendly: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium; formatter.timeStyle = .short; formatter.doesRelativeDateFormatting = true
        return formatter.string(from: self)
    }
}
