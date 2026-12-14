//
//  TempoSettingsTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@Suite struct TempoSettingsTests {

    @Test func ratioAndStroke() {
        let s = TempoSettings()  // putt default 670/317
        #expect(s.tempoRatio == 670.0 / 317.0)
        #expect(s.strokeMs == 987)

        var full = s
        full.mode = .full        // 800/267: Tour Tempo 24/8
        #expect(full.tempoRatio == 800.0 / 267.0)
        #expect(VisualizerModel.ratioText(full) == "3.0 : 1")
        #expect(full.strokeMs == 1067)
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
        #expect(s.value(for: .reachLeds, control: .loop, flip: 0, autoOff: 0) == 23)
        #expect(s.value(for: .brightness, control: .loop, flip: 0, autoOff: 0) == 40)
        #expect(s.value(for: .control, control: .preview, flip: 0, autoOff: 0) == 3)
        #expect(s.value(for: .mode, control: .loop, flip: 0, autoOff: 0) == 0)
        // `flip` is answered from the caller, not from TempoSettings — see AppState.flip.
        #expect(s.value(for: .flip, control: .loop, flip: 1, autoOff: 0) == 1)
    }

    @Test func railsLitRoutesThroughGlobal() {
        var s = TempoSettings()
        #expect(s.value(for: .railsLit, control: .loop, flip: 0, autoOff: 0) == 1)   // default on
        s.apply(0, for: .railsLit)
        #expect(s.global.railsLit == 0)
        #expect(Param.railsLit.scope == .global)
        #expect(Param.railsLit.tail == "000e")
    }

    @Test func reachCmConversion() {
        var s = TempoSettings()
        s.apply(72, for: .reachLeds)  // clamp not applied by apply(); use raw to test math
        #expect(StrokeKinematics.cmPerLed == 100.0 / 144.0)     // 144 LEDs per metre, as the web page has it
        #expect(abs(s.reachCm - 50) < 1e-12)
    }

    @Test func inactiveModeSeedsToDefault() {
        // On connect only the active mode is read; the inactive profile holds its default.
        let s = TempoSettings(mode: .putt, global: .default, profiles: [.puttDefault, .fullDefault])
        #expect(s.profiles[Int(Mode.full.rawValue)] == .fullDefault)
    }
}
