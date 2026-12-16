//
//  StrokeKinematics.swift
//  OSSTempo
//
//  A pure port of the firmware stroke animation (`tempo_trainer/stroke_kinematics.h`): the putt of
//  kinematics 2 and the full swing of kinematics 3. `position(at:)` returns the comet's NORMALIZED
//  offset from center, where ±1 == HALF (71 LEDs from center). To render to an LED index:
//  `index = center + normalized * half`, which reproduces the firmware's LED (center = 71.5,
//  half = 71).
//
//  Time layout per cycle (both modes):
//    [0, getReady)          get-ready countdown — comet rests at center (impact pulses);
//                           with a rolling start (…0018) its tail end is the comet's approach
//    [getReady, …)          the stroke (mode-specific segments)
//    … hold … rest          finish hold, then dark rest, then repeat
//
//  Durations are the stick's to the millisecond in both modes: float32 reference arithmetic, pinned
//  by the firmware's exhaustive checksums (PuttKinematicsParityTests, FullSwingKinematicsTests).
//  Positions are Double and agree with the firmware's golden output to 1e-3 LED
//  (OSSTempoTests/putt_kinematics_golden.csv, full_kinematics_golden.csv).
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
    /// "kin<N>" token in its Firmware Revision. A stick on an earlier version still plays the modes
    /// whose stroke has not changed since (below).
    static let kinematicsVersion = 3

    /// The first kinematics version that played each mode's current stroke (firmware
    /// `KIN_PUTT_SINCE`, `KIN_FULL_SINCE`, `KIN_WEDGE_SINCE`). Each golden CSV's first line is its
    /// mode's value, so a version bump for one mode leaves the other's file, and its pin, unchanged.
    static let puttKinematicsSince = 2
    static let fullKinematicsSince = 3
    static let wedgeKinematicsSince = 3

    /// CENTER as the firmware holds it, a float32 (71.5 exactly), for the putt's reference arithmetic.
    private static let centerF = Float(ledCount - 1) / 2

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
    // Putt: every style leaves the ball at exactly the speed the downswing arrived with.
    //   0 pendulum   the downswing mirrored through the ball: it takes the downswing's time and
    //                comes to rest `reach` past the ball
    //   1 constant   holds impact speed all the way to the same finish, so it gets there sooner
    //   2 tour       the default: coasts through the ball at impact speed, then slows to rest
    //                `tourLengthFactor` × the backswing past it, taking `tourTimeFactor` × the
    //                downswing (`tourEase`). Length and time shrink together by `tourScale` when the
    //                finish would run off the strip, which keeps the exit speed; the finish then lands
    //                exactly on LED 0.
    // Full swing: the shaft turns B = min(90, S) degrees past the ball and holds there (LED 0 for a
    // swing that reached shaft parallel).
    //   0 and 2      the measured finish: the head leaves impact at rho times its arrival speed (the
    //                collision) and slows (`swingFollowEase`)
    //   1 constant   it leaves at its arrival speed and the shaft keeps that rate to the finish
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

    // MARK: Full swing (kinematics 3) — the club's on-plane angle beta, projected onto the strip
    //
    // beta is in degrees: 0 at address and impact, 90 the shaft parallel to the ground, 180 the shaft
    // pointing up. The top of the backswing is the swing length S (`Profile.swingDeg`). A lever on a
    // plane that contains the target line projects onto it as W sin(beta), W = 71.5 LEDs, so the
    // club's widest backward excursion lands on the strip end, LED 143, whatever the club.
    //
    //   backswing   beta = S E(s), E the putt's matched-deceleration ease with a top deceleration d
    //               that grows with the swing (`swingBackD`); drawn at CENTER + W p(beta)
    //   top         beta = S for topHoldMs
    //   downswing   beta = S (1 − H(s, r)), H uniform acceleration at release 0, the fit to elite full
    //               swings at release 100 (`swingDownEase`); drawn at CENTER + W p(beta) above shaft
    //               parallel and CENTER + W q(beta) at and below it (`swingProjectDown`)
    //   follow      the shaft turns B = min(90, S) past the ball (`throughPendulum` above); drawn at
    //               CENTER − W sin(beta), then held there
    //
    //   p(beta) = sin beta up to 90, A sin beta + (1 − A) past it (A = 0.68: the hands carry the head
    //             back over the ball); q(beta) = (1 − c) sin beta + c sin⁵ beta, where c is the
    //             release law (`swingC`): at impact the club turns faster than the arms.
    //
    // ARITHMETIC. The stroke's parameters (c, rho, kk, d, sigma) are float32 functions written in the
    // firmware's operation order, so the durations built from them (`followDurationMs`, `rollLegMs`)
    // are the stick's to the millisecond: Float operands, each operation rounded on its own (no fma,
    // no `addingProduct`, no Double intermediate), truncated with `Int(_:)`. The positions are Double
    // from those parameters, in the header's expression order, with Foundation's `sin` and π / 180,
    // as the web page draws them; sin⁵ is ((((x·x)·x)·x)·x) from one `sin`, never `pow`.

    /// The strip end's distance from the ball's centre, in LEDs: CENTER ± W are LED 143 and LED 0.
    static let swingW = Double(ledCount - 1) - center            // 71.5
    /// The arc past shaft parallel (the lever model's prior; no data tests it).
    static let swingA = 0.68
    private static let radPerDeg = Double.pi / 180
    /// Degrees per radian as the firmware holds it (`KIN_DEG_PER_RAD`), for the rolling approach's time.
    private static let degPerRadF: Float = 57.29578
    /// The release law at and past the driver's 268°. q(beta) keeps its speed peak at impact only
    /// while c < 1/5.
    static let swingCMax: Float = 0.192
    /// 2 − K, with K = 1.23 fitted to Healy's 0.07 s from contact to shaft parallel (5-iron).
    private static let followKD: Float = 0.77

    /// The swing length as every reader plays it (firmware `clampSwing`): 1...300, so a zero plays as 1.
    static func clampSwing(_ swingDeg: Int) -> Int { swingDeg.clamped(to: Param.swingDeg.clampRange) }

    /// The release law c(S), firmware `swingC`: 0 up to 181° (chips and pitches are one lever), 0.030
    /// at the pitching wedge's 247°, 0.087 at the 5-iron's 257°, 0.192 from the driver's 268° on, linear
    /// between. In Full swing the swing length stands for the club; in the Wedge shot every swing is a
    /// wedge, so c holds at 0.030 past 247°.
    static func swingC(_ S: Float, mode: Mode) -> Float {
        if S <= 181 { return 0 }
        if S < 247 { return 0.030 * ((S - 181) / 66) }
        if mode == .wedge { return 0.030 }
        if S < 257 { return 0.030 + 0.057 * ((S - 247) / 10) }
        if S < 268 { return 0.087 + 0.105 * ((S - 257) / 11) }
        return swingCMax
    }

    /// Head-speed retention through the collision, firmware `swingRho`: driver 0.68, pitching wedge
    /// and shorter 0.85, linear between; the Wedge shot keeps 0.85 for every swing.
    static func swingRho(_ S: Float, mode: Mode) -> Float {
        mode == .wedge ? 0.85 : (S <= 247 ? 0.85 : (S >= 268 ? 0.68 : 0.85 - 0.17 * ((S - 247) / 21)))
    }

    /// The downswing's impact angular rate over its average: 2 at release 0, 2.25 at release 1.
    static func swingSigma(_ release01: Float) -> Float { 2 + 0.25 * release01 }

    /// The follow-through's starting slope kk = 2 − 0.77 B / 90, firmware `swingFollowKK`.
    static func swingFollowKK(_ B: Float) -> Float { 2 - followKD * (B / 90) }

    /// The backswing's top deceleration d (units of S / T_b²), firmware `swingBackD`: 6 below 133°,
    /// rising through the pitching wedge's 9.40 at 247°, at most 12 (the ease's monotonic limit).
    static func swingBackD(_ S: Float) -> Float {
        S < 133 ? 6 : (S < 247 ? 6 + (S - 133) * (3.4 / 114) : Float.minimum(12, 9.40 + 0.095 * (S - 247)))
    }

    /// Downswing progress H(s, r) = s² + r (s³ (1 + 0.75 s − 0.75 s²) − s²), firmware `swingDownEase`.
    static func swingDownEase(_ s: Double, release01 r: Double) -> Double {
        let s2 = s * s
        return s2 + r * ((s2 * s) * ((1 + 0.75 * s) - 0.75 * s2) - s2)
    }

    /// Follow-through progress kk s + (1 − kk) s²: slope kk at impact, 2 − kk at the end.
    static func swingFollowEase(_ s: Double, kk: Double) -> Double { kk * s + (1 - kk) * (s * s) }

    /// p(beta): the backswing's and the top's projection onto the strip, firmware `swingProject`.
    static func swingProject(_ beta: Double) -> Double {
        let x = sin(beta * radPerDeg)
        return beta <= 90 ? x : swingA * x + (1 - swingA)
    }

    /// The downswing's projection: p above shaft parallel, q at and below it, firmware `swingProjectDown`.
    static func swingProjectDown(_ beta: Double, c: Double) -> Double {
        if beta > 90 { return swingProject(beta) }
        let x = sin(beta * radPerDeg)
        return (1 - c) * x + c * ((((x * x) * x) * x) * x)
    }

    /// The segment of the swing's cycle, firmware `SwingSeg`.
    enum SwingSegment: Sendable { case ready, leadIn, backswing, top, downswing, follow, hold }

    /// Where the swing is at one instant: the segment and the club angle there (the angle past the
    /// ball in `follow` and `hold`; 0 in `ready` and `leadIn`).
    struct SwingPhase: Equatable, Sendable {
        let segment: SwingSegment
        let beta: Double
    }

    /// The swing's one segment walk, firmware `fullPhaseAt`, at `u` ms into the cycle. `followMs` is
    /// `followDurationMs` for this profile, mode and `g.throughMode`. Position, direction and level
    /// all read it, so they cannot disagree about where a segment ends. Every division is behind a
    /// `t < T` test with t ≥ 0, so a zero duration is skipped, never divided by.
    static func fullPhase(atMs u: Double, _ p: Profile, _ g: GlobalSettings, followMs fd: Int) -> SwingPhase {
        let S = Double(clampSwing(p.swingDeg))
        let getReady = Double(g.getReadyMs)
        if inLeadIn(ms: u, leadIn: leadInMs(leg: swingRollLegMs(p), g), g) { return SwingPhase(segment: .leadIn, beta: 0) }
        if u < getReady { return SwingPhase(segment: .ready, beta: 0) }
        var t = u - getReady
        let back = Double(p.backswingMs)
        if t < back {
            let s = t / back
            let progress = g.startMode == startRolling ? rollEase(s)
                                                       : puttBackEase(s, topDecel: Double(swingBackD(Float(S))))
            return SwingPhase(segment: .backswing, beta: S * progress)
        }
        t -= back
        let top = Double(p.topHoldMs)
        if t < top { return SwingPhase(segment: .top, beta: S) }
        t -= top
        let down = Double(p.downswingMs)
        if t < down {
            return SwingPhase(segment: .downswing, beta: S * (1 - swingDownEase(t / down, release01: Double(p.release) / 100)))
        }
        t -= down
        let B = min(90, S)
        if t < Double(fd) {
            let s = t / Double(fd)
            let progress = g.throughMode == throughConstant ? s : swingFollowEase(s, kk: Double(swingFollowKK(Float(B))))
            return SwingPhase(segment: .follow, beta: B * progress)
        }
        return SwingPhase(segment: .hold, beta: fd > 0 ? B : 0)          // follow-through off: held on the ball
    }

    /// The swing's head position as an LED index (0...143) at `u` ms, firmware `fullPositionAt`.
    static func fullPosition(atMs u: Double, _ p: Profile, _ g: GlobalSettings, mode: Mode, followMs fd: Int) -> Double {
        let phase = fullPhase(atMs: u, p, g, followMs: fd)
        switch phase.segment {
        case .leadIn:                         // steady from LED 0, meeting the ball as the backswing starts
            return center - swingW * ((Double(g.getReadyMs) - u) / Double(swingRollLegMs(p)))
        case .backswing, .top:
            return center + swingW * swingProject(phase.beta)
        case .downswing:
            let c = Double(swingC(Float(clampSwing(p.swingDeg)), mode: mode))
            return center + swingW * swingProjectDown(phase.beta, c: c)
        case .follow, .hold:
            return center - swingW * sin(phase.beta * radPerDeg)
        case .ready:
            return center
        }
    }

    /// The swing's travel direction for a phase, firmware `swingDirOf`: p rises with beta below 90°
    /// and above 270° and falls between, so the sign follows beta's quadrant; at exactly 90° or 270°
    /// it is the direction about to be taken.
    static func swingDirection(_ phase: SwingPhase) -> Int {
        switch phase.segment {
        case .leadIn:    return 1
        case .backswing: return (phase.beta < 90 || phase.beta >= 270) ? 1 : -1
        case .downswing: return (phase.beta <= 90 || phase.beta > 270) ? -1 : 1
        case .follow:    return -1
        case .ready, .top, .hold: return 0
        }
    }

    /// The swing's follow-through in whole ms, firmware `followDurFor` in a swing mode. The shaft
    /// arrives at omega = sigma S / T_d and turns B = min(90, S) after impact; the head arrives at
    /// (1 − c) omega W.
    ///     measured (0, 2)   leaves at rho (1 − c) omega, eases with slope kk:  kk B T_d / (rho (1 − c) sigma S)
    ///     constant (1)      keeps (1 − c) omega:                                  B T_d / ((1 − c) sigma S)
    /// Reference arithmetic; `Float.minimum` is the firmware's `fminf`.
    private static func swingFollowDurationMs(_ p: Profile, mode: Mode, throughMode: Int) -> Int {
        let S = Float(clampSwing(p.swingDeg)), B = Float.minimum(90, S)
        let release01 = Float(p.release) / 100
        let sigma = swingSigma(release01), oneMinusC = 1 - swingC(S, mode: mode)
        let num: Float, den: Float
        if throughMode == throughConstant {
            num = B * Float(p.downswingMs)
            den = (oneMinusC * sigma) * S
        } else {
            let rho = swingRho(S, mode: mode), kk = swingFollowKK(B)
            num = (kk * B) * Float(p.downswingMs)
            den = ((rho * oneMinusC) * sigma) * S
        }
        return Int(num / den)
    }

    /// The rolling start's approach in the swing modes, firmware `swingRollLegMs`: it holds the speed
    /// the rolling backswing leaves the ball with, S / T_b degrees per ms, so it takes T_b (180 / π) / S
    /// ms from LED 0 (286478 ms at S 1, T_b 5000). Reference arithmetic.
    static func swingRollLegMs(_ p: Profile) -> Int {
        max(1, Int((Float(p.backswingMs) * degPerRadF) / Float(clampSwing(p.swingDeg))))
    }

    /// The LED the top of a full swing of `swingDeg` projects onto, on the ball's LED for S 207-208.
    static func swingTopLed(_ swingDeg: Int) -> Int {
        Int((center + swingW * swingProject(Double(clampSwing(swingDeg)))).rounded())
    }

    /// The top of the backswing's LED, where the amber marker goes, firmware `amberIdxFor`. Full
    /// swing: where the swing length lands; a top that rounds onto the ball's LED (S 207-208) moves
    /// one LED away from the target, so the ball stays green. Putt: the reach behind the ball.
    static func amberLed(_ p: Profile, mode: Mode) -> Int {
        switch mode {
        case .putt:
            return Int((center + Double(p.reachLeds)).rounded())
        case .full, .wedge:
            let ball = Int(center.rounded()), top = swingTopLed(p.swingDeg)
            return top == ball ? ball + 1 : top
        }
    }

    // MARK: Time units

    private static func sec(_ ms: Int) -> Double { Double(ms) / 1000.0 }

    /// A cycle time in milliseconds, to the nanosecond, so that a whole millisecond given in seconds
    /// (0.33 for 330 ms) compares as the whole number the stick compares.
    private static func ms(_ t: TimeInterval) -> Double { (t * 1e9).rounded() / 1e6 }

    /// `t` wrapped into one cycle, in seconds; nil for an empty cycle.
    private static func wrapped(_ t: TimeInterval, _ s: TempoSettings) -> TimeInterval? {
        let cycle = cycleDuration(s)
        guard cycle > 0 else { return nil }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }
        return tt
    }

    // MARK: Rolling start (…0018) — how the comet arrives for the backswing
    //
    // With a rolling start the backswing's progress becomes rollEase(s) = s + s² − s³: it leaves the
    // green dot at the speed of its first leg's average and slows to rest at the top. For the putt
    // that leg is the whole backswing over the reach; for the full swing it is the club angle, which
    // leaves the ball at S / T_b degrees per ms. The comet approaches from the target side at exactly
    // that speed, held constant, so it rolls through the dot with no pause and no change of speed:
    // from the reach away (putt, taking one backswing) or from LED 0 (full swing, `swingRollLegMs`).
    // The approach overlays the end of the get-ready countdown and never lengthens the cycle; a
    // shorter countdown shows only the last part of it.

    /// 0 = standing: the comet appears on the ball as the backswing begins. 1 = rolling: it first
    /// rolls in from the target side and straight through the ball without stopping.
    static let startRolling = 1

    /// Progress 0…1 of the backswing with a rolling start: it leaves the ball already moving (slope
    /// 1) and slows to rest at the top (slope 0). Firmware `rollEase`.
    static func rollEase(_ p: Double) -> Double { p + p * p - p * p * p }

    private static func isRolling(_ s: TempoSettings) -> Bool { s.global.startMode == startRolling }

    /// The approach's time in whole milliseconds — firmware `rollLegMs`, truncation included: the
    /// whole backswing for a putt, `swingRollLegMs` for a full swing.
    static func rollLegMs(_ s: TempoSettings) -> Int {
        s.mode.isSwing ? swingRollLegMs(s.active) : s.active.backswingMs
    }

    /// The distance the approach covers, in LEDs: the putt's reach, or centre to LED 0.
    static func rollLegLeds(_ s: TempoSettings) -> Double {
        s.mode.isSwing ? swingW : Double(s.active.reachLeds)
    }

    /// How long before the backswing the rolling-start comet is on its way in, in whole
    /// milliseconds — firmware `leadInMs`: the whole approach, clipped to the get-ready countdown
    /// it overlays.
    static func leadInMs(_ s: TempoSettings) -> Int { leadInMs(leg: rollLegMs(s), s.global) }

    private static func leadInMs(leg: Int, _ g: GlobalSettings) -> Int {
        g.startMode == startRolling ? min(leg, g.getReadyMs) : 0
    }

    /// `leadInMs` in seconds.
    static func leadInDuration(_ s: TempoSettings) -> TimeInterval { sec(leadInMs(s)) }

    /// Firmware `inLeadIn`, `u < getReadyMs && (getReadyMs − u) <= leadInMs`, at `u` ms into the cycle.
    private static func inLeadIn(ms u: Double, leadIn: Int, _ g: GlobalSettings) -> Bool {
        let getReady = Double(g.getReadyMs)
        return u < getReady && getReady - u <= Double(leadIn)
    }

    /// True while the rolling-start comet is approaching the ball, for a time already wrapped
    /// into one cycle.
    private static func inLeadIn(_ tt: TimeInterval, _ s: TempoSettings) -> Bool {
        inLeadIn(ms: ms(tt), leadIn: leadInMs(s), s.global)
    }

    /// True while the rolling-start comet is approaching the ball at cycle time `t`. The comet
    /// travels toward the backswing side throughout, which callers drawing a tail need to know
    /// from here: a finite difference is wrong at the instant the approach begins.
    static func isLeadIn(at t: TimeInterval, _ s: TempoSettings) -> Bool {
        guard let tt = wrapped(t, s) else { return false }
        return inLeadIn(tt, s)
    }

    /// Follow-through duration in whole milliseconds — firmware `followDurMs`, truncation included.
    ///
    /// The speed the comet leaves impact with is fixed by the speed it arrived with: all of it for
    /// the putt (no hitch at the ball) and in the full swing's constant style, rho times it in the
    /// full swing's measured finish (the collision). So the time follows from the downswing rather
    /// than being a setting:
    ///
    ///     putt (the whole downswing arrives at impact, slope sigma = 2 + 2·release):
    ///       pendulum   followDur = downswing                         finish = reach
    ///       constant   followDur = downswing / sigma                 finish = reach
    ///       tour       followDur = (downswing × 1.59) × tourScale    finish = tourFinishLeds
    ///     full swing (`swingFollowDurationMs`):
    ///       measured (pendulum, tour)   kk B T_d / (rho (1 − c) sigma S)    finish = B past the ball
    ///       constant                    B T_d / ((1 − c) sigma S)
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
        case .full, .wedge:
            ms = swingFollowDurationMs(p, mode: mode, throughMode: throughMode)
        }
        return max(1, ms)
    }

    /// The animated stroke in whole milliseconds, excluding get-ready / hold / rest. The top pause
    /// is a full-swing segment: the putt never plays one, so it is not in the putt's stroke.
    static func strokeMs(_ s: TempoSettings) -> Int {
        let p = s.active
        let top = s.mode.isSwing ? p.topHoldMs : 0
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

    // MARK: Position, direction, level

    /// Normalized comet offset at cycle time `t` (seconds). Loops over `cycleDuration`.
    static func position(at t: TimeInterval, _ s: TempoSettings) -> Double {
        guard let tt = wrapped(t, s) else { return 0 }
        if s.mode.isSwing {
            let led = fullPosition(atMs: ms(tt), s.active, s.global, mode: s.mode, followMs: followDurationMs(s))
            return (led - center) / half
        }
        let getReady = sec(s.global.getReadyMs)
        // Lead-in: a steady approach at the speed the rolling backswing leaves the green dot with.
        if inLeadIn(tt, s) {
            let leg = rollLegMs(s)
            guard leg > 0 else { return 0 }
            return -(rollLegLeds(s) / half) * ((Double(s.global.getReadyMs) - ms(tt)) / Double(leg))
        }
        if tt < getReady { return 0 }                // get-ready countdown: comet rests at center
        return puttOffset(tt - getReady, s)
    }

    /// Travel direction at cycle time `t`, firmware `strokeDirAt`: +1 toward LED 143 (away from the
    /// target), −1 toward LED 0, 0 still. Read from the segment, not from a frame difference, so it is
    /// definite at the cycle start, on boundaries and at turnarounds.
    static func strokeDir(at t: TimeInterval, _ s: TempoSettings) -> Int {
        guard let tt = wrapped(t, s) else { return 0 }
        var u = ms(tt)
        if s.mode.isSwing { return swingDirection(fullPhase(atMs: u, s.active, s.global, followMs: followDurationMs(s))) }
        if inLeadIn(tt, s) { return 1 }                       // approaching in the backswing direction
        let p = s.active
        if u < Double(s.global.getReadyMs) { return 0 }
        u -= Double(s.global.getReadyMs)
        if u < Double(p.backswingMs) { return 1 }
        u -= Double(p.backswingMs)
        if u < Double(p.downswingMs) { return -1 }
        u -= Double(p.downswingMs)
        return u < Double(followDurationMs(s)) ? -1 : 0
    }

    /// The comet's brightness 0...255 at cycle time `t`, firmware `cometLevelAt`: `dim` while the club
    /// is above shaft parallel (backswing, top and downswing with beta > 90°), full in the hitting
    /// zone and everywhere in the putt.
    static func cometLevel(at t: TimeInterval, _ s: TempoSettings, dim: Int) -> Int {
        guard s.mode.isSwing, let tt = wrapped(t, s) else { return 255 }
        let phase = fullPhase(atMs: ms(tt), s.active, s.global, followMs: followDurationMs(s))
        let club = phase.segment == .backswing || phase.segment == .top || phase.segment == .downswing
        return club && phase.beta > 90 ? dim : 255
    }

    /// The top flash at cycle time `t`, firmware `topFlashAt`: lit for `flashMs` from the instant the
    /// backswing reaches the top, in the full swing; never when `flashMs` is 0.
    static func topFlash(at t: TimeInterval, _ s: TempoSettings, flashMs: Int) -> Bool {
        guard s.mode.isSwing, flashMs > 0, let tt = wrapped(t, s) else { return false }
        let u = ms(tt), top = Double(s.global.getReadyMs + s.active.backswingMs)
        return u >= top && u < top + Double(flashMs)
    }

    /// Normalized [lo, hi] the comet should be clipped to at cycle time `t`, mirroring the
    /// firmware's per-segment bounding. Putt: the backswing emerges from impact and parks at the
    /// amber; the through-stroke flows through impact out to the finish. Full swing: the whole strip,
    /// LED 0...143, since its path crosses the ball both ways.
    static func cometBounds(at t: TimeInterval, _ s: TempoSettings) -> (lo: Double, hi: Double) {
        guard let tt = wrapped(t, s) else { return (0, 0) }
        let strip = (lo: (0.0 - center) / half, hi: (Double(ledCount - 1) - center) / half)
        // The approach comes in over the rails from the far side, so nothing clips it either.
        if s.mode.isSwing || inLeadIn(tt, s) { return strip }
        let getReady = sec(s.global.getReadyMs)
        let reachN = Double(s.active.reachLeds) / half
        if tt < getReady { return (0, reachN) }                     // countdown / backswing origin
        let ts = tt - getReady
        if ts < sec(s.active.backswingMs) { return (0, reachN) }    // backswing [impact, amber]
        return (-puttFinishLeds(s) / half, reachN)                  // through-stroke envelope, out to the finish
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
}
