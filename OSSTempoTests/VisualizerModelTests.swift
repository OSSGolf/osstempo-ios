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

    @Test func fullReferenceDotsIncludeBothExtents() {
        var s = TempoSettings(); s.mode = .full   // reach 60
        let dots = VisualizerModel.referenceDots(s)
        #expect(dots.count == 4)
        #expect(dots.contains(RefDot(role: .top, ledFromCenter: 60)))
        #expect(dots.contains(RefDot(role: .extentNear, ledFromCenter: 71)))
        #expect(dots.contains(RefDot(role: .extentFar, ledFromCenter: -71)))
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
