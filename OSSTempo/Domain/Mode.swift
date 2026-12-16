//
//  Mode.swift
//  OSSTempo
//
//  The two stroke profiles the firmware exposes. Raw value is the on-wire byte
//  for GATT char `000a` (0 = putt, 1 = full).
//

import Foundation

nonisolated enum Mode: UInt8, CaseIterable, Sendable, Codable {
    case putt = 0
    case full = 1

    /// A swing mode: the stroke is drawn from the swing length (docs/swing-model.md), not the reach.
    var isSwing: Bool { self != .putt }
}
