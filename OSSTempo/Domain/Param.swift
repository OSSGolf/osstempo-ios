//
//  Param.swift
//  OSSTempo
//
//  The GATT parameter registry — the single source of truth mapping each tunable
//  to its characteristic UUID, byte width, scope, clamp range, and NOTIFY flag.
//  Mirrored from the firmware (`tempo_trainer.ino`): 23 tunables.
//

import Foundation

nonisolated enum Param: CaseIterable, Sendable {
    case backswingMs, downswingMs, reachLeds, brightness, control,
         getReadyMs, holdMs, restMs, mode, topHoldMs, release, followMs, railsLit,
         aim2Enabled, aim2Led, aim2When, flip, tail, through, autoOff, rollingStart, swingDeg, shot

    enum Width: Sendable { case u8, u16 }

    /// Ownership, not persistence. Only `.runtime` (control and the auto-off timer) is
    /// non-persisted on the device; `.perMode` and `.global` are both persisted to NVS.
    enum Scope: Sendable { case perMode, global, runtime }

    /// Characteristics a device may legitimately not have. Everything else is required: a stick
    /// missing one is not a tempo trainer. `flip` (0014), `tail` (0015) and `through` (0016) are
    /// newer than the rest of the table, so an un-reflashed stick must still connect and work — it
    /// just cannot be reoriented, or have its comet tail or through-swing style changed. `autoOff`
    /// (0017) is newer again, and doubles as the marker for firmware that has an off state at all
    /// (`Control.off`). `rollingStart` (0018) came next: without it the countdown is always the
    /// standing one. `swingDeg` (0019) and `shot` (001a) are the newest, from kinematics 3: without
    /// them the swing length cannot be set and the Wedge shot cannot be selected. Keeping the gate at
    /// "all required present" rather than "all present" is what stops one new tunable from turning
    /// every older stick into an "incompatible device".
    static let optionalParams: Set<Param> = [.flip, .tail, .through, .autoOff, .rollingStart, .swingDeg, .shot]
    static let requiredParams: [Param] = allCases.filter { !optionalParams.contains($0) }

    /// Per-mode characteristics that `refreshModeChars()` rewrites on a mode switch.
    static let perModeParams: [Param] = [.backswingMs, .downswingMs, .reachLeds, .topHoldMs, .release, .followMs,
                                         .swingDeg, .aim2Enabled, .aim2Led, .aim2When]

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
        case .tail:        return "0015"
        case .through:     return "0016"
        case .autoOff:     return "0017"
        case .rollingStart: return "0018"
        case .swingDeg:    return "0019"
        case .shot:        return "001a"
        }
    }

    /// Full 128-bit characteristic UUID string.
    var uuid: String { "6e40\(tail)-b5a3-f393-e0a9-e50e24dcca9e" }

    var width: Width {
        switch self {
        case .reachLeds, .brightness, .control, .mode, .release, .railsLit,
             .aim2Enabled, .aim2Led, .aim2When, .flip, .tail, .through, .rollingStart, .shot: return .u8
        case .backswingMs, .downswingMs, .getReadyMs, .holdMs, .restMs, .topHoldMs, .followMs, .autoOff,
             .swingDeg: return .u16
        }
    }

    var scope: Scope {
        switch self {
        case .backswingMs, .downswingMs, .reachLeds, .topHoldMs, .release, .followMs, .swingDeg,
             .aim2Enabled, .aim2Led, .aim2When: return .perMode
        case .brightness, .getReadyMs, .holdMs, .restMs, .mode, .railsLit, .flip, .tail, .through, .rollingStart,
             .shot: return .global
        case .control, .autoOff: return .runtime
        }
    }

    /// UI increment for steppers / numeric entry. Time params step in 10 ms; the get-ready
    /// countdown steps in whole seconds; counts/levels/toggles step by 1.
    var step: Int {
        switch self {
        case .getReadyMs: return 1000
        case .backswingMs, .downswingMs, .holdMs, .restMs, .topHoldMs, .followMs: return 10
        case .reachLeds, .brightness, .release, .mode, .control, .railsLit,
             .aim2Enabled, .aim2Led, .aim2When, .flip, .tail, .through, .autoOff, .rollingStart,
             .swingDeg, .shot: return 1
        }
    }

    /// Client-side clamp, the firmware `constrain()` backstop mirrored exactly.
    var clampRange: ClosedRange<Int> {
        switch self {
        case .backswingMs, .downswingMs: return 100...5000
        case .reachLeds:   return 1...71            // 1...HALF
        case .brightness:  return 0...255
        case .control:     return 0...4             // 4 = off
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
        case .tail:        return 0...20          // LEDs of fading trail behind the comet; 0 = none
        case .through:     return 0...2           // through-swing: 0 pendulum (mirrors the downswing) / 1 constant speed / 2 tour finish (putt only; the default)
        case .rollingStart: return 0...1          // countdown: 0 standing (comet appears on the ball) / 1 rolling start
        case .autoOff:     return 0...600         // minutes until the stick turns itself off; 0 = not armed
        case .swingDeg:    return 1...300         // swing length: the club's on-plane angle at the top, degrees (firmware clampSwing)
        case .shot:        return 0...2           // the mode as 001a carries it: 0 putt / 1 full swing / 2 wedge shot
        }
    }

    /// Whether the app sends this value to a stick in `mode`. The swing length moves nothing in a putt
    /// and the reach nothing in a swing mode: the stick stores either and ignores it, so neither is
    /// sent there. Every write path (an edit, a drag, a reset, an activation) goes through this.
    func isWritten(in mode: Mode) -> Bool {
        switch self {
        case .swingDeg:  return mode.isSwing
        case .reachLeds: return !mode.isSwing
        default:         return true
        }
    }

    /// Only `control` (0006) carries the NOTIFY property / CCCD.
    var notifies: Bool { self == .control }
}
