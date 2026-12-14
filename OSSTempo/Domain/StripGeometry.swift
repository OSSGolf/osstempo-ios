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
    func cometDots(at elapsed: TimeInterval, _ s: TempoSettings, tailLeds: Int, width: Double) -> [DrawnDot] {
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
        let lo = b.lo * half, hi = b.hi * half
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
                                 opacity: 1 - 0.8 * fade))
        }
        return dots
    }

    /// A one-point clip slop expressed in LEDs, for a strip drawn `width` points wide.
    /// Returns 0 at zero width (first layout) rather than an infinity that would defeat the clip.
    static func slopLeds(width: Double) -> Double {
        width > 0 ? span / width : 0
    }
}
