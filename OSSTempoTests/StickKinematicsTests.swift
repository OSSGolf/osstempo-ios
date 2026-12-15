//
//  StickKinematicsTests.swift
//  OSSTempoTests
//
//  The `kin<N>` word in a stick's Firmware Revision, parsed as the web page parses it
//  (`/(?:^|\s)kin(\d+)(?=\s|$)/`, then `parseInt`), and the state it gives in each mode against
//  this app's own stroke model.
//

import Testing
@testable import OSSTempo

@Suite struct StickKinematicsTests {

    private static let app = StrokeKinematics.kinematicsVersion

    @Test func theAppPreviewsKinematicsThree() {
        #expect(Self.app == 3)        // the full swing's golden file's "kinematics=3"; the cases below assume it
        #expect(StrokeKinematics.puttKinematicsSince == 2 && StrokeKinematics.fullKinematicsSince == 3)
    }

    @Test(arguments: [
        // The firmware's own format: <sha>[-dirty] kin<N> <date> <time>.
        ("abc1234 kin2 Dec 14 2026 10:00:00", 2),
        ("abc1234-dirty kin2 Dec 14 2026 10:00:00", 2),
        // At the start and at the end of the string, and alone.
        ("kin2 Dec 14 2026", 2),
        ("abc1234 kin2", 2),
        ("kin2", 2),
        // Any whitespace delimits it, as \s does.
        ("abc1234\tkin3\nDec", 3),
        // Leading zeros are the same number, as parseInt reads them.
        ("abc1234 kin02 x", 2),
        ("abc1234 kin0 x", 0),
        // The first whole word wins; a malformed one before it does not count.
        ("abc1234 kin1 kin2", 1),
        ("abc1234 kin2x kin3", 3),
        // A number too large for Int is still newer than any app.
        ("abc1234 kin99999999999999999999999 x", Int.max),
    ] as [(String, Int)])
    func aWholeWordKinNIsRead(revision: String, version: Int) {
        #expect(StickKinematics.version(inRevision: revision) == version)
    }

    @Test(arguments: [
        "abc1234 Nov 16 2026 14:23:28",     // firmware from before the token
        "",
        "abc1234 akin2 x",                  // not at a word start
        "abc1234 kin x",                    // no number
        "abc1234 kin2x",                    // not at a word end
        "abc1234 kin-2 x",
        "abc1234 kin 2",
        "abc1234 KIN2",                     // the token is lower case, as the web's regex is case-sensitive
        "abc1234 kin٢",                     // \d is ASCII only
        "abc1234 kin2,",
    ])
    func anythingElseIsNoToken(revision: String) {
        #expect(StickKinematics.version(inRevision: revision) == nil)
    }

    @Test func aRevisionWithoutTheTokenIsVersionOne() {
        #expect(StickKinematics.stickVersion(revision: "abc1234 kin3 x") == 3)
        #expect(StickKinematics.stickVersion(revision: "abc1234 Nov 16 2026 14:23:28") == 1)
        #expect(StickKinematics.stickVersion(revision: nil) == 1)
        #expect(StickKinematics.stickVersion(revision: "abc1234 kin99999999999999999999999 x") == Int.max)
    }

    /// A kinematics 2 stick plays the putt the preview shows and an older full swing: older is per
    /// mode, from the first version that played the mode's stroke. Newer is past the app in every mode.
    @Test func eachModeIsJudgedByItsOwnStroke() {
        let cases: [(stick: Int?, putt: StickKinematics, full: StickKinematics)] = [
            (nil, .unknown, .unknown),
            (1, .older, .older),
            (2, .current, .older),
            (3, .current, .current),
            (4, .newer, .newer),
            (Int.max, .newer, .newer),
        ]
        for c in cases {
            #expect(StickKinematics(stick: c.stick, mode: .putt) == c.putt, "kin\(String(describing: c.stick)) putt")
            #expect(StickKinematics(stick: c.stick, mode: .full) == c.full, "kin\(String(describing: c.stick)) full")
        }
    }

    /// An app still on kinematics 2 compared every mode with 2: a full swing older than the app's
    /// own version is never asked of a stick.
    @Test func anAppOnKinematicsTwoComparedEveryModeWithTwo() {
        for mode in Mode.allCases {
            #expect(StickKinematics(stick: 2, mode: mode, app: 2) == .current, "\(mode)")
            #expect(StickKinematics(stick: 1, mode: mode, app: 2) == .older, "\(mode)")
            #expect(StickKinematics(stick: 3, mode: mode, app: 2) == .newer, "\(mode)")
        }
    }

    @Test func onlyAStickOnAnotherModelGetsANoticeAndLosesItsDerivedTimes() {
        for mode in Mode.allCases {
            #expect(StickKinematics.unknown.notice(in: mode) == nil)
            #expect(StickKinematics.current.notice(in: mode) == nil)
            #expect(StickKinematics.newer.notice(in: mode) == "Update the app to match this stick.")
        }
        #expect(StickKinematics.older.notice(in: .putt) == "This stick plays the older putt stroke. Reflash it to match the preview.")
        #expect(StickKinematics.older.notice(in: .full) == "This stick plays the older full swing. Reflash it to match the preview.")
        #expect(StickKinematics.unknown.timesMatchPreview)
        #expect(StickKinematics.current.timesMatchPreview)
        #expect(!StickKinematics.older.timesMatchPreview)
        #expect(!StickKinematics.newer.timesMatchPreview)
    }

    @Test func theFakeStickIsCurrent() {
        let fake = StickKinematics.stickVersion(revision: FakeTransport.firmwareVersion)
        for mode in Mode.allCases { #expect(StickKinematics(stick: fake, mode: mode) == .current) }
    }

    /// The state's notice names the stroke of the mode it is read in.
    @Test func theNoticeNamesTheModesStroke() {
        var state = AppState.initial(hasPrimed: true, lastPeripheralID: nil)
        #expect(state.notice(in: .putt) == nil && state.notice(in: .full) == nil)    // no stick
        state.stickKin = 1
        #expect(state.notice(in: .putt) == "This stick plays the older putt stroke. Reflash it to match the preview.")
        #expect(state.notice(in: .full) == "This stick plays the older full swing. Reflash it to match the preview.")
        state.stickKin = 2                           // today's released firmware
        #expect(state.notice(in: .putt) == nil)
        #expect(state.notice(in: .full) == "This stick plays the older full swing. Reflash it to match the preview.")
        state.stickKin = Self.app
        #expect(state.notice(in: .putt) == nil && state.notice(in: .full) == nil)
        state.stickKin = Self.app + 1
        #expect(state.notice(in: .putt) == "Update the app to match this stick.")
        #expect(state.notice(in: .full) == "Update the app to match this stick.")
    }
}
