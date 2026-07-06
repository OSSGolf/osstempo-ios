//
//  CoreBluetoothTransport.swift
//  OSSTempo
//
//  The real transport. Concurrency invariant: every CoreBluetooth object and all
//  connection/write bookkeeping is touched ONLY on `bleQueue`; only Sendable
//  BLEEvents cross the seam. That queue-confinement is why `@unchecked Sendable`
//  is correct here (the compiler can't prove it, but the design guarantees it).
//
//  The CBCentralManager is built lazily on the first central-requiring command so
//  the system Bluetooth prompt fires only when the user opts in (Find my trainer),
//  or on a primed relaunch when the controller sends `.ensureCentral`.
//

import Foundation
import CoreBluetooth
import os

nonisolated final class CoreBluetoothTransport: NSObject, TempoTransport, @unchecked Sendable {

    let events: AsyncStream<BLEEvent>
    private let cont: AsyncStream<BLEEvent>.Continuation

    private let bleQueue = DispatchQueue(label: "com.ossgolf.OSSTempo.ble")
    // CBUUID is effectively immutable; sharing these constants across the bleQueue is safe.
    nonisolated(unsafe) private static let serviceUUID = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    nonisolated(unsafe) private static let charUUIDs = Param.allCases.map { CBUUID(string: $0.uuid) }
    nonisolated(unsafe) private static let paramByUUID: [CBUUID: Param] = Dictionary(
        uniqueKeysWithValues: Param.allCases.map { (CBUUID(string: $0.uuid), $0) })
    private let writeTimeout: TimeInterval = 3.0

    // All state below is confined to bleQueue.
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var lastKnown: CBPeripheral?
    private var chars: [Param: CBCharacteristic] = [:]
    private var discoveredCache: [PeripheralID: CBPeripheral] = [:]
    private var wantScan = false

    // Initial-sync gate (per-characteristic, not a counter).
    private var pendingReads: Set<Param> = []
    private var reReadIssued: Set<Param> = []

    // Write gating: one in-flight per characteristic + a 1-deep latest-pending slot.
    private var writeInFlight: [Param: WriteToken] = [:]
    private var writePending: [Param: (value: Int, token: WriteToken)] = [:]
    private var watchdogGen: [Param: Int] = [:]

    override init() {
        (events, cont) = AsyncStream<BLEEvent>.makeStream(bufferingPolicy: .unbounded)
        super.init()
    }

    // MARK: TempoTransport (synchronous enqueue, FIFO)

    func send(_ command: BLECommand) {
        bleQueue.async { [weak self] in self?.handle(command) }
    }

    private func emit(_ event: BLEEvent) { cont.yield(event) }

    private func handle(_ command: BLECommand) {
        switch command {
        case .ensureCentral:
            ensureCentral()
        case .startScan:
            ensureCentral(); wantScan = true; maybeScan()
        case .stopScan:
            wantScan = false; central?.stopScan()
        case .connect(let id):
            ensureCentral(); beginConnect(id, warm: false)
        case .reconnect(let id):
            ensureCentral(); beginConnect(id, warm: true)
        case .disconnect:
            if let p = peripheral { central?.cancelPeripheralConnection(p) }
            clearConnectionState()
            emit(.disconnected(reason: nil))
        case .subscribeControl:
            if let ch = chars[.control] { peripheral?.setNotifyValue(true, for: ch) }
        case .readActiveState:
            beginInitialSync()
        case .readPerModeChars:
            for p in Param.perModeParams { if let ch = chars[p] { peripheral?.readValue(for: ch) } }
        case .write(let param, let value, let token):
            handleWrite(param, value, token)
        }
    }

    // MARK: Central lifecycle

    private func ensureCentral() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: bleQueue)
        }
    }

    private func maybeScan() {
        guard wantScan, central?.state == .poweredOn else { return }
        central?.scanForPeripherals(withServices: [Self.serviceUUID],
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func beginConnect(_ id: PeripheralID, warm: Bool) {
        wantScan = false
        central?.stopScan()
        let target: CBPeripheral?
        if warm, let lk = lastKnown, lk.identifier == id.raw {
            target = lk                                              // warm reconnect (most reliable)
        } else if let cached = discoveredCache[id] {
            target = cached
        } else {
            target = central?.retrievePeripherals(withIdentifiers: [id.raw]).first   // cold
        }
        guard let p = target else { emit(.connectFailed(id)); return }
        peripheral = p
        p.delegate = self
        emit(.connecting(id))
        central?.connect(p, options: nil)
    }

    private func clearConnectionState() {
        chars = [:]
        pendingReads = []; reReadIssued = []
        writeInFlight = [:]; writePending = [:]; watchdogGen = [:]
        peripheral = nil
    }

    // MARK: Initial sync

    private func beginInitialSync() {
        pendingReads = []; reReadIssued = []
        // mode first, then globals + control + active per-mode chars.
        let order: [Param] = [.mode, .brightness, .getReadyMs, .holdMs, .restMs, .railsLit, .control] + Param.perModeParams
        for p in order where chars[p] != nil { pendingReads.insert(p) }
        for p in order { if let ch = chars[p] { peripheral?.readValue(for: ch) } }
    }

    private func completeReadIfDone() {
        if pendingReads.isEmpty { emit(.syncComplete) }
    }

    // MARK: Writes

    private func handleWrite(_ param: Param, _ value: Int, _ token: WriteToken) {
        guard chars[param] != nil else { emit(.writeFailed(param, token: token)); return }
        if writeInFlight[param] != nil {
            writePending[param] = (value, token)        // 1-deep latest; replaced token is dropped silently
        } else {
            startWrite(param, value, token)
        }
    }

    private func startWrite(_ param: Param, _ value: Int, _ token: WriteToken) {
        guard let ch = chars[param], let p = peripheral else { emit(.writeFailed(param, token: token)); return }
        writeInFlight[param] = token
        let gen = (watchdogGen[param] ?? 0) + 1
        watchdogGen[param] = gen
        p.writeValue(GATTCodec.encode(param, value), for: ch, type: .withResponse)   // forced: no WriteWithoutResponse prop
        bleQueue.asyncAfter(deadline: .now() + writeTimeout) { [weak self] in
            guard let self else { return }
            if self.watchdogGen[param] == gen, self.writeInFlight[param] == token {
                Log.ble.warning("write watchdog fired for \(param.tail, privacy: .public)")
                self.resolveWrite(param, token, success: false)
            }
        }
    }

    /// Resolves the in-flight write for `param` if `token` still matches. Idempotent
    /// against a late callback racing the watchdog (gen bump + token check).
    private func resolveWrite(_ param: Param, _ token: WriteToken, success: Bool) {
        guard writeInFlight[param] == token else { return }
        writeInFlight[param] = nil
        watchdogGen[param, default: 0] += 1                        // invalidate this slot's pending watchdog
        emit(success ? .writeAck(token) : .writeFailed(param, token: token))
        if let pend = writePending.removeValue(forKey: param) {
            startWrite(param, pend.value, pend.token)               // promote 1-deep pending
        }
    }

    // MARK: Helpers

    private func btState(_ state: CBManagerState) -> BTState {
        switch state {
        case .poweredOn: return .poweredOn
        case .poweredOff: return .poweredOff
        case .resetting: return .resetting
        case .unsupported: return .unsupported
        case .unauthorized: return .unauthorized
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }
}

// MARK: - CBCentralManagerDelegate

nonisolated extension CoreBluetoothTransport: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        emit(.central(btState(central.state)))
        if central.state == .poweredOn { maybeScan() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = PeripheralID(raw: peripheral.identifier)
        discoveredCache[id] = peripheral
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        emit(.discovered(DiscoveredDevice(id: id, name: name, rssi: RSSI.intValue)))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        lastKnown = peripheral
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        clearConnectionState()
        emit(.connectFailed(PeripheralID(raw: peripheral.identifier)))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        clearConnectionState()
        emit(.disconnected(reason: error?.localizedDescription))
    }
}

// MARK: - CBPeripheralDelegate

nonisolated extension CoreBluetoothTransport: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            Log.ble.error("service discovery error: \(error.localizedDescription, privacy: .public)")
            emit(.servicesUnsupported); return
        }
        let services = peripheral.services ?? []
        Log.ble.info("discovered \(services.count) services: \(services.map { $0.uuid.uuidString }.joined(separator: ", "), privacy: .public)")
        guard let svc = services.first(where: { $0.uuid == Self.serviceUUID }) else {
            Log.ble.error("PuttTempo service \(Self.serviceUUID.uuidString, privacy: .public) not found")
            emit(.servicesUnsupported); return
        }
        peripheral.discoverCharacteristics(Self.charUUIDs, for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            Log.ble.error("characteristic discovery error: \(error.localizedDescription, privacy: .public)")
            emit(.servicesUnsupported); return
        }
        chars = [:]
        let found = service.characteristics ?? []
        Log.ble.info("discovered \(found.count) characteristics: \(found.map { $0.uuid.uuidString }.joined(separator: ", "), privacy: .public)")
        for ch in found {
            if let param = Self.paramByUUID[ch.uuid] { chars[param] = ch }
        }
        // Require all 13 resolved, else this isn't a compatible device.
        let missing = Param.allCases.filter { chars[$0] == nil }
        guard missing.isEmpty else {
            Log.ble.error("incompatible: missing \(missing.count) characteristic(s) with tails [\(missing.map { $0.tail }.joined(separator: ", "), privacy: .public)]")
            emit(.servicesUnsupported); return
        }
        emit(.servicesReady)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let param = Self.paramByUUID[characteristic.uuid] else { return }
        let decoded = (error == nil) ? characteristic.value.flatMap { GATTCodec.decode(param, $0) } : nil

        if pendingReads.contains(param) {
            // Initial-sync path.
            if let v = decoded {
                emit(.value(param, v))
                pendingReads.remove(param); reReadIssued.remove(param)
            } else if !reReadIssued.contains(param) {
                reReadIssued.insert(param)
                if let ch = chars[param] { peripheral.readValue(for: ch) }   // one re-read, keep gated
            } else {
                pendingReads.remove(param)                                   // give up; seeded default stands
            }
            completeReadIfDone()
        } else if let v = decoded {
            // Live update (control NOTIFY, or a readPerModeChars response).
            emit(.value(param, v))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let param = Self.paramByUUID[characteristic.uuid], let token = writeInFlight[param] else { return }
        resolveWrite(param, token, success: error == nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error { Log.ble.error("notify state error: \(error.localizedDescription, privacy: .public)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        chars = [:]   // static GATT; if this ever fires, force re-discovery on next connect
    }
}
