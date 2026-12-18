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

    // Sync (multi-stick), additive to the GATT. …0012 = follower-status (read + NOTIFY),
    // …0013 = session-command (write). Optional on the device — a lone-stick firmware without
    // them leaves these nil and the sync commands no-op (the one-stick app is unaffected).
    nonisolated(unsafe) private static let followerStatusUUID = CBUUID(string: "6e400012-b5a3-f393-e0a9-e50e24dcca9e")
    nonisolated(unsafe) private static let sessionCmdUUID     = CBUUID(string: "6e400013-b5a3-f393-e0a9-e50e24dcca9e")
    // Standard Device Information Service: what firmware the stick is running (optional, read-only).
    nonisolated(unsafe) private static let deviceInfoUUID  = CBUUID(string: "180A")
    nonisolated(unsafe) private static let firmwareRevUUID = CBUUID(string: "2A26")
    nonisolated(unsafe) private static let modelNumberUUID = CBUUID(string: "2A24")
    private static let opChannel: UInt8 = 6              // CH_OP handed to the set (plan §5.1)
    // …0013 opcodes (Phase-5 firmware contract): 1 becomeLeader, 2 joinSession, 3 disband, 4 identify,
    // 5 reverse the followers' strips.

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

    // Sync state (bleQueue-confined). The leader's sync chars live on `peripheral`; the add flow
    // opens a TRANSIENT second peripheral (`candidate`) that is torn down after joinSession.
    private var followerStatusChar: CBCharacteristic?
    private var sessionCmdChar: CBCharacteristic?
    private var candidate: CBPeripheral?
    private var candidateID: PeripheralID?
    private var candidateSessionChar: CBCharacteristic?
    private var candidateGen = 0                        // invalidates a stale candidate watchdog on teardown
    private let candidateTimeout: TimeInterval = 8.0    // covers connect + discover + joinSession + firmware BLE-drop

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
        case .read(let param):
            if let ch = chars[param] { peripheral?.readValue(for: ch) }
        case .write(let param, let value, let token):
            handleWrite(param, value, token)

        // Sync (multi-stick). Wire format is the Phase-5 firmware contract; runtime-verified during
        // hardware bring-up (no firmware exposes …0012/…0013 yet). The mock covers all app behavior.
        case .becomeLeader(let key):
            writeSession(1, uuidBytes(key.raw) + [Self.opChannel], on: sessionCmdChar, peripheral)
        case .disband:
            writeSession(3, [], on: sessionCmdChar, peripheral)
        case .identify(let id):
            // Empty target = the connected clock stick itself; else the follower handle (…0012 report).
            let target = (id.raw == peripheral?.identifier) ? [] : uuidBytes(id.raw)
            writeSession(4, target, on: sessionCmdChar, peripheral)
        case .reverseFollowers:
            writeSession(5, [], on: sessionCmdChar, peripheral)
        case .readFollowerStatus:
            if let ch = followerStatusChar { peripheral?.readValue(for: ch) }
        case .subscribeFollowerStatus:
            if let ch = followerStatusChar { peripheral?.setNotifyValue(true, for: ch) }
        case .connectCandidate(let id):
            connectCandidate(id)
        case .cancelCandidate:
            clearCandidate()                         // aborts an in-flight/leaked candidate (Fix C/D)
        case .joinSession(let id, let key):
            writeSession(2, uuidBytes(key.raw) + [Self.opChannel], on: candidateSessionChar, candidate)
            _ = id   // the candidate drops BLE by design after this; teardown on didDisconnect
        }
    }

    // MARK: Sync wire helpers (Phase-5 firmware contract)

    private func uuidBytes(_ id: UUID) -> [UInt8] { withUnsafeBytes(of: id.uuid) { Array($0) } }

    /// Write an opcode-tagged session command (…0013) to a peripheral, if the char/peripheral exist.
    private func writeSession(_ opcode: UInt8, _ payload: [UInt8], on ch: CBCharacteristic?, _ p: CBPeripheral?) {
        guard let ch, let p else {
            Log.ble.error("session cmd \(opcode, privacy: .public): characteristic unavailable (older firmware?)")
            return
        }
        p.writeValue(Data([opcode] + payload), for: ch, type: .withResponse)
    }

    /// True iff this delegate callback is for the transient candidate (route by identity of the id,
    /// not object identity — a stale CBPeripheral could otherwise be misrouted to the primary). Fix C.
    private func isCandidate(_ p: CBPeripheral) -> Bool { p.identifier == candidateID?.raw }

    /// True iff `p` is the CURRENT primary link. A cancelled/replaced candidate's `cancelPeripheralConnection`
    /// is async, so its `didDisconnect`/`didFailToConnect` can arrive AFTER `candidateID` was nilled — those
    /// must be ignored, NOT misrouted into a primary teardown (which would report the good stick as dropped).
    private func isPrimary(_ p: CBPeripheral) -> Bool { p.identifier == peripheral?.identifier }

    private func connectCandidate(_ id: PeripheralID) {
        ensureCentral()
        if let existing = candidate { central?.cancelPeripheralConnection(existing) }   // Fix C: no leaked prior candidate
        let target = discoveredCache[id] ?? central?.retrievePeripherals(withIdentifiers: [id.raw]).first
        guard let p = target else { emit(.candidateFailed(id)); return }
        candidate = p; candidateID = id; candidateSessionChar = nil
        p.delegate = self
        central?.connect(p, options: nil)
        // CoreBluetooth's connect never times out; arm a watchdog so a candidate that never connects OR
        // never drops BLE after joinSession (rejected/buggy follower) can't leak the connection forever.
        candidateGen += 1
        let gen = candidateGen
        bleQueue.asyncAfter(deadline: .now() + candidateTimeout) { [weak self] in
            guard let self, self.candidateGen == gen, self.candidateID == id else { return }
            self.clearCandidate()
            self.emit(.candidateFailed(id))
        }
    }

    private func clearCandidate() {
        candidateGen += 1                                                 // invalidate any pending candidate watchdog
        if let p = candidate { central?.cancelPeripheralConnection(p) }   // Fix D: release the BLE slot on failure/abort
        candidate = nil; candidateID = nil; candidateSessionChar = nil
    }

    /// Parse a …0012 follower-status blob: [count] then count × ([mac:6][flags:1]) where flags
    /// bit0 = re-linking (stale age), bit1 = settled (clock locked). (§13-asks 1 & 5.) The follower
    /// handle is its 6-byte ESP-NOW MAC (the firmware's identity); padded into a stable PeripheralID.
    private func parseFollowerStatus(_ data: Data) {
        let bytes = [UInt8](data)
        guard let count = bytes.first else { return }
        var members: [FollowerReport] = []
        var i = 1
        for _ in 0..<Int(count) where i + 7 <= bytes.count {
            let handle = UUID(uuid: (bytes[i], bytes[i+1], bytes[i+2], bytes[i+3], bytes[i+4], bytes[i+5],
                                     0, 0, 0, 0, 0, 0, 0, 0, 0, 0))     // 6-byte MAC → stable UUID
            let flags = bytes[i+6]
            members.append(FollowerReport(id: PeripheralID(raw: handle),
                                          reLinking: flags & 0x01 != 0, settled: flags & 0x02 != 0))
            i += 7
        }
        // Report the count actually parsed, not the declared byte, so a truncated blob can't yield an
        // internally-inconsistent "k of N" downstream (declared count vs parsed members). Fix E.
        emit(.followerStatus(count: members.count, members: members))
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
        // Fix: never leak a prior primary. A connect/reconnect to a DIFFERENT device while one is live
        // must cancel the old link (its later disconnect is then ignored by the isPrimary guard).
        if let old = peripheral, old.identifier != id.raw { central?.cancelPeripheralConnection(old) }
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
        followerStatusChar = nil; sessionCmdChar = nil
        pendingReads = []; reReadIssued = []
        writeInFlight = [:]; writePending = [:]; watchdogGen = [:]
        peripheral = nil
        if candidate != nil { clearCandidate() }   // Fix D: a primary drop mid-add must not orphan the candidate
    }

    // MARK: Initial sync

    private func beginInitialSync() {
        pendingReads = []; reReadIssued = []
        // The mode first (the legacy view, then the exact one: `001a` right after `000a`, before any
        // per-mode value), then globals + control + the auto-off minutes left + active per-mode chars.
        let order: [Param] = [.mode, .shot, .brightness, .getReadyMs, .holdMs, .restMs, .railsLit, .tail, .through, .rollingStart, .flip, .control, .autoOff] + Param.perModeParams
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
        peripheral.delegate = self
        if isCandidate(peripheral) {
            peripheral.discoverServices([Self.serviceUUID])   // candidate: discover only …0013 next
            return
        }
        lastKnown = peripheral
        peripheral.discoverServices([Self.serviceUUID, Self.deviceInfoUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if isCandidate(peripheral) {
            let id = candidateID ?? PeripheralID(raw: peripheral.identifier)
            clearCandidate()
            emit(.candidateFailed(id))
            return
        }
        guard isPrimary(peripheral) else { return }   // stale/replaced candidate's async failure — not the primary
        clearConnectionState()
        emit(.connectFailed(PeripheralID(raw: peripheral.identifier)))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if isCandidate(peripheral) {
            clearCandidate()   // the candidate drops BLE by design after joinSession — expected, silent
            return
        }
        // A cancelled/replaced candidate (candidateID already nilled) or an already-torn-down primary lands
        // here too; only the CURRENT primary's drop is a real disconnect. Otherwise we'd falsely report the
        // live stick as gone whenever the user cancels an add after the candidate connected.
        guard isPrimary(peripheral) else { return }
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
            if isCandidate(peripheral) { let id = candidateID; clearCandidate(); if let id { emit(.candidateFailed(id)) }; return }
            emit(.servicesUnsupported); return
        }
        if isCandidate(peripheral) {
            peripheral.discoverCharacteristics([Self.sessionCmdUUID], for: svc)   // candidate: just …0013
            return
        }
        // clearCandidate() nils candidateID before the disconnect completes, so a discovery callback
        // already in flight for a cancelled/timed-out candidate would otherwise fall through here and
        // be treated as the primary — wiping its characteristic table and reporting the healthy
        // leader as incompatible. The central-manager callbacks already guard this way.
        guard isPrimary(peripheral) else { return }
        peripheral.discoverCharacteristics(Self.charUUIDs + [Self.followerStatusUUID, Self.sessionCmdUUID], for: svc)
        // Firmware identity, if the stick has it. Independent of the tempo service: older firmware
        // simply has no such service and nothing below waits on it, but the app is told, because a
        // stick that cannot name its stroke model plays the oldest one.
        if let info = services.first(where: { $0.uuid == Self.deviceInfoUUID }) {
            peripheral.discoverCharacteristics([Self.firmwareRevUUID, Self.modelNumberUUID], for: info)
        } else {
            emit(.firmwareUnreported)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // Device Information is advisory: read what is there and never let it affect the connect.
        if service.uuid == Self.deviceInfoUUID {
            guard isPrimary(peripheral) else { return }
            let found = error == nil ? service.characteristics ?? [] : []
            if !found.contains(where: { $0.uuid == Self.firmwareRevUUID }) { emit(.firmwareUnreported) }
            for ch in found where ch.uuid == Self.firmwareRevUUID || ch.uuid == Self.modelNumberUUID {
                peripheral.readValue(for: ch)
            }
            return
        }
        if let error {
            Log.ble.error("characteristic discovery error: \(error.localizedDescription, privacy: .public)")
            if isCandidate(peripheral) { let id = candidateID; clearCandidate(); if let id { emit(.candidateFailed(id)) }; return }
            emit(.servicesUnsupported); return
        }
        // Candidate (add flow): resolve …0013, then it's ready to receive joinSession.
        if isCandidate(peripheral) {
            candidateSessionChar = (service.characteristics ?? []).first { $0.uuid == Self.sessionCmdUUID }
            if candidateSessionChar != nil, let id = candidateID { emit(.candidateConnected(id)) }
            else { let id = candidateID; clearCandidate(); if let id { emit(.candidateFailed(id)) } }
            return
        }
        guard isPrimary(peripheral) else { return }   // see didDiscoverServices
        chars = [:]
        let found = service.characteristics ?? []
        followerStatusChar = found.first { $0.uuid == Self.followerStatusUUID }   // …0012 (optional)
        sessionCmdChar     = found.first { $0.uuid == Self.sessionCmdUUID }       // …0013 (optional)
        Log.ble.info("discovered \(found.count) characteristics: \(found.map { $0.uuid.uuidString }.joined(separator: ", "), privacy: .public)")
        for ch in found {
            if let param = Self.paramByUUID[ch.uuid] { chars[param] = ch }
        }
        // Require every REQUIRED tuning characteristic; a stick missing one is not a tempo trainer.
        // Optional ones (Param.optionalParams — …0014 flip, …0015 tail, …0016 through, …0017 auto-off and …0018 rolling start, which post-date the rest
        // of the table) are reported instead, so firmware older than a given tunable still connects
        // and works, with only that one control disabled.
        let missing = Param.requiredParams.filter { chars[$0] == nil }
        guard missing.isEmpty else {
            Log.ble.error("incompatible: missing \(missing.count) required characteristic(s) with tails [\(missing.map { $0.tail }.joined(separator: ", "), privacy: .public)]")
            emit(.servicesUnsupported); return
        }
        let unsupported = Param.optionalParams.filter { chars[$0] == nil }
        if !unsupported.isEmpty {
            Log.ble.info("device lacks optional characteristic(s) [\(unsupported.map { $0.tail }.sorted().joined(separator: ", "), privacy: .public)] — those controls stay disabled")
            emit(.paramsUnsupported(unsupported))
        }
        emit(.servicesReady)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == Self.firmwareRevUUID || characteristic.uuid == Self.modelNumberUUID {
            guard isPrimary(peripheral) else { return }
            let isRevision = characteristic.uuid == Self.firmwareRevUUID
            guard error == nil, let data = characteristic.value,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                if isRevision { emit(.firmwareUnreported) }     // no revision to read a stroke model from
                return
            }
            emit(isRevision ? .firmware(version: text, model: nil) : .firmware(version: nil, model: text))
            return
        }
        if characteristic.uuid == Self.followerStatusUUID {   // …0012 read / NOTIFY — the set-health channel
            if error == nil, let data = characteristic.value { parseFollowerStatus(data) }
            return
        }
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
        // static GATT; if this ever fires, drop ALL cached handles (incl. the sync chars) so a stale
        // …0012/…0013 ref can't be used, and force full re-discovery on the next connect.
        chars = [:]; followerStatusChar = nil; sessionCmdChar = nil
    }
}
