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

    /// Firmware before kinematics 2 has no tour finish and stores a 2 as constant speed: such a stick
    /// is sent the pendulum for it, and every other value as it is. A stick not answered yet is sent
    /// the value as it is.
    @Test func aStickBeforeKinematicsTwoIsNeverSentTheTourFinish() {
        #expect(ThroughStyle.written(Self.tour, stickKin: 1) == Self.pendulum)
        for stored in [Self.pendulum, Self.constant] { #expect(ThroughStyle.written(stored, stickKin: 1) == stored) }
        for stick in [nil, 2, 3, 4] as [Int?] {
            for stored in 0...2 { #expect(ThroughStyle.written(stored, stickKin: stick) == stored, "\(String(describing: stick))") }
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

    /// The full swing's two styles (docs/swing-model.md 3.4), in the web page's words: the hint, then
    /// the shown choice's caption. Its measured finish shows for a 0 and for the 2 it plays as that.
    static let fullHint = "After the ball: the measured finish, or constant speed. The stroke is the same up to impact."
    static let fullMeasured = "Slows as the club meets the ball, then carries on as far as the backswing went, out to shaft "
        + "parallel for a full swing, and holds there. The time after impact is set from a 5-iron study of skilled "
        + "amateurs (about 70 ms); at the default tempo it is 84 ms."
    static let fullConstant = "Keeps the speed the light had just before impact, so it gets out sooner. A full swing "
        + "still slows at the end as the club rises; a short swing stops sharply."

    @Test func theFullSwingCaptionIsTheHintThenTheShownStyle() {
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.pendulum)) == Self.fullHint + " " + Self.fullMeasured)
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.tour)) == Self.fullHint + " " + Self.fullMeasured)
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.constant)) == Self.fullHint + " " + Self.fullConstant)
        for style in ThroughStyle.allCases {
            #expect(style.caption(in: .putt) == style.caption)                // the putt's are unchanged
        }
    }

    /// The picker's choices are named for what the mode plays: no tour finish, and no pendulum, in a full swing.
    @Test func theFullSwingsChoicesAreTheMeasuredFinishAndConstantSpeed() {
        #expect(ThroughStyle.choices(for: .full).map { $0.title(in: .full) } == ["Measured finish", "Constant speed"])
        #expect(ThroughStyle.choices(for: .putt).map { $0.title(in: .putt) } == ["Tour finish", "Pendulum", "Constant speed"])
    }

    /// The picker's VoiceOver hint says what this mode offers.
    @Test func theHintDescribesTheModesChoices() {
        #expect(ThroughStyle.pickerHint(mode: .putt) == Param.through.caption)
        #expect(ThroughStyle.pickerHint(mode: .full) == Self.fullHint)
    }

    /// The follow-through row's caption: in a full swing it holds at the finish whichever style is chosen.
    @Test func theFollowThroughCaptionReadsForTheMode() {
        #expect(Param.followMs.caption(in: .full)
                == "Carries on past the ball and holds at the finish; the choice below sets how it slows.")
        #expect(Param.followMs.caption(in: .putt) == Param.followMs.caption)
        #expect(Param.rollingStart.caption(in: .full) == Param.rollingStart.caption
                + " In a full swing or a wedge shot this is a drill: the backswing's shape is not the measured one.")
        #expect(Param.rollingStart.caption(in: .putt) == Param.rollingStart.caption)
        #expect(Param.release.caption == "How the downswing gathers speed at the same tempo. 0 builds it evenly; "
                + "100 is the shape fitted to elite full swings, which arrives turning about 12% faster.")
        #expect(Param.release.endLabels(in: .full)?.0 == "Even" && Param.release.endLabels(in: .full)?.1 == "Elite full swing")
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
        #expect(ThroughStyle.pickerCaption(settings(.full, through: Self.tour, reach: 60)) == Self.fullHint + " " + Self.fullMeasured)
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
        // A full swing finishes where the shaft has turned B = min(90, S) past the ball, W·sin B, whatever
        // its reach and style: the far strip end from shaft parallel on, kept clear of the edge.
        #expect(StripGlyph.finishFrac(settings(.full, through: Self.pendulum, reach: 30)) == 0.03)   // 268°
        #expect(StripGlyph.finishFrac(settings(.full, through: Self.constant, reach: 60)) == 0.03)
        for (deg, frac) in [(90, 0.03), (120, 0.03), (30, 0.5 - 35.75 / span), (60, 0.5 - 71.5 * sin(Double.pi / 3) / span)] {
            var s = settings(.full, through: Self.pendulum); s.apply(deg, for: .swingDeg)
            #expect(abs(StripGlyph.finishFrac(s) - frac) < 1e-9, "swing \(deg)")
        }
    }

    /// Amber sits where the hero strip draws it: the reach behind the ball in a putt (as before), the
    /// swing's top in a full swing, past the ball for a long swing, kept clear of both ends.
    @Test func theGlyphsAmberIsTheTopOfTheBackswing() {
        let span = Double(StrokeKinematics.ledCount - 1)
        for reach in [0, 1, 23, 60, 71] {
            let s = settings(.putt, through: Self.tour, reach: reach)
            let before = min(max(0.5 + Double(reach) / span, 0.5), 0.97)          // the putt's old mapping
            #expect(StripGlyph.amberFrac(amberLed: VisualizerModel.amberLed(s)) == before, "reach \(reach)")
        }
        for (deg, led) in [(268, 46), (156, 114), (207, 73), (90, 143)] {
            var s = settings(.full, through: Self.pendulum); s.apply(deg, for: .swingDeg)
            #expect(VisualizerModel.amberLed(s) == led, "swing \(deg)")
        }
        #expect(StripGlyph.amberFrac(amberLed: 46) == 0.5 + (46 - 72) / span)    // past the ball
        #expect(StripGlyph.amberFrac(amberLed: 114) == 0.5 + (114 - 72) / span)
        #expect(StripGlyph.amberFrac(amberLed: 143) == 0.97)
        #expect(StripGlyph.amberFrac(amberLed: 0) == 0.03)
    }
}
