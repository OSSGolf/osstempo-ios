//
//  StripGeometry.swift
//  OSSTempo
//
//  Where an LED index becomes a position along the drawn strip — and where the 180° flip
//  happens on screen. Extracted from the SwiftUI Canvas for the same reason VisualizerModel
//  was: all of it is layout arithmetic with exact expected answers, so it belongs in a pure
//  value type the tests can drive directly, leaving StripView a thin renderer.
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

    static let ledCount = StrokeKinematics.ledCount
    private static let span = Double(ledCount - 1)          // 143 LED steps end to end

    init(flipped: Bool = false) { self.flipped = flipped }

    /// Signed LED offset from centre → fraction of the strip's width (0…1).
    func xFrac(ledFromCenter d: Double) -> Double {
        0.5 + (flipped ? -d : d) / Self.span
    }

    /// The exact inverse of `xFrac`. Kept here, next to it, because the two drifting apart is
    /// precisely the bug: the handle would be drawn mirrored while a drag read it unmirrored,
    /// so the first movement of every flipped drag would jump the value to its negation and
    /// clamp to minimum reach.
    func ledFromCenter(xFrac x: Double) -> Double {
        let d = (x - 0.5) * Self.span
        return flipped ? -d : d
    }

    /// One drawn dot of the comet: where it sits in signed LED space, and how it looks.
    struct TailDot: Equatable, Sendable {
        var ledFromCenter: Double
        var radius: Double
        var opacity: Double
    }

    static let tailDots = 6
    private static let tailSpacingLeds = 1.2                // trailing dot pitch, in LEDs

    /// The comet as a head plus a fading tail, entirely in LED space.
    ///
    /// Working in LED space rather than screen space is what makes this flip-safe. `dir` comes
    /// from the kinematics in LED space, and `bounds` is guaranteed ordered (lo ≤ hi) there — so
    /// the tail trails the head and the clip works in both orientations. Computing the trail
    /// offset in screen points instead (the earlier shape) would point the tail *ahead* of the
    /// head when mirrored, and inverting the bounds would make the clip reject every dot, so the
    /// comet would vanish outright.
    ///
    /// - Parameters:
    ///   - head:      head position, signed LEDs from centre.
    ///   - dir:       +1 travelling toward higher LED indices, -1 toward lower.
    ///   - bounds:    active segment's envelope in signed LEDs from centre, ordered lo ≤ hi.
    ///   - tolerance: clip slop in LEDs (the caller converts its 1-point slop via `slopLeds`).
    func cometTail(head: Double, dir: Double,
                   bounds: (lo: Double, hi: Double), tolerance: Double) -> [TailDot] {
        var dots: [TailDot] = []
        dots.reserveCapacity(Self.tailDots)
        for k in 0..<Self.tailDots {
            let led = head - dir * Double(k) * Self.tailSpacingLeds
            guard led >= bounds.lo - tolerance, led <= bounds.hi + tolerance else { continue }
            let radius = 3.5 - Double(k) * 0.45
            guard radius > 0 else { continue }
            dots.append(TailDot(ledFromCenter: led, radius: radius,
                                opacity: 1 - Double(k) * 0.16))
        }
        return dots
    }

    /// A one-point clip slop expressed in LEDs, for a strip drawn `width` points wide.
    /// Returns 0 at zero width (first layout) rather than an infinity that would defeat the clip.
    static func slopLeds(width: Double) -> Double {
        width > 0 ? span / width : 0
    }
}
