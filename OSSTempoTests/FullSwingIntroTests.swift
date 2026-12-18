//
//  FullSwingIntroTests.swift
//  OSSTempoTests
//
//  "How a swing is drawn": when it shows, and its words (the web page's, docs/swing-model.md 3.6).
//

import Testing
@testable import OSSTempo

@Suite struct FullSwingIntroTests {

    @Test func itShowsInASwingModeUntilGotItAndWheneverReopened() {
        #expect(FullSwingIntro.shouldShow(flag: false, mode: .full))
        #expect(!FullSwingIntro.shouldShow(flag: true, mode: .full))
        #expect(FullSwingIntro.shouldShow(flag: true, reopened: true, mode: .full))
    }

    @Test func itNeverShowsInAPutt() {
        for flag in [false, true] {
            for reopened in [false, true] {
                #expect(!FullSwingIntro.shouldShow(flag: flag, reopened: reopened, mode: .putt))
            }
        }
    }

    @Test func itsWordsAreTheWebPages() {
        #expect(FullSwingIntro.title == "How a swing is drawn")
        #expect(FullSwingIntro.link == "How a swing is drawn")
        #expect(FullSwingIntro.lead == "The strip shows the clubhead as seen from in front of you, along the target line, drawn to scale.")
        #expect(FullSwingIntro.steps == [
            "The light leaves the ball, bright, and runs back to the red end: the shaft is parallel to the ground.",
            "It dims, turns and comes back over the ball: the club is rising to the top, which for a full swing ends past the ball (amber).",
            "Coming down, it runs back out to the red end, still dimmed.",
            "From the red end it is bright again: that is the hitting zone, through impact and out to the other red end. Only the bright pass toward the target is impact.",
        ])
        #expect(FullSwingIntro.footnote == "Swings shorter than shaft parallel never dim.")
        #expect(FullSwingIntro.dismiss == "Got it")
        #expect(FullSwingIntro.defaultsKey == "fullSwingIntroShown")
    }
}
