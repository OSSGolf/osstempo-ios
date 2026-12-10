//
//  Control.swift
//  OSSTempo
//
//  Transport state for GATT char `0006` (the only NOTIFY characteristic).
//  Raw value is the on-wire byte. `control` is runtime-only on the device
//  (never persisted) and always boots to `.loop`.
//
//  `.off` is the stick's low-power state: strip dark, BLE still up. Writing any
//  other value turns it back on. Firmware older than the auto-off timer (`0017`)
//  has no off state and reads a 4 as Set point, so the app only offers it when
//  that characteristic is present.
//

import Foundation

nonisolated enum Control: UInt8, CaseIterable, Sendable {
    case idle = 0      // Stop
    case loop = 1      // Run (continuous)
    case single = 2    // Once
    case preview = 3   // Set point (static dot map for aiming)
    case off = 4       // Stick off (strip dark, still connectable)

    /// What turning the stick on returns it to: whatever it was doing before it went off, or
    /// running when that is not known. A single stroke is not replayed: it would have finished
    /// and settled on Stop.
    static func afterPowerOn(from prior: Control?) -> Control {
        switch prior {
        case .none, .off: return .loop
        case .single:     return .idle
        case .some(let c): return c
        }
    }
}
