//
//  AppReducer.swift
//  OSSTempo
//
//  The pure FSM. Every BLE event and timer tick flows through `reduce`, which
//  returns the next state plus a list of effects for the controller to run. No
//  tasks, clocks, or I/O here — fully synchronous and unit-testable.
//
//  Intent-only edges (idle→scanning, priming, optimistic commits) live in
//  TempoController; this reducer owns the connection FSM and write reconciliation.
//

import Foundation

nonisolated enum AppReducer {

    static let maxReconnectAttempts = 3

    static func reduce(_ state: AppState, _ event: AppEvent) -> (AppState, [Effect]) {
        var s = state
        var effects: [Effect] = []
        switch event {
        case .ble(let e):  reduceBLE(&s, &effects, e)
        case .timer(let t): reduceTimer(&s, &effects, t)
        }
        return (s, effects)
    }

    // MARK: BLE

    private static func reduceBLE(_ s: inout AppState, _ effects: inout [Effect], _ event: BLEEvent) {
        switch event {

        case .central(let bt):
            switch bt {
            case .poweredOn:
                switch s.connection {
                case .bluetoothUnavailable, .needsPriming: s.connection = .idle
                default: break   // mid-connection: leave the FSM alone
                }
                if let e = s.lastError, e == .bluetoothOff || e == .bluetoothUnauthorized || e == .bluetoothUnsupported {
                    s.lastError = nil
                }
            case .poweredOff:
                goUnavailable(&s, &effects, bt, error: .bluetoothOff)
            case .unauthorized:
                goUnavailable(&s, &effects, bt, error: .bluetoothUnauthorized)
            case .unsupported:
                goUnavailable(&s, &effects, bt, error: .bluetoothUnsupported)
            case .resetting, .unknown:
                goUnavailable(&s, &effects, bt, error: nil)
            }

        case .discovered(let device):
            if case .scanning = s.connection, !s.discovered.contains(where: { $0.id == device.id }) {
                s.discovered.append(device)
            }

        case .connecting(let id):
            s.lastConnectedID = id
            switch s.connection {
            case .reconnecting:
                break   // stay; the per-attempt connect-timeout is already armed
            default:
                s.connection = .connecting(id)
                effects.append(.armConnectTimeout)
            }

        case .connectFailed:
            effects.append(.cancelConnectTimeout)
            failOrAdvanceLadder(&s, &effects, terminalError: .connectFailed)

        case .servicesReady:
            // Accept from a fresh connect AND from a reconnect attempt (which stays
            // in .reconnecting across the inbound .connecting). The connect-timeout
            // stays armed through syncing so a hung initial read can't strand us.
            switch s.connection {
            case .connecting, .syncing, .connected, .reconnecting:
                s.connection = .syncing
                effects.append(.send(.readActiveState))
                effects.append(.send(.subscribeControl))
            default:
                break   // orphaned, drop
            }

        case .servicesUnsupported:
            effects.append(.cancelConnectTimeout)
            effects.append(.cancelReconnect)
            effects.append(.send(.disconnect))
            s.connection = .idle
            s.lastError = .incompatibleDevice

        case .syncComplete:
            guard case .syncing = s.connection else { break }
            for (p, v) in s.syncBuffer {           // apply per-mode values now mode has landed
                s.settings.active.setValue(v, for: p)
                s.lastConfirmed[p] = v
            }
            s.syncBuffer = [:]
            s.connection = .connected
            s.lastError = nil
            effects.append(.cancelConnectTimeout)
            effects.append(.haptic(.success))
            effects.append(.setLastPeripheral(s.lastConnectedID))

        case .value(let param, let v):
            applyValue(&s, param, v)

        case .writeAck(let token):
            guard case .connected = s.connection else { s.inFlightValue[token] = nil; break }
            if let param = s.pending.first(where: { $0.value == token })?.key {
                if let val = s.inFlightValue[token] { s.lastConfirmed[param] = val }
                s.pending[param] = nil
            }
            s.inFlightValue[token] = nil

        case .writeFailed(let param, let token):
            guard case .connected = s.connection else { s.inFlightValue[token] = nil; break }
            if s.pending[param] == token {
                if let last = s.lastConfirmed[param] { s.settings.apply(last, for: param) }  // revert
                s.pending[param] = nil
                s.lastError = .writeFailed(param)
                effects.append(.haptic(.warning))
            }
            s.inFlightValue[token] = nil

        case .disconnected:
            s.pending = [:]
            s.inFlightValue = [:]
            switch s.connection {
            case .reconnecting:
                break   // phase-guard: don't stack ladders; connectFailed/timeout drives advancement
            case .connected:
                s.connection = .reconnecting(attempt: 1)
                s.lastError = .connectionLost
                effects.append(.cancelConnectTimeout)
                effects.append(.armReconnect(attempt: 1))
            case .connecting, .syncing:
                s.connection = .idle
                s.lastError = .connectFailed
                effects.append(.cancelConnectTimeout)
            default:
                break
            }
        }
    }

    private static func applyValue(_ s: inout AppState, _ param: Param, _ v: Int) {
        guard s.isConnectedPhase else { return }   // phase-guard: drop orphaned progress

        if param == .control {
            if let c = Control(rawValue: UInt8(v.clamped(to: Param.control.clampRange))) { s.control = c }
            return
        }
        if param == .mode {
            if let m = Mode(rawValue: UInt8(v.clamped(to: Param.mode.clampRange))) { s.settings.mode = m }
            return
        }

        if case .syncing = s.connection {
            if param.scope == .perMode {
                s.syncBuffer[param] = v             // hold until mode lands (flushed at syncComplete)
            } else {
                s.settings.apply(v, for: param)
                s.lastConfirmed[param] = v
            }
        } else {                                    // connected
            if s.pending[param] != nil { return }   // stale-read guard: a read can't clobber a fresh edit
            s.settings.apply(v, for: param)
            s.lastConfirmed[param] = v
        }
    }

    // MARK: Timer

    private static func reduceTimer(_ s: inout AppState, _ effects: inout [Effect], _ event: TimerEvent) {
        switch event {
        case .connectTimedOut:
            switch s.connection {
            case .connecting, .syncing:
                // Covers both a hung connect and a hung initial read (sync).
                s.connection = .idle
                s.lastError = .connectTimedOut
                effects.append(.send(.disconnect))
            case .reconnecting:
                effects.append(.send(.disconnect))
                failOrAdvanceLadder(&s, &effects, terminalError: .connectFailed)
            default:
                break
            }
        case .reconnectTick(let attempt):
            guard case .reconnecting(let cur) = s.connection, cur == attempt else { break }
            guard let id = s.lastConnectedID else {
                s.connection = .idle
                effects.append(.cancelReconnect)
                return
            }
            effects.append(.send(.reconnect(id)))
            effects.append(.armConnectTimeout)
        }
    }

    // MARK: Helpers

    private static func goUnavailable(_ s: inout AppState, _ effects: inout [Effect], _ bt: BTState, error: UserFacingError?) {
        s.connection = .bluetoothUnavailable(bt)
        if let error { s.lastError = error }
        s.discovered = []
        effects.append(.cancelConnectTimeout)
        effects.append(.cancelReconnect)
    }

    /// Shared connectFailed / reconnect-timeout outcome: advance the reconnect ladder
    /// or fall back to idle after the cap.
    private static func failOrAdvanceLadder(_ s: inout AppState, _ effects: inout [Effect], terminalError: UserFacingError) {
        switch s.connection {
        case .reconnecting(let attempt):
            if attempt < maxReconnectAttempts {
                let next = attempt + 1
                s.connection = .reconnecting(attempt: next)
                effects.append(.armReconnect(attempt: next))
            } else {
                s.connection = .idle
                s.lastError = terminalError
                effects.append(.cancelReconnect)
            }
        case .connecting, .syncing:
            s.connection = .idle
            s.lastError = terminalError
        default:
            break
        }
    }
}
