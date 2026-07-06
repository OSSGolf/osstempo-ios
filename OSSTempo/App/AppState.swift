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
}
