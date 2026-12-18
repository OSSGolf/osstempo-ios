//
//  VisualizerModelTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@Suite struct VisualizerModelTests {

    @Test func modeBranchTable() {
        let s = TempoSettings()  // putt, reach 23
        #expect(VisualizerModel.mode(control: .idle, reduceMotion: false, s) == .staticBall)
        #expect(VisualizerModel.mode(control: .preview, reduceMotion: false, s) == .staticDotMap(reachLeds: 23))
        #expect(VisualizerModel.mode(control: .loop, reduceMotion: false, s) == .animate)
        #expect(VisualizerModel.mode(control: .single, reduceMotion: false, s) == .animate)
        #expect(VisualizerModel.mode(control: .off, reduceMotion: false, s) == .dark)
        // Reduce Motion swaps the running animation for a static diagram.
        if case .staticDiagram = VisualizerModel.mode(control: .loop, reduceMotion: true, s) {} else {
            Issue.record("expected staticDiagram under Reduce Motion")
        }
        if case .staticDiagram = VisualizerModel.mode(control: .single, reduceMotion: true, s) {} else {
            Issue.record("expected staticDiagram under Reduce Motion")
        }
    }

    @Test func puttReferenceDotsHaveNoRed() {
        let dots = VisualizerModel.referenceDots(TempoSettings(mode: .putt))
        #expect(dots.count == 2)
        #expect(dots.contains(RefDot(role: .impact, ledFromCenter: 0)))
        #expect(dots.contains(RefDot(role: .top, ledFromCenter: 23)))
        #expect(!dots.contains { $0.role == .extentNear || $0.role == .extentFar })
    }

    /// A full swing's markers in the stick's paint order: ball, both red ends, then amber from the
    /// swing length (here 268°, LED 46, 26 past the ball), whatever the reach holds.
    @Test func fullReferenceDotsIncludeBothExtents() {
        var s = TempoSettings(); s.mode = .full
        s.apply(268, for: .swingDeg); s.apply(60, for: .reachLeds)
        #expect(VisualizerModel.referenceDots(s) == [
            RefDot(role: .impact, ledFromCenter: 0),
            RefDot(role: .extentNear, ledFromCenter: 71),
            RefDot(role: .extentFar, ledFromCenter: -71),
            RefDot(role: .top, ledFromCenter: -26),
        ])
        s.apply(20, for: .reachLeds)                                   // the reach moves nothing in a full swing
        #expect(VisualizerModel.referenceDots(s).last == RefDot(role: .top, ledFromCenter: -26))
    }

    /// Where the top lands on a strip end (swing lengths 84 to 98), amber is painted after red, so
    /// the last marker on LED 143 is amber.
    @Test func amberIsPaintedAfterRedOnTheStripEnd() throws {
        let table = try FullVectors.vectors().amberLed
        var s = TempoSettings(); s.mode = .full
        for swing in 84...98 {
            s.apply(swing, for: .swingDeg)
            #expect(table[swing] == 143, "swing \(swing)")
            let onEnd = VisualizerModel.referenceDots(s).filter { $0.ledFromCenter == 71 }.map(\.role)
            #expect(onEnd == [.extentNear, .top], "swing \(swing)")
        }
        s.apply(99, for: .swingDeg)
        #expect(VisualizerModel.referenceDots(s).filter { $0.ledFromCenter == 71 }.map(\.role) == [.extentNear])
    }

    /// The preview's amber marker and the comet's top are the same LED, the firmware's amber for that
    /// swing length, for short, Wedge-length, past-the-ball and the longest swings.
    @Test func thePreviewsAmberAndTheCometsTopAgree() throws {
        let table = try FullVectors.vectors().amberLed
        for swing in [90, 156, 181, 247, 268, 270, 300] {
            var s = TempoSettings(); s.mode = .full
            s.apply(swing, for: .swingDeg)
            let marker = try #require(VisualizerModel.referenceDots(s).first { $0.role == .top })
            let top = StrokeKinematics.getReadyDuration(s) + Double(s.active.backswingMs) / 1000
            let comet = StrokeKinematics.center + StrokeKinematics.position(at: top, s) * StrokeKinematics.half
            #expect(VisualizerModel.amberLed(s) == table[swing], "swing \(swing)")
            #expect(marker.ledFromCenter + 72 == table[swing], "swing \(swing)")
            #expect(Int(comet.rounded()) == table[swing], "swing \(swing): comet at \(comet)")
        }
    }

    /// The aiming dot keeps off the ball, the amber from the swing length and both strip ends.
    @Test func theAimDotAvoidsTheAmberFromTheSwingLength() {
        var s = TempoSettings(); s.mode = .full
        s.apply(156, for: .swingDeg); s.apply(60, for: .reachLeds)
        #expect(VisualizerModel.occupiedLeds(s) == [72, 114, 0, 143])
        #expect(VisualizerModel.occupiedLeds(TempoSettings(mode: .putt)) == [72, 95, 0, 143])   // putt: the reach
    }

    /// The timed markers light the aiming dot from its moment on, firmware `aim2LitAt`: address (the
    /// end of get-ready), the top, the start of the downswing, impact. Never in a putt or when off.
    @Test func theTimedAimDotLightsFromItsMoment() {
        var s = TempoSettings(); s.mode = .full
        s.apply(1000, for: .getReadyMs); s.apply(842, for: .backswingMs); s.apply(150, for: .topHoldMs)
        s.apply(253, for: .downswingMs); s.apply(1, for: .aim2Enabled)
        let moments = [1000.0, 1842, 1992, 2245]                       // address, top, downswing, impact
        for (when, at) in moments.enumerated() {
            s.apply(when, for: .aim2When)
            #expect(!VisualizerModel.aim2Lit(atMs: at - 1, s), "when \(when)")
            #expect(VisualizerModel.aim2Lit(atMs: at, s), "when \(when)")
            #expect(VisualizerModel.aim2Lit(atMs: 9000, s), "when \(when): lit to the end of the cycle")
            #expect(!VisualizerModel.referenceDots(s, atMs: at - 1).contains { $0.role == .aim2 })
            #expect(VisualizerModel.referenceDots(s, atMs: at).last?.role == .aim2)
            #expect(VisualizerModel.referenceDots(s, atMs: at - 1) == VisualizerModel.referenceDots(s).dropLast())
        }
        s.apply(0, for: .aim2Enabled)
        #expect(!VisualizerModel.aim2Lit(atMs: 3000, s))
        var putt = TempoSettings(mode: .putt)
        putt.apply(1, for: .aim2Enabled); putt.apply(0, for: .aim2When)
        #expect(!VisualizerModel.aim2Lit(atMs: 3000, putt))
    }

    /// The top's words: past the ball, behind it, or on it (S 207-208, whose amber moves to LED 73).
    @Test func swingTopWords() {
        #expect(VisualizerModel.swingTopWords(268) == "top of backswing 26 LEDs past the ball")
        #expect(VisualizerModel.swingTopWords(156) == "top of backswing 42 LEDs behind the ball")
        #expect(VisualizerModel.swingTopWords(207) == "top of backswing on the ball")
        #expect(VisualizerModel.swingTopWords(206) == "top of backswing 1 LED behind the ball")
        #expect(VisualizerModel.swingTopWords(209) == "top of backswing 1 LED past the ball")
    }

    @Test func ratioText() {
        #expect(VisualizerModel.ratioText(TempoSettings(mode: .putt)) == "2.1 : 1")
        var full = TempoSettings(); full.mode = .full
        full.apply(800, for: .backswingMs); full.apply(267, for: .downswingMs)     // set here, not the default's
        #expect(VisualizerModel.ratioText(full) == "3.0 : 1")
    }

    @Test func reduceMotionDiagramCarriesLayout() {
        let s = TempoSettings(mode: .putt)
        let d = VisualizerModel.reduceMotionDiagram(s)
        #expect(d.reachLeds == 23)
        #expect(d.ratioText == "2.1 : 1")
        #expect(d.dots == VisualizerModel.referenceDots(s))
    }

    @Test func accessibilitySummaryContents() {
        let summary = VisualizerModel.accessibilitySummary(TempoSettings(mode: .putt), .loop)
        #expect(summary.contains("Putt mode"))
        #expect(summary.contains("2.1 : 1"))
        #expect(summary.contains("23 LEDs"))
        #expect(summary.contains("Running"))
    }

    @Test func fullAccessibilitySummaryNamesTheSwing() {
        var s = TempoSettings(); s.mode = .full
        s.apply(842, for: .backswingMs); s.apply(253, for: .downswingMs); s.apply(268, for: .swingDeg)
        #expect(VisualizerModel.accessibilitySummary(s, .loop)
                == "Full swing mode. Tempo 3.3 : 1. Swing 268 degrees, top of backswing 26 LEDs past the ball. Running.")
        #expect(!VisualizerModel.accessibilitySummary(s, .loop).contains("Reach"))
    }

    @Test func aim2DotAppearsOnlyInFullWhenEnabled() {
        var full = TempoSettings(); full.mode = .full
        #expect(!VisualizerModel.referenceDots(full).contains { $0.role == .aim2 })
        full.profiles[Int(Mode.full.rawValue)].aim2Enabled = 1
        #expect(VisualizerModel.referenceDots(full).contains { $0.role == .aim2 })
        // Putt never shows the full-swing aiming dot even if the flag is set.
        var putt = TempoSettings(); putt.mode = .putt
        putt.profiles[Int(Mode.putt.rawValue)].aim2Enabled = 1
        #expect(!VisualizerModel.referenceDots(putt).contains { $0.role == .aim2 })
    }
}
