import Foundation
import PadStepsCore

/// The few things PadSteps reads and writes in Google Health.
extension GoogleConnection: WorkoutStore {
    func userID() async throws -> String {
        guard let user = try await request("GET", "users/me/identity")["healthUserId"] as? String else {
            throw PadError.message("Google didn’t say which account this is. PadSteps will try again.")
        }
        return user
    }

    /// Steps Google already counted, from every source.
    func steps(in range: TimeRange) async throws -> Int {
        let family = "users/me/dataSourceFamilies/all-sources"
        // If Google reads our Apple Health steps back, they would be subtracted from themselves.
        let phoneApp = Bundle.main.object(forInfoDictionaryKey: "PadStepsPhoneBundleID") as? String ?? ""
        let records = try await points("steps",
            filter: "steps.interval.start_time >= \"\(text(range.start.addingTimeInterval(-60)))\" AND steps.interval.start_time < \"\(text(range.end))\"",
            query: ["pageSize": "10000", "dataSourceFamily": family])
        guard !records.contains(where: { application($0)["packageName"] as? String == phoneApp }) else {
            throw PadError.message("In Google Health, turn off reading Steps from Apple Health. Otherwise your pad steps are counted twice.")
        }
        let result = try await request("POST", "users/me/dataTypes/steps/dataPoints:rollUp", body: [
            "range": ["startTime": text(range.start), "endTime": text(range.end)],
            "windowSize": "86400s", "pageSize": 10, "dataSourceFamily": family])
        // No records is a real zero. A record we can't read is not.
        return try (result["rollupDataPoints"] as? [[String: Any]] ?? []).reduce(0) { total, point in
            guard let count = number((point["steps"] as? [String: Any])?["countSum"]), count >= 0 else {
                throw PadError.message("Couldn’t read Google’s step count. PadSteps will try again.")
            }
            return total + count
        }
    }

    func heartRate(in range: TimeRange) async throws -> [HeartObservation] {
        try await points("heart-rate",
            filter: "heart_rate.sample_time.physical_time >= \"\(text(range.start))\" AND heart_rate.sample_time.physical_time < \"\(text(range.end))\"",
            query: ["pageSize": "10000", "dataSourceFamily": "users/me/dataSourceFamilies/google-wearables"]).compactMap { point in
            guard let heart = point["heartRate"] as? [String: Any], let bpm = number(heart["beatsPerMinute"]),
                  let at = date((heart["sampleTime"] as? [String: Any])?["physicalTime"]) else { return nil }
            return HeartObservation(at: at, bpm: bpm)
        }
    }

    func workouts(overlapping range: TimeRange) async throws -> [ExistingWorkout] {
        // Google filters workouts by local date, so ask for the days around the walk and narrow it down here.
        let local = ISO8601DateFormatter()
        local.timeZone = .current; local.formatOptions = .withFullDate
        func day(_ date: Date) -> String { local.string(from: date) }
        return try await points("exercise",
            filter: "exercise.interval.civil_start_time >= \"\(day(range.start.addingTimeInterval(-86400)))\" AND exercise.interval.civil_start_time < \"\(day(range.end.addingTimeInterval(2 * 86400)))\"",
            query: ["pageSize": "25"]).compactMap { point in
            guard let name = point["name"] as? String, let interval = (point["exercise"] as? [String: Any])?["interval"] as? [String: Any],
                  let start = date(interval["startTime"]), let end = date(interval["endTime"]),
                  start < range.end, end > range.start else { return nil }
            let app = application(point)
            let ours = (point["dataSource"] as? [String: Any])?["platform"] as? String == "GOOGLE_WEB_API" && !clientID.isEmpty
                && (app["googleWebClientId"] as? String ?? app["webClientId"] as? String) == clientID
            return ExistingWorkout(name: name, range: TimeRange(start: start, end: end), ours: ours)
        }
    }

    func createWorkout(_ range: TimeRange, steps: Int?, metres: Int?, bpm: Int?) async throws {
        var metrics: [String: Any] = [:]
        if let steps { metrics["steps"] = String(steps) }
        if let metres { metrics["distanceMillimeters"] = metres * 1000 }
        if let bpm { metrics["averageHeartRateBeatsPerMinute"] = String(bpm) }
        func offset(_ date: Date) -> String { "\(TimeZone.current.secondsFromGMT(for: date))s" }
        try check(await request("POST", "users/me/dataTypes/exercise/dataPoints", body: [
            "dataSource": ["recordingMethod": "ACTIVELY_MEASURED", "platform": "GOOGLE_WEB_API"],
            "exercise": ["exerciseType": "WALKING", "activeDuration": String(format: "%.3fs", range.seconds), "metricsSummary": metrics,
                         "interval": ["startTime": text(range.start), "endTime": text(range.end),
                                      "startUtcOffset": offset(range.start), "endUtcOffset": offset(range.end)]]]))
    }

    func deleteWorkouts(_ names: [String]) async throws {
        let user = try await userID()
        try check(await request("POST", "users/\(user)/dataTypes/exercise/dataPoints:batchDelete", body: ["names": names]))
    }

    /// Google can answer 200 with a failure inside.
    private func check(_ operation: [String: Any]) throws {
        if operation["error"] != nil { throw PadError.message("Google didn’t accept the workout. PadSteps will try again.") }
    }
    private func application(_ point: [String: Any]) -> [String: Any] {
        (point["dataSource"] as? [String: Any])?["application"] as? [String: Any] ?? [:]
    }
    private func number(_ value: Any?) -> Int? { value.flatMap { Int(String(describing: $0)) } }
    private func text(_ date: Date) -> String { Self.formatter(fractions: true).string(from: date) }
    private func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { Self.formatter(fractions: true).date(from: $0) ?? Self.formatter(fractions: false).date(from: $0) }
    }
    private static func formatter(fractions: Bool) -> ISO8601DateFormatter {
        let format = ISO8601DateFormatter()
        format.formatOptions = fractions ? [.withInternetDateTime, .withFractionalSeconds] : .withInternetDateTime
        return format
    }
}
