//
//  Param.swift
//  OSSTempo
//
//  The GATT parameter registry — the single source of truth mapping each tunable
//  to its characteristic UUID, byte width, scope, clamp range, and NOTIFY flag.
//  Mirrored from the firmware (`tempo_trainer.ino`), verified 17/17.
//

import Foundation

nonisolated enum Param: CaseIterable, Sendable {
    case backswingMs, downswingMs, reachLeds, brightness, control,
         getReadyMs, holdMs, restMs, mode, topHoldMs, release, followMs, railsLit,
         aim2Enabled, aim2Led, aim2When, flip

    enum Width: Sendable { case u8, u16 }

    /// Ownership, not persistence. Only `.runtime` (control) is non-persisted on
    /// the device; `.perMode` and `.global` are both persisted to NVS.
    enum Scope: Sendable { case perMode, global, runtime }

    /// Characteristics a device may legitimately not have. Everything else is required: a stick
    /// missing one is not a tempo trainer. `flip` (0014) is newer than the rest of the table, so an
    /// un-reflashed stick must still connect and work — it just cannot be reoriented. Keeping the
    /// gate at "all required present" rather than "all present" is what stops one new tunable from
    /// turning every older stick into an "incompatible device".
    static let optionalParams: Set<Param> = [.flip]
    static var requiredParams: [Param] { allCases.filter { !optionalParams.contains($0) } }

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
        case .flip:        return "0014"      // 0012/0013 are the sync command/status chars, not Params
        }
    }

    /// Full 128-bit characteristic UUID string.
    var uuid: String { "6e40\(tail)-b5a3-f393-e0a9-e50e24dcca9e" }

    var width: Width {
        switch self {
        case .reachLeds, .brightness, .control, .mode, .release, .railsLit,
             .aim2Enabled, .aim2Led, .aim2When, .flip: return .u8
        case .backswingMs, .downswingMs, .getReadyMs, .holdMs, .restMs, .topHoldMs, .followMs: return .u16
        }
    }

    var scope: Scope {
        switch self {
        case .backswingMs, .downswingMs, .reachLeds, .topHoldMs, .release, .followMs,
             .aim2Enabled, .aim2Led, .aim2When: return .perMode
        case .brightness, .getReadyMs, .holdMs, .restMs, .mode, .railsLit, .flip: return .global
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
             .aim2Enabled, .aim2Led, .aim2When, .flip: return 1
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
        case .flip:        return 0...1           // 0 normal / 1 strip mirrored end-for-end
        }
    }

    /// Only `control` (0006) carries the NOTIFY property / CCCD.
    var notifies: Bool { self == .control }
}
