//
//  StrokeKinematicsParityTests.swift
//  OSSTempoTests
//
//  The swing modes, the full swing and the Wedge shot, against the stick's own output, sample for sample (full_kinematics_golden.csv,
//  the firmware's golden_kinematics.cpp --csv): durations, lead-in, cycle and amber exactly; the
//  position to `positionTol`; direction and level exactly on every sample, including those the file
//  marks as within float noise of a turnaround or of shaft parallel. Then the shape of position(at:) in
//  both modes: segment boundaries, zero velocity at turnarounds, the putt model (kinematics 2) and
//  the through-swing styles. The putt's agreement with the stick, sample for sample and
//  millisecond for millisecond, is PuttKinematicsParityTests.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct StrokeKinematicsParityTests {

    // MARK: The swing modes against the firmware's golden output

    /// The case's settings, as the firmware's golden generator plays them, in the case's mode.
    private func settings(_ c: FullVectors.Case) throws -> TempoSettings {
        var s = TempoSettings(mode: try #require(Mode(rawValue: UInt8(c.mode)), "\(c.id): mode \(c.mode)"))
        s.active = Profile(backswingMs: c.backswingMs, downswingMs: c.downswingMs, reachLeds: 60,
                           topHoldMs: c.topHoldMs, release: c.release, followMs: c.followMs, swingDeg: c.swingDeg)
        s.global.throughMode = c.through
        s.global.startMode = c.start
        s.global.getReadyMs = c.getReadyMs
        s.global.holdMs = c.holdMs
        return s
    }

    /// Every case: 51 in the full swing (mode 1), 16 in the Wedge shot (mode 2).
    private func swingCases() throws -> [FullVectors.Case] {
        let cases = try FullVectors.golden().cases
        #expect(cases.filter { $0.mode == 1 }.count == 51 && cases.filter { $0.mode == 2 }.count == 16)
        return cases
    }

    @Test func swingDurationsAreTheSticks() throws {
        for c in try swingCases() {
            let s = try settings(c)
            #expect(StrokeKinematics.followDurationMs(s) == c.followDurMs, "\(c.id)")
            #expect(StrokeKinematics.leadInMs(s) == c.leadInMs, "\(c.id)")
            #expect(StrokeKinematics.cycleMs(s) == c.cycleMs, "\(c.id)")
            #expect(StrokeKinematics.amberLed(s.active, mode: s.mode) == c.amberLed, "\(c.id)")
        }
    }

    @Test func swingPositionDirectionAndLevelAreTheSticks() throws {
        let v = try FullVectors.vectors()
        var samples = 0, near = 0, worst = 0.0, worstWedge = 0.0
        for c in try swingCases() {
            let s = try settings(c)
            for x in c.samples {
                let t = Double(x.u) / 1000
                let led = StrokeKinematics.center + StrokeKinematics.position(at: t, s) * StrokeKinematics.half
                worst = max(worst, abs(led - x.position))
                if s.mode == .wedge { worstWedge = max(worstWedge, abs(led - x.position)) }
                #expect(abs(led - x.position) <= v.positionTol, "\(c.id) at \(x.u) ms: LED \(led), the stick's \(x.position)")
                samples += 1
                if x.near { near += 1 }
                // The web check exempts the `near` samples; this port matches the stick on them too,
                // and they are where a segment boundary off by one shows.
                #expect(StrokeKinematics.strokeDir(at: t, s) == x.dir, "\(c.id) at \(x.u) ms: direction")
                #expect(StrokeKinematics.cometLevel(at: t, s, dim: v.levelDim) == x.level, "\(c.id) at \(x.u) ms: level")
            }
        }
        #expect(samples == 72_060)
        #expect(near > 715, "the full swing's 715 and the Wedge shot's own: \(near)")
        #expect(worst < 1e-4, "worst position error \(worst) LED")
        print("swing parity: \(samples) samples, \(near) near, worst \(worst) LED, Wedge shot worst \(worstWedge) LED")
    }

    // MARK: Settings the tests name explicitly (never the defaults' through style)

    /// A putt with these numbers and through style; everything else at its default.
    private func putt(_ back: Int = 650, _ down: Int = 325, reach: Int = 23, release: Int = 0,
                      through: Int) -> TempoSettings {
        var s = TempoSettings(); s.mode = .putt
        s.apply(back, for: .backswingMs); s.apply(down, for: .downswingMs)
        s.apply(reach, for: .reachLeds); s.apply(release, for: .release)
        s.apply(through, for: .through)
        return s
    }

    /// Elite · driver (842 / 253 ms, 268°; firmware `PROFILE_DEFAULT_FULL`) with this through style
    /// and release; everything else at its default.
    private func full(through: Int, release: Int = 100) -> TempoSettings {
        var s = TempoSettings(); s.mode = .full
        s.active = Profile(842, 253, 60, 0, release, 300, 0, 70, 1, 268)
        s.apply(through, for: .through)
        return s
    }

    private func settings(_ mode: Mode, through: Int) -> TempoSettings {
        mode == .putt ? putt(through: through) : full(through: through)
    }

    private static let pendulum = StrokeKinematics.throughPendulum
    private static let constant = StrokeKinematics.throughConstant
    private static let tour = StrokeKinematics.throughTour

    /// Seconds from cycle start to the top of the backswing.
    private func topTime(_ s: TempoSettings) -> TimeInterval {
        Double(s.global.getReadyMs + s.active.backswingMs) / 1000.0
    }

    /// Seconds from cycle start to impact.
    private func impactTime(_ s: TempoSettings) -> TimeInterval {
        let p = s.active
        let top = s.mode == .full ? p.topHoldMs : 0
        return Double(s.global.getReadyMs + p.backswingMs + top + p.downswingMs) / 1000.0
    }

    private func followSeconds(_ s: TempoSettings) -> TimeInterval {
        Double(StrokeKinematics.followDurationMs(s)) / 1000.0
    }

    /// Normalized units per second between two times.
    private func velocity(_ s: TempoSettings, from a: TimeInterval, to b: TimeInterval) -> Double {
        (StrokeKinematics.position(at: b, s) - StrokeKinematics.position(at: a, s)) / (b - a)
    }

    /// Second derivative at `t` from samples at t, t∓h, t∓2h, t∓3h (second-order one-sided), toward
    /// the past (`direction` −1) or the future (+1).
    private func acceleration(_ s: TempoSettings, at t: TimeInterval, h: Double, direction: Double) -> Double {
        let f = (0...3).map { StrokeKinematics.position(at: t + direction * Double($0) * h, s) }
        return (2 * f[0] - 5 * f[1] + 4 * f[2] - f[3]) / (h * h)
    }

    /// The position in LED indices, as the firmware states it.
    private func led(_ normalized: Double) -> Double { StrokeKinematics.center + normalized * StrokeKinematics.half }

    // MARK: position(at:) structure

    /// The putt's top is the reach behind the ball; the full swing's is where the swing length projects.
    @Test func positionAtTopIsTheBackswingsEnd() {
        for mode in Mode.allCases {
            let s = settings(mode, through: Self.tour)
            // Full: 71.5 (0.68 sin 268° + 0.32) LEDs from the ball, LED 45.79.
            let expected = mode == .putt ? Double(s.active.reachLeds) / StrokeKinematics.half
                : 71.5 * (0.68 * sin(268 * Double.pi / 180) + 0.32) / 71
            let pos = StrokeKinematics.position(at: topTime(s), s)
            #expect(abs(pos - expected) < 1e-9, "mode \(mode): pos \(pos) != \(expected)")
        }
    }

    @Test func getReadyHoldsCometAtCenter() {
        let s = putt(through: Self.tour)  // get-ready countdown 1000ms → comet at center for [0, 1s)
        #expect(StrokeKinematics.position(at: 0.0, s) == 0)
        #expect(StrokeKinematics.position(at: 0.5, s) == 0)
        #expect(StrokeKinematics.position(at: 0.999, s) == 0)
        #expect(StrokeKinematics.position(at: 1.0, s) == 0)   // stroke start, also at center
    }

    @Test func impactReturnsToCenter() {
        for mode in Mode.allCases {
            let s = settings(mode, through: Self.tour)
            #expect(abs(StrokeKinematics.position(at: impactTime(s), s)) < 1e-12, "mode \(mode)")
        }
    }

    @Test func zeroVelocityAtTopTurnaround() {
        for mode in Mode.allCases {
            let s = settings(mode, through: Self.tour)
            let t = topTime(s), dt = 1e-4
            let v = (StrokeKinematics.position(at: t + dt, s) - StrokeKinematics.position(at: t - dt, s)) / (2 * dt)
            #expect(abs(v) < 0.02, "mode \(mode): velocity at top = \(v), expected ~0")
        }
    }

    @Test func cometBoundsMatchSegments() {
        for through in [Self.pendulum, Self.constant, Self.tour] {
            let s = putt(through: through)                       // getReady 1 s, back 0.65 s
            let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
            // Backswing window [getReady, getReady+back): bounded [impact, amber].
            let backMid = StrokeKinematics.cometBounds(at: 1.0 + 0.35, s)
            #expect(abs(backMid.lo - 0) < 1e-12)
            #expect(abs(backMid.hi - reachN) < 1e-12)
            // Through-stroke (after the backswing): out to the finish on the far side, the amber behind.
            let finishN = through == Self.tour ? -1.78 * reachN : -reachN
            let stroke = StrokeKinematics.cometBounds(at: impactTime(s) + 0.1, s)
            #expect(abs(stroke.lo - finishN) < 1e-6, "through \(through)")
            #expect(abs(stroke.hi - reachN) < 1e-12)
        }
        // The full swing crosses the ball both ways, so it is bounded only by the strip, LED 0...143.
        let f = full(through: Self.pendulum)
        var t = 0.0
        while t < StrokeKinematics.cycleDuration(f) {
            let b = StrokeKinematics.cometBounds(at: t, f)
            #expect(abs(led(b.lo)) < 1e-12 && abs(led(b.hi) - 143) < 1e-12)
            t += 0.05
        }
    }

    @Test func cycleDurationComposesAllPhases() {
        // putt: 1000 + (650 + 325 + follow) + 600 + 3000. The pendulum mirrors the downswing and so
        // takes exactly as long; constant speed holds the impact speed, twice the average, so it
        // takes half: ⌊325 / 2⌋; the tour finish takes ⌊325 × 1.59⌋.
        let cases = [(Self.pendulum, 325), (Self.constant, 162), (Self.tour, 516)]
        for (through, follow) in cases {
            let s = putt(through: through)
            #expect(StrokeKinematics.followDurationMs(s) == follow)
            #expect(StrokeKinematics.strokeMs(s) == 650 + 325 + follow)
            #expect(StrokeKinematics.cycleMs(s) == 1000 + 650 + 325 + follow + 600)       // the stick's cycleDuration
            #expect(abs(StrokeKinematics.cycleDuration(s) - Double(5575 + follow) / 1000) < 1e-12)
        }
        // The putt never plays a top pause, so it is not in its cycle either; the full swing's is.
        var held = putt(through: Self.tour); held.apply(150, for: .topHoldMs)
        #expect(StrokeKinematics.cycleMs(held) == StrokeKinematics.cycleMs(putt(through: Self.tour)))
        var fullHeld = full(through: Self.pendulum); fullHeld.apply(150, for: .topHoldMs)
        #expect(StrokeKinematics.cycleMs(fullHeld) == StrokeKinematics.cycleMs(full(through: Self.pendulum)) + 150)
    }

    // MARK: Putt downswing — uniform acceleration (kinematics 2)

    @Test func puttDownswingIsUniformAcceleration() {
        let s = putt(through: Self.tour)                         // 650 / 325, reach 23, release 0
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        let top = topTime(s), down = 0.325
        // Progress s²: a quarter of the way down at half the time.
        for f in stride(from: 0.1, through: 0.9, by: 0.1) {
            let progress = 1 - StrokeKinematics.position(at: top + f * down, s) / reachN
            #expect(abs(progress - f * f) < 1e-12, "at \(f) of the downswing")
        }
        // One acceleration all the way: second differences are equal everywhere in the downswing.
        let h = 0.002
        let a0 = acceleration(s, at: top + 0.05, h: h, direction: 1)
        for t in stride(from: top + 0.05, to: top + down - 4 * h, by: 0.03) {
            #expect(abs(acceleration(s, at: t, h: h, direction: 1) / a0 - 1) < 1e-6)
        }
        #expect(abs(a0 - (-2 * reachN / (down * down))) < abs(a0) * 1e-6)
    }

    /// Impact speed is sigma = 2 + 2·release times the downswing's average speed: 2.0 at release 0,
    /// so backswing / (downswing time × impact speed) = 0.50, the tour ratio of means.
    @Test func puttImpactSpeedIsTwiceTheDownswingAverage() {
        for (release, sigma) in [(0, 2.0), (30, 2.6), (100, 4.0)] {
            let s = putt(release: release, through: Self.tour)
            let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
            let t = impactTime(s), h = 1e-5
            let vImpact = velocity(s, from: t - h - 1e-7, to: t - 1e-7)
            #expect(abs(vImpact / (-reachN / 0.325) - sigma) < 1e-3, "release \(release)")
            #expect(abs(StrokeKinematics.puttSigma(release01: Double(release) / 100) - sigma) < 1e-12)
        }
        // Half the impact speed at half the time, the mark of a constant acceleration.
        let s = putt(through: Self.tour)
        let mid = topTime(s) + 0.1625, h = 1e-5
        let vMid = velocity(s, from: mid - h, to: mid + h)
        let vImpact = velocity(s, from: impactTime(s) - h - 1e-7, to: impactTime(s) - 1e-7)
        #expect(abs(vMid / vImpact - 0.5) < 1e-4)
    }

    // MARK: Putt backswing — decelerates into the top at the downswing's first acceleration

    @Test func puttBackswingStartsAndEndsAtRest() {
        let s = putt(through: Self.tour)
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        let h = 1e-4
        #expect(abs(velocity(s, from: 1.0, to: 1.0 + h)) < reachN * 0.01)
        #expect(abs(velocity(s, from: topTime(s) - h, to: topTime(s))) < reachN * 0.01)
        #expect(StrokeKinematics.puttBackEase(0, topDecel: 8) == 0)
        #expect(abs(StrokeKinematics.puttBackEase(1, topDecel: 8.93) - 1) < 1e-15)
    }

    /// d = 2 (1 − release) R², the downswing's starting acceleration in units of reach / backswing²,
    /// so the acceleration does not jump at the top while d is inside 6…10.
    @Test func puttAccelerationIsContinuousThroughTheTop() {
        let cases = [putt(through: Self.tour),                               // R 2.0: d = 8
                     putt(670, 317, through: Self.tour),                     // R 2.11: d = 8.93
                     putt(720, 300, reach: 35, release: 30, through: Self.tour)]   // R 2.4, release 30: d = 8.06
        for s in cases {
            let p = s.active
            let ratio = Float(p.backswingMs) / Float(p.downswingMs)
            #expect(StrokeKinematics.puttTopDecel(p) == 2 * (1 - Float(p.release) / 100) * (ratio * ratio))
            let before = acceleration(s, at: topTime(s), h: 0.004, direction: -1)
            let after = acceleration(s, at: topTime(s), h: 0.004, direction: 1)
            #expect(abs(before / after - 1) < 0.02, "\(p.backswingMs) / \(p.downswingMs): \(before) then \(after)")
        }
    }

    /// Outside the measured shapes d is clamped: 6 is the symmetric parabola, halfway back at half
    /// the time; 10 is 3/8 of the way there.
    @Test func puttTopDecelerationIsClampedToTheMeasuredShapes() {
        let slow = putt(500, 500, reach: 30, through: Self.tour), quick = putt(900, 300, reach: 30, through: Self.tour)
        #expect(StrokeKinematics.puttTopDecel(slow.active) == 6)
        #expect(StrokeKinematics.puttTopDecel(quick.active) == 10)
        #expect(abs(StrokeKinematics.position(at: 1.25, slow) / (30 / StrokeKinematics.half) - 0.5) < 1e-12)
        #expect(abs(StrokeKinematics.position(at: 1.45, quick) / (30 / StrokeKinematics.half) - 0.375) < 1e-12)
        #expect(StrokeKinematics.puttBackEase(0.5, topDecel: 6) == 0.5)
        #expect(StrokeKinematics.puttBackEase(0.5, topDecel: 10) == 0.375)
        // A NaN ratio cannot leak out of the clamp: it comes back as a bound.
        let fromZeroOverZero = StrokeKinematics.puttTopDecel(Profile(0, 0, 23, 0, 0, 350))
        #expect(fromZeroOverZero == 6 || fromZeroOverZero == 10)
    }

    @Test func puttBackswingNeverMovesBackwards() {
        for s in [putt(500, 500, reach: 71, through: Self.tour),             // d = 6
                  putt(900, 300, reach: 71, through: Self.tour),             // d = 10
                  putt(720, 300, reach: 71, release: 30, through: Self.tour),
                  putt(600, 300, reach: 71, release: 100, through: Self.tour)] {
            var t = 1.0, last = 0.0
            while t < topTime(s) {
                let x = StrokeKinematics.position(at: t, s)
                #expect(x >= last)
                last = x
                t += 0.001
            }
        }
    }

    // MARK: Pendulum through-swing — the putt's downswing mirrored through the ball

    @Test func pendulumThroughSwingTakesAsLongAsTheDownswing() {
        for release in [0, 55, 100] {                            // release shapes it but never retimes it
            let p = putt(release: release, through: Self.pendulum)
            #expect(StrokeKinematics.followDurationMs(p) == 325)
            #expect(StrokeKinematics.followDurationMs(p) == p.active.downswingMs)
        }
        // The full swing plays its measured finish instead, kk B T_d / (rho (1 − c) sigma S), which the
        // release retimes through sigma: 84.5 ms at release 100 is Healy's contact-to-P8 for the driver.
        for (release, ms) in [(0, 95), (55, 88), (100, 84)] {
            #expect(StrokeKinematics.followDurationMs(full(through: Self.pendulum, release: release)) == ms, "release \(release)")
        }
        var s = putt(through: Self.pendulum)
        s.apply(500, for: .downswingMs)
        #expect(StrokeKinematics.followDurationMs(s) == 500)
        s.apply(0, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == 0)        // off is still off
    }

    /// Constant speed holds impact speed: downswing / sigma for the putt, B T_d / ((1 − c) sigma S) for
    /// the full swing, truncated. These are the firmware's spot values.
    @Test func constantThroughSwingTakesTheDownswingOverItsImpactSlope() {
        #expect(StrokeKinematics.followDurationMs(putt(670, 317, through: Self.constant)) == 158)
        #expect(StrokeKinematics.followDurationMs(putt(670, 317, release: 30, through: Self.constant)) == 121)
        #expect(StrokeKinematics.followDurationMs(putt(670, 100, release: 100, through: Self.constant)) == 25)
        #expect(StrokeKinematics.followDurationMs(putt(through: Self.constant)) == 162)         // ⌊325 / 2⌋
        #expect(StrokeKinematics.followDurationMs(full(through: Self.constant, release: 0)) == 52)     // ⌊22770 / 433.1⌋
        #expect(StrokeKinematics.followDurationMs(full(through: Self.constant, release: 100)) == 46)   // ⌊22770 / 487.2⌋
    }

    /// The putt's through-swing is its downswing reflected through impact, in place and in time:
    /// pos(impact + d) == 2·CENTER − pos(impact − d), which in offsets from centre is a sign flip.
    @Test func pendulumPuttMirrorsTheDownswingAboutImpact() {
        for release in [0, 40, 100] {
            let s = putt(release: release, through: Self.pendulum)
            let impact = impactTime(s), down = Double(s.active.downswingMs) / 1000.0
            var d = 0.005
            while d < down {
                let after = StrokeKinematics.position(at: impact + d, s)
                let before = StrokeKinematics.position(at: impact - d, s)
                #expect(abs(after + before) < 1e-9, "release \(release), \(d) s either side of impact")
                #expect(after < 0 && before > 0)
                #expect(abs(led(after) - (2 * StrokeKinematics.center - led(before))) < 1e-7)
                d += 0.005
            }
        }
    }

    /// It comes to rest exactly at the finish point and stays there through the hold: the reach past
    /// the ball for the putt, LED 0 for a full swing that reached shaft parallel (the shaft is still
    /// turning there, but across the strip, so the comet is at rest).
    @Test func pendulumThroughSwingEndsAtRestAtTheFinish() {
        for mode in Mode.allCases {
            let s = settings(mode, through: Self.pendulum)
            let impact = impactTime(s), h = 0.0005
            let fd = followSeconds(s)
            let finish = mode == .putt ? -Double(s.active.reachLeds) / StrokeKinematics.half
                                       : -StrokeKinematics.center / StrokeKinematics.half
            let vOut = velocity(s, from: impact, to: impact + h)
            #expect(vOut < 0)
            #expect(abs(velocity(s, from: impact + fd - h, to: impact + fd)) < abs(vOut) * 0.02, "mode \(mode)")
            #expect(abs(StrokeKinematics.position(at: impact + fd, s) - finish) < 1e-12, "mode \(mode)")
            #expect(abs(StrokeKinematics.position(at: impact + fd + 0.2, s) - finish) < 1e-12)
            // Always heading for the finish: it never doubles back on the way.
            var t = impact
            while t + 0.005 < impact + fd {
                #expect(StrokeKinematics.position(at: t + 0.005, s) < StrokeKinematics.position(at: t, s))
                t += 0.005
            }
        }
    }

    @Test func throughSwingStylesAgreeUpToImpactAndAtTheFinish() {
        for mode in Mode.allCases {
            let constant = settings(mode, through: Self.constant)
            let pendulum = settings(mode, through: Self.pendulum)
            let tour = settings(mode, through: Self.tour)
            let impact = impactTime(constant)
            var t = 0.0
            while t < impact {                                   // identical before the ball
                let c = StrokeKinematics.position(at: t, constant)
                #expect(c == StrokeKinematics.position(at: t, pendulum))
                #expect(c == StrokeKinematics.position(at: t, tour))
                t += 0.01
            }
            // Pendulum leaves at the same speed (the full swing's measured finish at rho times it, the
            // collision), then slows to rest at the same finish point.
            let h = 0.0005, fd = followSeconds(pendulum)
            let vOutC = velocity(constant, from: impact, to: impact + h)
            let vOutP = velocity(pendulum, from: impact, to: impact + h)
            let rho = mode == .putt ? 1 : 0.68                    // the driver's retention, at 268°
            #expect(abs(vOutP - rho * vOutC) < abs(vOutC) * 0.01, "mode \(mode)")
            #expect(abs(velocity(pendulum, from: impact + fd - h, to: impact + fd)) < abs(vOutC) * 0.02)
            let cEnd = impact + followSeconds(constant)
            #expect(abs(StrokeKinematics.position(at: impact + fd, pendulum) - StrokeKinematics.position(at: cEnd, constant)) < 1e-9)
        }
    }

    // MARK: Follow-through leaves at impact speed (firmware followDurMs)

    /// It leaves at the arrival speed and holds it: the comet's speed for the putt, the shaft's
    /// turning rate for the full swing (whose comet then slows as the shaft turns across the strip).
    @Test func constantFollowThroughLeavesImpactAtArrivalSpeedAndHoldsIt() {
        for mode in Mode.allCases {
            for release in [0, 60, 100] {
                var s = settings(mode, through: Self.constant)
                s.apply(release, for: .release)
                let t = impactTime(s), h = 0.0005
                let follow = followSeconds(s)
                let vIn = velocity(s, from: t - h - 1e-5, to: t - 1e-5)
                let vOut = velocity(s, from: t, to: t + h)
                // 3%: the duration is truncated to whole ms and vIn is a finite difference on a curve.
                #expect(abs(vOut - vIn) < abs(vIn) * 0.03, "mode \(mode) rel \(release): out \(vOut) vs in \(vIn)")
                if mode == .putt {
                    let vLate = velocity(s, from: t + follow - h - 1e-5, to: t + follow - 1e-5)
                    #expect(abs(vLate - vOut) < abs(vOut) * 1e-6, "rel \(release): slowed to \(vLate) from \(vOut)")
                } else {
                    let fd = StrokeKinematics.followDurationMs(s), impactMs = t * 1000
                    for f in [0.25, 0.5, 0.75] {
                        let beta = StrokeKinematics.fullPhase(atMs: impactMs + f * Double(fd), s.active, s.global, followMs: fd).beta
                        #expect(abs(beta - 90 * f) < 1e-9, "rel \(release): the shaft at \(f) of the follow-through")
                    }
                }
            }
        }
    }

    @Test func followThroughEndsAtTheFinishPoint() {
        for through in [Self.pendulum, Self.constant] {
            let p = putt(through: through)
            let pEnd = impactTime(p) + followSeconds(p)
            #expect(abs(StrokeKinematics.position(at: pEnd, p) + Double(p.active.reachLeds) / StrokeKinematics.half) < 1e-9)
            let f = full(through: through)
            let fEnd = impactTime(f) + followSeconds(f)
            #expect(abs(StrokeKinematics.position(at: fEnd, f) + StrokeKinematics.center / StrokeKinematics.half) < 1e-9)
        }
    }

    // MARK: Tour finish (…0016 = 2): coast at impact speed, then slow to rest 1.78 × reach past the ball

    @Test func tourFinishLengthAndTime() {
        let s = putt(670, 317, through: Self.tour)               // the tour average, reach 23
        #expect(StrokeKinematics.tourScale(reachLeds: 23) == 1)
        #expect(StrokeKinematics.followDurationMs(s) == 504)      // ⌊317 × 1.59⌋
        #expect(StrokeKinematics.puttFinishLeds(s) == Double(Float(1.78) * 23))
        let impact = impactTime(s), fd = followSeconds(s)
        let finish = -StrokeKinematics.puttFinishLeds(s) / StrokeKinematics.half
        #expect(abs(StrokeKinematics.position(at: impact + fd, s) - finish) < 1e-12)
        #expect(abs(StrokeKinematics.position(at: impact + fd + 0.3, s) - finish) < 1e-12)     // the hold
        #expect(abs(led(finish) - (StrokeKinematics.center - 1.78 * 23)) < 1e-5)
        // Not clipped at the old −reach wall on its way out there.
        #expect(abs(StrokeKinematics.cometBounds(at: impact + fd * 0.9, s).lo - finish) < 1e-12)
    }

    /// It leaves the ball at impact speed and holds it for the coast, phi = (1.78 − 1.59) / 1.59 of
    /// the finish's time; the speed is the same either side of the join; then it slows to rest at
    /// the finish and never doubles back on the way.
    @Test func tourFinishCoastsThenSlowsToRest() {
        for release in [0, 60] {
            let s = putt(670, 317, release: release, through: Self.tour)
            let impact = impactTime(s), fd = followSeconds(s), h = 1e-5
            let sigma = 2 + 2 * Double(release) / 100
            let phi = (1.78 - 1.59) / ((sigma - 1) * 1.59)
            let join = impact + phi * fd
            let vIn = velocity(s, from: impact - h - 1e-7, to: impact - 1e-7)
            let vOut = velocity(s, from: impact, to: impact + h)
            // The finish's time is truncated to whole ms, so it leaves up to 1/fd faster (0.006% here).
            #expect(abs(vOut / vIn - 1) < 0.002, "release \(release)")
            #expect(abs(velocity(s, from: join - 0.005 - h, to: join - 0.005) / vOut - 1) < 1e-9, "a coast")
            let beforeJoin = velocity(s, from: join - h, to: join)
            let afterJoin = velocity(s, from: join, to: join + h)
            #expect(abs(afterJoin / beforeJoin - 1) < 1e-3, "the join")
            #expect(velocity(s, from: join + 0.2, to: join + 0.2 + h) / vOut < 0.7)          // slowing after it
            #expect(abs(velocity(s, from: impact + fd - h, to: impact + fd)) < abs(vOut) * 0.001)   // at rest
            var t = impact
            while t + 0.005 < impact + fd {
                #expect(StrokeKinematics.position(at: t + 0.005, s) < StrokeKinematics.position(at: t, s))
                t += 0.005
            }
        }
        #expect(abs(StrokeKinematics.tourEase(1, release01: 0) - 1) < 1e-15)
        #expect(StrokeKinematics.tourEase(0, release01: 0) == 0)
    }

    /// 1.78 × 40 = 71.2 fits in the 71.5 LEDs past the ball; 1.78 × 41 does not. From there the
    /// finish lands exactly on LED 0, and its time shrinks by the same factor (firmware spot values).
    @Test func tourFinishIsCappedAtTheStripEndFromReach41() {
        #expect(StrokeKinematics.tourScale(reachLeds: 40) == 1)
        #expect(StrokeKinematics.tourScale(reachLeds: 41) < 1)
        #expect(StrokeKinematics.followDurationMs(putt(670, 317, reach: 40, through: Self.tour)) == 504)
        #expect(StrokeKinematics.followDurationMs(putt(670, 317, reach: 41, through: Self.tour)) == 493)
        #expect(StrokeKinematics.followDurationMs(putt(670, 317, reach: 71, through: Self.tour)) == 285)
        #expect(StrokeKinematics.followDurationMs(putt(100, 100, reach: 71, through: Self.tour)) == 89)
        #expect(StrokeKinematics.followDurationMs(putt(5000, 5000, reach: 1, through: Self.tour)) == 7950)
        for reach in [41, 60, 71] {
            let s = putt(670, 317, reach: reach, through: Self.tour)
            #expect(StrokeKinematics.tourFinishLeds(reachLeds: reach) == 71.5)          // exactly CENTER
            #expect(StrokeKinematics.puttFinishLeds(s) == StrokeKinematics.center)
            let end = impactTime(s) + followSeconds(s)
            #expect(abs(led(StrokeKinematics.position(at: end + 0.1, s))) < 1e-12, "reach \(reach): hold on LED 0")
            // Never past it on the way.
            var t = impactTime(s)
            while t < end { #expect(led(StrokeKinematics.position(at: t, s)) > -1e-12); t += 0.002 }
        }
        let uncapped = putt(670, 317, reach: 40, through: Self.tour)
        #expect(abs(led(StrokeKinematics.position(at: impactTime(uncapped) + 0.6, uncapped))
                    - (StrokeKinematics.center - Double(Float(1.78) * 40))) < 1e-12)
    }

    /// Length and time shrink together, so even a capped finish leaves the ball at arrival speed.
    @Test func tourFinishLeavesImpactAtArrivalSpeed() {
        for reach in [23, 41, 60] {
            for release in [0, 60, 100] {
                let s = putt(reach: reach, release: release, through: Self.tour)
                let t = impactTime(s), h = 1e-5
                let vIn = velocity(s, from: t - h - 1e-7, to: t - 1e-7)
                let vOut = velocity(s, from: t, to: t + h)
                #expect(abs(vOut / vIn - 1) < 0.015, "reach \(reach) rel \(release): out \(vOut) vs in \(vIn)")
            }
        }
    }

    /// The tour finish is the putt's: a full swing plays it as the pendulum (its measured finish).
    @Test func fullSwingTourFinishIsThePendulum() {
        let tour = full(through: Self.tour, release: 55), pendulum = full(through: Self.pendulum, release: 55)
        #expect(StrokeKinematics.followDurationMs(tour) == StrokeKinematics.followDurationMs(pendulum))
        #expect(StrokeKinematics.cycleMs(tour) == StrokeKinematics.cycleMs(pendulum))
        var t = 0.0
        while t < StrokeKinematics.cycleDuration(tour) {
            #expect(StrokeKinematics.position(at: t, tour) == StrokeKinematics.position(at: t, pendulum))
            #expect(StrokeKinematics.cometBounds(at: t, tour) == StrokeKinematics.cometBounds(at: t, pendulum))
            t += 0.001
        }
    }

    @Test func tourFinishWithTheFollowThroughOffIsStillOff() {
        var s = putt(through: Self.tour)
        s.apply(0, for: .followMs)
        #expect(StrokeKinematics.followDurationMs(s) == 0)
        #expect(abs(StrokeKinematics.position(at: impactTime(s) + 0.05, s)) < 1e-12)
        #expect(StrokeKinematics.cycleMs(s) == 1000 + 650 + 325 + 600)
    }

    @Test func followThroughTimeIgnoresTheFollowMsNumberButHonoursOff() {
        for through in [Self.pendulum, Self.constant, Self.tour] {
            var s = putt(through: through)
            s.apply(350, for: .followMs)
            let a = StrokeKinematics.followDurationMs(s)
            s.apply(3000, for: .followMs)
            #expect(StrokeKinematics.followDurationMs(s) == a)        // the number is unused…
            s.apply(0, for: .followMs)
            #expect(StrokeKinematics.followDurationMs(s) == 0)        // …but 0 still means no follow-through
            #expect(abs(StrokeKinematics.position(at: impactTime(s) + 0.05, s)) < 1e-9)
        }
    }
}
