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
        switch set.phase {
        case .solo:       return .none
        case .scanForAdd: return .scanningForAdd
        case .forming:    return .forming
        case .failed:     return .failed
        case .disbanding: return .disbanding
        case .synced:
            // Blind guard (UX §7 Rule B): set health is readable ONLY over the live
            // BLE link to the leader (…0012). If that link isn't up we assert nothing
            // about the set — only the phone-link truth.
            guard case .connected = connection else { return .reconnectingControls }
            let f = set.followerCount
            let n = f + 1
            let stale = set.reLinkingCount
            if stale == 0 { return .synced(n: n) }
            if n == 2 { return .syncedRosterAmber(n: 2) }   // one re-link at N==2: chip GREEN, roster amber
            return .reLinking(healthy: n - stale, total: n) // N>=3: chip "k of N"
        }
    }
}
