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
    // Sync axis (SetState.swift):
    case armJoinDeadline(candidate: PeripheralID), cancelJoinDeadline   // add-a-stick T_JOIN+margin
    case armDisbandTimeout, cancelDisbandTimeout                        // stop-syncing short bound
    // Auto-off timer (…0017). The countdown runs on the stick; these keep the on-screen mirror of it.
    case armAutoOff(minutes: Int)           // start the mirror from a duration just written
    case syncAutoOff(minutes: Int)          // align the mirror with the minutes left the stick reported
    case cancelAutoOff
}
