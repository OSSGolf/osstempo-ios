//
//  AppEvent.swift
//  OSSTempo
//
//  The single event type entering the reducer: BLE transport events and timer
//  ticks, so connect-timeout / reconnect-backoff are part of the pure FSM.
//

import Foundation

nonisolated enum TimerEvent: Equatable {
    case connectTimedOut
    case reconnectTick(attempt: Int)
    case joinDeadline(candidate: PeripheralID)   // T_JOIN+margin: forming -> failed if F hasn't risen (UX §5.2)
    case disbandTimeout                          // short bound: re-send disband / reconcile (UX §5.5)
    case autoOffExpired                          // the local mirror of the stick's auto-off countdown ran out
}

nonisolated enum AppEvent: Equatable {
    case ble(BLEEvent)
    case timer(TimerEvent)
}
