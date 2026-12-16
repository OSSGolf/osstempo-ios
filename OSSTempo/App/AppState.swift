//
//  AppState.swift
//  OSSTempo
//
//  The single source of UI truth. Mutated by the pure AppReducer (for BLE/timer
//  events) and by TempoController intents (optimistic edits, scan/priming edges).
//

import Foundation

nonisolated enum ConnectionState: Equatable {
    case bluetoothUnavailable(BTState)
    case needsPriming                   // first run, before any scan (derived from hasPrimed)
    case idle, scanning
    case connecting(PeripheralID), syncing, connected
    case reconnecting(attempt: Int)     // 1...3
}

/// The connected stick's stroke model against the one this app previews in one mode, from the
/// `kin<N>` word in its Firmware Revision.
nonisolated enum StickKinematics: Equatable, Sendable {
    case unknown        // not answered yet, or no stick
    case older          // plays an older stroke than the preview in this mode: reflash it
    case current
    case newer          // plays a stroke this app does not know: update the app

    /// A stick on kinematics `stick` (nil: it has not answered) seen from `mode`. It is older there
    /// when it predates the mode's current stroke (`StrokeKinematics.puttKinematicsSince` /
    /// `fullKinematicsSince`), or the app's own version if that is earlier: a kinematics 2 stick
    /// plays the putt this app previews, and its full swing too while the app is on 2. It is newer
    /// in every mode once it is past the app.
    init(stick: Int?, mode: Mode, app: Int = StrokeKinematics.kinematicsVersion) {
        guard let stick else { self = .unknown; return }
        let since: Int
        switch mode {
        case .putt:  since = StrokeKinematics.puttKinematicsSince
        case .full:  since = StrokeKinematics.fullKinematicsSince
        case .wedge: since = StrokeKinematics.wedgeKinematicsSince
        }
        self = stick > app ? .newer : stick < min(since, app) ? .older : .current
    }

    /// The kinematics version a Firmware Revision names. A string without a `kin<N>` word, or none
    /// at all (no Device Information Service, or no Firmware Revision), is version 1.
    static func stickVersion(revision: String?) -> Int {
        revision.flatMap(version(inRevision:)) ?? 1
    }

    /// N from the first whitespace-delimited word `kin<N>` (N ASCII digits) in `revision`, or nil.
    /// The same as the web page's `/(?:^|\s)kin(\d+)(?=\s|$)/` with `parseInt`: "kin02" is 2, and a
    /// number too large for Int reads as `Int.max`, newer than any app.
    static func version(inRevision revision: String) -> Int? {
        for word in revision.split(whereSeparator: \.isWhitespace) where word.hasPrefix("kin") {
            let digits = word.dropFirst(3)
            guard !digits.isEmpty, digits.unicodeScalars.allSatisfy(Self.asciiDigits.contains) else { continue }
            return Int(digits) ?? Int.max
        }
        return nil
    }

    private static let asciiDigits: ClosedRange<Unicode.Scalar> = "0"..."9"

    /// The inline notice for a stick whose stroke differs from the preview in `mode`, else nil.
    func notice(in mode: Mode) -> String? {
        switch self {
        case .older where mode == .putt:  return "This stick plays the older putt stroke. Reflash it to match the preview."
        case .older where mode == .wedge: return AppState.wedgeUnsupportedReason
        case .older:                      return "This stick plays the older full swing. Reflash it to match the preview."
        case .newer:                     return "Update the app to match this stick."
        case .unknown, .current:         return nil
        }
    }

    /// Whether the app's derived times (the follow-through) are the stick's. Not for a stick on
    /// another stroke model, whose times this app cannot compute.
    var timesMatchPreview: Bool { self == .unknown || self == .current }
}

nonisolated struct AppState: Equatable {
    var connection: ConnectionState
    var settings: TempoSettings
    var control: Control

    /// Physical strip orientation (0 normal / 1 mirrored end-for-end), as last read from or written
    /// to the connected stick. Device-owned, exactly like `control` — and deliberately NOT part of
    /// `TempoSettings`/`GlobalSettings`, because that is what a saved `Configuration` snapshots:
    /// orientation describes how a stick is lying on the ground, not how a stroke is shaped, so
    /// loading a practice setup must never rotate the strip. Keeping it out of the type means that
    /// invariant is structural rather than a comment someone has to remember.
    ///
    /// It is a cache of the CONNECTED device. A user with two sticks sees whichever they last
    /// talked to; the connect read-back is authoritative.
    var flip: Int = 0

    /// What the stick was doing when it was turned off, so turning it on returns there. Nil when
    /// that is not known: the stick was already off when the app connected.
    var controlBeforeOff: Control?

    /// Minutes on the stick's auto-off timer (…0017) as last written or read; 0 = not armed. The
    /// countdown itself runs on the stick, so this is only where the on-screen mirror of it starts
    /// from (`TempoController.autoOffDeadline`). Runtime state like `control`: never part of a
    /// saved `Configuration`, and cleared when the link drops because it can no longer be observed.
    var autoOffMinutes: Int = 0

    /// The duration chosen in the app for the running timer, so that choice can be shown as
    /// selected and tapped again to cancel. Nil when the timer was found already running on connect.
    var autoOffPick: Int?

    /// Optional characteristics the connected device does not implement (`Param.optionalParams`).
    /// Drives disabling the affected control rather than pretending a write happened.
    var unsupportedParams: Set<Param> = []

    /// What the connected stick reports it is running (Device Information Service). Nil until it
    /// answers, and nil for good on firmware that predates the service. Cleared on disconnect.
    var firmwareVersion: String?
    var firmwareModel: String?

    /// The connected stick's kinematics version, once its stroke model is resolved: its Firmware
    /// Revision has been read (`.firmware`), or the transport has established there is none to read
    /// (`.firmwareUnreported`: no Device Information Service, no revision in it, or a read that failed
    /// or came back empty, all of which is firmware on kinematics 1). Nil means NOT RESOLVED YET, never
    /// "kinematics 1": the read is independent of the sync and can land either side of it, so nothing
    /// that depends on the stick's model may decide while it is nil. Cleared on disconnect.
    var stickKin: Int?

    /// The connected stick's stroke model against the preview's in `mode`.
    func kinematics(in mode: Mode) -> StickKinematics { StickKinematics(stick: stickKin, mode: mode) }

    /// The inline notice for a stick whose stroke in `mode` differs from the preview, else nil. A stick
    /// on kinematics 3 or later without the swing length is seen through the phone's old copy of its
    /// characteristic list (it has one since kinematics 3), which says so in every mode.
    func notice(in mode: Mode) -> String? {
        let k = kinematics(in: mode)
        if k == .newer { return k.notice(in: mode) }
        if seesStaleCharacteristicList { return Self.staleCacheNotice }
        return k.notice(in: mode)
    }

    static let staleCacheNotice = "This phone has an old copy of the stick's settings list. Turn Bluetooth off and on, then reconnect."
    static let swingUnsupportedReason = "This stick's firmware predates the swing-length setting. Reflash it to change the swing length."
    static let wedgeUnsupportedReason = "This stick's firmware predates the Wedge shot. Reflash it to use it."

    /// Whether the Wedge shot can be played: always with no stick (a Wedge configuration edits the
    /// preview and is saved), and on a stick only if it has …001a.
    var wedgeAvailable: Bool { !unsupportedParams.contains(.shot) }

    /// Why the connected stick cannot take the Wedge shot, or nil when it can: the phone's old copy
    /// of the characteristic list on a stick new enough to have it, else old firmware.
    var wedgeReason: String? {
        guard !wedgeAvailable else { return nil }
        if let stickKin, stickKin >= StrokeKinematics.wedgeKinematicsSince { return Self.staleCacheNotice }
        return Self.wedgeUnsupportedReason
    }

    /// A stick new enough to have the swing length that the phone has not seen it on.
    var seesStaleCharacteristicList: Bool {
        guard let stickKin else { return false }
        return stickKin >= StrokeKinematics.fullKinematicsSince && unsupportedParams.contains(.swingDeg)
    }

    /// Whether the swing length can be set: always with no stick (an edit changes the preview and the
    /// saved configuration), and on a stick only if it has …0019.
    var swingSettable: Bool { !unsupportedParams.contains(.swingDeg) }

    /// Whether an edit of `param` may change anything, here or on the stick. The swing length is held
    /// back on a stick without it, which plays one length, and the app keeps the one it holds. Every
    /// per-mode value is held while `holdsPerModeEdits`.
    func editable(_ param: Param) -> Bool {
        !(param.scope == .perMode && holdsPerModeEdits) && (param != .swingDeg || swingSettable)
    }

    /// Whether the app has written the mode (`000a` or `001a`) on this link.
    var modeWrittenOnLink = false

    /// Per-mode values are neither edited nor sent: through a stale characteristic list the stick may
    /// serve another shot's profile (a Wedge shot reads as the full swing), until the app writes the
    /// mode on this link. The stale-list notice says what to do.
    var holdsPerModeEdits: Bool { seesStaleCharacteristicList && !modeWrittenOnLink }

    /// Why the swing length cannot be set on the connected stick, or nil when it can.
    var swingReason: String? {
        guard !swingSettable else { return nil }
        return seesStaleCharacteristicList ? Self.staleCacheNotice : Self.swingUnsupportedReason
    }

    /// Whether the follow-through time the app computes is the one the stick plays in `mode`: not on a
    /// stick on another stroke model, nor in a swing mode on one without the swing length (its swing
    /// is not the one the app holds).
    func followTimeKnown(in mode: Mode) -> Bool {
        kinematics(in: mode).timesMatchPreview && !(mode.isSwing && !swingSettable)
    }

    var discovered: [DiscoveredDevice]
    var previewActive: Bool
    var reachDragActive: Bool
    var lastError: UserFacingError?

    // Write reconciliation bookkeeping (all MainActor-touched).
    var pending: [Param: WriteToken]        // params with an unacked local write (newest)
    var inFlightValue: [WriteToken: Int]    // value carried per token (writeAck → lastConfirmed)
    var lastConfirmed: [Param: Int]
    var syncBuffer: [Param: Int]            // per-mode values received before `mode` during sync
    /// The aiming-dot reads sent after a swing-length or dot write in a swing mode, oldest first, each
    /// with the mode it was sent in: an answer that lands after the mode changed is that mode's, not
    /// this one's (the reducer drops it).
    var aimReads: [Mode] = []

    var lastConnectedID: PeripheralID?      // for the reconnect ladder / persistence

    var set: SetState = .initial            // the parallel multi-stick "sync" axis (SetState.swift)
    var setNotice: SetNotice?               // transient toast for an async set outcome (ended / disband failed)
    var noticeSeq: Int = 0                  // monotonic token source so repeat notices re-fire (reducer is pure)

    static func initial(hasPrimed: Bool, lastPeripheralID: PeripheralID?) -> AppState {
        AppState(
            connection: hasPrimed ? .bluetoothUnavailable(.unknown) : .needsPriming,
            settings: .default,
            control: .loop,
            discovered: [],
            previewActive: false,
            reachDragActive: false,
            lastError: nil,
            pending: [:],
            inFlightValue: [:],
            lastConfirmed: [:],
            syncBuffer: [:],
            lastConnectedID: lastPeripheralID
        )
    }

    /// `settings` as the connected stick plays them, for everything that describes the stroke (the
    /// strips, the glyphs, the derived follow-through time, the aiming dot's free LEDs, the strip
    /// handle, the pro-tempo match). Firmware without …0016 always holds impact speed after the ball,
    /// whatever the app holds, so it is previewed as constant speed; firmware before kinematics 2 plays
    /// a tour finish held as the pendulum it is sent (`ThroughStyle.written`); firmware without …0019 plays
    /// one swing length, the full-swing default, whatever a configuration holds. Edits still read and
    /// write `settings`, so a configuration keeps its own values for a stick that has them.
    var playedSettings: TempoSettings {
        var s = settings
        if unsupportedParams.contains(.through) { s.global.throughMode = StrokeKinematics.throughConstant }
        else { s.global.throughMode = ThroughStyle.written(s.global.throughMode, stickKin: stickKin) }
        if !swingSettable {
            for mode in Mode.allCases where mode.isSwing {
                s.profiles[Int(mode.rawValue)].swingDeg = Profile.fullDefault.swingDeg
            }
        }
        return s
    }

    /// Whether the connected stick can be turned off and on from the app. The off state arrived in
    /// the same firmware as the auto-off timer; older firmware reads `Control.off` as Set point, so
    /// the timer characteristic being present is what says an off state exists.
    var canPower: Bool {
        if case .connected = connection { return !unsupportedParams.contains(.autoOff) }
        return false
    }

    var isConnectedPhase: Bool {
        switch connection {
        case .connecting, .syncing, .connected: return true
        default: return false
        }
    }

    /// The single glanceable sync status the chip/roster render. This is where the
    /// honesty invariants (TEMPO_SYNC_UX.md §7) are decided — derived purely from
    /// (connection, set), so it is exhaustively unit-testable and can never assert
    /// more than the app observes.
    var setDisplay: SetDisplay {
        // Blind guard (UX §7 Rule B): every set state is observable ONLY over the live BLE link to the
        // leader (…0012). If that link isn't up we assert NOTHING about the set — for the transient
        // add/disband phases too, not just .synced (else a mid-add drop shows "Linking…" while blind).
        let blind: Bool = { if case .connected = connection { return false }; return true }()
        switch set.phase {
        case .solo:       return .none
        case .scanForAdd: return blind ? .reconnectingControls : .scanningForAdd
        case .forming:    return blind ? .reconnectingControls : .forming
        case .failed:     return blind ? .reconnectingControls : .failed
        case .disbanding: return blind ? .reconnectingControls : .disbanding
        case .synced:
            if blind { return .reconnectingControls }
            // Just reconnected but haven't re-read …0012 yet: the count/members are stale from before the
            // drop. Assert no health until a fresh report lands, so the chip can't flash a stale green/count.
            if !set.statusFresh { return .reconnectingControls }
            let f = set.followerCount
            let n = f + 1
            let stale = set.reLinkingCount
            if stale == 0 { return .synced(n: n) }
            if n == 2 { return .syncedRosterAmber(n: 2) }        // one re-link at N==2: chip GREEN, roster amber
            return .reLinking(healthy: max(0, n - stale), total: n) // N>=3: chip "k of N" (clamp: truncated …0012 can't go negative)
        }
    }

    /// How many sticks the visualizer should draw — derived from the SAME honesty-gated `setDisplay`
    /// channel as the chip, never the raw persisted `followerCount`. So the strip collapses to one row
    /// the instant the app goes blind (or during a transient add/disband) and only shows N when the set
    /// is observably synced — it can never over-claim membership the app isn't currently observing.
    var displayedStickCount: Int {
        switch setDisplay {
        case .synced(let n), .syncedRosterAmber(let n): return n
        case .reLinking(_, let total):                  return total
        case .none, .scanningForAdd, .forming, .failed, .disbanding, .reconnectingControls: return 1
        }
    }
}
