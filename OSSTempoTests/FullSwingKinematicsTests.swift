//
//  FullSwingKinematicsTests.swift
//  OSSTempoTests
//
//  The full swing's legs are the stick's to the millisecond. The firmware splits the backswing and
//  the downswing by LED distance in float32 (`positionAt`, `followDurFor`, `rollLegMs` in
//  `stroke_kinematics.h`) and truncates each share to whole ms, so the app's `fullLegs` is the same
//  arithmetic, operation for operation. The three exhaustive checksums are the firmware's own
//  expressions swept over every reach (and release) with the same FNV-1a step as the putt's.
//

import Foundation
import Testing
@testable import OSSTempo

@Suite struct FullSwingKinematicsTests {

    /// h = 2166136261; for each duration v, h = (h XOR v) × 16777619 mod 2^32.
    private struct Checksum {
        var hash: UInt32 = 2_166_136_261
        mutating func add(_ v: Int) { hash = (hash ^ UInt32(v)) &* 16_777_619 }
    }

    private func profile(back: Int = 800, down: Int, reach: Int, release: Int = 0, top: Int = 0) -> Profile {
        Profile(backswingMs: back, downswingMs: down, reachLeds: reach, topHoldMs: top, release: release, followMs: 320)
    }

    // MARK: The exhaustive checksums

    @Test func pendulumFollowThroughsAreTheSticksEverywhere() {
        var c = Checksum()
        for reach in 1...71 {
            for down in 100...1500 {
                c.add(StrokeKinematics.followDurationMs(profile(down: down, reach: reach), mode: .full,
                                                        throughMode: StrokeKinematics.throughPendulum))
            }
        }
        #expect(c.hash == 0xa725e34e)
    }

    @Test func constantSpeedFollowThroughsAreTheSticksEverywhere() {
        var c = Checksum()
        for release in 0...100 {
            for reach in 1...71 {
                for down in 100...1500 {
                    c.add(StrokeKinematics.followDurationMs(profile(down: down, reach: reach, release: release),
                                                            mode: .full, throughMode: StrokeKinematics.throughConstant))
                }
            }
        }
        #expect(c.hash == 0x32643fa9)
    }

    @Test func theBackswingsFirstLegIsTheSticksEverywhere() {
        var legs = Checksum(), rolls = Checksum()
        for reach in 1...71 {
            for back in 100...2000 {
                let p = profile(back: back, down: 267, reach: reach)
                legs.add(StrokeKinematics.fullLegs(p).bOut)
                var s = TempoSettings(); s.mode = .full; s.active = p
                rolls.add(StrokeKinematics.rollLegMs(s))           // the rolling start's leg is the same one
            }
        }
        #expect(legs.hash == 0xbdcfd9d8)
        #expect(rolls.hash == 0xbdcfd9d8)
    }

    /// A spot value the Double arithmetic got wrong by a millisecond.
    @Test func reachFortySixAtA194msDownswingFollowsThroughFor144ms() {
        #expect(StrokeKinematics.followDurationMs(profile(down: 194, reach: 46), mode: .full,
                                                  throughMode: StrokeKinematics.throughPendulum) == 144)
        #expect(StrokeKinematics.fullLegs(profile(down: 194, reach: 46)).dDown == 144)
    }

    /// The default full swing (800 / 267 ms, reach 60): 800 × 71.5 / 83 = 689.2 and 267 × 11.5 / 83
    /// = 36.99, each truncated, the other legs the rest.
    @Test func theDefaultSwingsLegs() {
        let legs = StrokeKinematics.fullLegs(.fullDefault)
        #expect(legs == StrokeKinematics.FullLegs(bOut: 689, bIn: 111, dBack: 36, dDown: 231))
    }

    // MARK: Positions on the whole-ms legs

    private func full(back: Int = 800, down: Int = 267, reach: Int = 60, top: Int = 0, release: Int = 0,
                      through: Int = StrokeKinematics.throughPendulum, rolling: Bool = false) -> TempoSettings {
        var s = TempoSettings(); s.mode = .full
        s.active = profile(back: back, down: down, reach: reach, release: release, top: top)
        s.global.throughMode = through
        if rolling { s.global.startMode = StrokeKinematics.startRolling }
        return s
    }

    /// The boundaries in ms from the cycle start: far end, top, end of the top pause, back at the
    /// far end, impact, finish.
    private func boundaries(_ s: TempoSettings) -> [Int] {
        let l = StrokeKinematics.fullLegs(s.active)
        let e1 = s.global.getReadyMs + l.bOut
        let e2 = e1 + l.bIn, e3 = e2 + s.active.topHoldMs, e4 = e3 + l.dBack, e5 = e4 + l.dDown
        return [e1, e2, e3, e4, e5, e5 + StrokeKinematics.followDurationMs(s)]
    }

    private func at(_ ms: Double, _ s: TempoSettings) -> Double { StrokeKinematics.position(at: ms / 1000, s) }

    /// Each leg starts on its whole millisecond, where the stick's does: the far end at 689 ms into
    /// the default swing, the top at 800, the far end again 36 ms after it, impact at 267.
    @Test func eachLegStartsOnTheSticksMillisecond() {
        let s = full()
        let backRed = (Double(StrokeKinematics.ledCount - 1) - StrokeKinematics.center) / StrokeKinematics.half
        let amber = 60 / StrokeKinematics.half
        let e = boundaries(s)
        #expect(e == [1689, 1800, 1800, 1836, 2067, 2298])
        #expect(at(Double(e[0]), s) == backRed)
        #expect(at(Double(e[0]) - 0.5, s) < backRed)
        #expect(at(Double(e[1]), s) == amber)
        #expect(at(Double(e[3]), s) == backRed)
        #expect(abs(at(Double(e[4]), s)) < 1e-12)                  // impact (cos(π/2) is not quite 0)
        #expect(at(Double(e[5]), s) == (0 - StrokeKinematics.center) / StrokeKinematics.half)
    }

    /// No jump anywhere: just before and at every boundary the comet is in the same place, for
    /// standing and rolling starts, every through style, a top pause and a late release.
    @Test func positionsAreContinuousAtEveryBoundary() {
        let cases = [full(), full(back: 1000, down: 300, reach: 46, top: 150, release: 60),
                     full(back: 950, down: 280, reach: 62, through: StrokeKinematics.throughConstant),
                     full(back: 700, down: 194, reach: 46, rolling: true),
                     full(back: 1234, down: 333, reach: 1, release: 100, through: StrokeKinematics.throughConstant),
                     full(back: 1500, down: 411, reach: 71, top: 75)]
        for s in cases {
            for e in boundaries(s) {
                let before = at(Double(e) - 1e-6, s), on = at(Double(e), s)
                #expect(abs(before - on) < 1e-6, "\(s.active) at \(e) ms: \(before) then \(on)")
            }
        }
    }

    /// The clipping bounds change on the same whole milliseconds.
    @Test func theBoundsChangeOnTheSticksMilliseconds() {
        let s = full()
        let e = boundaries(s)
        let reachN = 60 / StrokeKinematics.half
        #expect(StrokeKinematics.cometBounds(at: Double(e[0] - 1) / 1000, s).lo == 0)
        #expect(StrokeKinematics.cometBounds(at: Double(e[0]) / 1000, s).lo == reachN)
        #expect(StrokeKinematics.cometBounds(at: Double(e[3] - 1) / 1000, s).lo == reachN)
        #expect(StrokeKinematics.cometBounds(at: Double(e[3]) / 1000, s).lo < 0)
    }
}
