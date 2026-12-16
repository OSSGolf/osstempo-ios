//
//  StripGeometry.swift
//  OSSTempo
//
//  Where an LED index becomes a position along the drawn strip — and where the 180° flip
//  happens on screen. Extracted from the SwiftUI Canvas for the same reason VisualizerModel
//  was: all of it is layout arithmetic with exact expected answers, so it belongs in a pure
//  value type the tests can drive directly, leaving StripView a thin renderer.
//
//  It deliberately owns the COMPOSED results (`cometDots`, `reachLed`), not just the mapping.
//  The three ways a mirrored strip breaks are all choices made at the composition step, not in
//  the mapping itself, so pinning only `xFrac` would pin them in the wrong layer:
//    - the trail must be built in LED space, or it draws ahead of the head once mirrored;
//    - the clip bounds must stay ordered, or the comet vanishes outright;
//    - the forward and inverse mappings must be applied together, or a mirrored reach drag
//      jumps to the mirror index and clamps to minimum reach on first movement.
//
//  In the swing modes it also owns the stick's own frame composition (`sweptSpan`, the firmware's
//  drawSweep: the head on the stick's 8 ms frame grid, the streak it leaves, and the dim above shaft
//  parallel) and the amber drag's inverse of the swing projection (docs/swing-model.md 3.6, 3.9).
//
//  The firmware mirrors absolute indices (i → 143-i, reflecting about CENTER = 71.5). This
//  mirrors the signed offset-from-centre the app draws in (d → -d), which is the same
//  reflection expressed in the app's coordinate space. The two differ by half an LED, in
//  opposite directions per orientation — about two screen points, below the visible
//  threshold, and deliberately not chased: the on-screen strip is an illustration, not a
//  pixel-parity mirror of the hardware (DESIGN.md §8.4).
//

import Foundation

nonisolated struct StripGeometry: Equatable, Sendable {
    /// True when the physical stick is running mirrored end-for-end, so the drawn strip
    /// must match what the user is actually looking at.
    let flipped: Bool

    private static let span = Double(StrokeKinematics.ledCount - 1)   // 143 LED steps end to end

    init(flipped: Bool) { self.flipped = flipped }

    // MARK: Mapping

    /// Signed LED offset from centre → fraction of the strip's width (0…1).
    func xFrac(ledFromCenter d: Double) -> Double {
        0.5 + (flipped ? -d : d) / Self.span
    }

    /// The exact inverse of `xFrac`.
    func ledFromCenter(xFrac x: Double) -> Double {
        let d = (x - 0.5) * Self.span
        return flipped ? -d : d
    }

    /// A point position on the strip → the reach value a drag there means, clamped to range.
    /// Goes through `ledFromCenter` so it can never drift out of step with the drawn handle.
    func reachLed(fromX x: Double, width: Double, fallback: Int) -> Int {
        guard width > 0 else { return fallback }
        return Int(ledFromCenter(xFrac: x / width).rounded()).clamped(to: Param.reachLeds.clampRange)
    }

    /// Where the amber reach handle is drawn, as a fraction of the strip's width.
    func handleXFrac(reachLeds: Int) -> Double { xFrac(ledFromCenter: Double(reachLeds)) }

    // MARK: The strip's handle: the putt's reach, or a swing mode's swing length

    /// What the hero strip's amber handle sets: the putt's reach, or the swing modes' swing length.
    static func handleParam(_ s: TempoSettings) -> Param { s.mode.isSwing ? .swingDeg : .reachLeds }

    /// Where the handle is drawn, as a fraction of the strip's width: on the putt's reach, or on the
    /// swing modes' amber dot.
    func handleXFrac(_ s: TempoSettings) -> Double {
        s.mode.isSwing ? handleXFrac(amberLed: VisualizerModel.amberLed(s)) : handleXFrac(reachLeds: s.active.reachLeds)
    }

    /// False when the handle cannot be dragged: a swing past 270 degrees, which the slider sets.
    static func handleDraggable(_ s: TempoSettings) -> Bool {
        !s.mode.isSwing || swingDragAllowed(swingDeg: s.active.swingDeg)
    }

    /// What a drag at `x` means for the handle: the reach, or the swing length on the branch the drag
    /// started on (`dragsAboveShaftParallel`, fixed at its start). `fallback` at zero width.
    func handleValue(fromX x: Double, width: Double, _ s: TempoSettings, aboveShaftParallel high: Bool) -> Int {
        s.mode.isSwing
            ? swingDeg(fromX: x, width: width, aboveShaftParallel: high, fallback: s.active.swingDeg)
            : reachLed(fromX: x, width: width, fallback: s.active.reachLeds)
    }

    /// VoiceOver's step on the handle: the reach by 1 LED, the swing length by 5 degrees, each
    /// clamped to its range (from 268 the swing steps never land exactly on 90 or 300; the slider does).
    static func handleStep(_ s: TempoSettings, up: Bool) -> Int {
        let p = handleParam(s), step = p == .swingDeg ? 5 : 1
        let now = s.active.value(for: p) ?? 0
        return (up ? now + step : now - step).clamped(to: p.clampRange)
    }

    // MARK: The swing modes' amber drag

    /// The ball's LED. Marker dots are drawn at `LED − ball` from the centre (`VisualizerModel`), so
    /// the swing handle and its drag read the strip the same way the amber dot is drawn.
    private static let ballLed = StrokeKinematics.ledCount / 2              // 72
    private static let degPerRad = 180 / Double.pi

    /// Where the amber handle is drawn in a swing mode: on the amber dot (`VisualizerModel.amberLed`).
    func handleXFrac(amberLed: Int) -> Double { xFrac(ledFromCenter: Double(amberLed - Self.ballLed)) }

    /// Which branch a swing drag moves on, fixed when it starts: the amber's LED is one-to-one with the
    /// swing length on 90...270 and on 1...90, so a drag starting at a swing of at least shaft parallel
    /// stays above it, and one starting below stays below.
    static func dragsAboveShaftParallel(swingDeg: Int) -> Bool { swingDeg >= 90 }

    /// False past 270 degrees, where no amber position belongs to the swing (the slider sets those).
    static func swingDragAllowed(swingDeg: Int) -> Bool { swingDeg <= 270 }

    /// The swing length whose top lands on LED `led` (0...143), on the drag's branch: above shaft
    /// parallel, beta = 180 − asin((p − (1 − A)) / A), else beta = asin(p), with p = (led − 71.5) / 71.5.
    /// The argument is clamped before `asin` (past ±1 it is NaN, and rounding NaN to an Int traps),
    /// and the result to the branch, then rounded to whole degrees. The web page's `swingFromDragLed`.
    static func swingDeg(topLed led: Int, aboveShaftParallel high: Bool) -> Int {
        let p = (Double(led) - StrokeKinematics.center) / StrokeKinematics.swingW
        let a = StrokeKinematics.swingA
        if high {
            let beta = 180 - asin(((p - (1 - a)) / a).clamped(to: -1...1)) * degPerRad
            return Int(beta.clamped(to: 90...270).rounded())
        }
        return Int((asin(p.clamped(to: 0...1)) * degPerRad).clamped(to: 1...90).rounded())
    }

    /// A point position on the strip → the swing length a drag there means, on the drag's branch.
    /// Goes through `ledFromCenter` and the amber dot's offset, so it reads the strip as the handle
    /// is drawn, in either orientation.
    func swingDeg(fromX x: Double, width: Double, aboveShaftParallel high: Bool, fallback: Int) -> Int {
        guard width > 0 else { return fallback }
        let led = Int((ledFromCenter(xFrac: x / width) + Double(Self.ballLed)).rounded())
            .clamped(to: 0...(StrokeKinematics.ledCount - 1))
        return Self.swingDeg(topLed: led, aboveShaftParallel: high)
    }

    // MARK: The comet

    /// One drawn dot of the comet, in the strip's own point space.
    struct DrawnDot: Equatable, Sendable {
        var x: Double
        var radius: Double
        var opacity: Double
    }

    /// Firmware older than the tail setting (…0015) draws a fixed tail of this many LEDs.
    static let legacyTailLeds = 6
    private static let tailSpacingLeds = 1.2                // trailing dot pitch, in LEDs

    /// How many dots trail the head for a tail of `tailLeds` LEDs. 0 LEDs is 0 dots: head only.
    static func trailingDots(tailLeds: Int) -> Int {
        Int((Double(max(tailLeds, 0)) / tailSpacingLeds).rounded())
    }

    /// The comet — head plus fading tail — for a strip `width` points wide at cycle time
    /// `elapsed`, already mapped to point positions and clipped to the active segment.
    ///
    /// Every intermediate is in LED space and only the final positions are mapped, which is what
    /// makes it flip-safe: `dir` is produced by the kinematics in LED space, and `cometBounds`
    /// guarantees `lo ≤ hi` there, so the tail trails the head and the clip admits it in either
    /// orientation. Doing any of this in point space inverts one or the other when mirrored.
    ///
    /// Returns an empty array during the get-ready countdown, when there is no comet to draw,
    /// except for the rolling-start approach at its end (…0018).
    ///
    /// `tailLeds` is the stick's tail length (…0015). It is a parameter rather than read from `s`
    /// because the caller knows something `s` does not: a stick without that setting draws its
    /// fixed legacy tail whatever the app's saved value says.
    ///
    /// In a swing mode the head is the stick's (`sweptSpan`): at the frame's grid time, travelling as
    /// the segment says, and with the head and the whole tail at the head's level, since the tail is
    /// drawn behind the head in the same instant. There is no comet in the rest gap, as on the stick.
    func cometDots(at elapsed: TimeInterval, _ s: TempoSettings, tailLeds: Int, width: Double) -> [DrawnDot] {
        if s.mode.isSwing {
            guard let sweep = Self.sweptSpan(from: elapsed, to: elapsed, s) else { return [] }
            return cometDots(sweep, tailLeds: tailLeds, width: width)
        }
        let cycle = StrokeKinematics.cycleDuration(s)
        let tt = cycle > 0 ? elapsed.truncatingRemainder(dividingBy: cycle) : 0
        let leadIn = StrokeKinematics.isLeadIn(at: elapsed, s)
        guard leadIn || tt >= StrokeKinematics.getReadyDuration(s) else { return [] }

        let half = StrokeKinematics.half
        let head = StrokeKinematics.position(at: elapsed, s) * half
        let prev = StrokeKinematics.position(at: elapsed - 0.02, s) * half
        // The approach always travels toward the backswing side. Comparing with 20 ms ago is
        // wrong as it begins: before it, the comet was resting on the ball, ahead of where it enters.
        let dir: Double = leadIn || head >= prev ? 1 : -1
        let b = StrokeKinematics.cometBounds(at: elapsed, s)
        return dots(head: head, dir: dir, strength: 1, lo: b.lo * half, hi: b.hi * half, tailLeds: tailLeds, width: width)
    }

    /// A swing mode's head and tail for a sweep already computed for the instant drawn: the whole tail
    /// at the head's level, trailing opposite its travel (a still head trails as the firmware's does,
    /// toward LED 0), over the whole strip.
    func cometDots(_ sweep: Sweep, tailLeds: Int, width: Double) -> [DrawnDot] {
        let c = StrokeKinematics.center
        return dots(head: sweep.headLed - c, dir: sweep.dir < 0 ? -1 : 1, strength: Self.cometOpacity(level: sweep.level),
                    lo: -c, hi: Double(StrokeKinematics.ledCount - 1) - c, tailLeds: tailLeds, width: width)
    }

    /// The head at `head` LEDs from the centre and its tail behind it (opposite `dir`), clipped to
    /// `lo...hi` (from the centre), every dot's opacity scaled by `strength`.
    private func dots(head: Double, dir: Double, strength: Double, lo: Double, hi: Double,
                      tailLeds: Int, width: Double) -> [DrawnDot] {
        let tolerance = Self.slopLeds(width: width)         // the old code's one-point clip slop

        // k = 0 is the head; 1…trailing fade linearly down to a small faint dot at the tail's end.
        // (At the legacy 6 LEDs this is exactly the old fixed taper: 0.45 pt and 0.16 per dot.)
        let trailing = Self.trailingDots(tailLeds: tailLeds)
        var dots: [DrawnDot] = []
        dots.reserveCapacity(trailing + 1)
        for k in 0...trailing {
            let led = head - dir * Double(k) * Self.tailSpacingLeds
            guard led >= lo - tolerance, led <= hi + tolerance else { continue }
            let fade = trailing > 0 ? Double(k) / Double(trailing) : 0
            dots.append(DrawnDot(x: width * xFrac(ledFromCenter: led),
                                 radius: 3.5 - 2.25 * fade,
                                 opacity: strength * (1 - 0.8 * fade)))
        }
        return dots
    }

    // MARK: The swing modes' swept span (firmware `drawSweep`, frame_compose.h)

    /// The stick composes a swing frame every `frameMs` ms (firmware `FRAME_MS`), and a swing frame is
    /// a function of its grid time alone. The preview draws each displayed instant at that grid time,
    /// with the head where the stick's frame has it; its swept span covers the time since the last
    /// displayed frame (16-24 ms at 60 Hz, as on the web page) where the stick's covers 8.
    static let frameMs = 8
    /// The longest span a preview draws (firmware `SWEEP_MAX_MS`): after a stalled or resumed view it
    /// covers at most this many ms, never a full-strip streak.
    static let sweepMaxMs = 34
    /// The comet's level, of 255, while the club is above shaft parallel (firmware `COMET_DIM`, the
    /// normal build's value until the bench trial decides).
    static let cometDim = 96
    /// The radius of a swept-span dot, smaller than the head's 3.5.
    static let spanDotRadius = 2.5

    /// A drawn opacity for a comet level 0...255.
    static func cometOpacity(level: Int) -> Double { Double(level) / 255 }

    /// The swing modes' comet at one displayed instant: the head and the span behind it.
    struct Sweep: Equatable, Sendable {
        /// Strip LEDs `lo...hi` (absolute, 0...143) lit at `level` (0...255), one 1 ms segment of the span.
        struct Segment: Equatable, Sendable {
            let lo: Int
            let hi: Int
            let level: Int
        }
        let frameMs: Int               // the stick frame drawn: grid(now), ms into the cycle
        let spanMs: Int                // N, the ms behind it the span may cover (8...34)
        let headLed: Double            // absolute LED, fractional, at `frameMs`
        let dir: Int                   // +1 toward LED 143, −1 toward LED 0, 0 still (`strokeDir`)
        let level: Int                 // the head's level, which its tail is drawn at too
        let span: [Segment]            // from the head backwards; empty when the head is slow
    }

    /// Firmware `drawSweep` for the instants `from` and `to` (the previous displayed time and now, in
    /// seconds of the animation's clock): the head at the stick frame `to` falls in and the strip LEDs
    /// it crossed since `from`, sampled every 1 ms back from the head and cut at `sweepMaxMs`.
    ///   - qTo = grid(u), qFrom = grid(u − (to − from)), at most qTo − 8 and at least qTo − 34, with
    ///     u the cycle time of `to`; N = qTo − qFrom. A displayed pair across the cycle's wrap still
    ///     covers its interval, and one whose clock restarted (`from` after `to`) covers 8 ms.
    ///   - Sample j (0...N) is at qTo − j ms, clamped to the comet's first appearance, never skipped.
    ///   - From the head back, segment j joins samples j − 1 and j and is kept while it spans at least
    ///     one LED; the first slower one ends the span. It lights floor(min)...floor(max) at
    ///     255 (N + 1 − j) / (N + 1), scaled by the comet's level at sample j, in integers.
    /// Nil outside the swing modes, and when the stick draws no comet: the countdown (bar the rolling
    /// start's approach), read at the frame's grid time, and the rest gap, which the stick enters on
    /// the clock itself.
    static func sweptSpan(from: TimeInterval, to: TimeInterval, _ s: TempoSettings, dim: Int = cometDim) -> Sweep? {
        guard s.mode.isSwing, let uNs = cycleNs(at: to, s) else { return nil }
        // The grid in whole nanoseconds, so a displayed time on a frame boundary is on it exactly.
        let msNs: Int64 = 1_000_000, frameNs = Int64(frameMs) * msNs
        let qToNs = uNs / frameNs * frameNs
        let fromNs = uNs - Int64(((to - from) * 1e9).rounded())
        let gridFromNs = (fromNs >= 0 ? fromNs / frameNs : (fromNs - frameNs + 1) / frameNs) * frameNs
        let qFromNs = max(min(gridFromNs, qToNs - frameNs), qToNs - Int64(sweepMaxMs) * msNs)
        let qTo = Double(qToNs / msNs), n = Int((qToNs - qFromNs) / msNs)

        let getReady = Double(s.global.getReadyMs)
        let moving = StrokeKinematics.isLeadIn(at: qTo / 1000, s) || qTo >= getReady
        guard moving, uNs < Int64(StrokeKinematics.cycleMs(s)) * msNs else { return nil }
        let appear = getReady - Double(StrokeKinematics.leadInMs(s))
        let t0 = max(qTo, appear)

        let last = StrokeKinematics.ledCount - 1
        let head = position(atMs: t0, s)
        var span: [Sweep.Segment] = []
        var qPrev = head
        for j in stride(from: 1, through: n, by: 1) {
            let tj = max(qTo - Double(j), appear)
            let qj = position(atMs: tj, s)
            if abs(qPrev - qj) < 1 { break }                        // the first slow segment ends the span
            let lo = Int(min(qPrev, qj).rounded(.down)).clamped(to: 0...last)
            let hi = Int(max(qPrev, qj).rounded(.down)).clamped(to: 0...last)
            let l = 255 * (n + 1 - j) / (n + 1)
            span.append(Sweep.Segment(lo: lo, hi: hi, level: l * StrokeKinematics.cometLevel(at: tj / 1000, s, dim: dim) / 255))
            qPrev = qj
        }
        return Sweep(frameMs: Int(qTo), spanMs: n, headLed: head, dir: StrokeKinematics.strokeDir(at: t0 / 1000, s),
                     level: StrokeKinematics.cometLevel(at: t0 / 1000, s, dim: dim), span: span)
    }

    /// The span as drawn dots, one per lit LED at the brightest segment covering it (the stick
    /// combines segments by maximum), in LED order. An LED's dot sits where the comet's head is drawn
    /// when it is on that LED (`LED − 71.5` from the centre).
    func spanDots(_ sweep: Sweep, width: Double) -> [DrawnDot] {
        guard let lo = sweep.span.map(\.lo).min(), let hi = sweep.span.map(\.hi).max() else { return [] }
        var levels = [Int](repeating: 0, count: hi - lo + 1)
        for seg in sweep.span {
            for i in seg.lo...seg.hi { levels[i - lo] = max(levels[i - lo], seg.level) }
        }
        return levels.enumerated().map { k, level in
            DrawnDot(x: width * xFrac(ledFromCenter: Double(lo + k) - StrokeKinematics.center),
                     radius: Self.spanDotRadius, opacity: Self.cometOpacity(level: level))
        }
    }

    /// Cycle time in whole nanoseconds of the animation's clock `t`, wrapped into one cycle; nil for an
    /// empty cycle.
    private static func cycleNs(at t: TimeInterval, _ s: TempoSettings) -> Int64? {
        let cycle = StrokeKinematics.cycleDuration(s)
        guard cycle > 0 else { return nil }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }
        return Int64((tt * 1e9).rounded())
    }

    /// The swing's head as an absolute LED at `u` ms (`StrokeKinematics.fullPosition`).
    private static func position(atMs u: Double, _ s: TempoSettings) -> Double {
        StrokeKinematics.fullPosition(atMs: u, s.active, s.global, mode: s.mode,
                                      followMs: StrokeKinematics.followDurationMs(s))
    }

    /// A one-point clip slop expressed in LEDs, for a strip drawn `width` points wide.
    /// Returns 0 at zero width (first layout) rather than an infinity that would defeat the clip.
    static func slopLeds(width: Double) -> Double {
        width > 0 ? span / width : 0
    }
}
