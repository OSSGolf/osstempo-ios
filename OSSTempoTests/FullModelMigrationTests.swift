//
//  FullModelMigrationTests.swift
//  OSSTempoTests
//
//  The one-time move of stored full-swing configurations to the kinematics 3 swing model
//  (`FullModelMigration`), rule by rule against the firmware's version 3 migration, what it leaves
//  alone, and the launch gate in `TempoController`: runs once, saves only a change, never writes a
//  file for an empty first launch, and a Full swing configuration seeded from an older stick takes
//  the same rules.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct FullModelMigrationTests {

    /// A full-swing profile with every field off its default, so a rule that touches the wrong field shows.
    static func full(_ back: Int, _ down: Int, pause: Int = 0, release: Int = 55) -> Profile {
        Profile(back, down, 41, pause, release, 280, 1, 30, 2, 200)
    }

    static func config(_ p: Profile, mode: Mode = .full, sortIndex: Int = 0) -> Configuration {
        Configuration(name: mode == .full ? "Full swing" : "Putt", mode: mode, profile: p,
                      global: GlobalSettings(throughMode: 0), sortIndex: sortIndex)
    }

    @Test func theOldDefaultMovesToTheNewOne() {
        var want = Self.full(842, 253, release: 100)
        #expect(FullModelMigration.migrate(Self.full(800, 267)) == want)          // swing, reach, follow, aim kept
        want = .fullDefault
        var old = Profile.fullDefault
        old.backswingMs = 800; old.downswingMs = 267; old.release = 55
        #expect(FullModelMigration.migrate(old) == want)
    }

    /// Each rule on its own, as the firmware has them: the tempo rule needs exactly 800 / 267 with no
    /// pause; the release rule needs exactly 55 and ignores the tempo.
    @Test func eachRuleStandsAlone() {
        #expect(FullModelMigration.migrate(Self.full(800, 267, pause: 100)) == Self.full(800, 267, pause: 100, release: 100))
        #expect(FullModelMigration.migrate(Self.full(900, 300)) == Self.full(900, 300, release: 100))
        #expect(FullModelMigration.migrate(Self.full(800, 267, release: 70)) == Self.full(842, 253, release: 70))
        #expect(FullModelMigration.migrate(Self.full(800, 268, release: 0)) == Self.full(800, 268, release: 0))
        #expect(FullModelMigration.migrate(Self.full(801, 267, release: 54)) == Self.full(801, 267, release: 54))
    }

    /// Running it twice moves nothing more, and the new default is left where it is.
    @Test func itIsIdempotent() {
        for p in [Self.full(800, 267), Self.full(800, 267, pause: 100), Self.full(900, 300), .fullDefault] {
            #expect(FullModelMigration.migrate(FullModelMigration.migrate(p)) == FullModelMigration.migrate(p))
        }
        #expect(FullModelMigration.migrate(.fullDefault) == .fullDefault)
    }

    /// Only full-swing configurations move: a putt holding the same numbers, the order, the names and
    /// the global settings are kept.
    @Test func onlyFullSwingConfigurationsMove() {
        let putt = Self.config(Self.full(800, 267), mode: .putt, sortIndex: 0)
        let swing = Self.config(Self.full(800, 267), sortIndex: 1)
        let out = FullModelMigration.migrate(configs: [putt, swing])
        #expect(out[0] == putt)
        var want = swing; want.profile = Self.full(842, 253, release: 100)
        #expect(out[1] == want)
        #expect(FullModelMigration.migrate(configs: []) == [])
    }
}

/// The launch gate in `TempoController`, and the seeded Full swing configuration.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct FullModelMigrationLaunchTests {

    /// A throwaway suite with no full-swing model recorded (version 2) and the putt model current, so
    /// only the full-swing migration runs.
    private static func freshDefaults() -> (UserDefaults, String) {
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        defaults.set(PuttDistance.modelVersion, forKey: TempoController.Keys.puttModelVersion)
        return (defaults, suite)
    }

    private static func launch(_ defaults: UserDefaults, _ store: ConfigurationStore,
                               _ fake: FakeTransport = FakeTransport(scenario: .normal),
                               scheduler: ManualScheduler = ManualScheduler()) -> TempoController {
        TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                        store: store, testMode: true, now: { scheduler.date })
    }

    /// The full-swing model recorded in `defaults`, nil when none is.
    private static func version(_ defaults: UserDefaults) -> Int? {
        defaults.object(forKey: TempoController.Keys.fullModelVersion) as? Int
    }

    @Test func anOldLibraryMovesOnceAndSavesOnce() throws {
        let (defaults, suite) = Self.freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let putt = FullModelMigrationTests.config(.puttDefault, mode: .putt, sortIndex: 0)
        let untouched = FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267), sortIndex: 1)
        let paused = FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267, pause: 100, release: 40), sortIndex: 2)
        let store = FakeConfigurationStore([putt, untouched, paused])
        #expect(Self.version(defaults) == nil)

        let first = Self.launch(defaults, store)
        #expect(first.configurations.map(\.profile) == [.puttDefault, FullModelMigrationTests.full(842, 253, release: 100),
                                                         FullModelMigrationTests.full(800, 267, pause: 100, release: 40)])
        #expect(store.saveCount == 1 && store.saved == first.configurations)
        #expect(Self.version(defaults) == FullModelMigration.currentVersion)

        let second = Self.launch(defaults, store)                           // a relaunch changes nothing
        #expect(second.configurations == first.configurations)
        #expect(store.saveCount == 1)
    }

    /// A fresh install (no library) and a putt-only library write no file, and the version is recorded.
    @Test func nothingToMoveSavesNothing() {
        for library in [[], [FullModelMigrationTests.config(.puttDefault, mode: .putt)]] {
            let (defaults, suite) = Self.freshDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = FakeConfigurationStore(library)
            let c = Self.launch(defaults, store)
            #expect(c.configurations == library && store.saveCount == 0, "\(library.count) configurations")
            #expect(Self.version(defaults) == FullModelMigration.currentVersion)
        }
    }

    /// 800 / 267 at release 55 chosen after the migration is the golfer's: it is not moved again.
    @Test func aLibraryAlreadyOnTheNewModelIsNotMigrated() {
        let (defaults, suite) = Self.freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(FullModelMigration.currentVersion, forKey: TempoController.Keys.fullModelVersion)
        let chosen = [FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267))]
        let store = FakeConfigurationStore(chosen)
        #expect(Self.launch(defaults, store).configurations == chosen)
        #expect(store.saveCount == 0)
    }

    /// The first connect seeds Putt and Full swing from the stick, the Full swing one from what a stick
    /// in full swing reads back. A stick older than kinematics 3, or one that does not report a
    /// version, still holds the old default and moves it at its next reflash, so the seeded Full swing
    /// configuration takes the rules; a current stick's values are its own. The stick is not written.
    @Test func aConfigurationSeededFromAnOlderStickTakesTheRules() async throws {
        let cases: [(FakeTransport.Scenario, migrated: Bool)] = [(.kin2NoSwing, true), (.missingFlip, true), (.normal, false)]
        for (scenario, migrated) in cases {
            let (defaults, suite) = Self.freshDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(FullModelMigration.currentVersion, forKey: TempoController.Keys.fullModelVersion)
            defaults.set(true, forKey: TempoController.Keys.hasSeeded)        // the first visit seeds nothing
            let fake = FakeTransport(scenario: scenario)
            let store = FakeConfigurationStore()
            let c = Self.launch(defaults, store, fake)
            c.beginScan()
            await TestSync.drain(c) { !c.state.discovered.isEmpty }
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }
            c.setMode(.full)                                                  // leave the stick in full swing
            await TestSync.drain(c) { c.state.settings.mode == .full }
            fake.setStored(.backswingMs, 800, for: .full)                    // on the old default
            fake.setStored(.downswingMs, 267, for: .full)
            fake.setStored(.release, 55, for: .full)
            c.disconnect()
            defaults.removeObject(forKey: TempoController.Keys.hasSeeded)    // now as a first connect
            let start = fake.receivedCommands.count
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }

            let stick = c.state.settings.profiles[Int(Mode.full.rawValue)]
            let read: [Int] = [stick.backswingMs, stick.downswingMs, stick.release]
            try #require(read == [800, 267, 55], "\(scenario): the stick's own values are read back")
            let seeded = try #require(c.configurations.first { $0.mode == .full }, "\(scenario)")
            let got: [Int] = [seeded.profile.backswingMs, seeded.profile.downswingMs, seeded.profile.release]
            #expect(got == (migrated ? [842, 253, 100] : [800, 267, 55]), "\(scenario)")
            #expect(store.saved == c.configurations, "\(scenario)")
            #expect(!fake.receivedCommands[start...].contains { if case .write = $0 { return true }; return false },
                    "\(scenario): seeding writes nothing to the stick")
        }
    }
}
