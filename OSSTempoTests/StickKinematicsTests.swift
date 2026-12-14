//
//  StickKinematicsTests.swift
//  OSSTempoTests
//
//  The `kin<N>` word in a stick's Firmware Revision, parsed as the web page parses it
//  (`/(?:^|\s)kin(\d+)(?=\s|$)/`, then `parseInt`), and the state it gives against this app's
//  own stroke model.
//

import Testing
@testable import OSSTempo

@Suite struct StickKinematicsTests {

    private static let app = StrokeKinematics.kinematicsVersion

    @Test func theAppPreviewsKinematicsTwo() {
        #expect(Self.app == 2)        // the golden CSV's "kinematics=2"; the cases below assume it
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

    @Test func theStateComparesWithTheAppsOwnModel() {
        #expect(StickKinematics(revision: "abc1234 kin\(Self.app) x") == .current)
        #expect(StickKinematics(revision: "abc1234 kin\(Self.app - 1) x") == .older)
        #expect(StickKinematics(revision: "abc1234 kin\(Self.app + 1) x") == .newer)
        #expect(StickKinematics(revision: "abc1234 kin99999999999999999999999 x") == .newer)
        // No token, and no revision at all, are kinematics 1.
        #expect(StickKinematics(revision: "abc1234 Nov 16 2026 14:23:28") == .older)
        #expect(StickKinematics(revision: nil) == .older)
        #expect(StickKinematics(revision: "abc1234 kin1 x") == StickKinematics(revision: nil))
    }

    @Test func onlyAStickOnAnotherModelGetsANoticeAndLosesItsDerivedTimes() {
        #expect(StickKinematics.unknown.notice == nil)
        #expect(StickKinematics.current.notice == nil)
        #expect(StickKinematics.older.notice == "This stick plays the older putt stroke. Reflash it to match the preview.")
        #expect(StickKinematics.newer.notice == "Update the app to match this stick.")
        #expect(StickKinematics.unknown.timesMatchPreview)
        #expect(StickKinematics.current.timesMatchPreview)
        #expect(!StickKinematics.older.timesMatchPreview)
        #expect(!StickKinematics.newer.timesMatchPreview)
    }

    @Test func theFakeStickIsCurrent() {
        #expect(StickKinematics(revision: FakeTransport.firmwareVersion) == .current)
    }
}
