//
//  StrokeKinematics.swift
//  OSSTempo
//
//  A pure port of the firmware stroke animation (`tempo_trainer/stroke_kinematics.h`, kinematics 2).
//  `position(at:)` returns the comet's NORMALIZED offset from center, where ±1 == HALF (71 LEDs
//  from center). To render to an LED index: `index = center + normalized * half`, which
//  reproduces the firmware `CENTER + off` exactly (center = 71.5, half = 71).
//
//  Time layout per cycle (both modes):
//    [0, getReady)          get-ready countdown — comet rests at center (impact pulses);
//                           with a rolling start (…0018) its tail end is the comet's approach
//    [getReady, …)          the stroke (mode-specific segments)
//    … hold … rest          finish hold, then dark rest, then repeat
//
//  The putt's durations are the stick's to the millisecond and its positions agree to 1e-3 LED,
//  checked against the firmware's own output (OSSTempoTests/putt_kinematics_golden.csv). The full
//  swing's legs and follow-through are the stick's to the millisecond too (`fullLegs`, pinned by
//  exhaustive checksums in FullSwingKinematicsTests); its positions are Double on those legs.
//

import Foundation

nonisolated enum StrokeKinematics {

    static let ledCount = 144
    static let center = Double(ledCount - 1) / 2.0          // 71.5
    static let half = Double((ledCount - 1) / 2)            // 71.0
    /// The strip carries 144 LEDs per metre. The one cm-per-LED figure behind every length on
    /// screen and every suggested backswing; the web page uses the same 100 / 144.
    static let cmPerLed = 100.0 / Double(ledCount)

    /// The stroke this file plays: firmware `KINEMATICS_VERSION`, which the stick reports as the
    /// "kin<N>" token in its Firmware Revision and the golden CSV carries on its first line.
    static let kinematicsVersion = 2

    /// The first kinematics version that played each mode's current stroke (firmware
    /// `KIN_PUTT_SINCE`, `KIN_FULL_SINCE`, `KIN_WEDGE_SINCE`). Each golden CSV's first line is its
    /// mode's value, so a version bump for one mode leaves the other's file, and its pin, unchanged.
    static let puttKinematicsSince = 2
    static let fullKinematicsSince = 3
    static let wedgeKinematicsSince = 3

    /// CENTER as the firmware holds it, a float32 (71.5 exactly), for the putt's reference arithmetic.
    private static let centerF = Float(ledCount - 1) / 2

    // MARK: Easing (firmware parity)

    /// Zero velocity at both ends — used at turnarounds.
    static func easeInOut(_ p: Double) -> Double { 0.5 - 0.5 * cos(p * .pi) }

    /// Drop-to-impact shape: blends free pendulum (release 0) → late lag (release 1).
    /// Both ends start at zero velocity and reach 1 at impact, so tempo is unchanged.
    static func dropEase(_ p: Double, release01: Double) -> Double {
        let pendular = 1.0 - cos(p * .pi / 2.0)
        let lag = p * p * p * p
        return pendular + (lag - pendular) * release01
    }

    // MARK: Putt (kinematics 2) — what tour players' strokes measure
    //
    //   downswing   uniform acceleration from rest at the top to impact: progress s², blended toward
    //               a late hit (s⁴) by `release`. Impact speed is then sigma = 2 + 2·release times the
    //               downswing's average speed, so at release 0 backswing length / (downswing time ×
    //               impact speed) = 0.50, the ratio of the tour means (Marquardt 2007, 99 players:
    //               241 mm, 317 ms, 1.51 m/s). The apps keep release at 0 for the putt.
    //   backswing   from rest at the ball to rest at the top, decelerating into the top at
    //               d = 2 (1 − release) R² (R = backswing : downswing time, d in reach / backswing²),
    //               which is the downswing's first acceleration, so acceleration is continuous through
    //               the transition. d is clamped to 6…10, the measured range of shapes: d = 6 is the
    //               symmetric parabola (mean / peak speed 0.67), d = 10 peaks at 63% of the way (0.61).
    //   finish      per through style (below).
    //
    // REFERENCE ARITHMETIC. Every putt duration must equal the stick's to the millisecond, so whatever
    // feeds one is float32 in the firmware's exact operation order: Float operands, each operation
    // rounded on its own (no fma, no `addingProduct`, no Double intermediate), truncated with `Int(_:)`.
    // The exhaustive checksums in PuttKinematicsParityTests pin it. Positions may be Double.

    /// Impact speed over the downswing's average speed: 2 at release 0, 4 at full release.
    static func puttSigma(release01: Double) -> Double { 2.0 + 2.0 * release01 }

    /// Putt downswing progress 0…1 (top → impact), firmware `puttDownEase`.
    static func puttDownEase(_ s: Double, release01: Double) -> Double {
        let s2 = s * s
        return s2 + (s2 * s2 - s2) * release01
    }

    /// The backswing's deceleration into the top, firmware `puttTopDecel`, float32 in its order.
    /// `Float.minimum` / `maximum` behave as `fminf` / `fmaxf`: a NaN ratio yields the bound.
    static func puttTopDecel(_ p: Profile) -> Float {
        let ratio = Float(p.backswingMs) / Float(p.downswingMs)
        return Float.minimum(10, Float.maximum(6, 2 * (1 - Float(p.release) / 100) * (ratio * ratio)))
    }

    /// Putt backswing progress 0…1 for top deceleration `d`, firmware `puttBackEase`:
    /// E(s) = s² ((12 − d)/2 + (d − 8) s − (d − 6)/2 s²). E(0) = 0, E(1) = 1, E′ = 0 at both ends,
    /// E″(1) = −d; monotonic for d in 6…10.
    static func puttBackEase(_ s: Double, topDecel d: Double) -> Double {
        s * s * ((12.0 - d) * 0.5 + s * ((d - 8.0) - s * ((d - 6.0) * 0.5)))
    }

    // MARK: Through-swing style (…0016) — identical up to impact, differs only after it
    //
    // Every style leaves the ball at exactly the speed the downswing arrived with.
    //   0 pendulum   the downswing's last leg mirrored through the ball: it takes that leg's time
    //                and comes to rest `reach` past the ball (the full swing: at the far strip end)
    //   1 constant   holds impact speed all the way to the same finish, so it gets there sooner
    //   2 tour       putt only: coasts through the ball at impact speed, then slows to rest
    //                `tourLengthFactor` × the backswing past it, taking `tourTimeFactor` × the
    //                downswing (`tourEase`). Length and time shrink together by `tourScale` when the
    //                finish would run off the strip, which keeps the exit speed; the finish then lands
    //                exactly on LED 0. The full swing already finishes at the strip end, so there it
    //                plays as the pendulum.
    static let throughPendulum = 0
    static let throughConstant = 1
    static let throughTour = 2

    /// Tour finish length over backswing length (Marquardt 2007: the backswing is 36% of the
    /// forward swing). Firmware `TOUR_KL`.
    static let tourLengthFactor: Float = 1.78
    /// Tour finish time over downswing time, (820 − 317) / 317 ms: the top of the measured range
    /// (1.11–1.60), and the source does not say how it detects the end of the forward swing.
    /// Firmware `TOUR_KT`.
    static let tourTimeFactor: Float = 1.59

    /// How much the tour finish's length AND time shrink so it stays on the strip, firmware
    /// `tourScale`: 1 while 1.78 × reach fits in CENTER (reach 40 and under), else CENTER / (1.78 × reach).
    static func tourScale(reachLeds: Int) -> Float {
        let length = tourLengthFactor * Float(reachLeds)
        return length > centerF ? centerF / length : 1
    }

    /// The tour finish's distance past the ball in LEDs, firmware `tourFinishLeds`: 1.78 × reach,
    /// and exactly CENTER (LED 0) once capped.
    static func tourFinishLeds(reachLeds: Int) -> Float {
        Float.minimum(tourLengthFactor * Float(reachLeds), centerF)
    }

    /// How far past the ball a putt's through-swing finishes, in LEDs: the tour finish, or the reach.
    /// The geometry (`puttOffset`, `cometBounds`) uses this; the time uses `tourScale`.
    static func puttFinishLeds(_ s: TempoSettings) -> Double {
        s.global.throughMode == throughTour ? Double(tourFinishLeds(reachLeds: s.active.reachLeds))
                                            : Double(s.active.reachLeds)
    }

    /// Tour finish progress 0…1 (impact → finish) against its own phase 0…1, firmware `tourEase`.
    /// The comet coasts at impact speed for the time share phi, covering the length share lam, then
    /// the downswing plays backwards down to rest. With slope = sigma · KT / KL (progress per phase
    /// at impact speed), phi = (KL − KT) / ((sigma − 1) KT) and lam = slope · phi are the unique coast
    /// that meets both tour ratios, and the mirrored part starts at that same slope, so speed is
    /// continuous at the join (phi 0.12, lam 0.21 at release 0).
    static func tourEase(_ ph: Double, release01: Double) -> Double {
        let kL = Double(tourLengthFactor), kT = Double(tourTimeFactor)
        let sigma = puttSigma(release01: release01)
        let phi = (kL - kT) / ((sigma - 1.0) * kT)
        let slope = sigma * kT / kL
        let lam = slope * phi
        if ph < phi { return ph * slope }
        let q = (ph - phi) / (1.0 - phi)
        return lam + (1.0 - lam) * (1.0 - puttDownEase(1.0 - q, release01: release01))
    }

    /// Full-swing through-swing progress 0…1 (the firmware's inline expression in `positionAt`, the
    /// web page's `throughEase`). `downEaseAtMirror` is the last downswing leg's ease evaluated at
    /// `1 − p`: played backwards from impact, that leg is the pendulum through-swing, which the tour
    /// finish plays as here.
    static func fullThroughEase(_ p: Double, downEaseAtMirror: Double, _ s: TempoSettings) -> Double {
        s.global.throughMode == throughConstant ? p : 1.0 - downEaseAtMirror
    }

    // MARK: Full swing legs (reference arithmetic)

    /// The full swing's four legs in whole milliseconds: the backswing's run out to the far (red) end
    /// and back in to the top, the downswing's run back out to the far end and its last leg in to the
    /// ball, which is the one that arrives at impact.
    struct FullLegs: Equatable, Sendable {
        let bOut: Int, bIn: Int, dBack: Int, dDown: Int
    }

    /// The full swing's legs as the stick splits them (`positionAt`, `followDurFor`, `rollLegMs`): the
    /// backswing and the downswing in proportion to the LED distances, the first leg of each
    /// truncated to whole ms and the other taking the rest. Reference arithmetic, float32 in the
    /// firmware's order (dOut, dIn and their sum are exact; each quotient and product rounds on its
    /// own), checked exhaustively in FullSwingKinematicsTests. A reach the clamp keeps out (at or past
    /// the far end) splits nothing off rather than trapping on a non-finite share.
    static func fullLegs(_ p: Profile) -> FullLegs {
        let far = Float(ledCount - 1)
        let dOut: Float = far - centerF                              // ball → far end, 71.5
        let dIn: Float = far - (centerF + Float(p.reachLeds))       // top → far end
        let sum: Float = dIn + dOut
        guard sum > 0 else { return FullLegs(bOut: 0, bIn: p.backswingMs, dBack: 0, dDown: p.downswingMs) }
        let outShare: Float = dOut / sum, inShare: Float = dIn / sum
        let backOut: Float = Float(p.backswingMs) * outShare
        let downBack: Float = Float(p.downswingMs) * inShare
        let bOut = Int(backOut), dBack = Int(downBack)
        return FullLegs(bOut: bOut, bIn: p.backswingMs - bOut, dBack: dBack, dDown: p.downswingMs - dBack)
    }

    // MARK: Time units

    private static func sec(_ ms: Int) -> Double { Double(ms) / 1000.0 }

    /// A cycle time in milliseconds, to the nanosecond, so that a whole millisecond given in seconds
    /// (0.33 for 330 ms) compares as the whole number the stick compares.
    private static func ms(_ t: TimeInterval) -> Double { (t * 1e9).rounded() / 1e6 }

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
        s.mode == .full ? fullLegs(s.active).bOut : s.active.backswingMs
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
    /// into one cycle. Firmware `inLeadIn`, `u < getReadyMs && (getReadyMs − u) <= leadInMs`, in ms.
    private static func inLeadIn(_ tt: TimeInterval, _ s: TempoSettings) -> Bool {
        let u = ms(tt), getReady = Double(s.global.getReadyMs)
        return u < getReady && getReady - u <= Double(leadInMs(s))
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
    /// So the time follows from the downswing rather than being a setting:
    ///
    ///     putt (the whole downswing arrives at impact, slope sigma = 2 + 2·release):
    ///       pendulum   followDur = downswing                         finish = reach
    ///       constant   followDur = downswing / sigma                 finish = reach
    ///       tour       followDur = (downswing × 1.59) × tourScale    finish = tourFinishLeds
    ///     full swing (only the last leg, far end → ball, arrives; slope π/2 blending to 4 at release 1):
    ///       pendulum, tour   followDur = that leg
    ///       constant         followDur = that leg / slope
    ///
    /// `followMs` (000d) therefore no longer sets a time. It is only the on/off: 0 = no follow-through.
    static func followDurationMs(_ s: TempoSettings) -> Int {
        followDurationMs(s.active, mode: s.mode, throughMode: s.global.throughMode)
    }

    /// `followDurationMs` for one profile played in `mode` with through style `throughMode`.
    /// Reference arithmetic in both modes (float32, the firmware's operation order).
    static func followDurationMs(_ p: Profile, mode: Mode, throughMode: Int) -> Int {
        guard p.followMs > 0 else { return 0 }
        let ms: Int
        switch mode {
        case .putt:
            let release01 = Float(p.release) / 100
            switch throughMode {
            case throughConstant:
                ms = Int(Float(p.downswingMs) / (2 + 2 * release01))
            case throughTour:
                let time = Float(p.downswingMs) * tourTimeFactor        // rounded before the scale, as on the stick
                ms = Int(time * tourScale(reachLeds: p.reachLeds))
            default:
                ms = p.downswingMs
            }
        case .full:
            let leg = fullLegs(p).dDown                          // the last leg, far end → ball
            if throughMode == throughConstant {
                let base = Float(Double.pi / 2)                  // the firmware's (float)(KIN_PI / 2.0)
                let release01: Float = Float(p.release) / 100
                let slope: Float = base + (4 - base) * release01
                ms = Int(Float(leg) / slope)
            } else {
                ms = leg
            }
        }
        return max(1, ms)
    }

    /// The animated stroke in whole milliseconds, excluding get-ready / hold / rest. The top pause
    /// is a full-swing segment: the putt never plays one, so it is not in the putt's stroke.
    static func strokeMs(_ s: TempoSettings) -> Int {
        let p = s.active
        let top = s.mode == .full ? p.topHoldMs : 0
        return p.backswingMs + top + p.downswingMs + followDurationMs(s)
    }

    /// Firmware `cycleDuration`, in whole milliseconds: get-ready + stroke + finish hold. The dark
    /// rest gap is the loop's, not the cycle's.
    static func cycleMs(_ s: TempoSettings) -> Int { s.global.getReadyMs + strokeMs(s) + s.global.holdMs }

    /// `strokeMs` in seconds.
    static func strokeDuration(_ s: TempoSettings) -> TimeInterval { sec(strokeMs(s)) }

    /// The get-ready countdown window (N×1 s pulses ≈ getReadyMs).
    static func getReadyDuration(_ s: TempoSettings) -> TimeInterval { sec(s.global.getReadyMs) }

    /// Full visual cycle: get-ready countdown + stroke + finish hold + rest.
    static func cycleDuration(_ s: TempoSettings) -> TimeInterval { sec(cycleMs(s) + s.global.restMs) }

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
            let leg = rollLegMs(s)
            guard leg > 0 else { return 0 }
            return -(rollLegLeds(s) / half) * ((Double(s.global.getReadyMs) - ms(tt)) / Double(leg))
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
            return (-puttFinishLeds(s) / half, reachN)              // through-stroke envelope, out to the finish
        case .full:
            let backRedN = (Double(ledCount - 1) - center) / half
            let folRedN = (0.0 - center) / half
            if tt < getReady { return (0, backRedN) }
            let u = ms(tt - getReady)                                // ms into the stroke
            let legs = fullLegs(s.active)
            let e1 = legs.bOut, e4 = s.active.backswingMs + s.active.topHoldMs + legs.dBack
            if u < Double(e1) { return (0, backRedN) }               // center → red [impact, red]
            if u < Double(e4) { return (reachN, backRedN) }          // up to amber / back to red [amber, red]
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

        if ts < bEnd, back > 0 {                                 // backswing: center → top (or rolling)
            let ph = ts / back
            return reachN * (isRolling(s) ? rollEase(ph) : puttBackEase(ph, topDecel: Double(puttTopDecel(p))))
        }
        if ts < dEnd, down > 0 {                                 // downswing to impact, uniform acceleration
            return reachN * (1.0 - puttDownEase((ts - bEnd) / down, release01: rel))
        }
        let finishN = puttFinishLeds(s) / half                   // −reach, or the tour finish
        if ts < fEnd, follow > 0 {                               // through-swing: 0 → finish, leaving at impact speed
            let ph = (ts - dEnd) / follow
            let progress: Double
            switch s.global.throughMode {
            case throughTour:     progress = tourEase(ph, release01: rel)
            case throughConstant: progress = ph
            default:              progress = 1.0 - puttDownEase(1.0 - ph, release01: rel)
            }
            return -finishN * progress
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

        // The legs in whole ms, split by LED distance as the stick splits them; times in ms from here.
        let legs = fullLegs(p)
        let bOut = Double(legs.bOut), bIn = Double(legs.bIn), dBack = Double(legs.dBack), dDown = Double(legs.dDown)
        let top = Double(p.topHoldMs), follow = Double(followDurationMs(s))
        let u = ms(ts)

        let e1 = bOut, e2 = e1 + bIn, e3 = e2 + top, e4 = e3 + dBack, e5 = e4 + dDown, e6 = e5 + follow

        if u < e1, bOut > 0 {                                    // center → backRed (leaves at speed when rolling)
            let ph = u / bOut
            return backRedN * (isRolling(s) ? rollEase(ph) : easeInOut(ph))
        }
        if u < e2, bIn > 0 {                                     // backRed → backAmber (top)
            return backRedN + (backAmberN - backRedN) * easeInOut((u - e1) / bIn)
        }
        if u < e3 {                                              // hold at top
            return backAmberN
        }
        if u < e4, dBack > 0 {                                   // backAmber → backRed
            return backAmberN + (backRedN - backAmberN) * easeInOut((u - e3) / dBack)
        }
        if u < e5, dDown > 0 {                                   // backRed → center (impact, release-shaped)
            return backRedN * (1.0 - dropEase((u - e4) / dDown, release01: rel))
        }
        if u < e6, follow > 0 {                                  // center → folRed, leaving at impact speed
            let ph = (u - e5) / follow
            return folRedN * fullThroughEase(ph, downEaseAtMirror: dropEase(1.0 - ph, release01: rel), s)
        }
        return follow > 0 ? folRedN : 0                          // finish hold / rest
    }
}
