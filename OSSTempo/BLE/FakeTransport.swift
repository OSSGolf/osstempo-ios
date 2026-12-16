//
//  FakeTransport.swift
//  OSSTempo
//
//  An in-memory `PuttTempo` that honors the full command/event contract without
//  CoreBluetooth. Used by unit tests (deterministic, hook-driven) and by UI tests
//  via `-uitestMockBLE 1` + `-uitestScenario …`. Single-actor by construction:
//  the controller drives it from the MainActor and consumes its events there.
//

import Foundation

nonisolated final class FakeTransport: TempoTransport, @unchecked Sendable {

    /// A current stick's Firmware Revision: its `kin<N>` word is this app's own stroke model.
    static let firmwareVersion = "fake000 kin\(StrokeKinematics.kinematicsVersion) Jan  1 2026 00:00:00"
    /// The Firmware Revision of a stick on kinematics 2, the stroke model before the swing length.
    static let kin2FirmwareVersion = "fake000 kin2 Jan  1 2026 00:00:00"
    /// The Firmware Revision of a stick on kinematics 1 that reports one: no `kin` word.
    static let kin1FirmwareVersion = "fake000 Jan  1 2026 00:00:00"
    static let firmwareModel = "generic-esp32"

    enum Scenario: String {
        case normal, writeFail, dropConnect, btOff, missingChar, bootFull
        case bootWedge     // a current stick left in the Wedge shot: …000a reads 1, …001a reads 2
        // Older firmware: each connects fine with the controls it lacks disabled. They all predate
        // …0019 swing and …001a shot as well.
        case missingFlip   // firmware predating …0014: orientation control disabled; no version reporting (kinematics 1)
        case missingTail   // firmware predating …0015/…0016: tail + through-swing controls disabled; kinematics 1
        case kin1Through   // kinematics 1 firmware with …0014-…0016 and a Firmware Revision without a kin word:
                           // its …0016 has the pendulum and constant speed only and stores a 2 as 1
        case missingAutoOff // firmware predating …0017: power + auto-off controls disabled; reports kinematics 2
        case missingRollingStart // firmware predating …0018: rolling-start toggle disabled; reports kinematics 2
        case kin2NoSwing   // kinematics 2 firmware with everything up to …0018: no swing length, no Wedge shot
        case staleGattCache // a current stick seen through the phone's old copy of its characteristic list: …0019 and …001a not discovered
        case hangConnect   // yields .connecting then nothing (exercises the connect-timeout)
        case addFail       // candidate connects but never joins (follower-count never rises → join deadline)
        case disbandLost   // disband write "lost": no teardown observed (exercises the re-send/reconcile)
    }

    let events: AsyncStream<BLEEvent>
    private let cont: AsyncStream<BLEEvent>.Continuation

    /// Commands the device received, in order (test assertions on emitted sequences).
    private(set) var receivedCommands: [BLECommand] = []

    private let scenario: Scenario
    private var device: TempoSettings
    private var deviceControl: Control
    private var deviceFlip = 0                  // …0014, device-local orientation (lives outside TempoSettings)
    private var deviceAutoOff = 0               // …0017, minutes left on the auto-off timer (0 = not armed)
    private var centralEmitted = false
    /// The stick's version answer (`.firmware` or `.firmwareUnreported`) comes after the first sync's
    /// `.syncComplete` instead of before `.servicesReady`, as a slow Device Information read would.
    private let revisionAfterSync: Bool
    private var revisionOwed = false
    private var listRefreshed = false            // `.staleGattCache`: the phone has dropped its old copy
    private var firstDataWriteFailed = false

    /// Simulated set: the followers this (leader) stick would report on …0012.
    private var syncFollowers: [FollowerReport] = []

    static let deviceID = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-000000000001")!)
    /// A second, distinct stick surfaced during the add-a-stick scan (the primary is the leader,
    /// which the reducer filters out of the candidate list).
    static let candidateID = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-000000000002")!)
    private var discovered: DiscoveredDevice {
        DiscoveredDevice(id: Self.deviceID, name: "PuttTempo", rssi: -50)
    }
    private var candidateDevice: DiscoveredDevice {
        DiscoveredDevice(id: Self.candidateID, name: "PuttTempo", rssi: -55)
    }

    init(scenario: Scenario = .normal, deviceFlip: Int = 0, deviceControl: Control = .loop, deviceAutoOff: Int = 0,
         revisionAfterSync: Bool = false) {
        (events, cont) = AsyncStream<BLEEvent>.makeStream(bufferingPolicy: .unbounded)
        self.scenario = scenario
        self.revisionAfterSync = revisionAfterSync
        self.deviceFlip = deviceFlip        // lets a test model a stick that is ALREADY reversed
        self.deviceAutoOff = deviceAutoOff  // ... or one whose timer is ALREADY counting down
        var s = TempoSettings.default
        if scenario == .bootFull {
            s.mode = .full
            s.profiles[Int(Mode.full.rawValue)] = Profile(950, 280, 62, 175, 60, 320)  // customized full
        }
        if scenario == .bootWedge {
            s.mode = .wedge
            s.profiles[Int(Mode.wedge.rawValue)] = Profile(660, 270, 60, 0, 0, 300, 0, 70, 1, 181)  // Pitch · 72 yd
        }
        if scenario == .kin1Through { s.global.throughMode = 1 }   // that firmware's default: constant speed
        device = s
        self.deviceControl = deviceControl  // a real stick boots to loop; `.off` models one turned off earlier
    }

    /// Maps UI-test launch arguments to a scenario.
    convenience init(launchArguments args: [String]) {
        var scenario = Scenario.normal
        if let i = args.firstIndex(of: "-uitestScenario"), i + 1 < args.count,
           let s = Scenario(rawValue: args[i + 1]) {
            scenario = s
        }
        self.init(scenario: scenario)
    }

    // MARK: TempoTransport

    func send(_ command: BLECommand) {
        receivedCommands.append(command)
        switch command {
        case .ensureCentral:
            emitCentralOnce()
        case .startScan:
            emitCentralOnce()
            if scenario != .btOff {
                cont.yield(.discovered(discovered))
                cont.yield(.discovered(candidateDevice))   // a second stick for the add-a-stick flow
            }
        case .stopScan:
            break
        case .connect(let id), .reconnect(let id):
            if scenario == .dropConnect {
                cont.yield(.connecting(id)); cont.yield(.connectFailed(id)); return
            }
            if scenario == .hangConnect {
                cont.yield(.connecting(id)); return   // no servicesReady → connect-timeout fires
            }
            cont.yield(.connecting(id))
            if scenario == .missingChar { cont.yield(.servicesUnsupported); return }
            if !missingParams.isEmpty { cont.yield(.paramsUnsupported(missingParams)) }
            if revisionAfterSync { revisionOwed = true } else { emitRevision() }
            cont.yield(.servicesReady)
        case .disconnect:
            cont.yield(.disconnected(reason: nil))
        case .subscribeControl:
            break
        case .readActiveState:
            emitInitialSync()
        case .readPerModeChars:
            emitPerModeChars()
        case .read(let param):
            if param == .autoOff, !missingParams.contains(.autoOff) { cont.yield(.value(.autoOff, deviceAutoOff)) }
            if param == .aim2Led { cont.yield(.value(.aim2Led, device.active.aim2Led)) }
        case .write(let param, let value, let token):
            handleWrite(param, value, token)

        // MARK: Sync (multi-stick)
        case .becomeLeader:
            break                                   // session started (WiFi up) — nothing until a follower joins
        case .subscribeFollowerStatus, .readFollowerStatus:
            emitFollowerStatus()
        case .connectCandidate(let id):
            // Transient 2nd link. `.addFail` still connects (it just never joins below).
            cont.yield(.candidateConnected(id))
        case .cancelCandidate:
            break                                   // mock candidate is synchronous — nothing to tear down
        case .joinSession(let id, _):
            if scenario == .addFail { return }      // join never confirmed → leader's count never rises
            syncFollowers.append(FollowerReport(id: id, reLinking: false, settled: false))
            emitFollowerStatus()                    // A's …0012 count rises — the real success signal
        case .disband:
            if scenario == .disbandLost { return }  // write "lost": no teardown observed → re-send/reconcile
            syncFollowers.removeAll()
            emitFollowerStatus()
        case .identify:
            break                                   // Blink — no observable event
        case .reverseFollowers:
            break                                   // followers are radio-only: nothing comes back over BLE
        }
    }

    private func emitFollowerStatus() {
        cont.yield(.followerStatus(count: syncFollowers.count, members: syncFollowers))
    }

    // MARK: Set hooks (mid-session, no wall-clock) — tests drive these directly.

    /// The leader reports a follower's clock has locked (§13-ask-5) — unblocks the "Locked" proof.
    func settleFollowers() {
        syncFollowers = syncFollowers.map { FollowerReport(id: $0.id, reLinking: $0.reLinking, settled: true) }
        emitFollowerStatus()
    }

    /// The leader's last-heard-age for the first follower goes stale → "Re-linking" (§13-ask-1).
    func markFirstFollowerReLinking() {
        guard !syncFollowers.isEmpty else { return }
        let f = syncFollowers[0]
        syncFollowers[0] = FollowerReport(id: f.id, reLinking: true, settled: f.settled)
        emitFollowerStatus()
    }

    /// The leader reboots / the last follower orphans → F drops to 0 (set dissolves).
    func dissolveSet() {
        syncFollowers.removeAll()
        emitFollowerStatus()
    }

    // MARK: Device behavior hooks (no wall-clock)

    /// Sets a per-mode value the stick holds for `mode` without the app writing it, as another phone
    /// or the web page would. The app sees it at the next read of that mode.
    func setStored(_ param: Param, _ value: Int, for mode: Mode) {
        device.profiles[Int(mode.rawValue)].setValue(value, for: param)
    }

    /// Puts the stick in `mode` without the app writing it, as another phone or the web page would.
    func setStoredMode(_ mode: Mode) {
        device.mode = mode
    }

    /// The phone drops its old copy of the characteristic list (Bluetooth turned off and on): a
    /// `.staleGattCache` stick shows its whole list from the next connect.
    func refreshCharacteristicList() {
        listRefreshed = true
    }

    /// The per-mode value the stick holds for `mode`.
    func stored(_ param: Param, for mode: Mode) -> Int? {
        device.profiles[Int(mode.rawValue)].value(for: param)
    }

    /// Simulates the firmware NOTIFY when a single stroke auto-resets to idle.
    func completeStroke() {
        deviceControl = .idle
        cont.yield(.value(.control, 0))
    }

    /// Simulates the auto-off timer running out on the stick: it turns itself off, clears the
    /// timer and notifies on `control`.
    func expireAutoOff() {
        deviceControl = .off
        deviceAutoOff = 0
        cont.yield(.value(.control, Int(Control.off.rawValue)))
    }

    /// Simulates an unexpected link drop (for reconnect / safety-net tests).
    func dropLink() {
        cont.yield(.disconnected(reason: "link lost"))
    }

    // MARK: Internals

    /// The optional characteristics (`Param.optionalParams`) this scenario's stick does not have.
    private var missingParams: Set<Param> {
        let noSwing: Set<Param> = [.swingDeg, .shot]          // …0019 and …001a, kinematics 3
        switch scenario {
        case .missingFlip:         return noSwing.union([.flip])
        case .missingTail:         return noSwing.union([.tail, .through])   // 0016 is newer still
        case .missingAutoOff:      return noSwing.union([.autoOff])
        case .missingRollingStart: return noSwing.union([.rollingStart])
        case .kin1Through:         return noSwing.union([.autoOff, .rollingStart])
        case .kin2NoSwing:         return noSwing
        case .staleGattCache:      return listRefreshed ? [] : noSwing
        default:                   return []
        }
    }

    /// The Firmware Revision this scenario's stick reports, or nil for one without the Device
    /// Information Service. Firmware old enough to lack …0014 or …0015 also predates version
    /// reporting (kinematics 1); the auto-off timer and the rolling start are newer than version
    /// reporting and older than the swing length, so those sticks report kinematics 2; the first
    /// firmware with …0016 reports a revision with no kin word (kinematics 1). A stale GATT cache
    /// hides characteristics, not the version: that stick reports this app's own.
    private var firmwareRevision: String? {
        switch scenario {
        case .missingFlip, .missingTail: return nil
        case .kin1Through: return Self.kin1FirmwareVersion
        case .missingAutoOff, .missingRollingStart, .kin2NoSwing: return Self.kin2FirmwareVersion
        default: return Self.firmwareVersion
        }
    }

    /// What the stick says it runs: its revision and model, or that it has none to give.
    private func emitRevision() {
        if let revision = firmwareRevision {
            cont.yield(.firmware(version: revision, model: nil))
            cont.yield(.firmware(version: nil, model: Self.firmwareModel))
        } else {
            cont.yield(.firmwareUnreported)      // no Device Information Service: kinematics 1
        }
    }

    private func emitCentralOnce() {
        guard !centralEmitted else { return }
        centralEmitted = true
        cont.yield(.central(scenario == .btOff ? .poweredOff : .poweredOn))
    }

    private func emitInitialSync() {
        let globals: [(Param, Int)] = [
            (.mode, Int(device.mode.legacyValue)),                  // mode first: the legacy view (Wedge reads 1)
            (.shot, Int(device.mode.rawValue)),                     // then the exact one, on a stick that has it
            (.brightness, device.global.brightness),
            (.getReadyMs, device.global.getReadyMs),
            (.holdMs, device.global.holdMs),
            (.restMs, device.global.restMs),
            (.railsLit, device.global.railsLit),
            (.tail, device.global.tailLen),
            (.through, device.global.throughMode),
            (.rollingStart, device.global.startMode),
            (.flip, deviceFlip),
            (.control, Int(deviceControl.rawValue)),
            (.autoOff, deviceAutoOff),
        ]
        for (p, v) in globals where !missingParams.contains(p) { cont.yield(.value(p, v)) }
        emitPerModeChars()
        cont.yield(.syncComplete)
        if revisionOwed { revisionOwed = false; emitRevision() }
    }

    private func emitPerModeChars() {
        for p in Param.perModeParams where !missingParams.contains(p) {
            cont.yield(.value(p, device.active.value(for: p) ?? 0))
        }
    }

    private func handleWrite(_ param: Param, _ value: Int, _ token: WriteToken) {
        if scenario == .writeFail, !firstDataWriteFailed, param != .control, param != .mode {
            firstDataWriteFailed = true
            cont.yield(.writeFailed(param, token: token))
            return
        }
        let v = value.clamped(to: param.clampRange)
        switch param {
        case .control:
            deviceControl = Control(rawValue: UInt8(v)) ?? deviceControl
            if deviceControl == .off { deviceAutoOff = 0 }           // off by hand: the timer is done
        case .mode:                                                  // the legacy view: 0 putt, anything else full
            device.mode = v == 0 ? .putt : .full                     // refreshModeChars: active profile changes
        case .shot:
            device.mode = Mode(rawValue: UInt8(v)) ?? .wedge         // clamped 0...2 above
        case .flip:
            deviceFlip = v                                           // device-local orientation, not in TempoSettings
        case .autoOff:
            deviceAutoOff = v                                        // runtime countdown, not in TempoSettings
        case .through where scenario == .kin1Through:
            device.global.throughMode = min(v, 1)                    // no tour finish before kinematics 2
        case .aim2Led:
            device.active.aim2Led = Self.avoidAim2Overlap(v, amber: amberLed)
        default:
            device.apply(v, for: param)
            if movesAmber(param) { device.active.aim2Led = Self.avoidAim2Overlap(device.active.aim2Led, amber: amberLed) }
        }
        cont.yield(.writeAck(token))
    }

    // The aiming dot, as the firmware places it (`kin_staging.h` `kinWrite` and `avoidAim2Overlap`).

    /// Whether this stick's amber comes from the swing length in a swing mode (kinematics 3, even
    /// through a stale cached table); older firmware places it from the reach in every mode.
    private var amberFromSwingLength: Bool { !missingParams.contains(.swingDeg) || scenario == .staleGattCache }

    /// The LED of the amber marker the stick keeps its aiming dot off.
    private var amberLed: Int {
        StrokeKinematics.amberLed(device.active, mode: amberFromSwingLength ? device.mode : .putt)
    }

    /// Whether a write of `param` moves the amber: the swing length in a swing mode and the reach in
    /// the putt; on older firmware the reach in every mode.
    private func movesAmber(_ param: Param) -> Bool {
        guard amberFromSwingLength else { return param == .reachLeds }
        return device.mode.isSwing ? param == .swingDeg : param == .reachLeds
    }

    /// The dot held to 1...142, then moved off the ball, the amber and the strip ends, searching one
    /// LED up, then one down, then two, and so on.
    private static func avoidAim2Overlap(_ idx: Int, amber: Int) -> Int {
        let last = StrokeKinematics.ledCount - 1, ball = Int(StrokeKinematics.center.rounded())
        let taken = { (i: Int) in i == ball || i == amber || i == 0 || i == last }
        let i = idx.clamped(to: 1...(last - 1))
        if !taken(i) { return i }
        for step in 1...last {
            if i + step <= last - 1, !taken(i + step) { return i + step }
            if i - step >= 1, !taken(i - step) { return i - step }
        }
        return i
    }
}
