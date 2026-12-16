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
        #expect(StripFrame.legend(.full).map(\.label) == ["Ball", "Top of backswing", "Shaft parallel to the ground"])
        let roles: [RefDot.Role] = StripFrame.legend(.full).map(\.role)
        #expect(roles == [.impact, .top, .extentNear])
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
}
