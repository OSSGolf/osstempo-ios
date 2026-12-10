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

    private static let width = 350.0

    /// Traps 1 and 2 together, swept densely over a whole cycle in both modes. These assert on the
    /// DRAWN point positions, which is the only level at which either trap is observable: building
    /// the trail in point space points it ahead of the head when mirrored, and mirroring the bounds
    /// inverts their ordering so the clip rejects every dot and the comet disappears.
    @Test func cometIsDrawnCorrectlyInBothOrientations() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let cycle = StrokeKinematics.cycleDuration(s)
            var t = StrokeKinematics.getReadyDuration(s) + 0.001   // past the countdown
            var samples = 0
            while t < cycle {
                let plain = normal.cometDots(at: t, s, tailLeds: StripGeometry.legacyTailLeds, width: Self.width)
                let flip = mirrored.cometDots(at: t, s, tailLeds: StripGeometry.legacyTailLeds, width: Self.width)

                // Trap 2: the comet must never vanish, in either orientation.
                #expect(!plain.isEmpty, "mode \(mode) t=\(t): unmirrored comet empty")
                #expect(flip.count == plain.count, "mode \(mode) t=\(t): mirroring dropped dots")

                // The mirrored dots are the reflections of the unmirrored ones about the centre,
                // with radius and opacity untouched.
                let centre = Self.width / 2
                for (a, b) in zip(plain, flip) {
                    #expect(abs((a.x - centre) + (b.x - centre)) < 1e-9,
                            "mode \(mode) t=\(t): \(a.x) and \(b.x) are not reflections")
                    #expect(a.radius == b.radius && a.opacity == b.opacity)
                }

                // Trap 1: the tail trails the head on screen, whichever way the strip runs.
                for dots in [plain, flip] where dots.count > 1 {
                    let travel = dots[1].x - dots[0].x            // head -> first trailing dot
                    for k in 1..<dots.count {
                        let step = dots[k].x - dots[k - 1].x
                        #expect(step * travel > 0, "mode \(mode) t=\(t): tail reverses at k=\(k)")
                        #expect(dots[k].opacity < dots[k - 1].opacity)
                        #expect(dots[k].radius < dots[k - 1].radius)
                    }
                }
                samples += 1
                t += 0.005
            }
            #expect(samples > 100, "sweep too sparse to mean anything")
        }
    }

    @Test func noCometDuringTheGetReadyCountdown() {
        let s = TempoSettings()                                   // 1 s countdown
        #expect(normal.cometDots(at: 0.5, s, tailLeds: 6, width: Self.width).isEmpty)
        #expect(mirrored.cometDots(at: 0.5, s, tailLeds: 6, width: Self.width).isEmpty)
    }

    @Test func tailLengthSetsHowManyDotsTrailTheHead() {
        var s = TempoSettings()                                   // putt
        s.apply(58, for: .reachLeds)                              // a long backswing, so a 12-LED tail fits inside it
        // Mid-downswing: the head is well inside the through-stroke envelope, so nothing is clipped.
        let t = StrokeKinematics.getReadyDuration(s) + 0.65 + 0.2
        #expect(normal.cometDots(at: t, s, tailLeds: 0, width: Self.width).count == 1)    // head only
        #expect(normal.cometDots(at: t, s, tailLeds: 6, width: Self.width).count == 6)    // the legacy look
        let long = normal.cometDots(at: t, s, tailLeds: 12, width: Self.width)
        #expect(long.count == 11)
        #expect(long.first?.opacity == 1)                         // head is full strength…
        #expect((long.last?.opacity ?? 1) < 0.25)                 // …and the tail's end is faint
        #expect(zip(long, long.dropFirst()).allSatisfy { $0.radius > $1.radius })
    }

    /// Trap 3, at the layer where it is chosen: the drawn handle and the drag readout must agree.
    @Test func reachLedAgreesWithTheDrawnHandle() {
        for geo in [normal, mirrored] {
            for reach in Param.reachLeds.clampRange {
                let handleX = Self.width * geo.handleXFrac(reachLeds: reach)
                #expect(geo.reachLed(fromX: handleX, width: Self.width, fallback: -1) == reach,
                        "flipped=\(geo.flipped) reach=\(reach) read back wrong")
            }
        }
    }

    @Test func reachLedFallsBackAtZeroWidth() {
        #expect(mirrored.reachLed(fromX: 10, width: 0, fallback: 42) == 42)
    }
}
