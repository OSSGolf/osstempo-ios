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
            // A swing mode draws no comet in the rest gap, as the stick; the putt draws it resting.
            let cycle = mode == .putt ? StrokeKinematics.cycleDuration(s) : Double(StrokeKinematics.cycleMs(s)) / 1000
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

    /// The putt's strip, as drawn before the swing modes' swept span existed: every comet dot (position,
    /// size, opacity, to a millionth of a point) at every millisecond of four putt cycles that between
    /// them use every through-swing style, both starts and short, long and no tails, in both
    /// orientations, plus the reach handle and the reach drag across the whole strip. Pinned from that
    /// code, so any change to what a putt draws fails here.
    @Test func thePuttsStripIsDrawnAsBefore() {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ v: Double) { hash = (hash ^ UInt64(bitPattern: Int64((v * 1e6).rounded()))) &* 0x0000_0100_0000_01b3 }
        var dots = 0
        let cases: [(reach: Int, through: Int, start: Int, tail: Int)] = [(24, 2, 0, 6), (58, 0, 1, 0), (10, 1, 0, 12), (40, 2, 1, 20)]
        for c in cases {
            var s = TempoSettings()
            s.apply(c.reach, for: .reachLeds); s.apply(c.through, for: .through); s.apply(c.start, for: .rollingStart)
            let cycleMs = Int((StrokeKinematics.cycleDuration(s) * 1000).rounded())
            for geo in [normal, mirrored] {
                for ms in 0..<cycleMs {
                    for d in geo.cometDots(at: Double(ms) / 1000, s, tailLeds: c.tail, width: Self.width) {
                        mix(d.x); mix(d.radius); mix(d.opacity); dots += 1
                    }
                    mix(-1)                                                   // the frame's end
                }
                mix(geo.handleXFrac(reachLeds: c.reach))
                for x in stride(from: -10.0, through: Self.width + 10, by: 0.5) {
                    mix(Double(geo.reachLed(fromX: x, width: Self.width, fallback: -1)))
                }
            }
        }
        #expect(dots == 129_012)
        #expect(hash == 0xebd4_cc61_6f8c_ac17, "hash \(String(hash, radix: 16))")
    }

    @Test func reachLedFallsBackAtZeroWidth() {
        #expect(mirrored.reachLed(fromX: 10, width: 0, fallback: 42) == 42)
    }

    // MARK: The swing modes' swept span (docs/swing-model.md 3.6, firmware drawSweep)

    private static func full(_ edit: (inout TempoSettings) -> Void = { _ in }) -> TempoSettings {
        var s = TempoSettings(); s.mode = .full              // the default: Elite · driver, 842 / 253, 268°
        edit(&s)
        return s
    }
    private static let impactMs = 1000.0 + 842 + 253           // get-ready, backswing, downswing (no top pause)

    /// The segment levels a span of N + 1 samples falls through, before the dim: 255 (N + 1 − j) / (N + 1).
    private static func ramp(_ n: Int, _ j: Int) -> Int { 255 * (n + 1 - j) / (n + 1) }

    /// The frames a screen refreshing every `interval` s displays from the end of the countdown to the
    /// rest gap (a standing start), as (previous, now).
    private static func displayed(_ s: TempoSettings, every interval: Double) -> [(Double, Double)] {
        let start = StrokeKinematics.getReadyDuration(s), end = Double(StrokeKinematics.cycleMs(s)) / 1000
        return stride(from: start + interval, to: end, by: interval).map { ($0 - interval, $0) }
    }

    @Test func aSwingFrameIsTheSticksFrameAtItsGridTime() throws {
        let s = Self.full()
        for q in stride(from: 1000.0, to: Double(StrokeKinematics.cycleMs(s)), by: 8) {
            let at = try #require(StripGeometry.sweptSpan(from: q / 1000 - 0.008, to: q / 1000, s))
            let end = min(q + 7.9, Double(StrokeKinematics.cycleMs(s)) - 0.1)        // the rest gap starts at 2779
            let later = try #require(StripGeometry.sweptSpan(from: q / 1000 - 0.008, to: end / 1000, s))
            #expect(at == later, "\(q) ms")
            #expect(at.frameMs == Int(q) && at.spanMs == 8)
            #expect(at.headLed == StrokeKinematics.fullPosition(atMs: q, s.active, s.global, mode: .full,
                                                               followMs: StrokeKinematics.followDurationMs(s)))
        }
    }

    /// At 120 Hz a displayed frame is 8.33 ms after the last, so its grid time is 8 ms on (16 ms once
    /// in about 25 frames) and the span covers N = 8 or 16 ms; at 60 Hz N is 16 or 24, a longer streak
    /// than the stick's 8 by design. The first segment's level, 255 N / (N + 1) in the bright hitting
    /// zone, says which N was drawn.
    @Test func atSixtyAndOneHundredTwentyHertzTheSpanCoversTheTimeSinceTheLastFrame() throws {
        let s = Self.full()
        for (hz, ns) in [(120.0, [8, 16]), (60.0, [16, 24])] {
            var seen: Set<Int> = []
            for (from, to) in Self.displayed(s, every: 1 / hz) {
                let sweep = try #require(StripGeometry.sweptSpan(from: from, to: to, s))
                let n = sweep.spanMs
                #expect(ns.contains(n), "\(hz) Hz at \(to): N \(n)")
                let now = to * 1000 + 1e-6                    // the clock, read to the nanosecond
                #expect(sweep.frameMs % 8 == 0 && Double(sweep.frameMs) <= now && Double(sweep.frameMs + 8) > now)
                #expect(sweep.span.count <= n)
                if sweep.level == 255, let first = sweep.span.first {
                    #expect(first.level == Self.ramp(n, 1), "\(hz) Hz at \(to)")
                }
                seen.insert(n)
            }
            #expect(seen == Set(ns), "\(hz) Hz")
        }
    }

    @Test func aStalledViewDrawsAtMostThirtyFourMilliseconds() throws {
        let s = Self.full(), to = (Self.impactMs + 4) / 1000                // just after impact: fast, bright
        let stalled = try #require(StripGeometry.sweptSpan(from: to - 2.5, to: to, s))
        #expect(stalled.spanMs == 34 && stalled.span.count == 34)
        #expect(stalled.span.first?.level == Self.ramp(34, 1) && Self.ramp(34, 1) == 247)
        let reset = try #require(StripGeometry.sweptSpan(from: to + 3, to: to, s))   // the clock started again
        #expect(reset.spanMs == 8 && reset.span.count == 8 && reset.span.first?.level == 226)
        let same = try #require(StripGeometry.sweptSpan(from: to, to: to, s))        // one frame at least
        #expect(same == reset)
    }

    /// The span always touches the head and leaves no gap: the head's LED and every segment form one
    /// run of LEDs, on every frame of the default swing and of a Pitch, at both refresh rates.
    @Test func theSpanIsContiguousAndTouchesTheHead() throws {
        let pitch = Self.full { $0.apply(630, for: .backswingMs); $0.apply(270, for: .downswingMs)
                                $0.apply(156, for: .swingDeg); $0.apply(0, for: .release); $0.apply(0, for: .topHoldMs) }
        var spans = 0
        for s in [Self.full(), pitch] {
            for hz in [60.0, 120.0] {
                for (from, to) in Self.displayed(s, every: 1 / hz) {
                    let sweep = try #require(StripGeometry.sweptSpan(from: from, to: to, s))
                    guard !sweep.span.isEmpty else { continue }
                    spans += 1
                    var lit = Set(Int(sweep.headLed.rounded(.down))...Int(sweep.headLed.rounded(.down)))
                    for seg in sweep.span {
                        #expect(seg.lo <= seg.hi)
                        lit.formUnion(seg.lo...seg.hi)
                    }
                    #expect(lit.count == lit.max()! - lit.min()! + 1, "\(hz) Hz at \(to): \(sweep.span)")
                    #expect(sweep.span[0].lo...sweep.span[0].hi ~= Int(sweep.headLed.rounded(.down)))
                }
            }
        }
        #expect(spans > 25)
    }

    /// Each segment carries the comet's level at its own sample, scaled down the ramp: dimmed (96)
    /// while the club is above shaft parallel, full in the hitting zone. Both occur on the default swing.
    @Test func eachSegmentCarriesTheLevelAtItsOwnSample() throws {
        let s = Self.full()
        var levels: Set<Int> = []
        for (from, to) in Self.displayed(s, every: 1 / 120.0) {
            let sweep = try #require(StripGeometry.sweptSpan(from: from, to: to, s))
            let qTo = Double(sweep.frameMs), n = sweep.spanMs
            for (k, seg) in sweep.span.enumerated() {
                let j = k + 1
                let at = StrokeKinematics.cometLevel(at: (qTo - Double(j)) / 1000, s, dim: StripGeometry.cometDim)
                #expect(seg.level == Self.ramp(n, j) * at / 255, "at \(to), segment \(j)")
                levels.insert(at)
            }
            #expect(sweep.level == StrokeKinematics.cometLevel(at: qTo / 1000, s, dim: StripGeometry.cometDim))
        }
        #expect(levels == [96, 255])
    }

    /// The tail is drawn behind the head in the same instant, so it takes the head's level: dimmed
    /// above shaft parallel, full in the hitting zone.
    @Test func theTailIsDrawnAtTheHeadsLevel() throws {
        let s = Self.full()
        for (ms, level) in [(Self.impactMs - 80, 96), (Self.impactMs + 8, 255)] {
            let sweep = try #require(StripGeometry.sweptSpan(from: ms / 1000, to: ms / 1000, s))
            #expect(sweep.level == level, "\(ms) ms")
            let dots = normal.cometDots(at: ms / 1000, s, tailLeds: 6, width: Self.width)
            #expect(dots.count == 6 && dots == normal.cometDots(sweep, tailLeds: 6, width: Self.width))
            for (k, d) in dots.enumerated() {
                #expect(abs(d.opacity - StripGeometry.cometOpacity(level: level) * (1 - 0.8 * Double(k) / 5)) < 1e-12)
            }
            #expect(abs(dots[0].x - Self.width * normal.xFrac(ledFromCenter: sweep.headLed - StrokeKinematics.center)) < 1e-9)
        }
    }

    @Test func theSwingCometShowsWhenTheSticksDoes() {
        let s = Self.full(), ready = 1.0, cycle = Double(StrokeKinematics.cycleMs(s)) / 1000
        for t in [0.5, ready - 0.001, cycle, cycle + 1] {                            // countdown, rest gap
            // (the rest gap starts on the clock, at `cycle` itself, though its grid time is still in the hold)
            #expect(StripGeometry.sweptSpan(from: t - 0.008, to: t, s) == nil, "\(t)")
            #expect(normal.cometDots(at: t, s, tailLeds: 6, width: Self.width).isEmpty, "\(t)")
        }
        #expect(StripGeometry.sweptSpan(from: ready - 0.008, to: ready, s) != nil)
        #expect(StripGeometry.sweptSpan(from: cycle - 0.009, to: cycle - 0.001, s) != nil)  // the hold's last frame
        // A rolling start's approach (180 ms) begins at 820 ms; the stick's first frame of it is 824.
        let rolling = Self.full { $0.apply(StrokeKinematics.startRolling, for: .rollingStart) }
        #expect(StrokeKinematics.leadInMs(rolling) == 180)
        #expect(StripGeometry.sweptSpan(from: 0.816, to: 0.824, rolling) != nil)
        #expect(StripGeometry.sweptSpan(from: 0.808, to: 0.8239, rolling) == nil)
        #expect(StripGeometry.sweptSpan(from: 1.5, to: 1.508, TempoSettings()) == nil)   // the putt has none
    }

    /// A sample before the comet first shows is clamped to that instant, never skipped, so the first
    /// frames never join the head to where it rested during the countdown (the ball, LED 71.5). It
    /// shows on a fast rolling start: a 100 ms backswing to 270° approaches in 21 ms from LED 0, at
    /// 3.4 LEDs a millisecond, so its first frame (984 ms, 5 ms after it appears) is all span.
    @Test func samplesBeforeTheCometAppearsAreClampedToIt() throws {
        let fast = Self.full { $0.apply(100, for: .backswingMs); $0.apply(270, for: .swingDeg)
                               $0.apply(StrokeKinematics.startRolling, for: .rollingStart) }
        #expect(StrokeKinematics.leadInMs(fast) == 21)
        let first = try #require(StripGeometry.sweptSpan(from: 0.976, to: 0.984, fast))
        #expect(!first.span.isEmpty)
        #expect(first.span.last?.lo == 0, "back to where it appeared, LED 0: \(first.span)")
        #expect(first.span.allSatisfy { $0.hi <= Int(first.headLed) }, "never back to the ball: \(first.span)")
        let standing = try #require(StripGeometry.sweptSpan(from: 0.992, to: 1.0, Self.full()))
        #expect(standing.span.isEmpty && standing.headLed == StrokeKinematics.center)
    }

    @Test func spanDotsTakeTheBrightestSegmentPerLedAndMirror() {
        let sweep = StripGeometry.Sweep(frameMs: 2096, spanMs: 8, headLed: 40.2, dir: -1, level: 255, span: [
            .init(lo: 40, hi: 43, level: 226), .init(lo: 43, hi: 47, level: 198),
        ])
        let plain = normal.spanDots(sweep, width: Self.width), flip = mirrored.spanDots(sweep, width: Self.width)
        let levels: [Double] = [226, 226, 226, 226, 198, 198, 198, 198].map { $0 / 255 }
        #expect(plain.map(\.opacity) == levels)
        #expect(abs(plain[0].x - Self.width * 40 / 143) < 1e-9 && abs(plain[7].x - Self.width * 47 / 143) < 1e-9)
        for (a, b) in zip(plain, flip) { #expect(abs((a.x - Self.width / 2) + (b.x - Self.width / 2)) < 1e-9) }
        #expect(normal.spanDots(StripGeometry.Sweep(frameMs: 1840, spanMs: 8, headLed: 3, dir: 0, level: 96, span: []),
                                width: Self.width).isEmpty)
    }

    // MARK: The amber drag (docs/swing-model.md 3.9)

    @Test func theSwingDragInverseOnBothBranches() {
        let high: [(Int, Int)] = [(0, 270), (45, 270), (46, 264), (99, 175), (143, 90)]
        for (led, deg) in high { #expect(StripGeometry.swingDeg(topLed: led, aboveShaftParallel: true) == deg, "\(led)") }
        let low: [(Int, Int)] = [(0, 1), (72, 1), (99, 23), (143, 90)]
        for (led, deg) in low { #expect(StripGeometry.swingDeg(topLed: led, aboveShaftParallel: false) == deg, "\(led)") }
        #expect(StripGeometry.dragsAboveShaftParallel(swingDeg: 90) && !StripGeometry.dragsAboveShaftParallel(swingDeg: 89))
        #expect(StripGeometry.swingDragAllowed(swingDeg: 270) && !StripGeometry.swingDragAllowed(swingDeg: 271))
    }

    /// Every swing length a drag can reach comes back from its own top's LED as a swing with that
    /// same top, on its branch: dragging onto the amber never moves it.
    @Test func theDragInverseFindsEverySwingsOwnTop() {
        for deg in 1...270 {
            let led = StrokeKinematics.swingTopLed(deg)
            let back = StripGeometry.swingDeg(topLed: led, aboveShaftParallel: StripGeometry.dragsAboveShaftParallel(swingDeg: deg))
            #expect(StrokeKinematics.swingTopLed(back) == led, "\(deg)° (LED \(led)) came back as \(back)°")
        }
        for led in 0...143 {
            for high in [true, false] {
                let deg = StripGeometry.swingDeg(topLed: led, aboveShaftParallel: high)
                #expect(high ? (90...270).contains(deg) : (1...90).contains(deg))
            }
        }
    }

    @Test func theHandleIsTheReachInAPuttAndTheSwingLengthInASwingMode() {
        var putt = TempoSettings(); putt.apply(30, for: .reachLeds)
        var swing = Self.full()
        #expect(StripGeometry.handleParam(putt) == .reachLeds && StripGeometry.handleParam(swing) == .swingDeg)
        #expect(normal.handleXFrac(putt) == normal.handleXFrac(reachLeds: 30))
        #expect(normal.handleXFrac(swing) == normal.handleXFrac(amberLed: 46))           // 268°: LED 46
        swing.apply(207, for: .swingDeg)                                                  // a top on the ball shows on 73
        #expect(mirrored.handleXFrac(swing) == mirrored.handleXFrac(amberLed: 73))
        // A drag: the reach under the finger, or the swing on the drag's branch.
        let x = Self.width * normal.handleXFrac(amberLed: 99)
        #expect(normal.handleValue(fromX: x, width: Self.width, swing, aboveShaftParallel: true) == 175)
        #expect(normal.handleValue(fromX: x, width: Self.width, swing, aboveShaftParallel: false) == 23)
        #expect(normal.handleValue(fromX: Self.width * normal.handleXFrac(reachLeds: 41), width: Self.width, putt,
                                   aboveShaftParallel: true) == 41)
        #expect(normal.handleValue(fromX: 5, width: 0, swing, aboveShaftParallel: true) == 207)
        // Draggable, except a swing past 270.
        #expect(StripGeometry.handleDraggable(putt) && StripGeometry.handleDraggable(swing))
        swing.apply(271, for: .swingDeg)
        #expect(!StripGeometry.handleDraggable(swing))
    }

    /// VoiceOver steps the reach by 1 and the swing by 5, clamped at the ends of each range.
    @Test func theHandlesStepIsClamped() {
        var putt = TempoSettings(); putt.apply(30, for: .reachLeds)
        #expect(StripGeometry.handleStep(putt, up: true) == 31 && StripGeometry.handleStep(putt, up: false) == 29)
        putt.apply(Param.reachLeds.clampRange.upperBound, for: .reachLeds)
        #expect(StripGeometry.handleStep(putt, up: true) == Param.reachLeds.clampRange.upperBound)
        var swing = Self.full()
        #expect(StripGeometry.handleStep(swing, up: true) == 273 && StripGeometry.handleStep(swing, up: false) == 263)
        for (deg, up, next) in [(298, true, 300), (300, true, 300), (3, false, 1), (1, false, 1)] {
            swing.apply(deg, for: .swingDeg)
            #expect(StripGeometry.handleStep(swing, up: up) == next, "\(deg)")
        }
    }

    /// In both orientations a drag at the drawn handle reads back the handle's swing, through the
    /// same mapping the amber dot is drawn with.
    @Test func theSwingDragAgreesWithTheDrawnHandle() {
        for geo in [normal, mirrored] {
            for deg in 1...270 {
                let amber = StrokeKinematics.swingTopLed(deg)
                let x = Self.width * geo.handleXFrac(amberLed: amber)
                let back = geo.swingDeg(fromX: x, width: Self.width,
                                        aboveShaftParallel: StripGeometry.dragsAboveShaftParallel(swingDeg: deg), fallback: -1)
                #expect(StrokeKinematics.swingTopLed(back) == amber, "flipped \(geo.flipped) \(deg)°")
            }
            #expect(geo.swingDeg(fromX: 10, width: 0, aboveShaftParallel: true, fallback: 42) == 42)
            #expect(geo.swingDeg(fromX: -50, width: Self.width, aboveShaftParallel: true, fallback: 0) == (geo.flipped ? 90 : 270))
        }
    }
}
