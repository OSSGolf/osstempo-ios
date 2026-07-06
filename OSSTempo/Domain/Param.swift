//
//  Param.swift
//  OSSTempo
//
//  The GATT parameter registry — the single source of truth mapping each tunable
//  to its characteristic UUID, byte width, scope, clamp range, and NOTIFY flag.
//  Mirrored from the firmware (`tempo_trainer.ino`), verified 16/16.
//

import Foundation

nonisolated enum Param: CaseIterable, Sendable {
    case backswingMs, downswingMs, reachLeds, brightness, control,
         getReadyMs, holdMs, restMs, mode, topHoldMs, release, followMs, railsLit,
         aim2Enabled, aim2Led, aim2When

    enum Width: Sendable { case u8, u16 }

    /// Ownership, not persistence. Only `.runtime` (control) is non-persisted on
    /// the device; `.perMode` and `.global` are both persisted to NVS.
    enum Scope: Sendable { case perMode, global, runtime }

    /// Per-mode characteristics that `refreshModeChars()` rewrites on a mode switch.
    static let perModeParams: [Param] = [.backswingMs, .downswingMs, .reachLeds, .topHoldMs, .release, .followMs,
                                         .aim2Enabled, .aim2Led, .aim2When]

    /// UUID tail digits (`6e40<tail>-…`).
    var tail: String {
        switch self {
        case .backswingMs: return "0002"
        case .downswingMs: return "0003"
        case .reachLeds:   return "0004"
        case .brightness:  return "0005"
        case .control:     return "0006"
        case .getReadyMs:  return "0007"
        case .holdMs:      return "0008"
        case .restMs:      return "0009"
        case .mode:        return "000a"
        case .topHoldMs:   return "000b"
        case .release:     return "000c"
        case .followMs:    return "000d"
        case .railsLit:    return "000e"
        case .aim2Enabled: return "000f"
        case .aim2Led:     return "0010"
        case .aim2When:    return "0011"
        }
    }

    /// Full 128-bit characteristic UUID string.
    var uuid: String { "6e40\(tail)-b5a3-f393-e0a9-e50e24dcca9e" }

    var width: Width {
        switch self {
        case .reachLeds, .brightness, .control, .mode, .release, .railsLit,
             .aim2Enabled, .aim2Led, .aim2When: return .u8
        case .backswingMs, .downswingMs, .getReadyMs, .holdMs, .restMs, .topHoldMs, .followMs: return .u16
        }
    }

    var scope: Scope {
        switch self {
        case .backswingMs, .downswingMs, .reachLeds, .topHoldMs, .release, .followMs,
             .aim2Enabled, .aim2Led, .aim2When: return .perMode
        case .brightness, .getReadyMs, .holdMs, .restMs, .mode, .railsLit: return .global
        case .control: return .runtime
        }
    }

    /// UI increment for steppers / numeric entry. Time params step in 10 ms; the get-ready
    /// countdown steps in whole seconds; counts/levels/toggles step by 1.
    var step: Int {
        switch self {
        case .getReadyMs: return 1000
        case .backswingMs, .downswingMs, .holdMs, .restMs, .topHoldMs, .followMs: return 10
        case .reachLeds, .brightness, .release, .mode, .control, .railsLit,
             .aim2Enabled, .aim2Led, .aim2When: return 1
        }
    }

    /// Client-side clamp, the firmware `constrain()` backstop mirrored exactly.
    var clampRange: ClosedRange<Int> {
        switch self {
        case .backswingMs, .downswingMs: return 100...5000
        case .reachLeds:   return 1...71            // 1...HALF
        case .brightness:  return 0...255
        case .control:     return 0...3
        case .getReadyMs:  return 0...10000
        case .holdMs:      return 0...10000
        case .restMs:      return 0...20000
        case .mode:        return 0...1
        case .topHoldMs:   return 0...2000
        case .release:     return 0...100
        case .followMs:    return 0...10000
        case .railsLit:    return 0...1
        case .aim2Enabled: return 0...1
        case .aim2Led:     return 1...142         // absolute LED index, 1...NUM_LEDS-2
        case .aim2When:    return 0...3           // 0 address / 1 top / 2 downswing / 3 impact
        }
    }

    /// Only `control` (0006) carries the NOTIFY property / CCCD.
    var notifies: Bool { self == .control }
}
