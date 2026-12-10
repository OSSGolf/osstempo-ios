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
//    [0, getReady)          get-ready countdown — comet rests at center (impact pulses);
//                           with a rolling start (…0018) its tail end is the comet's approach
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

    // MARK: Putt — Grober's resonant pendulum (firmware puttBackEase / puttDownEase)
    //
    // R. D. Grober, "Resonance in Putting" (arXiv:0903.1762): a pendulum driven at twice its natural
    // frequency. In phase angle θ over [0, π] the putter's displacement is ∝ X(θ) = sin θ − sin 2θ / 2;
    // the top of the backswing is θ = 2π/3 and impact is θ = π. That yields the 2:1 tempo, a takeaway
    // that starts from rest, and zero acceleration at impact, where the head moves at 1.61× the
    // downswing's average speed.

    static let groberTop = 2.0 * Double.pi / 3.0
    static let groberAmp = 1.2990381                        // X(groberTop) = 3√3/4 (firmware float literal)
    /// d(progress)/d(phase) at impact for a pure-pendulum putt downswing.
    static let groberImpactSlope = (2.0 * Double.pi / 3.0) / groberAmp
    static func groberX(_ th: Double) -> Double { sin(th) - 0.5 * sin(2.0 * th) }

    /// Putt backswing progress 0…1: from rest at the ball to rest at the top.
    static func puttBackEase(_ p: Double) -> Double { groberX(p * groberTop) / groberAmp }

    /// Putt downswing progress 0…1; release blends Grober's curve toward the late-lag snap.
    static func puttDownEase(_ p: Double, release01: Double) -> Double {
        let pendular = 1.0 - groberX(groberTop + p * (Double.pi - groberTop)) / groberAmp
        let lag = p * p * p * p
        return pendular + (lag - pendular) * release01
    }

    // MARK: Through-swing style (…0016) — identical up to impact, differs only after it

    /// 0 = pendulum (the default): the downswing's last leg mirrored through the ball, so it takes
    /// the same time and comes to rest at the finish. 1 = constant: holds impact speed to the
    /// finish, so it gets there sooner. 2 = long finish: the putt's pendulum stretched by
    /// `throughStretch` in time AND length, so it still leaves impact at arrival speed; in a full
    /// swing the finish is already the far strip end, so it plays exactly as the pendulum.
    static let throughPendulum = 0
    static let throughConstant = 1
    static let throughLong = 2

    /// How much the long finish stretches the pendulum through-swing at most (tour putters take
    /// about 500 ms after impact and swing about 1.8× the backswing past the ball).
    static let longFinishStretch: Float = 1.5

    /// Through-swing progress 0…1 — firmware `throughEase`. `downEaseAtMirror` is the last
    /// downswing leg's ease evaluated at `1 − p`: played backwards from impact, that leg is the
    /// pendulum through-swing. The long finish has the pendulum's shape (scaled by `throughStretch`).
    static func throughEase(_ p: Double, downEaseAtMirror: Double, _ s: TempoSettings) -> Double {
        s.global.throughMode == throughConstant ? p : 1.0 - downEaseAtMirror
    }

    /// The long finish's stretch factor k, firmware `min(1.5, CENTER / amp)`: 1.5, shrunk at a long
    /// backswing so the finish (CENTER − k·amp) stays on the strip. 1 for every other style and for
    /// the full swing. Float, as the firmware computes it, so `followDurationMs` truncates the same.
    static func throughStretch(_ s: TempoSettings) -> Float {
        guard s.mode == .putt, s.global.throughMode == throughLong else { return 1 }
        return min(longFinishStretch, Float(center) / Float(max(s.active.reachLeds, 1)))
    }

    // MARK: Durations

    private static func sec(_ ms: Int) -> Double { Double(ms) / 1000.0 }

    // MARK: Rolling start (…0018) — how the comet arrives for the backswing

    //
    // With a rolling start the first leg of the backswing (the whole putt backswing; the full
    // swing's run out to the red extent) covers its distance D in time T as D·rollEase(t/T), with
    // rollEase(s) = s + s² − s³: it leaves the green dot at speed D/T and slows to rest at the end
    // of the leg. The comet approaches at exactly that speed, held constant, so it rolls through
    // the dot with no pause and no change of speed. Coming from D away on the target side takes T,
    // a full backswing leg. The approach overlays the end of the get-ready countdown and never
    // lengthens the cycle; a shorter countdown shows only the last part of it.

    /// 0 = standing: the comet appears on the ball as the backswing begins. 1 = rolling: it first
    /// rolls in from the target side and straight through the ball without stopping.
    static let startRolling = 1

    /// Progress 0…1 of the backswing's first leg with a rolling start: it leaves the ball already
    /// moving (slope 1, the leg's average speed) and slows to rest at the end of the leg (slope 0).
    /// Firmware `rollEase`.
    static func rollEase(_ p: Double) -> Double { p + p * p - p * p * p }

    private static func isRolling(_ s: TempoSettings) -> Bool { s.global.startMode == startRolling }

    /// The backswing's first leg in whole milliseconds — firmware `rollLegMs`, truncation included:
    /// the whole backswing for a putt, the run out to the red extent for a full swing.
    static func rollLegMs(_ s: TempoSettings) -> Int {
        let p = s.active
        guard s.mode == .full else { return p.backswingMs }
        let dOut = Double(ledCount - 1) - center
        let dIn = dOut - Double(p.reachLeds)
        return dOut + dIn > 0 ? Int(Double(p.backswingMs) * (dOut / (dOut + dIn))) : 0
    }

    /// The distance that leg covers, in LEDs: the putt's reach, or centre to the red extent.
    static func rollLegLeds(_ s: TempoSettings) -> Double {
        s.mode == .full ? Double(ledCount - 1) - center : Double(s.active.reachLeds)
    }

    /// How long before the backswing the rolling-start comet is on its way in, in whole
    /// milliseconds — firmware `leadInMs`: the whole of the first leg's time, clipped to the
    /// get-ready countdown it overlays.
    static func leadInMs(_ s: TempoSettings) -> Int {
        guard isRolling(s) else { return 0 }
        return min(rollLegMs(s), s.global.getReadyMs)
    }

    /// `leadInMs` in seconds.
    static func leadInDuration(_ s: TempoSettings) -> TimeInterval { sec(leadInMs(s)) }

    /// True while the rolling-start comet is approaching the ball, for a time already wrapped
    /// into one cycle.
    private static func inLeadIn(_ tt: TimeInterval, _ s: TempoSettings) -> Bool {
        let getReady = sec(s.global.getReadyMs)
        return tt < getReady && getReady - tt <= leadInDuration(s)
    }

    /// True while the rolling-start comet is approaching the ball at cycle time `t`. The comet
    /// travels toward the backswing side throughout, which callers drawing a tail need to know
    /// from here: a finite difference is wrong at the instant the approach begins.
    static func isLeadIn(at t: TimeInterval, _ s: TempoSettings) -> Bool {
        let cycle = cycleDuration(s)
        guard cycle > 0 else { return false }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }
        return inLeadIn(tt, s)
    }

    /// Follow-through duration in whole milliseconds — firmware `followDurMs`, truncation included.
    ///
    /// The comet always leaves impact at exactly the speed it arrived with: no hitch at the ball.
    /// The finish point is fixed (putt: −reach, or −k·reach for the long finish; full: the far strip
    /// end) and is the final downswing leg's distance from the ball (k times it for the long finish),
    /// so the time follows from that leg:
    ///
    ///     pendulum through-swing:  followDur = downLegMs            (that leg, mirrored)
    ///     long finish (putt):      followDur = downLegMs · k        (mirrored, stretched; k = throughStretch)
    ///     constant through-swing:  followDur = downLegMs / slope    (impact speed, held)
    ///
    /// where slope is the downswing's progress slope at impact: 1.61 for the putt (Grober), π/2 for
    /// the full swing, blending to 4 at full lag release.
    ///
    /// `followMs` (000d) therefore no longer sets a time. It is only the on/off: 0 = no follow-through.
    static func followDurationMs(_ s: TempoSettings) -> Int {
        let p = s.active
        guard p.followMs > 0 else { return 0 }
        var downLeg = p.downswingMs
        var base = groberImpactSlope
        if s.mode == .full {                                    // only the last leg (far end → ball) arrives at impact
            let dOut = Double(ledCount - 1) - center
            let dIn = dOut - Double(p.reachLeds)
            downLeg = p.downswingMs - Int(Double(p.downswingMs) * (dIn / (dIn + dOut)))
            base = Double.pi / 2.0
        }
        if s.global.throughMode != throughConstant {             // pendulum, or the long finish (k = 1 in a full swing)
            return max(1, Int(Float(downLeg) * throughStretch(s)))
        }
        let slope = base + (4.0 - base) * (Double(p.release) / 100.0)
        return max(1, Int(Double(downLeg) / slope))
    }

    /// The animated stroke length (mode-specific), excluding get-ready / hold / rest.
    static func strokeDuration(_ s: TempoSettings) -> TimeInterval {
        let p = s.active
        switch s.mode {
        case .putt: return sec(p.backswingMs + p.downswingMs + followDurationMs(s))
        case .full: return sec(p.backswingMs + p.topHoldMs + p.downswingMs + followDurationMs(s))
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
        // Lead-in: a steady approach at the speed the rolling backswing leaves the green dot with.
        if inLeadIn(tt, s) {
            let leg = sec(rollLegMs(s))
            guard leg > 0 else { return 0 }
            return -(rollLegLeds(s) / half) * ((getReady - tt) / leg)
        }
        if tt < getReady { return 0 }                // get-ready countdown: comet rests at center
        return strokeOffset(tt - getReady, s)
    }

    /// Offset at stroke-local time `ts` (0 = the backswing begins).
    private static func strokeOffset(_ ts: TimeInterval, _ s: TempoSettings) -> Double {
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

        // The approach comes in over the rails from the far side, so nothing clips it: the whole strip.
        if inLeadIn(tt, s) { return ((0.0 - center) / half, (Double(ledCount - 1) - center) / half) }

        switch s.mode {
        case .putt:
            if tt < getReady { return (0, reachN) }                 // countdown / backswing origin
            let ts = tt - getReady
            if ts < sec(s.active.backswingMs) { return (0, reachN) } // backswing [impact, amber]
            return (-reachN * Double(throughStretch(s)), reachN)     // through-stroke envelope (out to a long finish)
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
        let back = sec(p.backswingMs), down = sec(p.downswingMs), follow = sec(followDurationMs(s))
        let bEnd = back, dEnd = back + down, fEnd = back + down + follow

        if ts < bEnd, back > 0 {                                 // backswing: center → top (Grober, or rolling)
            let ph = ts / back
            return reachN * (isRolling(s) ? rollEase(ph) : puttBackEase(ph))
        }
        if ts < dEnd, down > 0 {                                 // drop to impact (Grober, release-shaped)
            return reachN * (1.0 - puttDownEase((ts - bEnd) / down, release01: rel))
        }
        let finishN = reachN * Double(throughStretch(s))           // −reach, or −k·reach for the long finish
        if ts < fEnd, follow > 0 {                               // through-swing: 0 → finish, leaving at impact speed
            let ph = (ts - dEnd) / follow
            return -finishN * throughEase(ph, downEaseAtMirror: puttDownEase(1.0 - ph, release01: rel), s)
        }
        return follow > 0 ? -finishN : 0                         // finish hold / rest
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
        let top = sec(p.topHoldMs), follow = sec(followDurationMs(s))
        let span = dOut + dIn
        let bOut = span > 0 ? back * dOut / span : 0
        let bIn = back - bOut
        let dBack = span > 0 ? down * dIn / span : 0
        let dDown = down - dBack

        let e1 = bOut, e2 = bOut + bIn, e3 = e2 + top, e4 = e3 + dBack, e5 = e4 + dDown, e6 = e5 + follow

        if ts < e1, bOut > 0 {                                   // center → backRed (leaves at speed when rolling)
            let ph = ts / bOut
            return backRedN * (isRolling(s) ? rollEase(ph) : easeInOut(ph))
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
        if ts < e6, follow > 0 {                                 // center → folRed, leaving at impact speed
            let ph = (ts - e5) / follow
            return folRedN * throughEase(ph, downEaseAtMirror: dropEase(1.0 - ph, release01: rel), s)
        }
        return follow > 0 ? folRedN : 0                          // finish hold / rest
    }
}
