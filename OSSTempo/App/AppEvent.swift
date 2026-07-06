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
}

nonisolated enum AppEvent: Equatable {
    case ble(BLEEvent)
    case timer(TimerEvent)
}
