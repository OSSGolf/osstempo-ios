//
//  ThroughStyleTests.swift
//  OSSTempoTests
//
//  The through-swing picker (…0016) and the finish the previews draw: the choices and their order
//  per mode, what shows as selected, what a pick writes, the web page's captions, the shortened tour
//  finish, a stick without …0016 previewed as constant speed, and the glyph's finish position.
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
@Suite struct ThroughStyleTests {

    private static let tour = StrokeKinematics.throughTour
    private static let pendulum = StrokeKinematics.throughPendulum
    private static let constant = StrokeKinematics.throughConstant

    private func settings(_ mode: Mode, through: Int, reach: Int? = nil) -> TempoSettings {
        var s = TempoSettings(); s.mode = mode
        s.apply(through, for: .through)
        if let reach { s.apply(reach, for: .reachLeds) }
        return s
    }

    // MARK: Choices, selection, writes

    @Test func theRawValuesAreTheCharacteristics() {
        #expect(ThroughStyle.tour.rawValue == Self.tour)
        #expect(ThroughStyle.pendulum.rawValue == Self.pendulum)
        #expect(ThroughStyle.constant.rawValue == Self.constant)
    }

    @Test func thePuttOffersTheTourFinishFirstAndTheFullSwingOffersTwo() {
        #expect(ThroughStyle.choices(for: .putt) == [.tour, .pendulum, .constant])
        #expect(ThroughStyle.choices(for: .putt).map(\.label) == ["Tour finish", "Pendulum", "Constant speed"])
        #expect(ThroughStyle.choices(for: .full) == [.pendulum, .constant])
    }

    @Test func theShownStyleIsWhatTheStickPlays() {
        #expect(ThroughStyle.shown(throughMode: Self.tour, mode: .putt) == .tour)
        #expect(ThroughStyle.shown(throughMode: Self.pendulum, mode: .putt) == .pendulum)
        #expect(ThroughStyle.shown(throughMode: Self.constant, mode: .putt) == .constant)
        // A full swing plays 2 as the pendulum, so Pendulum shows for 0 and for 2.
        #expect(ThroughStyle.shown(throughMode: Self.tour, mode: .full) == .pendulum)
        #expect(ThroughStyle.shown(throughMode: Self.pendulum, mode: .full) == .pendulum)
        #expect(ThroughStyle.shown(throughMode: Self.constant, mode: .full) == .constant)
    }

    @Test func everyShownStyleIsOneOfTheModesChoices() {
        for mode in [Mode.putt, .full] {
            for stored in 0...2 {
                #expect(ThroughStyle.choices(for: mode).contains(ThroughStyle.shown(throughMode: stored, mode: mode)),
                        "\(mode) \(stored)")
            }
        }
    }

    @Test func aFullSwingPendulumWritesTheTourFinishSoThePuttKeepsIt() {
        for stick in [StickKinematics.unknown, .current, .newer] {
            #expect(ThroughStyle.value(picking: .pendulum, mode: .full, stick: stick) == Self.tour, "\(stick)")
            #expect(ThroughStyle.value(picking: .constant, mode: .full, stick: stick) == Self.constant, "\(stick)")
        }
        for stick in [StickKinematics.unknown, .older, .current, .newer] {
            #expect(ThroughStyle.value(picking: .tour, mode: .putt, stick: stick) == Self.tour, "\(stick)")
            #expect(ThroughStyle.value(picking: .pendulum, mode: .putt, stick: stick) == Self.pendulum, "\(stick)")
            #expect(ThroughStyle.value(picking: .constant, mode: .putt, stick: stick) == Self.constant, "\(stick)")
        }
    }

    /// The pick reads the stick's putt stroke: a kinematics 2 stick plays the current putt, so it
    /// knows value 2 and keeps the putt's tour finish, although its full swing is the older one.
    @Test func aKinematicsTwoStickKeepsThePuttsTourFinish() {
        let putt = StickKinematics(stick: 2, mode: .putt), full = StickKinematics(stick: 2, mode: .full)
        #expect(putt == .current && full == .older)
        #expect(ThroughStyle.value(picking: .pendulum, mode: .full, stick: putt) == Self.tour)
        // A stick with no version token predates value 2, in the putt as well.
        #expect(ThroughStyle.value(picking: .pendulum, mode: .full, stick: StickKinematics(stick: 1, mode: .putt)) == Self.pendulum)
    }

    /// What the picker writes for the app's state reads the stick's putt stroke in every mode: a Full
    /// Pendulum on a kinematics 2 stick (whose full swing is the older one) keeps the putt's tour
    /// finish; on a stick with no version token it writes the pendulum; in a putt each style writes
    /// itself.
    @Test func thePickForTheAppsStateReadsThePuttStroke() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: nil); s.settings.mode = .full
        for (stick, pendulum) in [(nil, Self.tour), (1, Self.pendulum), (2, Self.tour), (3, Self.tour), (4, Self.tour)] {
            s.stickKin = stick
            #expect(ThroughStyle.value(picking: .pendulum, for: s) == pendulum, "kinematics \(String(describing: stick))")
            #expect(ThroughStyle.value(picking: .constant, for: s) == Self.constant)
        }
        s.settings.mode = .putt; s.stickKin = 2
        #expect(ThroughStyle.allCases.allSatisfy { ThroughStyle.value(picking: $0, for: s) == $0.rawValue })
    }

    @Test func onAnOlderStickAFullSwingPendulumWritesThePendulum() {
        // Firmware that predates value 2 clamps it to constant speed, so a 2 would not play the pendulum.
        #expect(ThroughStyle.value(picking: .pendulum, mode: .full, stick: .older) == Self.pendulum)
        #expect(ThroughStyle.value(picking: .constant, mode: .full, stick: .older) == Self.constant)
        #expect(ThroughStyle.shown(throughMode: Self.pendulum, mode: .full) == .pendulum)   // and it still shows so
    }

    // MARK: Captions (the web page's words)

    @Test func theCaptionsAreTheWebPagesWords() {
        let suffix = " Same stroke up to impact in every style."
        #expect(ThroughStyle.pickerCaption(settings(.putt, through: Self.tour)) ==
                "Coasts through the ball, then slows to a stop about 1.8× the backswing past it, taking about 1.6× the downswing. The tour average." + suffix)
        #expect(ThroughStyle.pickerCaption(settings(.putt, through: Self.pendulum)) ==
                "The downswing mirrored through the ball, slowing to a stop at the finish in the same time as the downswing." + suffix)
        #expect(ThroughStyle.pickerCaption(settings(.putt, through: Self.constant)) ==
                "Holds impact speed all the way to the finish, so it finishes sooner." + suffix)
    }

    /// The full swing's pendulum mirrors only the downswing's last leg, to the far end: the web page's
    /// THROUGH_CAP_FULL_PENDULUM, for a 0 and for the 2 it plays as the pendulum.
    @Test func theFullSwingPendulumCaptionNamesTheLastLeg() {
        let full = "The downswing's last leg mirrored through the ball, slowing to a stop at the far end in the same time as that leg."
        let suffix = " Same stroke up to impact in every style."
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.pendulum)) == full + suffix)
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.tour)) == full + suffix)
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.constant))
                == "Holds impact speed all the way to the finish, so it finishes sooner." + suffix)
        #expect(ThroughStyle.pendulum.caption(in: .putt) == ThroughStyle.pendulum.caption)
    }

    /// The picker's VoiceOver hint says what this mode offers: no tour finish in full swing.
    @Test func theHintDescribesTheModesChoices() {
        #expect(ThroughStyle.pickerHint(mode: .putt) == Param.through.caption)
        let full = ThroughStyle.pickerHint(mode: .full)
        #expect(!full.localizedCaseInsensitiveContains("tour"))
        #expect(full.localizedCaseInsensitiveContains("pendulum") && full.localizedCaseInsensitiveContains("constant speed"))
        #expect(full == "After the ball: a pendulum finish that slows to a stop at the far end, or constant speed. "
                + "The stroke is the same up to impact.")
    }

    @Test func theShortenedTourFinishSaysSoPastFortyLeds() {
        let shortened = " At this backswing the finish is shortened to stay on the strip."
        #expect(!ThroughStyle.finishShortened(settings(.putt, through: Self.tour, reach: 40)))
        #expect(!ThroughStyle.pickerCaption(settings(.putt, through: Self.tour, reach: 40)).contains(shortened))
        #expect(ThroughStyle.finishShortened(settings(.putt, through: Self.tour, reach: 41)))
        #expect(ThroughStyle.pickerCaption(settings(.putt, through: Self.tour, reach: 41)) ==
                ThroughStyle.tour.caption + shortened + " Same stroke up to impact in every style.")
        // Only the tour finish is shortened; the full swing plays a 2 as the pendulum, whose finish is
        // the strip end at any reach (the full default reach is 60).
        #expect(!ThroughStyle.finishShortened(settings(.putt, through: Self.pendulum, reach: 60)))
        #expect(!ThroughStyle.finishShortened(settings(.full, through: Self.tour, reach: 60)))
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.tour, reach: 60)) ==
                ThroughStyle.pendulum.caption(in: .full) + " Same stroke up to impact in every style.")
    }

    @Test func noCaptionStillCallsItTheLongFinish() {
        for style in ThroughStyle.allCases {
            #expect(!style.caption.localizedCaseInsensitiveContains("long finish"))
            #expect(!style.caption.contains("1.5"))
        }
    }

    // MARK: A stick without …0016

    @Test func aStickWithoutTheSettingIsPreviewedAsConstantSpeed() {
        var state = AppState.initial(hasPrimed: true, lastPeripheralID: nil)
        state.settings.global.throughMode = Self.tour
        #expect(state.playedSettings == state.settings)                    // a stick that has it: as held
        state.unsupportedParams = [.tail, .through]
        let played = state.playedSettings
        #expect(played.global.throughMode == Self.constant)
        #expect(state.settings.global.throughMode == Self.tour)           // what the app holds is untouched
        var expected = state.settings
        expected.global.throughMode = Self.constant
        #expect(played == expected)                                        // and nothing else differs
        #expect(StrokeKinematics.followDurationMs(played) == 317 / 2)      // the preview plays constant speed
        #expect(ThroughStyle.shown(throughMode: played.global.throughMode, mode: played.mode) == .constant)
    }

    // MARK: The glyph's finish

    @Test func theGlyphDrawsTheFinishWhereTheKinematicsPutIt() {
        let span = Double(StrokeKinematics.ledCount - 1)
        let tour = settings(.putt, through: Self.tour, reach: 23)
        #expect(abs(StripGlyph.finishFrac(tour) - (0.5 - StrokeKinematics.puttFinishLeds(tour) / span)) < 1e-12)
        #expect(abs(StripGlyph.finishFrac(tour) - (0.5 - Double(Float(1.78) * 23) / span)) < 1e-12)  // 1.78× the reach
        let pendulum = settings(.putt, through: Self.pendulum, reach: 23)
        #expect(abs(StripGlyph.finishFrac(pendulum) - (0.5 - 23.0 / span)) < 1e-12)
        let constant = settings(.putt, through: Self.constant, reach: 23)
        #expect(StripGlyph.finishFrac(constant) == StripGlyph.finishFrac(pendulum))
        #expect(StripGlyph.finishFrac(tour) < StripGlyph.finishFrac(pendulum))                     // further out
        // Shortened, the tour finish lands on LED 0: the strip end, kept clear of the edge as amber is.
        #expect(StripGlyph.finishFrac(settings(.putt, through: Self.tour, reach: 41)) == 0.03)
        // A full swing finishes at the far strip end whatever its reach and style.
        #expect(StripGlyph.finishFrac(settings(.full, through: Self.pendulum, reach: 30)) == 0.03)
        #expect(StripGlyph.finishFrac(settings(.full, through: Self.constant, reach: 60)) == 0.03)
    }
}
