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
            if case .scanForAdd = s.set.phase {
                // Add-a-stick scan runs while still connected to the leader — route candidates to the
                // set's own list and exclude the stick we're already on (can't add yourself).
                if device.id != s.lastConnectedID, !s.set.candidateScan.contains(where: { $0.id == device.id }) {
                    s.set.candidateScan.append(device)
                }
            } else if case .scanning = s.connection, !s.discovered.contains(where: { $0.id == device.id }) {
                s.discovered.append(device)
            }

        case .candidateConnected(let candidate):
            // Transient 2nd link is up → send joinSession to the candidate (it then drops BLE).
            if case .forming(let c) = s.set.phase, c == candidate, let key = s.set.pendingKey {
                effects.append(.send(.joinSession(candidate, key)))
            }

        case .candidateFailed(let candidate):
            if case .forming(let c) = s.set.phase, c == candidate {
                effects.append(.cancelJoinDeadline)
                abandonForming(&s, &effects)
            }

        case .connecting(let id):
            s.lastConnectedID = id
            // Capability is per-device: start each connection assuming everything is supported and
            // let service discovery say otherwise, or a stick with old firmware would leave the
            // orientation control disabled for the next, newer stick the user connects to.
            s.unsupportedParams = []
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
                // Re-arm + re-read the set-health channel on EVERY (re)connect so the set is
                // reconciled from truth: rediscovers a live set on relaunch (UX §9), and — critically —
                // corrects a stale .synced after a blind drop instead of showing a frozen false green
                // (UX §7/§8). Safe no-ops on firmware without …0012.
                effects.append(.send(.subscribeFollowerStatus))
                effects.append(.send(.readFollowerStatus))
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
            applyValue(&s, &effects, param, v)

        case .paramsUnsupported(let params):
            s.unsupportedParams = params

        case .firmware(let version, let model):
            if let version {
                s.firmwareVersion = version
                s.stickKin = StickKinematics.stickVersion(revision: version)
            }
            if let model { s.firmwareModel = model }        // says nothing about the stroke model

        case .firmwareUnreported:
            s.stickKin = StickKinematics.stickVersion(revision: nil)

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
                if param == .autoOff {
                    // Minutes left keep moving, so the last confirmed figure is out of date by
                    // however long ago it was read. Drop the display and ask the stick instead.
                    clearAutoOff(&s, &effects)
                    effects.append(.send(.read(.autoOff)))
                } else if let last = s.lastConfirmed[param] {
                    applyConfirmed(&s, &effects, param, last)                              // revert
                }
                s.pending[param] = nil
                s.lastError = .writeFailed(param)
                effects.append(.haptic(.warning))
            }
            s.inFlightValue[token] = nil

        case .followerStatus(let count, let members):
            reduceFollowerStatus(&s, &effects, count: count, members: members)

        case .disconnected:
            s.pending = [:]
            s.inFlightValue = [:]
            s.aimReads = []
            s.modeWrittenOnLink = false
            s.unsupportedParams = []        // a fact about a link we no longer have
            s.firmwareVersion = nil; s.firmwareModel = nil   // likewise
            s.stickKin = nil
            loseSightOfPower(&s, &effects)
            // NOTE: `s.set` is deliberately NOT cleared on a link drop. A formed set outlives
            // the phone (plan §1.0-b); while the app↔leader link is down it is BLIND, and
            // `setDisplay` returns `.reconnectingControls` (asserting no set health) until a
            // reconnect + fresh …0012 read reconciles it. (UX §7 Rule B / §8.)
            s.set.statusFresh = false               // the health just read is now stale until the next …0012
            // A drop mid-add / mid-disband must not leave those timers armed to fire a false
            // .failed / disband-retry while blind (they'd act on a link we can no longer see).
            if case .forming = s.set.phase { effects.append(.cancelJoinDeadline) }
            if case .disbanding = s.set.phase { effects.append(.cancelDisbandTimeout) }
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

    /// Route a device-authoritative value into the slot that owns it. `flip` lives on `AppState`
    /// rather than in `TempoSettings` (see `AppState.flip`), so both the read-back path and the
    /// write-failure revert have to go through here rather than `settings.apply` alone.
    private static func applyConfirmed(_ s: inout AppState, _ effects: inout [Effect], _ param: Param, _ v: Int) {
        if param == .flip { s.flip = v.clamped(to: Param.flip.clampRange); return }
        if param == .autoOff {
            // A read of the minutes left. A running timer keeps the duration chosen for it; it is
            // only forgotten once the stick says nothing is armed.
            let minutes = v.clamped(to: Param.autoOff.clampRange)
            if minutes == 0 { clearAutoOff(&s, &effects); return }
            s.autoOffMinutes = minutes
            effects.append(.syncAutoOff(minutes: minutes))
            return
        }
        s.settings.apply(v, for: param)
    }

    /// The stick's run state as it reports it (a read on connect, or a NOTIFY). Going off ends the
    /// auto-off timer, and remembers what the stick was doing so turning it on can return there.
    /// It never produces a write: an off stick that the app connects to stays off.
    private static func applyControl(_ s: inout AppState, _ effects: inout [Effect], _ control: Control) {
        if control == .off {
            if case .syncing = s.connection {
                s.controlBeforeOff = nil            // already off when we connected: what came before is unknown
            } else if s.control != .off {
                s.controlBeforeOff = s.control
            }
            clearAutoOff(&s, &effects)
        }
        s.control = control
    }

    /// Stop mirroring the auto-off countdown. No effect is emitted when nothing was armed.
    private static func clearAutoOff(_ s: inout AppState, _ effects: inout [Effect]) {
        s.autoOffPick = nil
        guard s.autoOffMinutes > 0 else { return }
        s.autoOffMinutes = 0
        effects.append(.cancelAutoOff)
    }

    /// The link is gone, and with it any view of the stick's power state. The timer keeps counting
    /// on the stick and "off" may stop being true (a power cycle boots running), so neither is
    /// held on screen: the strip goes back to the hardware-free preview, and the next connect
    /// reads both back.
    private static func loseSightOfPower(_ s: inout AppState, _ effects: inout [Effect]) {
        clearAutoOff(&s, &effects)
        if s.control == .off { s.control = Control.afterPowerOn(from: s.controlBeforeOff) }
    }

    private static func applyValue(_ s: inout AppState, _ effects: inout [Effect], _ param: Param, _ v: Int) {
        guard s.isConnectedPhase else { return }   // phase-guard: drop orphaned progress

        if param == .control {
            if let c = Control(rawValue: UInt8(v.clamped(to: Param.control.clampRange))) { applyControl(&s, &effects, c) }
            return
        }
        // The mode comes in two views (docs/swing-model.md, the GATT table): `000a` the legacy one, where
        // the Wedge shot reads 1 like the full swing, then `001a` the exact one, read right after it and
        // before any per-mode value. `000a` decides alone on a stick without `001a`; on one with it,
        // a 1 is taken to agree with a Wedge shot already held, so a late `000a` never turns the Wedge
        // shot into a full swing, and `001a` settles it.
        if param == .mode {
            let legacy = UInt8(v.clamped(to: Param.mode.clampRange))
            let agrees = !s.unsupportedParams.contains(.shot) && s.settings.mode.legacyValue == legacy
            if !agrees, let m = Mode(rawValue: legacy) { s.settings.mode = m }
            return
        }
        if param == .shot {
            if let m = Mode(rawValue: UInt8(v.clamped(to: Param.shot.clampRange))) { s.settings.mode = m }
            return
        }

        // A stick before kinematics 2 is sent the pendulum for a tour finish (`ThroughStyle.written`): its
        // 0 agrees with the 2 held, which the configuration keeps for the reflashed stick.
        let held = s.settings.global.throughMode
        if param == .through, held != v, ThroughStyle.written(held, stickKin: s.stickKin) == v {
            if s.pending[param] == nil { s.lastConfirmed[param] = held }
            return
        }
        if case .syncing = s.connection {
            if param.scope == .perMode {
                s.syncBuffer[param] = v             // hold until mode lands (flushed at syncComplete)
            } else {
                applyConfirmed(&s, &effects, param, v)
                s.lastConfirmed[param] = v
            }
        } else {                                    // connected
            // The answer to an aiming-dot read sent in a mode the app has since left (`aimReads`).
            if param == .aim2Led, !s.aimReads.isEmpty, s.aimReads.removeFirst() != s.settings.mode { return }
            if s.pending[param] != nil { return }   // stale-read guard: a read can't clobber a fresh edit
            applyConfirmed(&s, &effects, param, v)
            s.lastConfirmed[param] = v
        }
    }

    // MARK: Sync axis — the leader's follower-status (…0012) is the ONLY set-health source.

    private static func reduceFollowerStatus(_ s: inout AppState, _ effects: inout [Effect],
                                             count: Int, members: [FollowerReport]) {
        s.set.followerCount = count
        s.set.members = members.map {
            SetMember(id: $0.id, health: $0.reLinking ? .reLinking : .synced, settled: $0.settled)
        }
        s.set.statusFresh = true                    // a …0012 landed on the live link → set health is now observable

        switch s.set.phase {
        case .forming(let candidate):
            // Join is confirmed by a follower-count RISE above the baseline at add-start — never the
            // absolute value (adding a 3rd stick starts at F=1, so `>= 1` would false-confirm instantly),
            // and never the candidate's BLE drop (identical on success and failure). UX §5.2 / plan §12.
            _ = candidate
            if count > s.set.formingBase {
                s.set.phase = .synced
                s.set.pendingKey = nil
                effects.append(.cancelJoinDeadline)
                effects.append(.haptic(.success))   // "Linked" beat; the locked proof waits on `settled` (Phase C)
            }

        case .synced:
            // F -> 0 dissolves the set (last follower orphaned / leader reboot / all left). UX §8.
            // F > 0 (even if shrunk, or some re-linking) stays synced — the re-link/shrink nuance is
            // a DISPLAY decision (AppState.setDisplay), never a phase change here.
            if count == 0 { s.set = .initial; postNotice(&s, .ended) }   // surface it — the set silently vanishing was the gap (UX §8)

        case .disbanding:
            // "Sync ended" only on an OBSERVED F -> 0 — never at F > 0 (UX §5.5). A non-zero count
            // here means the leader hasn't torn down yet; the disbandTimeout drives the re-send.
            if count == 0 {
                s.set = .initial
                effects.append(.cancelDisbandTimeout)
                effects.append(.haptic(.success))   // disband-complete confirmation (UX §10)
                postNotice(&s, .ended)
            }

        case .solo:
            // Relaunch / foreground rediscovering a live set: reconnect + …0012 read reports F>=1. UX §9.
            if count >= 1 { s.set.phase = .synced }

        case .scanForAdd, .failed:
            break   // mid-add UI states; a stray status doesn't move them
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

        case .autoOffExpired:
            // The stick turns itself off at this moment and says so on `control`. Showing it now
            // means the screen does not wait on a notify that is late or lost; the notify, when it
            // lands, finds the state already off and changes nothing.
            guard case .connected = s.connection, s.autoOffMinutes > 0 else { break }
            applyControl(&s, &effects, .off)

        case .joinDeadline(let candidate):
            // T_JOIN+margin elapsed with no follower-count rise → the join failed. The candidate has
            // self-reverted (plan §6) and is re-selectable.
            if case .forming(let c) = s.set.phase, c == candidate {
                abandonForming(&s, &effects)
            }

        case .disbandTimeout:
            guard case .disbanding = s.set.phase, s.set.followerCount > 0 else { break }
            if !s.set.disbandRetried {
                s.set.disbandRetried = true
                effects.append(.send(.disband))       // the write may have been lost — re-send once
                effects.append(.armDisbandTimeout)
            } else {
                // Two attempts, leader still hasn't torn down → the disband write is failing and the
                // set is still LIVE. Report still-synced — never a false "ended", never a hang (UX §5.5).
                s.set.phase = .synced
                s.set.disbandRetried = false
                effects.append(.haptic(.warning))
                postNotice(&s, .failed)               // and SAY it — "still linked, tap Stop syncing again"
            }
        }
    }

    // MARK: Helpers

    /// A forming add was abandoned (candidate failed / join deadline elapsed). If this was the FIRST
    /// follower (base 0), leader A is a lone zombie → fail + disband it. If we were adding to an
    /// ALREADY-LIVE set (base>0), the set is still alive — just drop the candidate and stay synced;
    /// disbanding here would dissolve the whole set the user still has (BLOCKER 2).
    private static func abandonForming(_ s: inout AppState, _ effects: inout [Effect]) {
        s.set.pendingKey = nil
        if s.set.formingBase > 0 {
            s.set.phase = .synced                 // the existing set survives the failed add
        } else {
            s.set.phase = .failed
            effects.append(.send(.disband))       // no zombie leader (UX §5.2 / plan §5.3-5)
        }
    }

    /// Post a transient user-facing set notice (bumps a monotonic token so an identical repeat re-fires).
    private static func postNotice(_ s: inout AppState, _ kind: SetNotice.Kind) {
        s.noticeSeq += 1
        s.setNotice = SetNotice(id: s.noticeSeq, kind: kind)
    }

    private static func goUnavailable(_ s: inout AppState, _ effects: inout [Effect], _ bt: BTState, error: UserFacingError?) {
        s.connection = .bluetoothUnavailable(bt)
        if let error { s.lastError = error }
        s.discovered = []
        loseSightOfPower(&s, &effects)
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
