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

    enum Scenario: String {
        case normal, writeFail, dropConnect, btOff, missingChar, bootFull
        case hangConnect   // yields .connecting then nothing (exercises the connect-timeout)
    }

    let events: AsyncStream<BLEEvent>
    private let cont: AsyncStream<BLEEvent>.Continuation

    /// Commands the device received, in order (test assertions on emitted sequences).
    private(set) var receivedCommands: [BLECommand] = []

    private let scenario: Scenario
    private var device: TempoSettings
    private var deviceControl: Control
    private var centralEmitted = false
    private var firstDataWriteFailed = false

    static let deviceID = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-000000000001")!)
    private var discovered: DiscoveredDevice {
        DiscoveredDevice(id: Self.deviceID, name: "PuttTempo", rssi: -50)
    }

    init(scenario: Scenario = .normal) {
        (events, cont) = AsyncStream<BLEEvent>.makeStream(bufferingPolicy: .unbounded)
        self.scenario = scenario
        var s = TempoSettings.default
        if scenario == .bootFull {
            s.mode = .full
            s.profiles[Int(Mode.full.rawValue)] = Profile(950, 280, 62, 175, 60, 320)  // customized full
        }
        device = s
        deviceControl = .loop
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
            if scenario != .btOff { cont.yield(.discovered(discovered)) }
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
            cont.yield(scenario == .missingChar ? .servicesUnsupported : .servicesReady)
        case .disconnect:
            cont.yield(.disconnected(reason: nil))
        case .subscribeControl:
            break
        case .readActiveState:
            emitInitialSync()
        case .readPerModeChars:
            emitPerModeChars()
        case .write(let param, let value, let token):
            handleWrite(param, value, token)
        }
    }

    // MARK: Device behavior hooks (no wall-clock)

    /// Simulates the firmware NOTIFY when a single stroke auto-resets to idle.
    func completeStroke() {
        deviceControl = .idle
        cont.yield(.value(.control, 0))
    }

    /// Simulates an unexpected link drop (for reconnect / safety-net tests).
    func dropLink() {
        cont.yield(.disconnected(reason: "link lost"))
    }

    // MARK: Internals

    private func emitCentralOnce() {
        guard !centralEmitted else { return }
        centralEmitted = true
        cont.yield(.central(scenario == .btOff ? .poweredOff : .poweredOn))
    }

    private func emitInitialSync() {
        cont.yield(.value(.mode, Int(device.mode.rawValue)))        // mode first
        cont.yield(.value(.brightness, device.global.brightness))
        cont.yield(.value(.getReadyMs, device.global.getReadyMs))
        cont.yield(.value(.holdMs, device.global.holdMs))
        cont.yield(.value(.restMs, device.global.restMs))
        cont.yield(.value(.railsLit, device.global.railsLit))
        cont.yield(.value(.control, Int(deviceControl.rawValue)))
        for p in Param.perModeParams {
            cont.yield(.value(p, device.active.value(for: p) ?? 0))
        }
        cont.yield(.syncComplete)
    }

    private func emitPerModeChars() {
        for p in Param.perModeParams {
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
        case .mode:
            device.mode = Mode(rawValue: UInt8(v)) ?? .putt          // refreshModeChars: active profile changes
        default:
            device.apply(v, for: param)
        }
        cont.yield(.writeAck(token))
    }
}
