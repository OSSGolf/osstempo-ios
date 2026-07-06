//
//  UserFacingError.swift
//  OSSTempo
//
//  User-facing error states, mapped from BLE events/state in the reducer.
//  Presentation (banner vs toast vs full-screen) is decided per-case in the UI.
//

import Foundation

nonisolated enum UserFacingError: Equatable {
    case bluetoothOff
    case bluetoothUnauthorized
    case bluetoothUnsupported
    case deviceNotFound
    case connectTimedOut
    case connectFailed
    case incompatibleDevice
    case connectionLost
    case writeFailed(Param)

    var message: String {
        switch self {
        case .bluetoothOff:         return "Bluetooth is off. Turn it on in Settings to connect your trainer."
        case .bluetoothUnauthorized: return "OSSTempo needs Bluetooth access. Enable it in Settings › OSSTempo."
        case .bluetoothUnsupported: return "This device doesn't support Bluetooth LE."
        case .deviceNotFound:       return "Couldn't find your trainer. Make sure it's powered on and nearby."
        case .connectTimedOut:      return "Connection timed out. Tap to try again."
        case .connectFailed:        return "Couldn't connect. Tap to try again."
        case .incompatibleDevice:   return "That device isn't a compatible tempo trainer."
        case .connectionLost:       return "Lost connection. Reconnecting…"
        case .writeFailed:          return "Couldn't update that setting. Reverted."
        }
    }
}
