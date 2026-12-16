//
//  StripViewTests.swift
//  OSSTempoTests
//
//  The hero strip's words and its markers at an instant (`StripFrame`): the putt's as before, the
//  swing modes' from docs/swing-model.md 3.6 and the web page's.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct StripViewTests {

    private static func full(_ edit: (inout TempoSettings) -> Void = { _ in }) -> TempoSettings {
        var s = TempoSettings(); s.mode = .full
        edit(&s)
        return s
    }

    @Test func theStripsLabelNamesWhatItsHandleSets() {
        let putt = TempoSettings(), full = Self.full()
        #expect(StripFrame.accessibilityLabel(rows: 1, putt) == "Stroke visualizer and reach control")
        #expect(StripFrame.accessibilityLabel(rows: 2, putt) == "Stroke visualizer for 2 sticks and reach control")
        #expect(StripFrame.accessibilityLabel(rows: 1, full) == "Stroke visualizer and swing-length control")
        #expect(StripFrame.accessibilityLabel(rows: 3, full) == "Stroke visualizer for 3 sticks and swing-length control")
    }

    @Test func theLegendNamesEachModesMarkers() {
        #expect(StripFrame.legend(.putt).map(\.label) == ["Impact", "Top of backswing"])
        for mode in [Mode.full, .wedge] {
            #expect(StripFrame.legend(mode).map(\.label) == ["Ball", "Top of backswing", "Shaft parallel to the ground", "Aiming dot"])
            let roles: [RefDot.Role] = StripFrame.legend(mode).map(\.role)
            #expect(roles == [.impact, .top, .extentNear, .aim2])
        }
    }

    @Test func theSwingReadoutSaysWhereTheTopLands() {
        let shown = { (deg: Int) -> String in
            let r = StripFrame.swingReadout(Self.full { $0.apply(deg, for: .swingDeg) })
            return "Swing \(r.value) · \(r.words)"
        }
        #expect(shown(268) == "Swing 268° · top of backswing 26 LEDs past the ball")
        #expect(shown(156) == "Swing 156° · top of backswing 42 LEDs behind the ball")
        #expect(shown(207) == "Swing 207° · top of backswing on the ball")
    }

    @Test func pastTwoSeventyTheStripSaysToUseTheSlider() {
        #expect(StripFrame.dragHint(Self.full { $0.apply(270, for: .swingDeg) }, swingReason: nil) == nil)
        #expect(StripFrame.dragHint(Self.full { $0.apply(271, for: .swingDeg) }, swingReason: nil) == "Use the slider for swings past 270°")
        #expect(StripFrame.dragHint(TempoSettings(), swingReason: nil) == nil)
    }

    @Test func theScaleLineIsTheFullSwings() {
        #expect(StripFrame.scaleLine(.full) == "Full swing is drawn to scale: about a third of life size for a driver, half for a wedge.")
        #expect(StripFrame.scaleLine(.putt) == nil)
    }

    /// The aiming dot appears with the stick's frame: lit from the top (1842 ms) in a frame that
    /// starts at or after it, so the frame at 1840 still has none, and the next, at 1848, has it.
    @Test func theAimingDotAppearsWithTheSticksFrame() {
        let s = Self.full { $0.apply(1, for: .aim2Enabled); $0.apply(1, for: .aim2When) }
        let lit = { (ms: Double) in StripFrame.markers(at: ms / 1000, s).contains { $0.role == .aim2 } }
        #expect(!lit(1841) && !lit(1842) && !lit(1847.9))
        #expect(lit(1848) && lit(2500))
        #expect(lit(Double(StrokeKinematics.cycleMs(s)) + 500), "and through the rest gap")
        #expect(!lit(StrokeKinematics.cycleDuration(s) * 1000 + 1500), "not in the next countdown")
        let putt = TempoSettings()
        #expect(StripFrame.markers(at: 1.5, putt) == VisualizerModel.referenceDots(putt))
    }

    /// The rest gap begins on the raw clock, and the stick lights an enabled dot all through it. With
    /// the dot lit from impact, at the very end of the cycle (1900 ms, no finish), the frame slot that
    /// holds 1900.5 ms starts at 1896, before impact, but the stick is already in the rest gap.
    @Test func theAimingDotIsLitFromTheFirstInstantOfTheRestGap() {
        var s = TempoSettings(); s.mode = .wedge
        for (p, v) in [(Param.aim2Enabled, 1), (.aim2When, 3), (.followMs, 0)] { s.apply(v, for: p) }
        s.global.getReadyMs = 1000; s.global.holdMs = 0
        #expect(StrokeKinematics.cycleMs(s) == 1900)
        let lit = { (ms: Double) in StripFrame.markers(at: ms / 1000, s).contains { $0.role == .aim2 } }
        #expect(!lit(1899.5), "the stick's frame at 1896")
        #expect(lit(1900) && lit(1900.5) && lit(1903.9), "the rest gap")
    }

    /// The countdown and the rolling start's lead-in are read at the stick's frame time in a swing
    /// mode: a Wedge 630 ms at swing 89 rolls in for 405 ms, from 595 ms into a 1000 ms countdown, so
    /// the frame slot that starts at 592 still pulses and the one at 600 shows the ball solid. A
    /// countdown of 1003 ms pulses through the slot that starts at 1000. The putt reads its own clock.
    @Test func theCountdownAndTheLeadInReadTheSticksFrameTime() {
        var wedge = TempoSettings(); wedge.mode = .wedge
        wedge.apply(89, for: .swingDeg)
        wedge.global.getReadyMs = 1000; wedge.global.startMode = StrokeKinematics.startRolling
        #expect(StrokeKinematics.leadInMs(wedge) == 405)
        for ms in [595.0, 595.5, 599.9] {
            let g = StripFrame.gates(at: ms / 1000, wedge)
            #expect(g.countdown && !g.leadIn, "\(ms)")
            #expect(g.level == sin(0.592 * .pi), "\(ms): the pulse of the frame at 592")
        }
        #expect(StripFrame.gates(at: 0.6, wedge).leadIn)
        wedge.global.startMode = 0; wedge.global.getReadyMs = 1003
        #expect(StripFrame.gates(at: 1.0035, wedge).countdown && !StripFrame.gates(at: 1.008, wedge).countdown)

        var putt = TempoSettings()
        putt.global.getReadyMs = 1003
        #expect(StripFrame.gates(at: 1.0025, putt).countdown && !StripFrame.gates(at: 1.0035, putt).countdown)
        putt.global.startMode = StrokeKinematics.startRolling
        putt.apply(597, for: .backswingMs)                       // rolls in from 406 ms
        #expect(!StripFrame.gates(at: 0.4059, putt).leadIn && StripFrame.gates(at: 0.406, putt).leadIn)
        #expect(StripFrame.gates(at: 0.4005, putt).level == sin(0.4005 * .pi))
    }
}
