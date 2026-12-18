//
//  ConfigurationTests.swift
//  OSSTempoTests
//
//  Configuration value semantics and the JSON store, plus the in-memory fake store
//  reused by the controller CRUD tests.
//

import Testing
import Foundation
@testable import OSSTempo

// FakeConfigurationStore lives in the app target (used by both the UI-test composition
// root and these unit tests via @testable).

@Suite struct ConfigurationTests {

    private var puttConfig: Configuration {
        Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0)
    }

    @Test func codableRoundTrip() throws {
        let c = Configuration(name: "7-iron", mode: .full,
                              profile: Profile(950, 280, 62, 175, 60, 320, 1, 68, 2),
                              global: GlobalSettings(brightness: 90, getReadyMs: 2000, holdMs: 500, restMs: 4000, railsLit: 0),
                              sortIndex: 3)
        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(Configuration.self, from: data)
        #expect(back == c)
    }

    @Test func appliedSetsModeProfileAndGlobals() {
        var settings = TempoSettings(mode: .putt)   // start in putt
        let c = Configuration(name: "Full", mode: .full,
                              profile: Profile(900, 300, 60, 150, 55, 300),
                              global: GlobalSettings(brightness: 120, getReadyMs: 3000, holdMs: 700, restMs: 5000, railsLit: 0),
                              sortIndex: 0)
        settings = c.applied(to: settings)
        #expect(settings.mode == .full)
        #expect(settings.active == c.profile)
        #expect(settings.global == c.global)
        // Inactive (putt) profile is untouched.
        #expect(settings.profiles[Int(Mode.putt.rawValue)] == TempoSettings(mode: .putt).profiles[Int(Mode.putt.rawValue)])
    }

    @Test func snapshotCapturesActiveState() {
        var s = TempoSettings(mode: .full)
        s.active.backswingMs = 1234
        s.global.brightness = 77
        let c = Configuration.snapshot(of: s, name: "Snap", sortIndex: 1)
        #expect(c.mode == .full)
        #expect(c.profile.backswingMs == 1234)
        #expect(c.global.brightness == 77)
    }

    @Test func makeDefaultUsesFirmwareDefaults() {
        #expect(puttConfig.profile == .puttDefault)
        #expect(puttConfig.global == .default)
        let full = Configuration.makeDefault(mode: .full, name: "Full", sortIndex: 1)
        #expect(full.profile == .fullDefault)
    }

    @Test func jsonStoreRoundTripsAndSortsByIndex() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cfg-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("configurations.json")
        let store = JSONConfigurationStore(url: url)

        let a = Configuration.makeDefault(mode: .putt, name: "A", sortIndex: 2)
        let b = Configuration.makeDefault(mode: .full, name: "B", sortIndex: 0)
        store.save([a, b])
        let loaded = store.load()
        #expect(loaded.map(\.name) == ["B", "A"])   // sorted by sortIndex

        try? FileManager.default.removeItem(at: dir)
    }

    @Test func jsonStoreReturnsEmptyWhenAbsent() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("missing-\(UUID().uuidString).json")
        #expect(JSONConfigurationStore(url: url).load().isEmpty)
    }

    @Test func fakeStoreRecordsSaves() {
        let store = FakeConfigurationStore()
        #expect(store.load().isEmpty)
        store.save([puttConfig])
        #expect(store.saveCount == 1)
        #expect(store.load().count == 1)
    }

    @Test func profileDecodesWhenNewerFieldsMissing() throws {
        // An older saved profile (no aim2 fields) must still load, defaulting them.
        let json = #"{"backswingMs":700,"downswingMs":350,"reachLeds":58,"topHoldMs":0,"release":0,"followMs":350}"#
        let p = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(p.aim2Enabled == 0 && p.aim2Led == 70 && p.aim2When == 1)
    }

    /// A full-swing configuration saved before the swing length existed loads at 268, the firmware's
    /// default, and keeps every other field; saved again, it carries the swing and reads back the same.
    @Test func aConfigurationSavedWithoutASwingLengthLoadsAt268() throws {
        let json = #"{"id":"7B1D4B1A-0000-4000-8000-000000000001","name":"Driver","mode":1,"sortIndex":1,"#
            + #""profile":{"backswingMs":800,"downswingMs":267,"reachLeds":60,"topHoldMs":0,"release":55,"#
            + #""followMs":300,"aim2Enabled":1,"aim2Led":40,"aim2When":2},"#
            + #""global":{"brightness":40,"getReadyMs":1000,"holdMs":600,"restMs":3000,"railsLit":1}}"#
        let old = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
        #expect(old.mode == .full)
        #expect(old.profile == Profile(800, 267, 60, 0, 55, 300, 1, 40, 2, 268))
        let data = try JSONEncoder().encode(old)
        let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((fields["profile"] as? [String: Any])?["swingDeg"] as? Int == 268)
        #expect(try JSONDecoder().decode(Configuration.self, from: data) == old)
        var chosen = old; chosen.profile.swingDeg = 181
        #expect(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(chosen)).profile.swingDeg == 181)
    }

    @Test func storeWritesVersionedEnvelope() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cfg-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("c.json")
        JSONConfigurationStore(url: url).save([puttConfig])
        let lib = try JSONDecoder().decode(StoredLibrary.self, from: Data(contentsOf: url))
        #expect(lib.version == StoredLibrary.currentVersion && lib.configs.count == 1)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func corruptFileIsPreservedNotLost() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("c.json")
        try Data("this is not json".utf8).write(to: url)
        let store = JSONConfigurationStore(url: url)
        #expect(store.load().isEmpty)   // does not crash, returns empty
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path),
                "the undecodable file is preserved as .corrupt, not silently dropped")
        try? FileManager.default.removeItem(at: dir)
    }
}
