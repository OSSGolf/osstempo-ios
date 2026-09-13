//
//  StripGeometryTests.swift
//  OSSTempoTests
//
//  The on-screen half of the 180° flip. The firmware's mirror is proved by a whole-frame
//  sweep in the firmware repo; the app draws the strip a second, independent time, so it
//  needs its own proof. These are the three ways a naive "just negate the x mapping" breaks,
//  each pinned by a test that fails loudly rather than producing a subtly wrong picture.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct StripGeometryTests {

    private let normal = StripGeometry(flipped: false)
    private let mirrored = StripGeometry(flipped: true)

    // MARK: The mapping and its inverse

    @Test func xFracMirrorsAboutTheCentre() {
        #expect(normal.xFrac(ledFromCenter: 0) == 0.5)
        #expect(mirrored.xFrac(ledFromCenter: 0) == 0.5)          // impact is the fixed point
        for d in stride(from: -71.0, through: 71.0, by: 1) {
            let a = normal.xFrac(ledFromCenter: d)
            let b = mirrored.xFrac(ledFromCenter: d)
            #expect(abs((a - 0.5) + (b - 0.5)) < 1e-12, "d=\(d): \(a) and \(b) are not reflections")
        }
    }

    /// Trap 3. The drawn handle goes through `xFrac` but a drag reads x back through the inverse.
    /// If the two are not exact inverses under flip, the first movement of every mirrored drag maps
    /// the grabbed position to its negation, clamps to the bottom of the range, and collapses reach
    /// to 1. Checked for every legal reach in both orientations.
    @Test func ledFromCentreExactlyInvertsXFrac() {
        for geo in [normal, mirrored] {
            for reach in Param.reachLeds.clampRange {
                let round = geo.ledFromCenter(xFrac: geo.xFrac(ledFromCenter: Double(reach)))
                #expect(abs(round - Double(reach)) < 1e-9,
                        "flipped=\(geo.flipped) reach=\(reach) round-tripped to \(round)")
            }
        }
    }

    @Test func slopIsFiniteAtZeroWidth() {
        // First layout passes width 0. A naive span/width would be +infinity, which makes the
        // comet clip admit everything instead of nothing.
        #expect(StripGeometry.slopLeds(width: 0) == 0)
        #expect(StripGeometry.slopLeds(width: 143) == 1)          // one point == one LED at that width
    }

    // MARK: The comet

    private let fullBounds = (lo: -71.0, hi: 71.0)

    /// Trap 1. `dir` is produced in LED space; if the trail offset is applied in screen space the
    /// tail draws in FRONT of the head once mirrored. In LED space it cannot.
    @Test func tailTrailsTheHeadInBothOrientations() {
        for geo in [normal, mirrored] {
            for dir in [1.0, -1.0] {
                let dots = geo.cometTail(head: 0, dir: dir, bounds: fullBounds, tolerance: 1)
                #expect(dots.count == StripGeometry.tailDots)
                for (k, dot) in dots.enumerated() {
                    // Every trailing dot sits behind the head, i.e. opposite the direction of travel.
                    #expect(dot.ledFromCenter * dir <= 1e-12, "flipped=\(geo.flipped) dir=\(dir) k=\(k)")
                    if k > 0 { #expect(dot.opacity < dots[k - 1].opacity) }
                }
            }
        }
    }

    /// Trap 2, the worst one. `cometBounds` guarantees lo ≤ hi in LED space. Mirroring the mapping
    /// first would invert that ordering in screen space, so the clip would reject every dot and the
    /// comet would vanish outright. Swept densely over a whole cycle, in both modes.
    @Test func cometIsNeverEmptyWhenMirrored() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let cycle = StrokeKinematics.cycleDuration(s)
            let half = StrokeKinematics.half
            var t = StrokeKinematics.getReadyDuration(s)          // past the countdown: comet is moving
            while t < cycle {
                let p = StrokeKinematics.position(at: t, s)
                let prev = StrokeKinematics.position(at: t - 0.02, s)
                let dir: Double = p >= prev ? 1 : -1
                let b = StrokeKinematics.cometBounds(at: t, s)
                let bounds = (lo: b.lo * half, hi: b.hi * half)
                let plain = normal.cometTail(head: p * half, dir: dir, bounds: bounds, tolerance: 1)
                let flip = mirrored.cometTail(head: p * half, dir: dir, bounds: bounds, tolerance: 1)
                #expect(!plain.isEmpty, "mode \(mode) t=\(t): unmirrored comet empty")
                #expect(flip == plain, "mode \(mode) t=\(t): mirroring changed the comet in LED space")
                t += 0.005
            }
        }
    }

    /// The tail is computed once, in LED space, and only the mapping differs — so the drawn
    /// positions are exact reflections while radius and opacity are untouched.
    @Test func drawnTailReflectsExactly() {
        let dots = normal.cometTail(head: 40, dir: 1, bounds: fullBounds, tolerance: 1)
        for dot in dots {
            let a = normal.xFrac(ledFromCenter: dot.ledFromCenter)
            let b = mirrored.xFrac(ledFromCenter: dot.ledFromCenter)
            #expect(abs((a - 0.5) + (b - 0.5)) < 1e-12)
        }
    }

    @Test func boundsClipStillExcludesDotsOutsideTheSegment() {
        // Backswing envelope [impact, amber]: the tail behind a head at impact is clipped away.
        let dots = mirrored.cometTail(head: 0, dir: 1, bounds: (lo: 0, hi: 58), tolerance: 0)
        #expect(dots.count == 1, "only the head sits inside [0, 58]; got \(dots.count)")
        #expect(dots[0].ledFromCenter == 0)
    }
}
