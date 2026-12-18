//
//  Mode.swift
//  OSSTempo
//
//  The three strokes the firmware plays. The raw value is the on-wire byte of `001a shot`
//  (0 = putt, 1 = full swing, 2 = Wedge shot); `000a mode` carries `legacyValue`, where the Wedge
//  shot reads as the full swing it is drawn like.
//

import Foundation

nonisolated enum Mode: UInt8, CaseIterable, Sendable, Codable {
    case putt = 0
    case full = 1
    case wedge = 2

    /// A swing mode: the stroke is drawn from the swing length (docs/swing-model.md), not the reach.
    var isSwing: Bool { self != .putt }

    /// The value `000a mode` carries, firmware `legacyModeValue`: the Wedge shot reads as the full
    /// swing, so a client that predates it sees a swing it can draw.
    var legacyValue: UInt8 { self == .wedge ? Mode.full.rawValue : rawValue }
}
