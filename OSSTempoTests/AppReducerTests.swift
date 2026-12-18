//
//  AppReducerTests.swift
//  OSSTempoTests
//
//  Pure FSM tests — no tasks, clocks, or I/O. Drives the ConnectionState
//  transition table and write reconciliation directly through AppReducer.reduce.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct AppReducerTests {

    private let id = PeripheralID(raw: UUID())
    private func token(_ n: UInt64) -> WriteToken { WriteToken(raw: n) }

    private func base(_ connection: ConnectionState) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: id)
        s.connection = connection
        s.lastConnectedID = id
        return s
    }

    // MARK: Bluetooth availability

    @Test func poweredOffSetsUnavailableWithError() {
        let (s, _) = AppReducer.reduce(base(.idle), .ble(.central(.poweredOff)))
        #expect(s.connection == .bluetoothUnavailable(.poweredOff))
        #expect(s.lastError == .bluetoothOff)
    }

    @Test func unauthorizedAndUnsupportedMapToErrors() {
        #expect(AppReducer.reduce(base(.idle), .ble(.central(.unauthorized))).0.lastError == .bluetoothUnauthorized)
        #expect(AppReducer.reduce(base(.idle), .ble(.central(.unsupported))).0.lastError == .bluetoothUnsupported)
    }

    @Test func poweredOnFromUnavailableGoesIdleAndClearsError() {
        var start = base(.bluetoothUnavailable(.poweredOff))
        start.lastError = .bluetoothOff
        let (s, _) = AppReducer.reduce(start, .ble(.central(.poweredOn)))
        #expect(s.connection == .idle)
        #expect(s.lastError == nil)
    }

    @Test func poweredOffWhileConnectedGoesUnavailable() {
        let (s, _) = AppReducer.reduce(base(.connected), .ble(.central(.poweredOff)))
        #expect(s.connection == .bluetoothUnavailable(.poweredOff))
    }

    // MARK: Discovery / connect

    @Test func discoveredAppendsOnlyWhileScanning() {
        let device = DiscoveredDevice(id: id, name: "PuttTempo", rssi: -40)
        let (scanning, _) = AppReducer.reduce(base(.scanning), .ble(.discovered(device)))
        #expect(scanning.discovered == [device])
        let (idle, _) = AppReducer.reduce(base(.idle), .ble(.discovered(device)))
        #expect(idle.discovered.isEmpty)
    }

    @Test func connectingArmsTimeout() {
        let (s, effects) = AppReducer.reduce(base(.scanning), .ble(.connecting(id)))
        #expect(s.connection == .connecting(id))
        #expect(s.lastConnectedID == id)
        #expect(effects.contains(.armConnectTimeout))
    }

    @Test func servicesReadyStartsSync() {
        let (s, effects) = AppReducer.reduce(base(.connecting(id)), .ble(.servicesReady))
        #expect(s.connection == .syncing)
        #expect(effects.contains(.send(.readActiveState)))
        #expect(effects.contains(.send(.subscribeControl)))
        // Regression (review Finding A): EVERY (re)connect must re-arm + re-read …0012, else a stale
        // .synced survives a blind drop as a frozen false green, and a live set is never rediscovered.
        #expect(effects.contains(.send(.subscribeFollowerStatus)))
        #expect(effects.contains(.send(.readFollowerStatus)))
        // Connect-timeout stays armed through syncing (a hung read must not strand us).
        #expect(!effects.contains(.cancelConnectTimeout))
    }

    @Test func servicesReadyDuringReconnectStartsSync() {
        // Regression: a successful reconnect (which stays in .reconnecting across
        // .connecting) must advance to syncing, not be dropped.
        let (s, effects) = AppReducer.reduce(base(.reconnecting(attempt: 2)), .ble(.servicesReady))
        #expect(s.connection == .syncing)
        #expect(effects.contains(.send(.readActiveState)))
    }

    @Test func connectTimeoutWhileSyncingGoesIdle() {
        let (s, effects) = AppReducer.reduce(base(.syncing), .timer(.connectTimedOut))
        #expect(s.connection == .idle)
        #expect(s.lastError == .connectTimedOut)
        #expect(effects.contains(.send(.disconnect)))
    }

    @Test func servicesUnsupportedIsIncompatible() {
        let (s, effects) = AppReducer.reduce(base(.connecting(id)), .ble(.servicesUnsupported))
        #expect(s.connection == .idle)
        #expect(s.lastError == .incompatibleDevice)
        #expect(effects.contains(.send(.disconnect)))
    }

    // MARK: Sync ordering

    @Test func syncCompleteConnectsAndPersists() {
        let (s, effects) = AppReducer.reduce(base(.syncing), .ble(.syncComplete))
        #expect(s.connection == .connected)
        #expect(effects.contains(.haptic(.success)))
        #expect(effects.contains(.setLastPeripheral(id)))
    }

    @Test func syncCompleteIgnoredWhenNotSyncing() {
        let (s, _) = AppReducer.reduce(base(.idle), .ble(.syncComplete))
        #expect(s.connection == .idle)   // orphaned, dropped
    }

    @Test func fullBootOrderingBuffersPerModeUntilModeLands() {
        // mode arrives first (1=full), then a per-mode value; flushed at syncComplete to the full profile.
        var s = base(.syncing)
        (s, _) = AppReducer.reduce(s, .ble(.value(.mode, 1)))
        #expect(s.settings.mode == .full)
        (s, _) = AppReducer.reduce(s, .ble(.value(.reachLeds, 62)))
        #expect(s.syncBuffer[.reachLeds] == 62)
        #expect(s.settings.active.reachLeds != 62)     // not applied yet
        (s, _) = AppReducer.reduce(s, .ble(.syncComplete))
        #expect(s.settings.active.reachLeds == 62)     // flushed to full profile
    }

    @Test func globalValueAppliesDuringSync() {
        let (s, _) = AppReducer.reduce(base(.syncing), .ble(.value(.brightness, 120)))
        #expect(s.settings.global.brightness == 120)
        #expect(s.lastConfirmed[.brightness] == 120)
    }

    // MARK: Write reconciliation

    @Test func writeAckUpdatesLastConfirmedAndClearsPending() {
        var s = base(.connected)
        s.pending[.brightness] = token(1)
        s.inFlightValue[token(1)] = 120
        s.lastConfirmed[.brightness] = 40
        let (out, _) = AppReducer.reduce(s, .ble(.writeAck(token(1))))
        #expect(out.lastConfirmed[.brightness] == 120)
        #expect(out.pending[.brightness] == nil)
        #expect(out.inFlightValue[token(1)] == nil)
    }

    @Test func writeFailedRevertsAndClears() {
        var s = base(.connected)
        s.pending[.brightness] = token(1)
        s.inFlightValue[token(1)] = 200
        s.lastConfirmed[.brightness] = 40
        s.settings.global.brightness = 200            // optimistic value
        let (out, effects) = AppReducer.reduce(s, .ble(.writeFailed(.brightness, token: token(1))))
        #expect(out.settings.global.brightness == 40) // reverted
        #expect(out.pending[.brightness] == nil)
        #expect(out.inFlightValue[token(1)] == nil)
        #expect(out.lastError == .writeFailed(.brightness))
        #expect(effects.contains(.haptic(.warning)))
    }

    @Test func staleReadIgnoredWhilePending() {
        var s = base(.connected)
        s.pending[.brightness] = token(1)
        s.settings.global.brightness = 200
        let (out, _) = AppReducer.reduce(s, .ble(.value(.brightness, 40)))  // stale read-back
        #expect(out.settings.global.brightness == 200)  // not clobbered
    }

    @Test func echoGuardControlValueEmitsNoWrite() {
        let (s, effects) = AppReducer.reduce(base(.connected), .ble(.value(.control, 0)))
        #expect(s.control == .idle)
        #expect(!effects.contains { if case .send = $0 { return true } else { return false } })
    }

    @Test func orphanedProgressEventDroppedWhenIdle() {
        let (s, _) = AppReducer.reduce(base(.idle), .ble(.value(.brightness, 99)))
        #expect(s.settings.global.brightness == GlobalSettings.default.brightness)
    }

    // MARK: Reconnect ladder

    @Test func unexpectedDisconnectStartsLadder() {
        var s = base(.connected)
        s.pending[.reachLeds] = token(5)
        let (out, effects) = AppReducer.reduce(s, .ble(.disconnected(reason: nil)))
        #expect(out.connection == .reconnecting(attempt: 1))
        #expect(out.lastError == .connectionLost)
        #expect(out.pending.isEmpty)
        #expect(effects.contains(.armReconnect(attempt: 1)))
    }

    @Test func disconnectWhileReconnectingDoesNotStack() {
        let (s, effects) = AppReducer.reduce(base(.reconnecting(attempt: 2)), .ble(.disconnected(reason: nil)))
        #expect(s.connection == .reconnecting(attempt: 2))
        #expect(!effects.contains { if case .armReconnect = $0 { return true } else { return false } })
    }

    @Test func connectFailedAdvancesLadderThenIdleAtCap() {
        let (s2, e2) = AppReducer.reduce(base(.reconnecting(attempt: 1)), .ble(.connectFailed(id)))
        #expect(s2.connection == .reconnecting(attempt: 2))
        #expect(e2.contains(.armReconnect(attempt: 2)))

        let (s3, e3) = AppReducer.reduce(base(.reconnecting(attempt: 3)), .ble(.connectFailed(id)))
        #expect(s3.connection == .idle)
        #expect(s3.lastError == .connectFailed)
        #expect(e3.contains(.cancelReconnect))
    }

    @Test func reconnectTickIssuesReconnect() {
        let (s, effects) = AppReducer.reduce(base(.reconnecting(attempt: 1)), .timer(.reconnectTick(attempt: 1)))
        #expect(s.connection == .reconnecting(attempt: 1))
        #expect(effects.contains(.send(.reconnect(id))))
        #expect(effects.contains(.armConnectTimeout))
    }

    // MARK: Connect timeout (branches on phase)

    @Test func connectTimeoutWhileConnectingGoesIdle() {
        let (s, effects) = AppReducer.reduce(base(.connecting(id)), .timer(.connectTimedOut))
        #expect(s.connection == .idle)
        #expect(s.lastError == .connectTimedOut)
        #expect(effects.contains(.send(.disconnect)))
    }

    @Test func connectTimeoutWhileReconnectingAdvancesLadder() {
        let (s, effects) = AppReducer.reduce(base(.reconnecting(attempt: 2)), .timer(.connectTimedOut))
        #expect(s.connection == .reconnecting(attempt: 3))
        #expect(effects.contains(.send(.disconnect)))
        #expect(effects.contains(.armReconnect(attempt: 3)))
    }

    // MARK: Firmware identity (Device Information Service)

    @Test func firmwareFieldsMergeAndClearOnDisconnect() {
        var s = base(.connected)
        (s, _) = AppReducer.reduce(s, .ble(.firmware(version: "abc1234 Nov 16 2026 14:23:28", model: nil)))
        (s, _) = AppReducer.reduce(s, .ble(.firmware(version: nil, model: "generic-esp32")))
        #expect(s.firmwareVersion == "abc1234 Nov 16 2026 14:23:28")   // the second event did not wipe it
        #expect(s.firmwareModel == "generic-esp32")
        (s, _) = AppReducer.reduce(s, .ble(.disconnected(reason: nil)))
        #expect(s.firmwareVersion == nil)                              // a fact about a link we no longer have
        #expect(s.firmwareModel == nil)
    }

    // MARK: The stick's stroke model (kin<N> in the Firmware Revision)

    private func reduced(_ s: AppState, _ events: BLEEvent...) -> AppState {
        events.reduce(s) { AppReducer.reduce($0, .ble($1)).0 }
    }

    @Test func theStrokeModelIsUnknownUntilTheStickAnswers() {
        #expect(AppState.initial(hasPrimed: true, lastPeripheralID: nil).stickKin == nil)
        #expect(base(.connected).stickKin == nil)
        for mode in Mode.allCases { #expect(base(.connected).kinematics(in: mode) == .unknown) }
    }

    @Test func aCurrentRevisionIsCurrent() {
        let s = reduced(base(.connected), .firmware(version: "abc1234 kin\(StrokeKinematics.kinematicsVersion) Dec 14 2026 10:00:00", model: nil))
        #expect(s.stickKin == StrokeKinematics.kinematicsVersion)
        for mode in Mode.allCases {
            #expect(s.kinematics(in: mode) == .current)
            #expect(s.notice(in: mode) == nil)
        }
    }

    @Test func aRevisionWithoutTheTokenIsOlder() {
        let s = reduced(base(.connected), .firmware(version: "abc1234 Nov 16 2026 14:23:28", model: nil))
        #expect(s.stickKin == 1)
        #expect(s.kinematics(in: .putt) == .older && s.kinematics(in: .full) == .older)
        #expect(s.notice(in: .putt) == "This stick plays the older putt stroke. Reflash it to match the preview.")
        #expect(s.notice(in: .full) == "This stick plays the older full swing. Reflash it to match the preview.")
    }

    @Test func aLowerTokenIsOlder() {
        let s = reduced(base(.connected), .firmware(version: "abc1234 kin1 Dec 14 2026 10:00:00", model: nil))
        #expect(s.stickKin == 1)
        #expect(s.kinematics(in: .putt) == .older)
    }

    @Test func noFirmwareRevisionIsOlder() {
        let s = reduced(base(.connecting(id)), .firmwareUnreported)
        #expect(s.stickKin == 1)
        #expect(s.kinematics(in: .putt) == .older)
        #expect(s.firmwareVersion == nil)                              // nothing to show in Diagnostics either
    }

    @Test func aHigherTokenAsksForTheAppToBeUpdated() {
        let s = reduced(base(.connected), .firmware(version: "abc1234 kin\(StrokeKinematics.kinematicsVersion + 1) Jan  2 2027 09:00:00", model: nil))
        for mode in Mode.allCases {
            #expect(s.kinematics(in: mode) == .newer)
            #expect(s.notice(in: mode) == "Update the app to match this stick.")
        }
    }

    @Test func aModelNumberAloneLeavesTheStrokeModelUnknown() {
        let s = reduced(base(.connected), .firmware(version: nil, model: "generic-esp32"))
        #expect(s.stickKin == nil)
        #expect(s.kinematics(in: .putt) == .unknown)
        // ...and does not undo a revision already read.
        let both = reduced(base(.connected), .firmware(version: "abc1234 kin1 x", model: nil),
                           .firmware(version: nil, model: "generic-esp32"))
        #expect(both.stickKin == 1)
    }

    @Test func theStrokeModelIsClearedOnDisconnect() {
        for answer in [BLEEvent.firmwareUnreported, .firmware(version: "abc1234 kin\(StrokeKinematics.kinematicsVersion) x", model: nil),
                       .firmware(version: "abc1234 kin99 x", model: nil)] {
            let s = reduced(base(.connected), answer, .disconnected(reason: nil))
            #expect(s.stickKin == nil, "\(answer)")
            for mode in Mode.allCases { #expect(s.notice(in: mode) == nil) }
        }
    }
}
