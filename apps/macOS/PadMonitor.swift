import AppKit
import CoreBluetooth
import PadStepsCore

struct DesktopState: Codable {
    var schemaVersion: Int? = 2
    var recorder = WalkRecorder()
    var walks: [Walk] = []
    var deviceID: UUID?
    var healthUserID: String?
}

/// Records the pad over Bluetooth, then keeps Google Health and the phone up to date.
@MainActor
final class PadMonitor: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    /// After this long without the pad, the walk is treated as over.
    private static let lostPadTimeout: TimeInterval = 600

    @Published private(set) var state = DesktopState()
    @Published private(set) var padStatus = "Looking for your pad…"
    @Published private(set) var problem: String?
    @Published private(set) var linked = false
    @Published private(set) var syncing = false
    let google = GoogleConnection()

    private let directory = URL.applicationSupportDirectory.appendingPathComponent("PadSteps", isDirectory: true)
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var loaded = false
    private var lastSync = Date.distantPast
    private var central: CBCentralManager!
    private var pad: CBPeripheral?
    private var query: CBCharacteristic?
    private var decoder = UARTFrameDecoder()
    private var timer: Timer?
    /// When the pad last answered, or when the current connection attempt began.
    private var lastHeard = Date.distantPast
    private var awake: NSObjectProtocol?

    var walks: [Walk] { state.walks.filter { $0.status != .empty } }
    var stepsToday: Int { walks.filter { Calendar.current.isDateInToday($0.end) }.reduce(0) { $0 + $1.steps } }

    override init() {
        super.init()
        do { try load() } catch {
            // Never record over walks we couldn't read.
            problem = "Couldn’t read your saved walks, so recording is paused. \(error.localizedDescription)"
            return
        }
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    // MARK: Saved walks

    private func load() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let data = try Data(contentsOf: stateURL)
            state = try JSONDecoder().decode(DesktopState.self, from: data)
            let version = state.schemaVersion ?? 1
            guard version <= 2 else { throw PadError.message("They were saved by a newer PadSteps.") }
            if version < 2 {
                // Version 1 held more detail. Keep the original in case it's ever needed.
                let backup = directory.appendingPathComponent("state-v1.json")
                try data.write(to: backup, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                state.schemaVersion = 2
                // Old notes asked for reviews that no longer exist.
                for index in state.walks.indices { state.walks[index].detail = "" }
            }
            state.recorder.disconnected()
        }
        loaded = true
    }

    private func save() {
        guard loaded else { return }
        do {
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
            if problem?.hasPrefix("Couldn’t save") == true { problem = nil }
        } catch { problem = "Couldn’t save your walk to disk. Free some space and keep PadSteps open." }
    }

    private func finished(_ walk: Walk) {
        state.walks.insert(walk, at: 0)
        lastSync = .distantPast
        save()
    }

    // MARK: Syncing

    func sync(force: Bool = false) async {
        guard !syncing, loaded else { return }
        syncing = true; lastSync = Date()
        defer { syncing = false }
        google.restore()
        let due = state.walks.filter { force ? $0.isRecent(at: Date()) : $0.isDue(at: Date()) }
        if google.connected, !due.isEmpty {
            do {
                let user = try await google.userID()
                guard state.healthUserID == nil || state.healthUserID == user else {
                    throw PadError.message("This is a different Google account. Connect the one used for your earlier walks.")
                }
                state.healthUserID = user
                if problem?.hasPrefix("Couldn’t save") != true { problem = nil }
                for walk in due { await check(walk) }
            } catch { problem = error.localizedDescription }
        }
        if let account = state.healthUserID {
            do { try StepFeed(walks: state.walks, account: account, now: Date()).send() } catch { problem = error.localizedDescription }
        }
    }

    private func check(_ original: Walk) async {
        var walk = original
        let now = Date()
        walk.checkedAt = now
        do {
            walk.googleSteps = try await google.steps(in: walk.range)
            if walk.needsWorkoutCheck(at: now) { try await WorkoutSync.run(&walk, store: google, now: now) }
        } catch { walk.detail = error.localizedDescription }
        if let index = state.walks.firstIndex(where: { $0.id == walk.id }) { state.walks[index] = walk }
        save()
    }

    // MARK: Pad connection

    private func tick() {
        if let pad, Date().timeIntervalSince(lastHeard) > 15 {
            // Stuck, silent, or gone. Drop the connection; `lost` starts a new one.
            lastHeard = Date()
            if pad.state == .disconnected { lost() } else { central.cancelPeripheralConnection(pad) }
        } else if let pad, pad.state == .connected, let query {
            pad.writeValue(SperaxUART.statusQuery, for: query, type: .withoutResponse)
        }
        if let active = state.recorder.active, Date().timeIntervalSince(active.last.at) > Self.lostPadTimeout,
           let walk = state.recorder.finish() { finished(walk) }
        if state.recorder.active != nil, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Recording a walk")
        } else if state.recorder.active == nil, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity); awake = nil
        }
        if Date().timeIntervalSince(lastSync) >= 60 { Task { await sync() } }
    }

    private func connect() {
        guard central.state == .poweredOn, pad == nil else { return }
        padStatus = "Looking for your pad…"
        if let id = state.deviceID, let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            attach(known)
        } else {
            central.scanForPeripherals(withServices: [CBUUID(string: SperaxUART.serviceUUID)])
        }
    }

    private func attach(_ found: CBPeripheral) {
        central.stopScan(); pad = found; found.delegate = self; lastHeard = Date()
        central.connect(found)
    }

    private func lost() {
        pad = nil; query = nil; linked = false
        state.recorder.disconnected(); save()
        connect()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: connect()
        case .unauthorized: lostBluetooth("Allow Bluetooth for PadSteps in System Settings.")
        case .poweredOff: lostBluetooth("Turn on Bluetooth to find your pad.")
        default: lostBluetooth("Bluetooth isn’t available.")
        }
    }
    private func lostBluetooth(_ message: String) {
        pad = nil; query = nil; linked = false; padStatus = message
        state.recorder.disconnected()
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard pad == nil, state.deviceID.map({ $0 == peripheral.identifier }) ?? name.uppercased().contains("SPERAX_P2MAX") else { return }
        attach(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        decoder = UARTFrameDecoder(); lastHeard = Date()
        peripheral.discoverServices([CBUUID(string: SperaxUART.serviceUUID)])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { lost() }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { lost() }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics([CBUUID(string: SperaxUART.notifyUUID), CBUUID(string: SperaxUART.queryUUID)], for: service)
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == CBUUID(string: SperaxUART.queryUUID) { query = characteristic }
            if characteristic.uuid == CBUUID(string: SperaxUART.notifyUUID) { peripheral.setNotifyValue(true, for: characteristic) }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, error == nil else { return }
        for value in decoder.append(data).compactMap(SperaxUART.telemetry) {
            lastHeard = Date(); linked = true; padStatus = "Pad connected"
            state.deviceID = peripheral.identifier
            if let walk = state.recorder.observe(value, at: lastHeard) { finished(walk) }
        }
        if state.recorder.active != nil { save() }
    }
}
