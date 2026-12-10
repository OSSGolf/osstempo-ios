//
//  StrokeKinematicsParityTests.swift
//  OSSTempoTests
//
//  Asserts the Swift easing port against the C-derived golden CSV
//  (Tools/dump_kinematics.c → golden_easing.csv), plus structural properties of
//  position(at:) — reach scaling, segment boundaries, and zero velocity at
//  turnarounds.
//

import Testing
import Foundation
@testable import OSSTempo

/// Anchors `Bundle(for:)` to the test bundle so the golden CSV resource resolves.
private final class TestBundleAnchor {}

@Suite struct StrokeKinematicsParityTests {

    private static let tolerance = 1e-5

    private static func goldenRows() throws -> [(fn: String, release: Double, phase: Double, value: Double)] {
        let bundle = Bundle(for: TestBundleAnchor.self)
        let url = try #require(bundle.url(forResource: "golden_easing", withExtension: "csv"),
                               "golden_easing.csv must be bundled in the test target")
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").dropFirst().compactMap { line in
            let f = line.split(separator: ",")
            guard f.count == 4, let rel = Double(f[1]), let ph = Double(f[2]), let v = Double(f[3]) else { return nil }
            return (String(f[0]), rel, ph, v)
        }
    }

    @Test func easingMatchesGoldenOracle() throws {
        let rows = try Self.goldenRows()
        #expect(rows.count >= 50)
        for row in rows {
            let actual: Double
            switch row.fn {
            case "easeInOut": actual = StrokeKinematics.easeInOut(row.phase)
            case "easeOut":   actual = StrokeKinematics.easeOut(row.phase)
            case "dropEase":  actual = StrokeKinematics.dropEase(row.phase, release01: row.release)
            default: Issue.record("unknown fn \(row.fn)"); continue
            }
            #expect(abs(actual - row.value) < Self.tolerance,
                    "\(row.fn)(\(row.phase), rel=\(row.release)) = \(actual), expected \(row.value)")
        }
    }

    // MARK: position(at:) structure

    /// Time (seconds) at the top of backswing = after the get-ready countdown + backswing.
    private func topOfBackswingTime(_ s: TempoSettings) -> TimeInterval {
        Double(s.global.getReadyMs) / 1000.0 + Double(s.active.backswingMs) / 1000.0
    }

    @Test func positionAtTopEqualsReachOverHalf() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let expected = Double(s.active.reachLeds) / StrokeKinematics.half
            let pos = StrokeKinematics.position(at: topOfBackswingTime(s), s)
            #expect(abs(pos - expected) < 1e-6, "mode \(mode): pos \(pos) != \(expected)")
        }
    }

    @Test func getReadyHoldsCometAtCenter() {
        let s = TempoSettings()  // get-ready countdown 1000ms → comet at center for [0, 1s)
        #expect(StrokeKinematics.position(at: 0.0, s) == 0)
        #expect(StrokeKinematics.position(at: 0.5, s) == 0)
        #expect(StrokeKinematics.position(at: 0.999, s) == 0)
        #expect(StrokeKinematics.position(at: 1.0, s) == 0)   // stroke start, also at center
    }

    @Test func impactReturnsToCenter() {
        // Putt impact = get-ready + back + down.
        let s = TempoSettings()
        let impact = 1.0 + 0.65 + 0.325
        #expect(abs(StrokeKinematics.position(at: impact, s)) < 1e-6)
    }

    @Test func zeroVelocityAtTopTurnaround() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let t = topOfBackswingTime(s)
            let dt = 1e-4
            let v = (StrokeKinematics.position(at: t + dt, s) - StrokeKinematics.position(at: t - dt, s)) / (2 * dt)
            #expect(abs(v) < 0.02, "mode \(mode): velocity at top = \(v), expected ~0")
        }
    }

    @Test func cometBoundsMatchSegments() {
        let s = TempoSettings()  // putt, getReady 1s, back 0.65
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        // Backswing window [getReady, getReady+back): bounded [impact, amber].
        let backMid = StrokeKinematics.cometBounds(at: 1.0 + 0.35, s)
        #expect(abs(backMid.lo - 0) < 1e-9)
        #expect(abs(backMid.hi - reachN) < 1e-9)
        // Through-stroke (after backswing): envelope [-amber, amber].
        let through = StrokeKinematics.cometBounds(at: 1.0 + 0.65 + 0.2, s)
        #expect(abs(through.lo - (-reachN)) < 1e-9)
        #expect(abs(through.hi - reachN) < 1e-9)
    }

    @Test func cycleDurationComposesAllPhases() {
        // putt: 1000 + (650 + 325 + follow) + 600 + 3000. The default through-swing is the pendulum,
        // which mirrors the downswing and so takes exactly as long: 325 ms.
        var s = TempoSettings()
        #expect(s.global.throughMode == StrokeKinematics.throughPendulum)
        #expect(StrokeKinematics.followDurationMs(s) == 325)
        #expect(abs(StrokeKinematics.cycleDuration(s) - 5.9) < 1e-9)
        // constant speed holds the impact speed, so it finishes sooner: ⌊325 / 1.6123⌋ = 201 ms
        s.apply(StrokeKinematics.throughConstant, for: .through)
        #expect(StrokeKinematics.followDurationMs(s) == 201)
        #expect(abs(StrokeKinematics.cycleDuration(s) - 5.776) < 1e-9)
    }

    // MARK: Pendulum through-swing — the downswing's last leg mirrored through the ball

    private func constantThrough(_ mode: Mode = .putt) -> TempoSettings {
        var s = TempoSettings(); s.mode = mode
        s.apply(StrokeKinematics.throughConstant, for: .through)
        return s
    }

    /// The downswing leg that arrives at impact, in whole ms as the firmware splits it: the whole
    /// putt downswing; the full swing's far-end-to-ball leg.
    private func lastDownLegMs(_ s: TempoSettings) -> Int {
        let p = s.active
        guard s.mode == .full else { return p.downswingMs }
        let dOut = Double(StrokeKinematics.ledCount - 1) - StrokeKinematics.center
        let dIn = dOut - Double(p.reachLeds)
        return p.downswingMs - Int(Double(p.downswingMs) * (dIn / (dIn + dOut)))
    }

    @Test func pendulumThroughSwingTakesAsLongAsTheDownswingLeg() {
        for release in [0, 55, 100] {                            // release shapes it but never retimes it
            var putt = TempoSettings(); putt.apply(release, for: .release)
            #expect(StrokeKinematics.followDurationMs(putt) == 325)
            #expect(StrokeKinematics.followDurationMs(putt) == putt.active.downswingMs)
            var full = TempoSettings(); full.mode = .full; full.apply(release, for: .release)
            // 267 ms down, reach 60: 267 − ⌊267 × 11.5 / 83⌋ = 267 − 36 = 231
            #expect(StrokeKinematics.followDurationMs(full) == 231)
            #expect(StrokeKinematics.followDurationMs(full) == lastDownLegMs(full))
        }
        var s = TempoSettings()
        s.apply(500, for: .downswingMs)
        #expect(StrokeKinematics.followDurationMs(s) == 500)
        s.apply(0, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == 0)        // off is still off
    }

    /// The constant style is untouched by the pendulum change: downLeg / slope, truncated.
    @Test func constantThroughSwingDurationIsUnchanged() {
        var putt = constantThrough()
        #expect(StrokeKinematics.followDurationMs(putt) == 201)   // ⌊325 / 1.6123⌋
        putt.apply(100, for: .release)
        #expect(StrokeKinematics.followDurationMs(putt) == 81)    // ⌊325 / 4⌋
        var full = constantThrough(.full)
        full.apply(0, for: .release)
        #expect(StrokeKinematics.followDurationMs(full) == 147)   // ⌊231 / (π/2)⌋
        full.apply(100, for: .release)
        #expect(StrokeKinematics.followDurationMs(full) == 57)    // ⌊231 / 4⌋
    }

    /// The putt's through-swing is its downswing reflected through impact, in place and in time:
    /// pos(impact + d) == 2·CENTER − pos(impact − d), which in offsets from centre is a sign flip.
    @Test func pendulumPuttMirrorsTheDownswingAboutImpact() {
        for release in [0, 40, 100] {
            var s = TempoSettings(); s.apply(release, for: .release)
            let impact = impactTime(s), down = Double(s.active.downswingMs) / 1000.0
            var d = 0.005
            while d < down {
                let after = StrokeKinematics.position(at: impact + d, s)
                let before = StrokeKinematics.position(at: impact - d, s)
                #expect(abs(after + before) < 1e-9, "release \(release), \(d) s either side of impact")
                #expect(after < 0 && before > 0)
                // In LED indices, as the firmware states it.
                let c = StrokeKinematics.center, hf = StrokeKinematics.half
                #expect(abs((c + after * hf) - (2 * c - (c + before * hf))) < 1e-7)
                d += 0.005
            }
        }
    }

    /// The full swing mirrors its last downswing leg the same way (to the far strip end). The
    /// follow time is that leg in whole ms while the leg itself is untruncated, so compare by phase.
    @Test func pendulumFullSwingMirrorsItsLastDownswingLeg() {
        var s = TempoSettings(); s.mode = .full
        let impact = impactTime(s)
        let dOut = Double(StrokeKinematics.ledCount - 1) - StrokeKinematics.center
        let dIn = dOut - Double(s.active.reachLeds)
        let leg = Double(s.active.downswingMs) / 1000.0 * dOut / (dOut + dIn)
        let follow = Double(StrokeKinematics.followDurationMs(s)) / 1000.0
        var ph = 0.05
        while ph < 1 {
            let after = StrokeKinematics.position(at: impact + ph * follow, s)
            let before = StrokeKinematics.position(at: impact - ph * leg, s)
            #expect(abs(after + before) < 1e-9, "phase \(ph)")
            ph += 0.05
        }
    }

    /// It comes to rest exactly at the finish point and stays there through the hold.
    @Test func pendulumThroughSwingEndsAtRestAtTheFinish() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let impact = impactTime(s), h = 0.0005
            let fd = Double(StrokeKinematics.followDurationMs(s)) / 1000.0
            let finish = mode == .putt ? -Double(s.active.reachLeds) / StrokeKinematics.half
                                       : -StrokeKinematics.center / StrokeKinematics.half
            let vOut = velocity(s, from: impact, to: impact + h)
            #expect(vOut < 0)
            #expect(abs(velocity(s, from: impact + fd - h, to: impact + fd)) < abs(vOut) * 0.02, "mode \(mode)")
            // 1e-7: Grober's amplitude is the firmware's 8-digit float literal.
            #expect(abs(StrokeKinematics.position(at: impact + fd, s) - finish) < 1e-7, "mode \(mode)")
            #expect(abs(StrokeKinematics.position(at: impact + fd + 0.2, s) - finish) < 1e-12)
            // Always heading for the finish: it never doubles back on the way.
            var t = impact
            while t + 0.005 < impact + fd {
                #expect(StrokeKinematics.position(at: t + 0.005, s) < StrokeKinematics.position(at: t, s))
                t += 0.005
            }
        }
    }

    // MARK: Grober's resonant pendulum (arXiv:0903.1762) — the putt up to impact

    @Test func puttMatchesGrobersSignatures() {
        let s = TempoSettings()                                  // putt 650 / 325, reach 23
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        let t0 = 1.0, top = 1.65, impact = 1.975, h = 0.0005
        // The takeaway starts from rest, and the putter is at rest at the top.
        #expect(abs(velocity(s, from: t0, to: t0 + h)) < reachN * 0.01)
        #expect(abs(velocity(s, from: top - h, to: top + h)) < reachN * 0.01)
        // Halfway through the backswing TIME it is only a third of the way back.
        #expect(abs(StrokeKinematics.position(at: t0 + 0.325, s) / reachN - 1.0 / 3.0) < 0.002)
        // Impact speed is 1.61× the downswing's average, and acceleration there is zero.
        let vImpact = velocity(s, from: impact - h - 1e-5, to: impact - 1e-5)
        #expect(abs(vImpact / (-reachN / 0.325) - 1.6123) < 0.01)
        let vJustBefore = velocity(s, from: impact - 0.005 - h, to: impact - 0.005)
        #expect(abs(vJustBefore / vImpact - 1.0) < 0.002)
    }

    @Test func throughSwingStylesAgreeUpToImpactAndAtTheFinish() {
        var constant = TempoSettings(); constant.apply(StrokeKinematics.throughConstant, for: .through)
        var pendulum = TempoSettings(); pendulum.apply(StrokeKinematics.throughPendulum, for: .through)
        for mode in Mode.allCases {
            constant.mode = mode; pendulum.mode = mode
            let impact = impactTime(constant)
            var t = 0.0
            while t < impact {                                   // identical before the ball
                #expect(StrokeKinematics.position(at: t, constant) == StrokeKinematics.position(at: t, pendulum))
                t += 0.01
            }
            // Pendulum leaves at the same speed, then slows to rest at the same finish point.
            let h = 0.0005, fd = Double(StrokeKinematics.followDurationMs(pendulum)) / 1000.0
            let vOutC = velocity(constant, from: impact, to: impact + h)
            let vOutP = velocity(pendulum, from: impact, to: impact + h)
            #expect(abs(vOutP - vOutC) < abs(vOutC) * 0.01)
            #expect(abs(velocity(pendulum, from: impact + fd - h, to: impact + fd)) < abs(vOutC) * 0.02)
            let cEnd = impact + Double(StrokeKinematics.followDurationMs(constant)) / 1000.0
            #expect(abs(StrokeKinematics.position(at: impact + fd, pendulum) - StrokeKinematics.position(at: cEnd, constant)) < 1e-9)
        }
    }

    // MARK: Follow-through leaves at impact speed (firmware followDurMs)

    /// Seconds from cycle start to impact.
    private func impactTime(_ s: TempoSettings) -> TimeInterval {
        let p = s.active
        let top = s.mode == .full ? p.topHoldMs : 0
        return Double(s.global.getReadyMs + p.backswingMs + top + p.downswingMs) / 1000.0
    }

    private func velocity(_ s: TempoSettings, from a: TimeInterval, to b: TimeInterval) -> Double {
        (StrokeKinematics.position(at: b, s) - StrokeKinematics.position(at: a, s)) / (b - a)
    }

    @Test func constantFollowThroughLeavesImpactAtArrivalSpeedAndHoldsIt() {
        for mode in Mode.allCases {
            for release in [0, 60, 100] {
                var s = constantThrough(mode)
                s.apply(release, for: .release)
                let t = impactTime(s), h = 0.0005
                let follow = Double(StrokeKinematics.followDurationMs(s)) / 1000.0
                let vIn = velocity(s, from: t - h - 1e-5, to: t - 1e-5)
                let vOut = velocity(s, from: t, to: t + h)
                let vLate = velocity(s, from: t + follow - h - 1e-5, to: t + follow - 1e-5)
                // 3%: the duration is truncated to whole ms and vIn is a finite difference on a curve.
                #expect(abs(vOut - vIn) < abs(vIn) * 0.03, "mode \(mode) rel \(release): out \(vOut) vs in \(vIn)")
                #expect(abs(vLate - vOut) < abs(vOut) * 1e-6, "mode \(mode) rel \(release): slowed to \(vLate) from \(vOut)")
            }
        }
    }

    @Test func followThroughEndsAtTheFinishPoint() {
        for through in [StrokeKinematics.throughPendulum, StrokeKinematics.throughConstant] {
            var putt = TempoSettings(); putt.mode = .putt; putt.apply(through, for: .through)
            let pEnd = impactTime(putt) + Double(StrokeKinematics.followDurationMs(putt)) / 1000.0
            #expect(abs(StrokeKinematics.position(at: pEnd, putt) + Double(putt.active.reachLeds) / StrokeKinematics.half) < 1e-9)
            var full = TempoSettings(); full.mode = .full; full.apply(through, for: .through)
            let fEnd = impactTime(full) + Double(StrokeKinematics.followDurationMs(full)) / 1000.0
            #expect(abs(StrokeKinematics.position(at: fEnd, full) + StrokeKinematics.center / StrokeKinematics.half) < 1e-9)
        }
    }

    // MARK: Long finish (…0016 = 2) — the pendulum through-swing stretched k× in time and length

    private func longFinish(_ mode: Mode = .putt, reach: Int? = nil, release: Int = 0) -> TempoSettings {
        var s = TempoSettings(); s.mode = mode
        s.apply(StrokeKinematics.throughLong, for: .through)
        if let reach { s.apply(reach, for: .reachLeds) }
        s.apply(release, for: .release)
        return s
    }

    /// k = min(1.5, CENTER / reach), in Float as the firmware computes it.
    private func stretch(reach: Int) -> Float { min(1.5, Float(StrokeKinematics.center) / Float(reach)) }

    @Test func longFinishTakesOneAndAHalfDownswingsAtANormalReach() {
        let s = longFinish()                                     // putt 650 / 325, reach 23: k = 1.5
        #expect(StrokeKinematics.throughStretch(s) == 1.5)
        #expect(StrokeKinematics.followDurationMs(s) == 487)     // ⌊325 × 1.5⌋
        var t = s; t.apply(300, for: .downswingMs)
        #expect(StrokeKinematics.followDurationMs(t) == 450)
        // The cycle carries the longer finish: 1000 + (650 + 325 + 487) + 600 + 3000.
        #expect(abs(StrokeKinematics.cycleDuration(s) - 6.062) < 1e-9)
    }

    @Test func longFinishStretchIsCappedSoTheFinishStaysOnTheStrip() {
        let s = longFinish(reach: 60)                            // 1.5 × 60 = 90 LEDs would run off the strip
        let k = stretch(reach: 60)
        #expect(k < 1.5)
        #expect(StrokeKinematics.throughStretch(s) == k)
        #expect(StrokeKinematics.followDurationMs(s) == Int(Float(325) * k))   // 387
        #expect(StrokeKinematics.followDurationMs(s) == 387)
        // The finish lands on the strip's end LED (index 0), not past it.
        let fd = Double(StrokeKinematics.followDurationMs(s)) / 1000.0
        let finishLed = StrokeKinematics.center + StrokeKinematics.position(at: impactTime(s) + fd, s) * StrokeKinematics.half
        #expect(abs(finishLed) < 1e-4)
        // At the longest reach it is barely a stretch at all, but never less than the pendulum.
        #expect(StrokeKinematics.throughStretch(longFinish(reach: 71)) >= 1)
    }

    @Test func longFinishEndsAtKTimesTheReachAndHoldsThere() {
        for reach in [23, 40, 60] {
            let s = longFinish(reach: reach)
            let k = Double(stretch(reach: reach))
            let finish = -k * Double(reach) / StrokeKinematics.half
            let fd = Double(StrokeKinematics.followDurationMs(s)) / 1000.0
            let impact = impactTime(s)
            // 1e-6: the duration is whole ms and Grober's amplitude is the firmware's float literal.
            #expect(abs(StrokeKinematics.position(at: impact + fd, s) - finish) < 1e-6, "reach \(reach)")
            #expect(abs(StrokeKinematics.position(at: impact + fd + 0.3, s) - finish) < 1e-12, "reach \(reach): hold")
            // The comet is not clipped at the old −reach wall on its way out there.
            #expect(abs(StrokeKinematics.cometBounds(at: impact + fd * 0.9, s).lo - finish) < 1e-9)
            // It comes to rest at the finish, and never doubles back on the way.
            let h = 0.0005
            #expect(abs(velocity(s, from: impact + fd - h, to: impact + fd)) < abs(velocity(s, from: impact, to: impact + h)) * 0.02)
            var t = impact
            while t + 0.005 < impact + fd {
                #expect(StrokeKinematics.position(at: t + 0.005, s) < StrokeKinematics.position(at: t, s))
                t += 0.005
            }
        }
    }

    /// Time and length are stretched by the same k, so it leaves the ball at the speed it arrived:
    /// no hitch at impact.
    @Test func longFinishLeavesImpactAtArrivalSpeed() {
        for reach in [23, 60] {
            for release in [0, 60, 100] {
                let s = longFinish(reach: reach, release: release)
                let t = impactTime(s), h = 0.0005
                let vIn = velocity(s, from: t - h - 1e-5, to: t - 1e-5)
                let vOut = velocity(s, from: t, to: t + h)
                // 3%: the duration is truncated to whole ms and vIn is a finite difference on a curve.
                #expect(abs(vOut - vIn) < abs(vIn) * 0.03, "reach \(reach) rel \(release): out \(vOut) vs in \(vIn)")
            }
        }
    }

    @Test func longFinishIsThePendulumUpToImpact() {
        let long = longFinish()
        var pendulum = TempoSettings(); pendulum.apply(StrokeKinematics.throughPendulum, for: .through)
        let impact = impactTime(long)
        var t = 0.0
        while t < impact {
            #expect(StrokeKinematics.position(at: t, long) == StrokeKinematics.position(at: t, pendulum))
            t += 0.01
        }
        // …and afterwards it is the pendulum's own shape, scaled by k in both time and distance.
        let fdP = Double(StrokeKinematics.followDurationMs(pendulum)) / 1000.0
        let fdL = Double(StrokeKinematics.followDurationMs(long)) / 1000.0
        for ph in stride(from: 0.1, to: 1.0, by: 0.1) {
            let p = StrokeKinematics.position(at: impact + ph * fdP, pendulum)
            let l = StrokeKinematics.position(at: impact + ph * fdL, long)
            #expect(abs(l - 1.5 * p) < 1e-9, "phase \(ph)")
        }
    }

    /// A full swing already finishes at the far strip end, so the long finish plays as the pendulum.
    @Test func fullSwingLongFinishIsThePendulum() {
        let long = longFinish(.full, release: 55)
        var pendulum = TempoSettings(); pendulum.mode = .full
        pendulum.apply(StrokeKinematics.throughPendulum, for: .through); pendulum.apply(55, for: .release)
        #expect(StrokeKinematics.throughStretch(long) == 1)
        #expect(StrokeKinematics.followDurationMs(long) == StrokeKinematics.followDurationMs(pendulum))
        #expect(StrokeKinematics.cycleDuration(long) == StrokeKinematics.cycleDuration(pendulum))
        var t = 0.0
        while t < StrokeKinematics.cycleDuration(long) {
            #expect(StrokeKinematics.position(at: t, long) == StrokeKinematics.position(at: t, pendulum))
            #expect(StrokeKinematics.cometBounds(at: t, long) == StrokeKinematics.cometBounds(at: t, pendulum))
            t += 0.01
        }
    }

    @Test func longFinishWithTheFollowThroughOffIsStillOff() {
        var s = longFinish()
        s.apply(0, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == 0)
        #expect(abs(StrokeKinematics.position(at: impactTime(s) + 0.05, s)) < 1e-9)
    }

    @Test func followThroughTimeIgnoresTheFollowMsNumberButHonoursOff() {
        var s = TempoSettings()
        s.apply(350, for: .followMs)
        let a = StrokeKinematics.followDurationMs(s)
        s.apply(3000, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == a)        // the number is unused…
        s.apply(0, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == 0)        // …but 0 still means no follow-through
        #expect(abs(StrokeKinematics.position(at: impactTime(s) + 0.05, s)) < 1e-9)
    }
}
