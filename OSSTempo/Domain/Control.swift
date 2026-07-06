//
//  Control.swift
//  OSSTempo
//
//  Transport state for GATT char `0006` (the only NOTIFY characteristic).
//  Raw value is the on-wire byte. `control` is runtime-only on the device
//  (never persisted) and always boots to `.loop`.
//

import Foundation

nonisolated enum Control: UInt8, CaseIterable, Sendable {
    case idle = 0      // Stop
    case loop = 1      // Run (continuous)
    case single = 2    // Once
    case preview = 3   // Set point (static dot map for aiming)
}
