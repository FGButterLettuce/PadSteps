import HealthKit
import PadStepsCore

/// Copies the Mac's step numbers into Apple Health. Apple Health itself remembers what was saved.
@MainActor
final class StepSync: ObservableObject {
    @Published private(set) var entries: [StepFeed.Entry] = []
    @Published private(set) var synced = false
    @Published private(set) var problem: String?
    @Published private(set) var syncing = false
    private let health = HKHealthStore()
    private let steps = HKQuantityType(.stepCount)

    init() {
        // iCloud can deliver a walk a moment after the app opens.
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.sync() }
        }
    }

    var today: Int { entries.filter { Calendar.current.isDateInToday($0.end) }.reduce(0) { $0 + $1.padSteps } }

    func sync() async {
        guard !syncing else { return }
        syncing = true
        synced = false
        defer { syncing = false }
        do {
            guard let feed = try StepFeed.received() else { problem = nil; return }
            entries = feed.entries
            try await health.requestAuthorization(toShare: [steps], read: [steps])
            guard health.authorizationStatus(for: steps) == .sharingAuthorized else {
                throw SyncProblem(errorDescription: "Allow PadSteps to add Steps: Health app → your picture → Apps → PadSteps.")
            }
            for entry in feed.entries { try await apply(entry) }
            synced = true; problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func apply(_ entry: StepFeed.Entry) async throws {
        let mine = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: .default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [entry.id])])
        let saved = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: steps, predicate: mine)], sortDescriptors: [])
            .result(for: health).map { Int($0.quantity.doubleValue(for: .count()).rounded()) }
        switch entry.change(saved: saved) {
        case .none: break
        case .remove: _ = try await health.deleteObjects(of: steps, predicate: mine)
        case .save:
            // Apple Health replaces an older version of the same identifier, so a walk is never added twice.
            try await health.save(HKQuantitySample(type: steps, quantity: HKQuantity(unit: .count(), doubleValue: Double(entry.missing)),
                start: entry.start, end: entry.end, device: HKDevice(name: "Sperax P2 Max", manufacturer: "Sperax", model: "P2 Max",
                    hardwareVersion: nil, firmwareVersion: nil, softwareVersion: nil, localIdentifier: nil, udiDeviceIdentifier: nil),
                metadata: [HKMetadataKeySyncIdentifier: entry.id, HKMetadataKeySyncVersion: Int(Date().timeIntervalSince1970)]))
        }
    }
}

private struct SyncProblem: LocalizedError { let errorDescription: String? }
