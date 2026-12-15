//
//  RollingStartTests.swift
//  OSSTempoTests
//
//  The rolling-start countdown (…0018): the registry entry and where the value is stored, the
//  approach the strip preview draws (a steady roll in from the target side at the speed the
//  backswing then leaves the ball with, overlaid on the end of the get-ready time), and the write
//  path to the stick.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct RollingStartParamTests {

    @Test func registryMatchesTheFirmware() {
        #expect(Param.rollingStart.tail == "0018")
        #expect(Param.rollingStart.uuid == "6e400018-b5a3-f393-e0a9-e50e24dcca9e")
        #expect(Param.rollingStart.scope == .global)
        #expect(Param.rollingStart.width == .u8)
        #expect(Param.rollingStart.clampRange == 0...1)
        #expect(!Param.rollingStart.notifies)
    }

    @Test func encodesAsOneByteAndClamps() {
        #expect(GATTCodec.encode(.rollingStart, 0) == Data([0x00]))
        #expect(GATTCodec.encode(.rollingStart, 1) == Data([0x01]))
        #expect(GATTCodec.encode(.rollingStart, 7) == Data([0x01]))
        #expect(GATTCodec.decode(.rollingStart, Data([0x01])) == 1)
    }

    @Test func optionalSoOlderFirmwareStillConnects() {
        #expect(Param.optionalParams.contains(.rollingStart))
        #expect(!Param.requiredParams.contains(.rollingStart))
    }

    @Test func livesInGlobalSettingsAndDefaultsToStanding() {
        var s = TempoSettings()
        #expect(s.global.startMode == 0)
        #expect(s.value(for: .rollingStart, control: .loop, flip: 0, autoOff: 0) == 0)
        s.apply(1, for: .rollingStart)
        #expect(s.global.startMode == StrokeKinematics.startRolling)
        #expect(GlobalSettings(startMode: 9).clamped().startMode == 1)
    }

    /// It is a stroke setting like the through-swing style, so a saved configuration carries it,
    /// and one saved before the setting existed loads as the standing countdown.
    @Test func savedConfigurationsCarryItAndOldOnesDefault() throws {
        var settings = TempoSettings(mode: .putt)
        settings.apply(1, for: .rollingStart)
        let config = Configuration.snapshot(of: settings, name: "Putt", sortIndex: 0)
        let back = try JSONDecoder().decode(Configuration.self, from: try JSONEncoder().encode(config))
        #expect(back.global.startMode == 1)
        #expect(back.applied(to: TempoSettings()).global.startMode == 1)

        let old = Data(#"{"brightness":40,"getReadyMs":1000,"holdMs":600,"restMs":3000,"railsLit":1}"#.utf8)
        #expect(try JSONDecoder().decode(GlobalSettings.self, from: old).startMode == 0)
    }
}

@Suite struct RollingStartKinematicsTests {

    private func rolling(_ mode: Mode = .putt) -> TempoSettings {
        var s = TempoSettings(); s.mode = mode
        s.apply(StrokeKinematics.startRolling, for: .rollingStart)
        return s
    }

    /// A rolling full swing at 800 / 267 ms, swing 268 and release 100, set here so the numbers pinned
    /// against it do not follow the full-swing default.
    private func rollingFull800() -> TempoSettings {
        var s = rolling(.full)
        s.apply(800, for: .backswingMs); s.apply(267, for: .downswingMs); s.apply(0, for: .topHoldMs)
        s.apply(268, for: .swingDeg); s.apply(100, for: .release)
        return s
    }

    private func standing(_ mode: Mode = .putt) -> TempoSettings {
        var s = TempoSettings(); s.mode = mode
        return s
    }

    private func getReady(_ s: TempoSettings) -> TimeInterval { StrokeKinematics.getReadyDuration(s) }

    @Test func standingCountdownHasNoLeadIn() {
        for mode in Mode.allCases {
            let s = standing(mode)
            #expect(StrokeKinematics.leadInDuration(s) == 0)
            var t = 0.0
            while t < getReady(s) {
                #expect(StrokeKinematics.position(at: t, s) == 0)
                #expect(!StrokeKinematics.isLeadIn(at: t, s))
                t += 0.01
            }
        }
    }

    private func backswing(_ s: TempoSettings) -> TimeInterval { Double(s.active.backswingMs) / 1000 }

    /// The top of the backswing, normalized: the reach behind the ball for a putt, where the swing
    /// length projects for a full swing.
    private func topN(_ s: TempoSettings) -> Double {
        s.mode == .putt ? Double(s.active.reachLeds) / StrokeKinematics.half
            : 71.5 * (0.68 * sin(Double(s.active.swingDeg) * .pi / 180) + 0.32) / 71    // a top past shaft parallel
    }

    /// The approach speed in normalized units per second: D/leg, with the firmware's
    /// whole-millisecond leg.
    private func approachSpeed(_ s: TempoSettings) -> Double {
        let legSec = Double(StrokeKinematics.rollLegMs(s)) / 1000
        return StrokeKinematics.rollLegLeds(s) / StrokeKinematics.half / legSec
    }

    /// rollEase(s) = s + s² − s³: from 0 to 1, leaving at slope 1 (the leg's average speed, which
    /// is what the approach holds) and arriving at slope 0 (at rest at the end of the leg).
    @Test func rollEaseIsTheFirmwareCubic() {
        #expect(StrokeKinematics.rollEase(0) == 0)
        #expect(StrokeKinematics.rollEase(1) == 1)
        #expect(StrokeKinematics.rollEase(0.5) == 0.625)
        #expect(abs(StrokeKinematics.rollEase(0.25) - (0.25 + 0.0625 - 0.015625)) < 1e-15)
        let h = 1e-6
        #expect(abs(StrokeKinematics.rollEase(h) / h - 1) < 1e-5)
        #expect(abs((1 - StrokeKinematics.rollEase(1 - h)) / h) < 1e-5)
        for i in 0..<100 {                                       // monotonic: it never doubles back
            #expect(StrokeKinematics.rollEase(Double(i + 1) / 100) > StrokeKinematics.rollEase(Double(i) / 100))
        }
    }

    @Test func legAndDistanceMatchTheFirmware() {
        // Putt: the whole backswing (670 ms) over the reach (23 LEDs).
        #expect(StrokeKinematics.rollLegMs(rolling()) == 670)
        #expect(StrokeKinematics.rollLegLeds(rolling()) == 23)
        // Full (800 ms back, 268°): the shaft leaves the ball at 268 / 800 degrees per ms, and the
        // comet at W = 71.5 LEDs per radian of it, so the approach from LED 0 takes
        // 800 × 57.29578 / 268 = 171.03 ms, truncated, over 71.5 LEDs.
        #expect(StrokeKinematics.rollLegMs(rollingFull800()) == 171)
        #expect(StrokeKinematics.rollLegLeds(rollingFull800()) == 71.5)
    }

    /// The approach lasts exactly as long as the backswing it runs into takes to cover its distance at
    /// the speed it leaves the ball with: the whole backswing for a putt, `swingRollLegMs` for a full
    /// swing.
    @Test func leadInLastsTheWholeFirstBackswingLeg() {
        #expect(StrokeKinematics.leadInMs(rolling()) == 670)
        #expect(StrokeKinematics.leadInMs(rolling()) == rolling().active.backswingMs)
        #expect(StrokeKinematics.leadInMs(rollingFull800()) == 171)
        #expect(abs(StrokeKinematics.leadInDuration(rolling()) - 0.67) < 1e-12)
        #expect(abs(StrokeKinematics.leadInDuration(rollingFull800()) - 0.171) < 1e-12)
        // It tracks the backswing, whatever that is set to.
        var s = rolling(); s.apply(800, for: .backswingMs)
        #expect(StrokeKinematics.leadInMs(s) == 800)
        // The window on the clock is exactly that long: in progress just inside it, not before.
        let start = getReady(s) - 0.8
        #expect(StrokeKinematics.isLeadIn(at: start + 1e-6, s))
        #expect(!StrokeKinematics.isLeadIn(at: start - 1e-6, s))
        #expect(StrokeKinematics.isLeadIn(at: getReady(s) - 1e-6, s))
    }

    /// The comet appears on the stick's millisecond, `u = getReady − leadIn`, where the firmware's
    /// `(getReadyMs − u) <= leadInMs` first holds, and not one before. Compared in seconds, the two
    /// sides rounded differently and the comet appeared an instant late (still on the ball) for
    /// about a third of the putts. Cases: (reach, backswing, get-ready), the golden CSV's
    /// `rolling-short` (a countdown shorter than the lead-in, so the instant is u = 0) and
    /// `rolling-pend41`, and backswings that the seconds arithmetic missed; then full swings.
    @Test func theApproachAppearsOnTheSticksMillisecond() {
        let putts = [(23, 670, 300), (41, 700, 1000), (23, 300, 1000), (30, 600, 2000), (35, 850, 2500),
                     (50, 1200, 5000), (23, 670, 1000)]
        let fulls = [(60, 800, 1000), (46, 1000, 3000), (62, 950, 2000), (12, 1300, 4000)]
        let cases = putts.map { (Mode.putt, $0) } + fulls.map { (Mode.full, $0) }
        for (mode, (reach, back, ready)) in cases {
            var s = rolling(mode)
            s.apply(reach, for: .reachLeds); s.apply(back, for: .backswingMs); s.apply(ready, for: .getReadyMs)
            let lead = StrokeKinematics.leadInMs(s), leg = StrokeKinematics.rollLegMs(s)
            let u = ready - lead
            let t = Double(u) / 1000
            let label = "\(mode) reach \(reach), backswing \(back), get-ready \(ready): u = \(u) ms"
            #expect(StrokeKinematics.isLeadIn(at: t, s), "\(label)")
            let dN = StrokeKinematics.rollLegLeds(s) / StrokeKinematics.half
            #expect(abs(StrokeKinematics.position(at: t, s) + dN * Double(lead) / Double(leg)) < 1e-9, "\(label)")
            if u > 0 {
                #expect(!StrokeKinematics.isLeadIn(at: Double(u - 1) / 1000, s), "\(label), a ms before")
                #expect(StrokeKinematics.position(at: Double(u - 1) / 1000, s) == 0, "\(label), a ms before")
            }
        }
    }

    /// Unclipped, the approach appears exactly D away on the target side, and nothing moves
    /// before that.
    @Test func approachAppearsALegAwayOnTheTargetSide() {
        for mode in Mode.allCases {
            let s = rolling(mode)
            let dN = StrokeKinematics.rollLegLeds(s) / StrokeKinematics.half
            let start = getReady(s) - StrokeKinematics.leadInDuration(s)
            #expect(StrokeKinematics.position(at: start - 0.01, s) == 0)
            #expect(!StrokeKinematics.isLeadIn(at: start - 0.01, s))
            #expect(StrokeKinematics.isLeadIn(at: start + 1e-6, s))
            let entry = StrokeKinematics.position(at: start + 1e-6, s)
            #expect(entry >= -dN - 1e-12, "mode \(mode): it never starts beyond D")
            #expect(abs(entry + dN) < approachSpeed(s) * 2e-6, "mode \(mode): appears at CENTER − D")
        }
    }

    /// The exact firmware formula: CENTER − D·((getReady − u)/leg), in LEDs.
    @Test func approachPositionMatchesTheFirmwareFormula() {
        let putt = rolling()
        #expect(abs(StrokeKinematics.position(at: 0.8, putt) * StrokeKinematics.half
                    - (-23.0 * (200.0 / 670.0))) < 1e-9)
        let full = rollingFull800()
        #expect(abs(StrokeKinematics.position(at: 0.9, full) * StrokeKinematics.half
                    - (-71.5 * (100.0 / 171.0))) < 1e-9)
    }

    /// The whole approach is at one speed, D/leg, toward the backswing side.
    @Test func approachSpeedIsSteady() {
        for mode in Mode.allCases {
            let s = rolling(mode)
            let g = getReady(s), v = approachSpeed(s), h = 0.001
            // In LEDs per millisecond this is D/leg with leg in ms.
            let ledsPerMs = v * StrokeKinematics.half / 1000
            #expect(abs(ledsPerMs - StrokeKinematics.rollLegLeds(s)
                        / Double(StrokeKinematics.rollLegMs(s))) < 1e-12)
            var t = g - StrokeKinematics.leadInDuration(s) + 0.001
            while t + h < g {
                let speed = (StrokeKinematics.position(at: t + h, s) - StrokeKinematics.position(at: t, s)) / h
                #expect(abs(speed - v) < 1e-9, "mode \(mode) at \(t) s")
                #expect(StrokeKinematics.position(at: t, s) < 0, "the approach stays on the target side")
                t += 0.01
            }
        }
    }

    @Test func approachReachesTheBallAsTheBackswingStarts() {
        for mode in Mode.allCases {
            let s = rolling(mode)
            #expect(abs(StrokeKinematics.position(at: getReady(s) - 1e-6, s)) < 1e-5)
            #expect(StrokeKinematics.position(at: getReady(s), s) == 0)
            #expect(!StrokeKinematics.isLeadIn(at: getReady(s), s))
        }
    }

    /// No pause at the green dot: the backswing leaves the ball at the speed the approach arrived
    /// with. (With a standing start, and with the old mirrored approach, the speed here is zero.)
    @Test func rollsThroughTheBallWithoutSlowing() {
        for mode in Mode.allCases {
            let s = rolling(mode)
            let g = getReady(s), v = approachSpeed(s), h = 0.0005
            let vIn = (StrokeKinematics.position(at: g - 1e-9, s) - StrokeKinematics.position(at: g - h, s)) / h
            let vOut = (StrokeKinematics.position(at: g + h, s) - StrokeKinematics.position(at: g, s)) / h
            #expect(abs(vIn - v) < v * 1e-4, "mode \(mode)")
            // 0.5%: the full swing's leg is truncated to whole ms on the approach only (under
            // 0.1%), and vOut is a finite difference on a curve.
            #expect(abs(vOut - v) < v * 0.005, "mode \(mode): \(vOut) leaving, \(v) arriving")
            // Straddling the ball it is the same again: no dip.
            let across = (StrokeKinematics.position(at: g + h, s) - StrokeKinematics.position(at: g - h, s)) / (2 * h)
            #expect(abs(across - v) < v * 0.005, "mode \(mode)")
            let standingOut = StrokeKinematics.position(at: g + h, standing(mode)) / h
            #expect(standingOut < v * 0.01, "mode \(mode): a standing start leaves from rest")
        }
    }

    /// The backswing is rollEase (s + s² − s³) with a rolling start: the putt's distance, the full
    /// swing's club angle. It runs ahead of the standing backswing all the way and meets it at the top.
    @Test func theBackswingUsesRollEase() {
        let putt = rolling(), puttOff = standing()
        let dN = StrokeKinematics.rollLegLeds(putt) / StrokeKinematics.half
        var ph = 0.05
        while ph < 1 {
            let x = StrokeKinematics.position(at: getReady(putt) + ph * backswing(putt), putt)
            #expect(abs(x - dN * (ph + ph * ph - ph * ph * ph)) < 1e-9, "putt phase \(ph)")
            #expect(x > StrokeKinematics.position(at: getReady(putt) + ph * backswing(putt), puttOff))
            ph += 0.05
        }
        let full = rolling(.full), fullOff = standing(.full)
        let S = Double(full.active.swingDeg), back = Double(full.active.backswingMs), ready = Double(full.global.getReadyMs)
        let fd = StrokeKinematics.followDurationMs(full)
        ph = 0.05
        while ph < 1 {
            let u = ready + ph * back
            let on = StrokeKinematics.fullPhase(atMs: u, full.active, full.global, followMs: fd)
            let off = StrokeKinematics.fullPhase(atMs: u, fullOff.active, fullOff.global, followMs: fd)
            #expect(on.segment == .backswing && abs(on.beta - S * (ph + ph * ph - ph * ph * ph)) < 1e-9, "full phase \(ph)")
            #expect(on.beta > off.beta)
            ph += 0.05
        }
    }

    /// The top (position and time), the downswing, the follow-through and the cycle are the
    /// standing stroke's exactly: only the backswing and the countdown's end differ.
    @Test func everythingFromTheTopAndTheCycleAreUnchanged() {
        for mode in Mode.allCases {
            let on = rolling(mode), off = standing(mode)
            #expect(StrokeKinematics.cycleDuration(on) == StrokeKinematics.cycleDuration(off))
            #expect(StrokeKinematics.strokeDuration(on) == StrokeKinematics.strokeDuration(off))
            #expect(StrokeKinematics.followDurationMs(on) == StrokeKinematics.followDurationMs(off))

            // The top: same place at the same time.
            let top = getReady(on) + backswing(on)
            #expect(abs(StrokeKinematics.position(at: top, on) - topN(on)) < 1e-9, "mode \(mode)")
            #expect(abs(StrokeKinematics.position(at: top, on) - StrokeKinematics.position(at: top, off)) < 1e-12)

            var t = top + 1e-9
            while t < StrokeKinematics.cycleDuration(on) {
                #expect(StrokeKinematics.position(at: t, on) == StrokeKinematics.position(at: t, off),
                        "mode \(mode) at \(t) s")
                t += 0.01
            }
            // The clipping bounds do not change anywhere in the stroke, the backswing included.
            t = getReady(on)
            while t < StrokeKinematics.cycleDuration(on) {
                let a = StrokeKinematics.cometBounds(at: t, on), b = StrokeKinematics.cometBounds(at: t, off)
                #expect(a.lo == b.lo && a.hi == b.hi)
                t += 0.01
            }
            // And it repeats: the approach belongs to every cycle, not only the first.
            let start = getReady(on) - StrokeKinematics.leadInDuration(on) + 0.1
            #expect(abs(StrokeKinematics.position(at: start + StrokeKinematics.cycleDuration(on), on)
                        - StrokeKinematics.position(at: start, on)) < 1e-9)
        }
    }

    /// A countdown shorter than the lead-in shows only the last part of the approach: it is in
    /// progress from the first instant, part-way in, at the same speed, and still meets the ball
    /// on time.
    @Test func leadInIsClippedToAShortCountdown() {
        var s = rolling()
        s.apply(300, for: .getReadyMs)                                      // unclipped lead-in is 670 ms
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        #expect(StrokeKinematics.leadInMs(s) == 300)
        #expect(abs(StrokeKinematics.leadInDuration(s) - 0.3) < 1e-12)
        #expect(StrokeKinematics.isLeadIn(at: 0.001, s))
        let entry = StrokeKinematics.position(at: 0.001, s)
        #expect(entry < 0 && entry > -reachN)
        #expect(abs(entry - (-reachN * (0.299 / 0.67))) < 1e-12)
        let speed = (StrokeKinematics.position(at: 0.101, s) - entry) / 0.1
        #expect(abs(speed - approachSpeed(s)) < 1e-9)
        #expect(abs(StrokeKinematics.position(at: 0.3 - 1e-6, s)) < 1e-5)
        #expect(StrokeKinematics.cycleDuration(s) == { var o = standing(); o.apply(300, for: .getReadyMs); return StrokeKinematics.cycleDuration(o) }())
        // No countdown at all: nothing to overlay the approach on.
        s.apply(0, for: .getReadyMs)
        #expect(StrokeKinematics.leadInDuration(s) == 0)
        #expect(!StrokeKinematics.isLeadIn(at: 0, s))
    }

    @Test func approachIsNotClippedByTheBackswingBounds() {
        for mode in Mode.allCases {
            let s = rolling(mode)
            let b = StrokeKinematics.cometBounds(at: getReady(s) - 0.1, s)
            #expect(abs(b.lo - (0.0 - StrokeKinematics.center) / StrokeKinematics.half) < 1e-12)
            #expect(abs(b.hi - (Double(StrokeKinematics.ledCount - 1) - StrokeKinematics.center) / StrokeKinematics.half) < 1e-12)
        }
    }

    /// What the strip preview draws: a comet during the approach, on the target side, with its
    /// tail trailing behind it (away from the ball) in either orientation, from the first frame.
    @Test func stripDrawsTheApproachWithTheTailBehind() {
        let s = rolling()
        let width = 300.0
        let start = getReady(s) - StrokeKinematics.leadInDuration(s)
        for flipped in [false, true] {
            let geo = StripGeometry(flipped: flipped)
            #expect(geo.cometDots(at: start - 0.05, s, tailLeds: 6, width: width).isEmpty)   // still counting down
            for t in [start + 0.001, start + 0.3, getReady(s) - 0.05] {
                let dots = geo.cometDots(at: t, s, tailLeds: 6, width: width)
                #expect(dots.count > 1, "no comet at \(t) s")
                let head = dots[0].x, tail = dots[dots.count - 1].x
                // Unflipped the target side is the left half and the comet moves right.
                #expect(flipped ? head >= width / 2 - 1 : head <= width / 2 + 1)
                #expect(flipped ? tail > head : tail < head, "tail drawn ahead of the head at \(t) s")
            }
        }
        // Standing countdown: no comet anywhere in the get-ready time.
        #expect(StripGeometry(flipped: false).cometDots(at: getReady(s) - 0.05, standing(), tailLeds: 6, width: width).isEmpty)
    }
}

@Suite struct RollingStartReducerTests {

    private let id = PeripheralID(raw: UUID())

    private func base(_ connection: ConnectionState) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: id)
        s.connection = connection
        s.lastConnectedID = id
        return s
    }

    @Test func valueReadOnConnectLandsInTheGlobals() {
        let (s, effects) = AppReducer.reduce(base(.syncing), .ble(.value(.rollingStart, 1)))
        #expect(s.settings.global.startMode == 1)
        #expect(s.lastConfirmed[.rollingStart] == 1)
        #expect(effects.isEmpty)
    }

    @Test func failedWriteRevertsTheToggle() {
        var start = base(.connected)
        start.settings.global.startMode = 1                 // optimistic
        start.lastConfirmed[.rollingStart] = 0
        start.pending[.rollingStart] = WriteToken(raw: 3)
        let (s, _) = AppReducer.reduce(start, .ble(.writeFailed(.rollingStart, token: WriteToken(raw: 3))))
        #expect(s.settings.global.startMode == 0)
        #expect(s.pending[.rollingStart] == nil)
        #expect(s.lastError == .writeFailed(.rollingStart))
    }

    @Test func unsupportedIsReportedPerDevice() {
        let (s, _) = AppReducer.reduce(base(.connecting(id)), .ble(.paramsUnsupported([.rollingStart])))
        #expect(s.unsupportedParams == [.rollingStart])
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RollingStartControllerTests {

    private func connect(_ scenario: FakeTransport.Scenario = .normal) async -> (TempoController, FakeTransport) {
        let fake = FakeTransport(scenario: scenario)
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: ManualScheduler(), defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        return (c, fake)
    }

    private func writeTrace(_ cmds: ArraySlice<BLECommand>) -> [String] {
        cmds.compactMap { cmd in
            if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }
            return nil
        }
    }

    @Test func connectReadsTheSettingBack() async {
        let (c, _) = await connect()
        #expect(c.state.settings.global.startMode == 0)
        #expect(c.state.lastConfirmed[.rollingStart] == 0)
        #expect(c.state.unsupportedParams.isEmpty)
    }

    @Test func togglingWritesTheCharacteristicAndIsAcked() async {
        let (c, fake) = await connect()
        let start = fake.receivedCommands.count
        c.commit(.rollingStart, 1)
        #expect(c.state.settings.global.startMode == 1)             // optimistic, so the preview is instant
        #expect(writeTrace(fake.receivedCommands[start...]) == ["rollingStart:1"])
        await TestSync.drain(c) { c.state.pending[.rollingStart] == nil }
        #expect(c.state.lastConfirmed[.rollingStart] == 1)
        c.commit(.rollingStart, 0)
        #expect(writeTrace(fake.receivedCommands[start...]) == ["rollingStart:1", "rollingStart:0"])
    }

    @Test func activeConfigurationFollowsTheToggleAndReappliesIt() async throws {
        let (c, fake) = await connect()
        c.commit(.rollingStart, 1)
        let active = try #require(c.configurations.first { $0.id == c.activeConfigID })
        #expect(active.global.startMode == 1)
        let id = active.id
        c.addConfiguration(mode: .full)                             // a fresh one: standing countdown
        #expect(c.state.settings.global.startMode == 0)
        let start = fake.receivedCommands.count
        c.activate(id)
        #expect(c.state.settings.global.startMode == 1)
        #expect(writeTrace(fake.receivedCommands[start...]).contains("rollingStart:1"))
    }

    @Test func resetToDefaultsReturnsToTheStandingCountdown() async {
        let (c, fake) = await connect()
        c.commit(.rollingStart, 1)
        let start = fake.receivedCommands.count
        c.resetToDefaults()
        #expect(c.state.settings.global.startMode == 0)
        #expect(writeTrace(fake.receivedCommands[start...]).contains("rollingStart:0"))
    }

    /// Firmware older than …0018 must still connect and work, and is never written the setting,
    /// not by the toggle and not by a bulk write.
    @Test func stickWithoutTheSettingIsNeverWrittenIt() async {
        let (c, fake) = await connect(.missingRollingStart)
        #expect(c.state.connection == .connected, "an older stick must not be rejected as incompatible")
        #expect(c.state.unsupportedParams == [.rollingStart, .swingDeg, .shot])
        #expect(c.state.firmwareVersion == FakeTransport.kin2FirmwareVersion)    // newer than version reporting
        let start = fake.receivedCommands.count
        c.commit(.rollingStart, 1)
        c.resetToDefaults()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("rollingStart:") })
        #expect(trace.contains("through:2"))                        // the rest of the reset still goes out
        #expect(c.state.lastError == nil)
    }
}
