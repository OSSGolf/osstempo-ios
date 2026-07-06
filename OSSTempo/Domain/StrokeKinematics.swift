//
//  StrokeKinematics.swift
//  OSSTempo
//
//  A pure port of the firmware stroke animation. `position(at:)` returns the
//  comet's NORMALIZED offset from center, where ±1 == HALF (71 LEDs from center).
//  To render to an LED index: `index = center + normalized * half`, which
//  reproduces the firmware `CENTER + off` exactly (center = 71.5, half = 71).
//
//  Time layout per cycle (both modes):
//    [0, getReady)          get-ready countdown — comet rests at center (impact pulses)
//    [getReady, …)          the stroke (mode-specific segments)
//    … hold … rest          finish hold, then dark rest, then repeat
//

import Foundation

nonisolated enum StrokeKinematics {

    static let ledCount = 144
    static let center = Double(ledCount - 1) / 2.0          // 71.5
    static let half = Double((ledCount - 1) / 2)            // 71.0
    static let cmPerLed = 0.6944                            // ~1 m / 144 LEDs

    // MARK: Easing (firmware parity)

    /// Zero velocity at both ends — used at turnarounds.
    static func easeInOut(_ p: Double) -> Double { 0.5 - 0.5 * cos(p * .pi) }

    /// Fast → slow (decelerate to a stop). Firmware `sinf(ph*π/2)`.
    static func easeOut(_ p: Double) -> Double { sin(p * .pi / 2.0) }

    /// Drop-to-impact shape: blends free pendulum (release 0) → late lag (release 1).
    /// Both ends start at zero velocity and reach 1 at impact, so tempo is unchanged.
    static func dropEase(_ p: Double, release01: Double) -> Double {
        let pendular = 1.0 - cos(p * .pi / 2.0)
        let lag = p * p * p * p
        return pendular + (lag - pendular) * release01
    }

    // MARK: Durations

    private static func sec(_ ms: Int) -> Double { Double(ms) / 1000.0 }

    /// The animated stroke length (mode-specific), excluding get-ready / hold / rest.
    static func strokeDuration(_ s: TempoSettings) -> TimeInterval {
        let p = s.active
        switch s.mode {
        case .putt: return sec(p.backswingMs + p.downswingMs + p.followMs)
        case .full: return sec(p.backswingMs + p.topHoldMs + p.downswingMs + p.followMs)
        }
    }

    /// The get-ready countdown window (N×1 s pulses ≈ getReadyMs).
    static func getReadyDuration(_ s: TempoSettings) -> TimeInterval { sec(s.global.getReadyMs) }

    /// Full visual cycle: get-ready countdown + stroke + finish hold + rest.
    static func cycleDuration(_ s: TempoSettings) -> TimeInterval {
        sec(s.global.getReadyMs) + strokeDuration(s) + sec(s.global.holdMs) + sec(s.global.restMs)
    }

    // MARK: Position

    /// Normalized comet offset at cycle time `t` (seconds). Loops over `cycleDuration`.
    static func position(at t: TimeInterval, _ s: TempoSettings) -> Double {
        let cycle = cycleDuration(s)
        guard cycle > 0 else { return 0 }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }

        let getReady = sec(s.global.getReadyMs)
        if tt < getReady { return 0 }                // get-ready countdown: comet rests at center
        let ts = tt - getReady                       // stroke-local time
        switch s.mode {
        case .putt: return puttOffset(ts, s)
        case .full: return fullOffset(ts, s)
        }
    }

    /// Normalized [lo, hi] the comet should be clipped to at cycle time `t`, mirroring the
    /// firmware's per-segment bounding: the backswing emerges from impact and parks at the
    /// amber; the through-stroke flows through impact; turnarounds/extents are hard walls.
    static func cometBounds(at t: TimeInterval, _ s: TempoSettings) -> (lo: Double, hi: Double) {
        let cycle = cycleDuration(s)
        guard cycle > 0 else { return (0, 0) }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }
        let getReady = sec(s.global.getReadyMs)
        let reachN = Double(s.active.reachLeds) / half

        switch s.mode {
        case .putt:
            if tt < getReady { return (0, reachN) }                 // countdown / backswing origin
            let ts = tt - getReady
            if ts < sec(s.active.backswingMs) { return (0, reachN) } // backswing [impact, amber]
            return (-reachN, reachN)                                 // through-stroke envelope
        case .full:
            let backRedN = (Double(ledCount - 1) - center) / half
            let folRedN = (0.0 - center) / half
            if tt < getReady { return (0, backRedN) }
            let ts = tt - getReady
            let dOut = Double(ledCount - 1) - center
            let dIn = dOut - Double(s.active.reachLeds)
            let back = sec(s.active.backswingMs), down = sec(s.active.downswingMs)
            let top = sec(s.active.topHoldMs)
            let span = dOut + dIn
            let bOut = span > 0 ? back * dOut / span : 0
            let bIn = back - bOut
            let dBack = span > 0 ? down * dIn / span : 0
            let e1 = bOut, e4 = bOut + bIn + top + dBack
            if ts < e1 { return (0, backRedN) }                      // center → red [impact, red]
            if ts < e4 { return (reachN, backRedN) }                 // up to amber / back to red [amber, red]
            return (folRedN, backRedN)                               // drop-through + follow envelope
        }
    }

    // MARK: Putt segments

    private static func puttOffset(_ ts: TimeInterval, _ s: TempoSettings) -> Double {
        let p = s.active
        let reachN = Double(p.reachLeds) / half
        let rel = Double(p.release) / 100.0
        let back = sec(p.backswingMs), down = sec(p.downswingMs), follow = sec(p.followMs)
        let bEnd = back, dEnd = back + down, fEnd = back + down + follow

        if ts < bEnd, back > 0 {                                 // backswing: center → top
            return reachN * easeOut(ts / back)
        }
        if ts < dEnd, down > 0 {                                 // drop to impact (release-shaped)
            return reachN * (1.0 - dropEase((ts - bEnd) / down, release01: rel))
        }
        if ts < fEnd, follow > 0 {                               // follow-through: 0 → -reach
            return -reachN * easeOut((ts - dEnd) / follow)
        }
        return follow > 0 ? -reachN : 0                          // finish hold / rest
    }

    // MARK: Full segments (arc projected onto the strip)

    private static func fullOffset(_ ts: TimeInterval, _ s: TempoSettings) -> Double {
        let p = s.active
        let backRedN = (Double(ledCount - 1) - center) / half   // +71.5/71
        let folRedN = (0.0 - center) / half                     // -71.5/71
        let backAmberN = Double(p.reachLeds) / half
        let rel = Double(p.release) / 100.0

        // Time split by LED distance (mirrors the firmware float math).
        let dOut = Double(ledCount - 1) - center                // 71.5
        let dIn = dOut - Double(p.reachLeds)                    // backRed → backAmber
        let back = sec(p.backswingMs), down = sec(p.downswingMs)
        let top = sec(p.topHoldMs), follow = sec(p.followMs)
        let span = dOut + dIn
        let bOut = span > 0 ? back * dOut / span : 0
        let bIn = back - bOut
        let dBack = span > 0 ? down * dIn / span : 0
        let dDown = down - dBack

        let e1 = bOut, e2 = bOut + bIn, e3 = e2 + top, e4 = e3 + dBack, e5 = e4 + dDown, e6 = e5 + follow

        if ts < e1, bOut > 0 {                                   // center → backRed
            return backRedN * easeInOut(ts / bOut)
        }
        if ts < e2, bIn > 0 {                                    // backRed → backAmber (top)
            return backRedN + (backAmberN - backRedN) * easeInOut((ts - e1) / bIn)
        }
        if ts < e3 {                                             // hold at top
            return backAmberN
        }
        if ts < e4, dBack > 0 {                                  // backAmber → backRed
            return backAmberN + (backRedN - backAmberN) * easeInOut((ts - e3) / dBack)
        }
        if ts < e5, dDown > 0 {                                  // backRed → center (impact, release-shaped)
            return backRedN * (1.0 - dropEase((ts - e4) / dDown, release01: rel))
        }
        if ts < e6, follow > 0 {                                 // center → folRed
            return folRedN * easeOut((ts - e5) / follow)
        }
        return follow > 0 ? folRedN : 0                          // finish hold / rest
    }
}
