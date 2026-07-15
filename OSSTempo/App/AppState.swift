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

nonisolated struct AppState: Equatable {
    var connection: ConnectionState
    var settings: TempoSettings
    var control: Control
    var discovered: [DiscoveredDevice]
    var previewActive: Bool
    var reachDragActive: Bool
    var lastError: UserFacingError?

    // Write reconciliation bookkeeping (all MainActor-touched).
    var pending: [Param: WriteToken]        // params with an unacked local write (newest)
    var inFlightValue: [WriteToken: Int]    // value carried per token (writeAck → lastConfirmed)
    var lastConfirmed: [Param: Int]
    var syncBuffer: [Param: Int]            // per-mode values received before `mode` during sync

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
