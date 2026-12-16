//
//  SwingSupportTests.swift
//  OSSTempoTests
//
//  A stick without the swing length (…0019): kinematics 2 or earlier firmware, or a current stick
//  seen through the phone's old copy of its characteristic list. What it plays, what the app says,
//  what matches, and which values are sent in which mode.
//

import Testing
@testable import OSSTempo

@Suite struct SwingSupportTests {

    private static let stale = "This phone has an old copy of the stick's settings list. Turn Bluetooth off and on, then reconnect."
    private static let swingReason = "This stick's firmware predates the swing-length setting. Reflash it to change the swing length."
    private static let fullOlder = "This stick plays the older full swing. Reflash it to match the preview."
    private static let puttOlder = "This stick plays the older putt stroke. Reflash it to match the preview."

    private static func state(kin: Int?, swing: Bool, mode: Mode = .full, swingDeg: Int = 247) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: nil)
        s.stickKin = kin
        if !swing { s.unsupportedParams = [.swingDeg, .shot] }
        s.settings.mode = mode
        s.settings.profiles[Int(Mode.full.rawValue)].swingDeg = swingDeg
        return s
    }

    // MARK: What the app says

    @Test func theNoticeInEachModeForEachStick() {
        let kin = StrokeKinematics.kinematicsVersion
        let cases: [(kin: Int?, swing: Bool, putt: String?, full: String?)] = [
            (nil, true, nil, nil),                       // no stick, or not resolved yet
            (1, false, Self.puttOlder, Self.fullOlder),            // kinematics 1 or no version reporting
            (2, false, nil, Self.fullOlder),                  // kinematics 2: no swing length
            (kin, false, Self.stale, Self.stale),                  // a current stick through a stale list
            (kin, true, nil, nil),                       // a current stick
            (kin + 1, true, "Update the app to match this stick.", "Update the app to match this stick."),
            (kin + 1, false, "Update the app to match this stick.", "Update the app to match this stick."),
        ]
        for c in cases {
            let s = Self.state(kin: c.kin, swing: c.swing)
            #expect(s.notice(in: .putt) == c.putt, "kin \(String(describing: c.kin)) swing \(c.swing), putt")
            #expect(s.notice(in: .full) == c.full, "kin \(String(describing: c.kin)) swing \(c.swing), full")
        }
    }

    @Test func theSwingRowSaysWhyItIsHeld() {
        #expect(Self.state(kin: nil, swing: true).swingReason == nil)
        #expect(Self.state(kin: 3, swing: true).swingReason == nil)
        #expect(Self.state(kin: 2, swing: false).swingReason == Self.swingReason)
        #expect(Self.state(kin: 1, swing: false).swingReason == Self.swingReason)
        #expect(Self.state(kin: nil, swing: false).swingReason == Self.swingReason)   // version not read yet
        #expect(Self.state(kin: StrokeKinematics.kinematicsVersion, swing: false).swingReason == Self.stale)
    }

    @Test func theFollowTimeIsHiddenInASwingModeWithoutTheSwingLength() {
        #expect(Self.state(kin: nil, swing: true).followTimeKnown(in: .full))
        #expect(Self.state(kin: 3, swing: true).followTimeKnown(in: .full))
        #expect(!Self.state(kin: 3, swing: false).followTimeKnown(in: .full))      // stale list
        #expect(Self.state(kin: 2, swing: false).followTimeKnown(in: .putt))       // kin 2 plays this putt
        #expect(!Self.state(kin: 2, swing: false).followTimeKnown(in: .full))
        #expect(!Self.state(kin: 1, swing: false).followTimeKnown(in: .putt))
    }

    // MARK: What it plays

    @Test func aStickWithoutTheSwingLengthIsPreviewedAtTheDefaultSwing() {
        let held = Self.state(kin: 2, swing: false, swingDeg: 247)
        #expect(held.playedSettings.active.swingDeg == 268)
        #expect(held.settings.active.swingDeg == 247, "the configuration keeps its own")
        var expected = held.settings
        expected.profiles[Int(Mode.full.rawValue)].swingDeg = 268
        expected.profiles[Int(Mode.wedge.rawValue)].swingDeg = 268          // both swing modes play one length
        #expect(held.playedSettings == expected, "and nothing else differs")
        #expect(Self.state(kin: 3, swing: true, swingDeg: 247).playedSettings.active.swingDeg == 247)
        #expect(Self.state(kin: nil, swing: true, swingDeg: 247).playedSettings.active.swingDeg == 247)  // no stick
    }

    @Test func onlyTheSwingLengthIsHeldBack() {
        let held = Self.state(kin: 2, swing: false)
        #expect(!held.editable(.swingDeg))
        #expect(Param.allCases.filter { !held.editable($0) } == [.swingDeg])
        #expect(Param.allCases.allSatisfy { Self.state(kin: nil, swing: true).editable($0) })
    }

    // MARK: Which values are sent

    @Test func theSwingLengthIsSentOnlyInASwingModeAndTheReachOnlyInAPutt() {
        #expect(!Param.swingDeg.isWritten(in: .putt) && Param.swingDeg.isWritten(in: .full))
        #expect(Param.reachLeds.isWritten(in: .putt) && !Param.reachLeds.isWritten(in: .full))
        let others = Param.allCases.filter { $0 != .swingDeg && $0 != .reachLeds }
        #expect(others.allSatisfy { $0.isWritten(in: .putt) && $0.isWritten(in: .full) })
    }

    // MARK: What matches

    @Test func withoutTheSwingLengthAPresetMatchesOnItsOtherValues() {
        var p = Profile.fullDefault                        // Elite · driver: 842 / 253, 268°, release 100
        p.swingDeg = 200
        #expect(ProTempo.matching(.full, p) == nil)
        #expect(ProTempo.matching(.full, p, withSwing: false) == .eliteDriver)
        p.release = 55
        #expect(ProTempo.matching(.full, p, withSwing: false) == nil, "the release still counts")
        #expect(ProTempo.customLabel(.full, p) == "Custom · 842 / 253 ms · 200° swing · release 55")
        #expect(ProTempo.customLabel(.full, p, withSwing: false) == "Custom · 842 / 253 ms · release 55")
        #expect(ProTempo.customLabel(.putt, .puttDefault, withSwing: false) == ProTempo.customLabel(.putt, .puttDefault))
        var settings = TempoSettings(); settings.mode = .full; settings.active = p
        #expect(ProTempo.pickerLabel(settings, withSwing: false) == "Custom · 842 / 253 ms · release 55")
    }

    // MARK: The strip's handle

    @Test func theStripsHandleIsHeldWithTheSwingRow() {
        var full = TempoSettings(); full.mode = .full
        #expect(StripFrame.handleEnabled(full, swingReason: nil))
        #expect(!StripFrame.handleEnabled(full, swingReason: Self.swingReason))
        #expect(StripFrame.dragHint(full, swingReason: Self.swingReason) == Self.swingReason)
        #expect(StripFrame.dragHint(full, swingReason: nil) == nil)
        let putt = TempoSettings()                        // the putt's handle is the reach: never held
        #expect(StripFrame.handleEnabled(putt, swingReason: Self.swingReason))
        #expect(StripFrame.dragHint(putt, swingReason: Self.swingReason) == nil)
    }
}
