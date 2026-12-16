//
//  FullSwingKinematicsTests.swift
//  OSSTempoTests
//
//  The full swing's durations are the stick's to the millisecond: the exhaustive duration checksums
//  of `full_vectors.json` (the firmware's KIN_CHECKSUM_FULL_*), each preset's follow-through, roll
//  leg and amber LED, the amber LED for every swing length, and the top flash. Then the shape of the
//  swing model on a coarse grid: the release law, joins, the impact speed and the step at impact,
//  monotonic club angles, bounds and landmarks (the model is described in the firmware repo's
//  `docs/swing-model.md`). Every expectation is written from an explicit profile, never from
//  `Profile.fullDefault`, so a change of default moves none of them. The sample-by-sample agreement
//  with the stick is StrokeKinematicsParityTests.
//

import Foundation
import Testing
@testable import OSSTempo

@Suite struct FullSwingKinematicsTests {

    /// h = 2166136261; for each duration v, h = (h XOR v) × 16777619 mod 2^32.
    fileprivate struct Checksum {
        var hash: UInt32 = 2_166_136_261
        var count = 0
        mutating func add(_ v: Int) { hash = (hash ^ UInt32(v)) &* 16_777_619; count += 1 }
    }

    /// The firmware's `PROFILE_DEFAULT_FULL` (Elite · driver, 842 / 253 ms, 268°, release 100), the
    /// profile its checksum sweeps start from.
    fileprivate static let eliteDriver = Profile(842, 253, 60, 0, 100, 300, 0, 70, 1, 268)

    private static let measured = StrokeKinematics.throughPendulum
    private static let constant = StrokeKinematics.throughConstant

    private func followSweep(style: Int, swings: ClosedRange<Int>, releases: ClosedRange<Int>) -> Checksum {
        Self.followSweep(style: style, swings: swings, releases: releases)
    }

    /// The firmware's `kinSwingFollowSweep`: swing (outer) → release → downswing 100...5000 (inner).
    fileprivate static func followSweep(style: Int, swings: ClosedRange<Int>, releases: ClosedRange<Int>) -> Checksum {
        var c = Checksum()
        var p = eliteDriver
        for swing in swings {
            p.swingDeg = swing
            for release in releases {
                p.release = release
                for down in 100...5000 {
                    p.downswingMs = down
                    c.add(StrokeKinematics.followDurationMs(p, mode: .full, throughMode: style))
                }
            }
        }
        return c
    }

    // MARK: The exhaustive checksums (firmware golden_kinematics.cpp, web check_full_kinematics.js)

    @Test func measuredFinishOverEverySwingLength() throws {
        let c = followSweep(style: Self.measured, swings: 1...300, releases: 100...100)
        #expect(c.count == 1_470_300)
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_FOLLOW")))
    }

    @Test func measuredFinishOverEveryRelease() throws {
        let c = followSweep(style: Self.measured, swings: 268...268, releases: 0...100)
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_RELEASE")))
    }

    @Test func constantSpeedOverEverySwingLength() throws {
        let c = followSweep(style: Self.constant, swings: 1...300, releases: 100...100)
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_CONSTANT")))
    }

    @Test func rollingApproachOverEverySwingLengthAndBackswing() throws {
        var c = Checksum()
        var p = Self.eliteDriver
        for swing in 1...300 {
            p.swingDeg = swing
            for back in 100...5000 {
                p.backswingMs = back
                c.add(StrokeKinematics.swingRollLegMs(p))
            }
        }
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_ROLL")))
    }

    /// The Wedge shot's measured finish over every swing length, firmware `kinChecksumWedgeFollow`:
    /// c held at 0.030 past 247° and ρ 0.85 for every swing.
    @Test func wedgeFinishOverEverySwingLength() throws {
        var c = Checksum()
        var p = Self.eliteDriver
        p.release = 100
        for swing in 1...300 {
            p.swingDeg = swing
            for down in 100...5000 {
                p.downswingMs = down
                c.add(StrokeKinematics.followDurationMs(p, mode: .wedge, throughMode: Self.measured))
            }
        }
        #expect(c.count == 1_470_300)
        #expect(c.hash == (try FullVectors.vectors().checksum("WEDGE_FOLLOW")))
    }

    /// The Wedge shot's c and ρ by swing length: the full swing's up to 247°, then held.
    @Test func theWedgeShotKeepsAWedgesReleaseAndRetention() {
        for S: Float in [1, 90, 181, 200, 246] {
            #expect(StrokeKinematics.swingC(S, mode: .wedge) == StrokeKinematics.swingC(S, mode: .full), "c at \(S)")
        }
        for S: Float in [247, 257, 268, 300] {
            #expect(StrokeKinematics.swingC(S, mode: .wedge) == 0.030, "c at \(S)")
            #expect(StrokeKinematics.swingRho(S, mode: .wedge) == 0.85, "rho at \(S)")
        }
        #expect(StrokeKinematics.swingC(268, mode: .full) == 0.192 && StrokeKinematics.swingRho(268, mode: .full) == 0.68)
    }

    /// The tour finish (2) plays as the measured finish (0) in the full swing.
    @Test func theTourFinishIsTheMeasuredFinish() {
        var p = Self.eliteDriver
        for swing in [1, 90, 156, 268, 300] {
            p.swingDeg = swing
            #expect(StrokeKinematics.followDurationMs(p, mode: .full, throughMode: StrokeKinematics.throughTour)
                    == StrokeKinematics.followDurationMs(p, mode: .full, throughMode: Self.measured))
        }
    }

    // MARK: full_vectors.json: presets, amber, top flash

    @Test func everySwingPresetHasTheSticksDurationsAndAmber() throws {
        let presets = try FullVectors.vectors().presets
        #expect(presets.count == 27)
        for v in presets {
            let mode = try #require(Mode(rawValue: UInt8(v.mode)))
            let p = Profile(backswingMs: v.backswingMs, downswingMs: v.downswingMs, reachLeds: 60,
                            topHoldMs: v.topHoldMs, release: v.release, followMs: 300, swingDeg: v.swingDeg)
            #expect(StrokeKinematics.followDurationMs(p, mode: mode, throughMode: Self.measured) == v.followDurMeasured, "\(v.id)")
            #expect(StrokeKinematics.followDurationMs(p, mode: mode, throughMode: Self.constant) == v.followDurConstant, "\(v.id)")
            #expect(StrokeKinematics.swingRollLegMs(p) == v.rollLegMs, "\(v.id)")
            #expect(StrokeKinematics.amberLed(p, mode: mode) == v.amberLed, "\(v.id)")
        }
    }

    /// The top's LED for swing lengths 0...301 (0 and 301 show the clamp); 207 and 208 round onto the
    /// ball and are moved one LED away from the target.
    @Test func theAmberLedForEverySwingLength() throws {
        let table = try FullVectors.vectors().amberLed
        #expect(table.count == 302)
        var p = Self.eliteDriver
        for (swing, want) in table.enumerated() {
            p.swingDeg = swing
            #expect(StrokeKinematics.amberLed(p, mode: .full) == want, "swing \(swing)")
        }
        #expect(table[207] == 73 && table[208] == 73)
        // The putt's amber is the reach behind the ball, whatever the swing length.
        #expect(StrokeKinematics.amberLed(Self.eliteDriver, mode: .putt) == 72 + 60)
    }

    @Test func theTopFlashIsLitForItsTimeFromTheTop() throws {
        var s = TempoSettings(mode: .full, profiles: [Self.eliteDriver, Self.eliteDriver])
        s.global.getReadyMs = 1000
        let vectors = try FullVectors.vectors().topFlash
        for v in vectors {
            #expect(StrokeKinematics.topFlash(at: Double(v[0]) / 1000, s, flashMs: v[1]) == (v[2] == 1), "\(v)")
        }
        // The putt never flashes, even on the same profile at a time the swing is lit: 1850 and 1896 ms
        // are inside the flash (1842...1905) and on the stick's 8 ms frame grid.
        for t in [1.850, 1.896] {
            #expect(StrokeKinematics.topFlash(at: t, s, flashMs: 64), "lit in the full swing at \(t) s")
            s.mode = .putt
            #expect(!StrokeKinematics.topFlash(at: t, s, flashMs: 64), "never in the putt (\(t) s)")
            s.mode = .full
        }
    }

    /// The comet is dimmed while the club is above shaft parallel, beta > 90°, and full at it: a
    /// 90° swing's top pause sits exactly on shaft parallel and stays full; a 91° one is dimmed.
    @Test func theCometDimsOnlyAboveShaftParallel() {
        for (S, level) in [(90, 255), (91, 96), (89, 255)] {
            let s = settings(swing(S, top: 200))                     // top pause 1842...2042 ms
            for u in [1850.0, 1950.0, 2040.0] {
                #expect(StrokeKinematics.fullPhase(atMs: u, s.active, s.global,
                                                   followMs: StrokeKinematics.followDurationMs(s)).segment == .top)
                #expect(StrokeKinematics.cometLevel(at: u / 1000, s, dim: 96) == level, "\(S)° at \(u) ms")
            }
        }
        // Full in the hitting zone and through the finish, whatever the swing.
        let driver = settings(swing(268))
        for u in [1000.0, 1050.0, 2090.0, 2120.0, 2300.0] {
            #expect(StrokeKinematics.cometLevel(at: u / 1000, driver, dim: 96) == 255, "at \(u) ms")
        }
        #expect(StrokeKinematics.cometLevel(at: 1.6, driver, dim: 96) == 96, "above shaft parallel late in the backswing")
    }

    /// A profile saved before the swing length existed plays the firmware's default, 268.
    @Test func theSwingLengthDefaultsTo268() throws {
        #expect(Profile.defaultSwingDeg == 268)
        #expect(Profile(800, 267, 60, 0, 55, 300).swingDeg == 268)
        let old = Data(#"{"backswingMs":842,"downswingMs":253,"reachLeds":60,"topHoldMs":0,"release":100,"followMs":300}"#.utf8)
        #expect(try JSONDecoder().decode(Profile.self, from: old) == Self.eliteDriver)
        #expect(Profile(842, 253, 60, 0, 100, 300, 0, 70, 1, 0).clamped().swingDeg == 1)
        #expect(Profile(842, 253, 60, 0, 100, 300, 0, 70, 1, 400).clamped().swingDeg == 300)
    }

    // MARK: Shape, on a coarse grid

    private static let W = StrokeKinematics.swingW
    private static let center = StrokeKinematics.center

    private func settings(_ p: Profile, through: Int = StrokeKinematics.throughPendulum, rolling: Bool = false,
                          getReady: Int = 1000) -> TempoSettings {
        var s = TempoSettings(mode: .full)
        s.active = p
        s.global.throughMode = through
        s.global.startMode = rolling ? StrokeKinematics.startRolling : 0
        s.global.getReadyMs = getReady
        return s
    }

    private func led(_ s: TempoSettings, atMs u: Double) -> Double {
        StrokeKinematics.fullPosition(atMs: u, s.active, s.global, mode: s.mode,
                                      followMs: StrokeKinematics.followDurationMs(s))
    }

    private func phase(_ s: TempoSettings, atMs u: Double) -> StrokeKinematics.SwingPhase {
        StrokeKinematics.fullPhase(atMs: u, s.active, s.global, followMs: StrokeKinematics.followDurationMs(s))
    }

    /// The segment boundaries in ms from the cycle start: top, end of the top pause, impact, finish.
    private func boundaries(_ s: TempoSettings) -> (top: Int, down: Int, impact: Int, finish: Int) {
        let p = s.active, top = s.global.getReadyMs + p.backswingMs
        let down = top + p.topHoldMs, impact = down + p.downswingMs
        return (top, down, impact, impact + StrokeKinematics.followDurationMs(s))
    }

    private func swing(_ swingDeg: Int, back: Int = 842, down: Int = 253, top: Int = 0, release: Int = 100) -> Profile {
        Profile(back, down, 60, top, release, 300, 0, 70, 1, swingDeg)
    }

    private static let coarseSwings = Array(stride(from: 1, through: 300, by: 13)) + [90, 181, 182, 207, 208, 247, 257, 268, 300]

    /// c(S) is continuous, held outside its knots, exactly 0.030f / 0.087f / 0.192f at 247 / 257 /
    /// 268 and on, and below 1/5 so q keeps its speed peak at impact.
    @Test func theReleaseLawIsContinuousAndHitsEachClub() {
        let c = { (S: Float) in StrokeKinematics.swingC(S, mode: .full) }
        #expect(c(1) == 0 && c(181) == 0)
        #expect(c(247) == 0.030 && c(257) == 0.087 && c(268) == 0.192 && c(300) == 0.192)
        #expect(StrokeKinematics.swingCMax < 0.2)
        for knot: Float in [181, 247, 257, 268] {
            #expect(abs(c(knot - 1e-3) - c(knot)) < 1e-4, "continuous at \(knot)")
        }
        // The impact speed at a fixed tempo, (1 − c) S, rises with the swing except from the PW's 247°
        // to the driver's 268°, where the strip scale of the longer club outweighs its swing.
        let speed = { (S: Int) in (1 - c(Float(S))) * Float(S) }
        for S in 1..<300 where !(247..<268).contains(S) { #expect(speed(S + 1) > speed(S), "at \(S)") }
        for S in 247..<268 { #expect(speed(S + 1) < speed(S), "falls at \(S)") }
    }

    /// The downswing's projection below shaft parallel is (1 − c) sin beta + c sin⁵ beta with sin⁵
    /// formed as ((((x·x)·x)·x)·x) from one sine, exactly as the firmware and the web page form it, so
    /// the three agree bit for bit (`pow` rounds differently).
    @Test func theFifthPowerIsFourLeftAssociatedProducts() {
        var differsFromPow = 0
        for c in [0.0, 0.030, 0.087, 0.192] {
            var beta = 0.25
            while beta <= 90 {
                let x = sin(beta * (Double.pi / 180))              // in radians as the projection converts it
                let fifth = (((x * x) * x) * x) * x
                #expect(StrokeKinematics.swingProjectDown(beta, c: c) == (1 - c) * x + c * fifth, "beta \(beta), c \(c)")
                if fifth != pow(x, 5) { differsFromPow += 1 }
                beta += 0.25
            }
        }
        #expect(differsFromPow > 0, "the grid must tell the product from pow")
    }

    /// Position is continuous at every join: just before and at each boundary the comet is
    /// in the same place, for both starts, both styles, a top pause, every release shape.
    @Test func positionIsContinuousAtEveryJoin() {
        var joins = 0
        for S in Self.coarseSwings {
            for release in [0, 50, 100] {
                for top in [0, 150] {
                    for through in [Self.measured, Self.constant] {
                        for rolling in [false, true] {
                            let s = settings(swing(S, top: top, release: release), through: through, rolling: rolling)
                            let b = boundaries(s)
                            for e in [s.global.getReadyMs, b.top, b.down, b.impact, b.finish] {
                                let before = led(s, atMs: Double(e) - 1e-9), on = led(s, atMs: Double(e))
                                #expect(abs(before - on) < 1e-6, "S \(S) r \(release) top \(top) through \(through) rolling \(rolling) at \(e)")
                                joins += 1
                            }
                        }
                    }
                }
            }
        }
        #expect(joins > 2000)
    }

    /// The comet's X-speed just before impact is the scaled measured head speed for the three
    /// clubs (Madrid 2020: 49.4 / 42.1 / 38.2 m/s; W 1.47 / 1.17 / 1.08 m), to 0.1%.
    @Test func impactSpeedIsTheMeasuredHeadSpeedForEachClub() {
        let clubs = [(swing(268, back: 842, down: 253), 49.4, 1.47),       // Elite · driver
                     (swing(257, back: 802, down: 256), 42.1, 1.17),       // Elite · 5-iron
                     (swing(247, back: 777, down: 266), 38.2, 1.08)]       // Elite · pitching wedge
        for (p, v, w) in clubs {
            let s = settings(p), impact = Double(boundaries(s).impact), h = 1e-4
            let comet = (led(s, atMs: impact - h) - led(s, atMs: impact)) / h          // LEDs per ms
            let scaled = v / w * Self.W / 1000
            #expect(abs(comet / scaled - 1) < 1e-3, "\(p.swingDeg)°: \(comet) LED/ms against \(scaled)")
        }
    }

    /// The X-speed over the last 60 ms of the downswing peaks at impact.
    @Test func theDownswingIsFastestAtImpact() {
        for S in Self.coarseSwings {
            for release in [0, 50, 100] {
                for down in [100, 253, 5000] {
                    let s = settings(swing(S, down: down, release: release)), impact = Double(boundaries(s).impact)
                    let h = 0.01, atImpact = (led(s, atMs: impact - h) - led(s, atMs: impact)) / h
                    var t = impact - min(60, Double(down))
                    while t < impact - h {
                        let v = abs(led(s, atMs: t + h) - led(s, atMs: t)) / h
                        #expect(v <= atImpact * (1 + 1e-4), "S \(S) r \(release) Td \(down) at \(impact - t) ms before impact")
                        t += 1
                    }
                }
            }
        }
    }

    /// The measured finish leaves the ball at rho times the arrival speed (the collision), within the
    /// whole-millisecond truncation of its time; constant speed leaves at the arrival speed.
    @Test func theStepAtImpactIsTheCollision() {
        for S in [25, 90, 181, 214, 247, 257, 268, 300] {
            for release in [0, 100] {
                for down in stride(from: 100, through: 5000, by: 700) {
                    let p = swing(S, down: down, release: release)
                    let rho = Double(StrokeKinematics.swingRho(Float(S), mode: .full))
                    for through in [Self.measured, Self.constant] {
                        let s = settings(p, through: through), impact = Double(boundaries(s).impact), h = 1e-4
                        let vIn = (led(s, atMs: impact - h) - led(s, atMs: impact)) / h
                        let vOut = (led(s, atMs: impact) - led(s, atMs: impact + h)) / h
                        let fd = Double(StrokeKinematics.followDurationMs(s))
                        let want = through == Self.measured ? rho : 1
                        #expect(abs(vOut / vIn - want) <= want / fd + 0.005, "S \(S) r \(release) Td \(down) through \(through)")
                    }
                }
            }
        }
    }

    /// The club angle only moves one way in each segment: out in the backswing, back in the
    /// downswing, on past the ball in the follow-through; and the comet stays on the strip.
    @Test func eachSegmentMovesOneWayAndStaysOnTheStrip() {
        for S in Self.coarseSwings {
            for release in [0, 25, 50, 75, 100] {
                for rolling in [false, true] {
                    let s = settings(swing(S, release: release), rolling: rolling)
                    let cycle = StrokeKinematics.cycleMs(s)
                    var last = phase(s, atMs: 0)
                    var u = 0.5
                    while u < Double(cycle) {
                        let now = phase(s, atMs: u)
                        if now.segment == last.segment {
                            switch now.segment {
                            case .backswing, .follow: #expect(now.beta >= last.beta, "S \(S) at \(u) ms")
                            case .downswing:          #expect(now.beta <= last.beta, "S \(S) at \(u) ms")
                            default:                  #expect(now.beta == last.beta)
                            }
                        }
                        let x = led(s, atMs: u)
                        #expect(x >= -1e-9 && x <= 143 + 1e-9, "S \(S) at \(u) ms: LED \(x)")
                        last = now
                        u += 0.5
                    }
                }
            }
        }
    }

    /// After impact the X-speed never rises again, in both styles.
    @Test func theFollowThroughNeverSpeedsUp() {
        for S in Self.coarseSwings {
            for through in [Self.measured, Self.constant] {
                let s = settings(swing(S, release: 0), through: through), b = boundaries(s)
                var last = Double.infinity, u = Double(b.impact)
                while u + 0.5 <= Double(b.finish) {
                    let v = (led(s, atMs: u) - led(s, atMs: u + 0.5)) / 0.5
                    #expect(v >= -1e-12 && v <= last + 1e-9, "S \(S) through \(through) at \(u) ms")
                    last = v
                    u += 0.5
                }
            }
        }
    }

    /// The top pause sits where the backswing ended and the downswing starts; the finish holds at
    /// CENTER − W sin B, exactly LED 0 once the swing reaches shaft parallel; off, it holds on the ball.
    @Test func theLandmarks() {
        for S in Self.coarseSwings {
            let s = settings(swing(S, top: 200)), b = boundaries(s)
            let x = sin(Double(S) * .pi / 180)
            let top = 71.5 + 71.5 * (S <= 90 ? x : 0.68 * x + 0.32)
            #expect(abs(led(s, atMs: Double(b.top)) - top) < 1e-12)
            #expect(abs(led(s, atMs: Double(b.down) - 1e-6) - top) < 1e-12)
            #expect(abs(led(s, atMs: Double(b.down)) - top) < 1e-9)
            let hold = 71.5 - 71.5 * sin(min(90, Double(S)) * .pi / 180)
            #expect(abs(led(s, atMs: Double(b.finish) + 1) - hold) < 1e-12)
            if S >= 90 { #expect(led(s, atMs: Double(b.finish) + 1) == 0) }
            var off = s
            off.active.followMs = 0
            #expect(StrokeKinematics.followDurationMs(off) == 0)
            #expect(led(off, atMs: Double(b.impact) + 5) == Self.center)
        }
    }

    /// A zeroed swing length plays exactly as 1, in durations and in positions.
    @Test func aZeroSwingLengthPlaysAsOne() {
        let zero = settings(swing(0)), one = settings(swing(1))
        #expect(StrokeKinematics.followDurationMs(zero) == StrokeKinematics.followDurationMs(one))
        #expect(StrokeKinematics.rollLegMs(zero) == StrokeKinematics.rollLegMs(one))
        #expect(StrokeKinematics.amberLed(zero.active, mode: .full) == 73)
        var u = 0.0
        while u < Double(StrokeKinematics.cycleMs(one)) {
            #expect(led(zero, atMs: u) == led(one, atMs: u))
            u += 3
        }
    }

    /// The swing functions read only what they are given: the same profile and globals give the same
    /// stroke whichever mode the settings around them are in.
    @Test func theSwingFunctionsReadOnlyTheirArguments() {
        let p = swing(156, release: 0)
        var asFull = settings(p), asPutt = settings(p)
        asPutt.mode = .putt
        asFull.profiles[0] = Profile(500, 500, 30, 0, 0, 350)        // a different putt beside it
        let fd = StrokeKinematics.followDurationMs(p, mode: .full, throughMode: Self.measured)
        var u = 0.0
        while u < Double(StrokeKinematics.cycleMs(asFull)) {
            let a = StrokeKinematics.fullPosition(atMs: u, asFull.active, asFull.global, mode: .full, followMs: fd)
            let b = StrokeKinematics.fullPosition(atMs: u, asPutt.profiles[1], asPutt.global, mode: .full, followMs: fd)
            #expect(a == b)
            u += 5
        }
    }
}

/// The two cross sweeps, 148.5 M follow-through durations each: every swing length, release and
/// downswing, in both styles. They take about 18 s each in a Debug build, so they run only when
/// OSSTEMPO_FULL_SWEEPS=1 is set, which `Tools/test.sh all` does. The firmware's host test and the
/// web page's check pin the same two checksums on every run, and the four smaller sweeps above
/// (every swing length or every release, with every downswing) run in the unit suite.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OSSTEMPO_FULL_SWEEPS"] == "1",
                "set OSSTEMPO_FULL_SWEEPS=1 (Tools/test.sh all does)"))
struct FullSwingCrossSweepTests {

    @Test func measuredFinishOverEverySwingReleaseAndDownswing() throws {
        let c = FullSwingKinematicsTests.followSweep(style: StrokeKinematics.throughPendulum, swings: 1...300, releases: 0...100)
        #expect(c.count == 148_500_300)
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_CROSS_MEASURED")))
    }

    @Test func constantSpeedOverEverySwingReleaseAndDownswing() throws {
        let c = FullSwingKinematicsTests.followSweep(style: StrokeKinematics.throughConstant, swings: 1...300, releases: 0...100)
        #expect(c.count == 148_500_300)
        #expect(c.hash == (try FullVectors.vectors().checksum("FULL_CROSS_CONSTANT")))
    }
}
