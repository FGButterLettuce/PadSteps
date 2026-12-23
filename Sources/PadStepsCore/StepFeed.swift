import Foundation

/// What the Mac tells the phone about each recent walk: what the pad counted and what Google counted.
/// It travels through iCloud's small key-value store, so both apps need only the same iCloud account.
public struct StepFeed: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        /// The Apple Health sync identifier. It must never change for a walk, or its steps would be added twice.
        public let id: String
        public let start: Date
        public let end: Date
        public let padSteps: Int
        public let googleSteps: Int
        public var missing: Int { max(0, padSteps - googleSteps) }

        public enum Change: Equatable, Sendable { case none, save, remove }
        /// Compares with the step counts of this walk's records already in Apple Health.
        public func change(saved: [Int]) -> Change {
            if missing == 0 { return saved.isEmpty ? .none : .remove }
            return saved == [missing] ? .none : .save
        }
    }
    public let entries: [Entry]

    public init(walks: [Walk], account: String, now: Date) {
        entries = walks.compactMap { walk in
            guard walk.isRecent(at: now), let google = walk.googleSteps else { return nil }
            let key = walk.stepIdentityResource.map { "google_\(account)_\($0.split(separator: "/").last ?? "")" }
                ?? "pad_session_\(account)_\(walk.id.uuidString.lowercased())"
            return Entry(id: "padsteps.\(key).steps", start: walk.start, end: walk.end, padSteps: walk.steps, googleSteps: google)
        }.sorted { $0.start > $1.start }
    }

    private static let key = "step-feed"

    public static func received() throws -> StepFeed? {
        NSUbiquitousKeyValueStore.default.synchronize()
        return try NSUbiquitousKeyValueStore.default.data(forKey: key).map { try JSONDecoder().decode(StepFeed.self, from: $0) }
    }

    public func send() throws {
        guard (try? Self.received()) != self else { return }
        NSUbiquitousKeyValueStore.default.set(try JSONEncoder().encode(self), forKey: Self.key)
        NSUbiquitousKeyValueStore.default.synchronize()
    }
}
