//
//  TempoSettingsTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@Suite struct TempoSettingsTests {

    @Test func ratioAndStroke() {
        let s = TempoSettings()  // putt default 700/350
        #expect(s.tempoRatio == 2.0)
        #expect(s.strokeMs == 1050)

        var full = s
        full.mode = .full        // 900/300
        #expect(full.tempoRatio == 3.0)
        #expect(full.strokeMs == 1200)
    }

    @Test func activeFollowsMode() {
        var s = TempoSettings()
        #expect(s.active == .puttDefault)
        s.mode = .full
        #expect(s.active == .fullDefault)
    }

    @Test func applyRoutesByScope() {
        var s = TempoSettings()
        s.apply(64, for: .reachLeds)          // per-mode → active profile
        #expect(s.active.reachLeds == 64)
        s.apply(120, for: .brightness)        // global
        #expect(s.global.brightness == 120)
        s.apply(1, for: .mode)                // mode handled elsewhere — ignored by apply
        #expect(s.mode == .putt)
    }

    @Test func valueForReadsCorrectScope() {
        let s = TempoSettings()
        #expect(s.value(for: .reachLeds, control: .loop) == 58)
        #expect(s.value(for: .brightness, control: .loop) == 40)
        #expect(s.value(for: .control, control: .preview) == 3)
        #expect(s.value(for: .mode, control: .loop) == 0)
    }

    @Test func railsLitRoutesThroughGlobal() {
        var s = TempoSettings()
        #expect(s.value(for: .railsLit, control: .loop) == 1)   // default on
        s.apply(0, for: .railsLit)
        #expect(s.global.railsLit == 0)
        #expect(Param.railsLit.scope == .global)
        #expect(Param.railsLit.tail == "000e")
    }

    @Test func reachCmConversion() {
        var s = TempoSettings()
        s.apply(72, for: .reachLeds)  // clamp not applied by apply(); use raw to test math
        #expect(abs(s.reachCm - 72 * 0.6944) < 0.0001)
    }

    @Test func inactiveModeSeedsToDefault() {
        // On connect only the active mode is read; the inactive profile holds its default.
        let s = TempoSettings(mode: .putt, global: .default, profiles: [.puttDefault, .fullDefault])
        #expect(s.profiles[Int(Mode.full.rawValue)] == .fullDefault)
    }
}
