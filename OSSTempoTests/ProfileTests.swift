//
//  ProfileTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@Suite struct ProfileTests {

    @Test func defaultsMatchFirmware() {
        #expect(Profile.puttDefault == Profile(700, 350, 58, 0, 0, 350))
        #expect(Profile.fullDefault == Profile(900, 300, 60, 150, 55, 300))
        #expect(Profile.default(for: .putt) == .puttDefault)
        #expect(Profile.default(for: .full) == .fullDefault)
    }

    @Test func clampsEachField() {
        let dirty = Profile(backswingMs: 50, downswingMs: 9000, reachLeds: 200,
                            topHoldMs: 9000, release: 250, followMs: 99999)
        let c = dirty.clamped()
        #expect(c.backswingMs == 100)
        #expect(c.downswingMs == 5000)
        #expect(c.reachLeds == 71)
        #expect(c.topHoldMs == 2000)
        #expect(c.release == 100)
        #expect(c.followMs == 10000)
    }

    @Test func perFieldAccessors() {
        var p = Profile.puttDefault
        #expect(p.value(for: .reachLeds) == 58)
        #expect(p.value(for: .brightness) == nil)   // not per-mode
        p.setValue(64, for: .reachLeds)
        #expect(p.reachLeds == 64)
        p.setValue(999, for: .control)              // ignored (not per-mode)
        #expect(p == Profile(700, 350, 64, 0, 0, 350))
    }

    @Test func globalSettingsClampAndDefaults() {
        #expect(GlobalSettings.default == GlobalSettings(brightness: 40, getReadyMs: 1000, holdMs: 600, restMs: 3000))
        let c = GlobalSettings(brightness: 300, getReadyMs: 99999, holdMs: -5, restMs: 99999).clamped()
        #expect(c.brightness == 255)
        #expect(c.getReadyMs == 10000)
        #expect(c.holdMs == 0)
        #expect(c.restMs == 20000)
    }
}
