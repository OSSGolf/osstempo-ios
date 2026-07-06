//
//  Effect.swift
//  OSSTempo
//
//  Side effects the reducer requests; the controller's effect runner performs them.
//

import Foundation

nonisolated enum HapticKind: Equatable { case selection, success, warning }

nonisolated enum Effect: Equatable {
    case send(BLECommand)
    case armConnectTimeout, cancelConnectTimeout
    case armReconnect(attempt: Int), cancelReconnect
    case ensureCentral                      // build the lazy CBCentralManager (primed relaunch)
    case setLastPeripheral(PeripheralID?)   // UserDefaults write/clear
    case haptic(HapticKind)
}
