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
@Suite(.throwawayDefaults, .timeLimit(.minutes(1))) struct FullModelMigrationLaunchTests {

    /// A throwaway suite with no full-swing model recorded (version 2) and the putt model current, so
    /// only the full-swing migration runs.
    private static func freshDefaults() -> UserDefaults {
        let defaults = ThrowawayDefaults.make()
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        defaults.set(PuttDistance.modelVersion, forKey: TempoController.Keys.puttModelVersion)
        return defaults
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
        let defaults = Self.freshDefaults()
        let putt = FullModelMigrationTests.config(.puttDefault, mode: .putt, sortIndex: 0)
        let untouched = FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267), sortIndex: 1)
        let paused = FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267, pause: 100, release: 40), sortIndex: 2)
        let store = FakeConfigurationStore([putt, untouched, paused])
        #expect(Self.version(defaults) == nil)

        let first = Self.launch(defaults, store)
        #expect(first.configurations.filter { $0.mode != .wedge }.map(\.profile)
                == [.puttDefault, FullModelMigrationTests.full(842, 253, release: 100),
                    FullModelMigrationTests.full(800, 267, pause: 100, release: 40)])
        #expect(first.configurations.last?.mode == .wedge, "the Wedge shot joins in the same save")
        #expect(store.saveCount == 1 && store.saved == first.configurations)
        #expect(Self.version(defaults) == FullModelMigration.currentVersion)

        let second = Self.launch(defaults, store)                           // a relaunch changes nothing
        #expect(second.configurations == first.configurations)
        #expect(store.saveCount == 1)
    }

    /// A fresh install (no library) writes no file and gains no configuration: it seeds its own
    /// three when a stick first connects. The version is recorded.
    @Test func anEmptyLibraryGetsNothingAppendedAndNoSave() {
        let defaults = Self.freshDefaults()
        let store = FakeConfigurationStore([])
        let c = Self.launch(defaults, store)
        #expect(c.configurations.isEmpty && store.saveCount == 0)
        #expect(Self.version(defaults) == FullModelMigration.currentVersion)
    }

    /// A library from before the Wedge shot gains one "Wedge" configuration at the end, from the Wedge
    /// default with the first configuration's globals, once; a library that has one already, or that
    /// is already on version 4, gains nothing.
    @Test func aLibraryFromBeforeTheWedgeShotGainsOneOnce() throws {
        let defaults = Self.freshDefaults()
        var putt = FullModelMigrationTests.config(.puttDefault, mode: .putt, sortIndex: 4)
        putt.global.brightness = 120
        let store = FakeConfigurationStore([putt])
        let first = Self.launch(defaults, store)
        let wedge = try #require(first.configurations.last)
        #expect(first.configurations.count == 2 && first.configurations[0] == putt)
        #expect(wedge.name == "Wedge" && wedge.mode == .wedge && wedge.profile == .wedgeDefault)
        #expect(wedge.global == putt.global && wedge.sortIndex == 5)
        #expect(store.saveCount == 1)
        let again = Self.launch(defaults, store)                            // a relaunch adds nothing
        #expect(again.configurations == first.configurations && store.saveCount == 1)

        let held = FullModelMigration.migrate(configs: first.configurations, from: 2)   // already has one
        #expect(held.filter { $0.mode == .wedge }.count == 1)
        #expect(FullModelMigration.migrate(configs: [putt], from: 4) == [putt])
        #expect(FullModelMigration.migrate(configs: [], from: 2).isEmpty)
    }

    /// 800 / 267 at release 55 chosen after the migration is the golfer's: it is not moved again.
    @Test func aLibraryAlreadyOnTheNewModelIsNotMigrated() {
        let defaults = Self.freshDefaults()
        defaults.set(FullModelMigration.currentVersion, forKey: TempoController.Keys.fullModelVersion)
        let chosen = [FullModelMigrationTests.config(FullModelMigrationTests.full(800, 267))]
        let store = FakeConfigurationStore(chosen)
        #expect(Self.launch(defaults, store).configurations == chosen)
        #expect(store.saveCount == 0)
    }

    /// A first connect (fresh install) to a `scenario` stick left in full swing on `back` / `down` /
    /// `release`: a first visit that seeds nothing puts the stick in full swing, then the library is
    /// made as a fresh install's. Returns the controller, the stick and where the first connect's
    /// commands start.
    private static func firstConnectInFullSwing(_ scenario: FakeTransport.Scenario, _ defaults: UserDefaults,
                                                _ store: FakeConfigurationStore, back: Int = 800, down: Int = 267,
                                                release: Int = 55, revisionAfterSync: Bool = false)
        async -> (TempoController, FakeTransport, Int) {
        defaults.set(FullModelMigration.currentVersion, forKey: TempoController.Keys.fullModelVersion)
        defaults.set(true, forKey: TempoController.Keys.hasSeeded)            // the first visit seeds nothing
        let fake = FakeTransport(scenario: scenario, revisionAfterSync: revisionAfterSync)
        let c = Self.launch(defaults, store, fake)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        c.setMode(.full)                                                      // leave the stick in full swing
        await TestSync.drain(c) { c.state.settings.mode == .full }
        fake.setStored(.backswingMs, back, for: .full)
        fake.setStored(.downswingMs, down, for: .full)
        fake.setStored(.release, release, for: .full)
        c.disconnect()
        defaults.removeObject(forKey: TempoController.Keys.hasSeeded)        // now as a first connect
        let start = fake.receivedCommands.count
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        return (c, fake, start)
    }

    private static func writes(_ fake: FakeTransport, from start: Int) -> [String] {
        fake.receivedCommands[start...].compactMap { if case .write(let p, let v, _) = $0 { return "\(p):\(v)" }; return nil }
    }

    private static func fullValues(_ p: Profile) -> [Int] { [p.backswingMs, p.downswingMs, p.release] }

    /// The first connect seeds Putt and Full swing from the stick, the Full swing one from what a stick
    /// in full swing reads back. A stick older than kinematics 3, or one that does not report a
    /// version, still holds the old default and moves it at its next reflash, so the seeded Full swing
    /// configuration takes the rules and, being the active one, is applied to the stick at once: the
    /// stick, the preview, the picker and the configuration agree. A current stick's values are its
    /// own, and nothing is written.
    @Test func aConfigurationSeededFromAnOlderStickTakesTheRules() async throws {
        let cases: [(FakeTransport.Scenario, migrated: Bool)] = [(.kin2NoSwing, true), (.missingFlip, true), (.normal, false)]
        for (scenario, migrated) in cases {
            let defaults = Self.freshDefaults()
            let store = FakeConfigurationStore()
            let (c, fake, start) = await Self.firstConnectInFullSwing(scenario, defaults, store)
            if migrated { await TestSync.drainReadBack(c) }

            let seeded = try #require(c.configurations.first { $0.mode == .full }, "\(scenario)")
            #expect(c.activeConfigID == seeded.id, "\(scenario)")
            let want = migrated ? [842, 253, 100] : [800, 267, 55]
            #expect(Self.fullValues(seeded.profile) == want, "\(scenario)")
            #expect(Self.fullValues(c.state.settings.active) == want, "\(scenario): the stick and the preview")
            #expect(store.saved == c.configurations, "\(scenario)")
            let w = Self.writes(fake, from: start)
            if migrated {
                #expect(w.first == "mode:1", "\(scenario)")
                #expect(["backswingMs:842", "downswingMs:253", "release:100"].allSatisfy(w.contains), "\(scenario): \(w)")
                #expect(!w.contains { $0.hasPrefix("backswingMs:800") || $0 == "release:55" }, "\(scenario): \(w)")
                #expect(c.selectedProTempo == .eliteDriver, "\(scenario): the picker reads the stick's new values")
            } else {
                #expect(w.isEmpty, "\(scenario): \(w)")
            }
        }
    }

    /// The seed waits for the stick to say what it runs, whichever comes first, its version or the end
    /// of the sync: a current stick's own 800 / 267 / 55 is seeded as it is in both orders, and an older
    /// stick's (kinematics 2, or no Device Information at all) takes the rules in both. With the version
    /// late, nothing is seeded at the end of the sync.
    @Test func theSeedWaitsForTheSticksStrokeModelInEitherOrder() async throws {
        let sticks: [(FakeTransport.Scenario, migrated: Bool)] = [(.normal, false), (.kin2NoSwing, true), (.missingFlip, true)]
        for late in [false, true] {
            for (scenario, migrated) in sticks {
                let label = "\(scenario), version \(late ? "after" : "before") the sync"
                let defaults = Self.freshDefaults()
                let store = FakeConfigurationStore()
                let (c, _, _) = await Self.firstConnectInFullSwing(scenario, defaults, store, revisionAfterSync: late)
                if late {
                    #expect(c.state.stickKin == nil, "\(label)")
                    #expect(c.configurations.isEmpty && store.saveCount == 0, "\(label): nothing seeded yet")
                }
                await TestSync.drain(c) { !c.configurations.isEmpty }
                #expect(c.state.stickKin != nil, "\(label)")
                if migrated { await TestSync.drainReadBack(c) }
                let seeded = try #require(c.configurations.first { $0.mode == .full }, "\(label)")
                #expect(Self.fullValues(seeded.profile) == (migrated ? [842, 253, 100] : [800, 267, 55]), "\(label)")
                #expect(Self.fullValues(c.state.settings.active) == Self.fullValues(seeded.profile), "\(label)")
                #expect(defaults.bool(forKey: TempoController.Keys.hasSeeded), "\(label)")
            }
        }
    }

    /// A first connect that drops before the stick names its model seeds nothing, even when the answer
    /// then arrives; the next connect seeds once its own answer does.
    @Test func aDropBeforeTheVersionSeedsNothing() async throws {
        let defaults = Self.freshDefaults()
        let store = FakeConfigurationStore()
        let (c, _, _) = await Self.firstConnectInFullSwing(.normal, defaults, store, revisionAfterSync: true)
        c.disconnect()
        await TestSync.drain(c) { c.state.stickKin != nil }                  // the answer lands after the drop
        #expect(c.configurations.isEmpty && !defaults.bool(forKey: TempoController.Keys.hasSeeded))
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { !c.configurations.isEmpty }
        #expect(c.configurations.map(\.mode) == [.putt, .wedge, .full])
    }

    /// A configuration added while the seed waits for the stick's version is kept: the answer seeds
    /// nothing over it.
    @Test func aConfigurationAddedWhileTheSeedWaitsIsKept() async throws {
        let defaults = Self.freshDefaults()
        let store = FakeConfigurationStore()
        let (c, _, _) = await Self.firstConnectInFullSwing(.normal, defaults, store, revisionAfterSync: true)
        #expect(c.state.stickKin == nil && c.configurations.isEmpty)
        let added = c.addConfiguration(mode: .putt)
        await TestSync.drain(c) { c.state.stickKin != nil }
        #expect(c.configurations.map(\.id) == [added])
        #expect(store.saved.map(\.id) == [added])
    }

    /// A stick left in the Wedge shot, seen through the phone's old copy of its characteristic list,
    /// reads as the full swing with the Wedge's values. Nothing is seeded from it, in either order of
    /// version and sync, and the app keeps its own full swing. The next connect that sees the whole
    /// list seeds once: Putt, Wedge (the stick's) and Full swing (the app's), in that order.
    @Test func aStaleListSeedsNothingAndTheWholeListSeedsOnce() async throws {
        for late in [false, true] {
            let label: Comment = "version \(late ? "after" : "before") the sync"
            let defaults = Self.freshDefaults()
            let store = FakeConfigurationStore()
            let fake = FakeTransport(scenario: .staleGattCache, revisionAfterSync: late)
            fake.setStoredMode(.wedge)
            for (p, v) in [(Param.backswingMs, 700), (.downswingMs, 280), (.swingDeg, 181), (.release, 0)] {
                fake.setStored(p, v, for: .wedge)
            }
            let c = Self.launch(defaults, store, fake)
            let ownFull = c.state.settings.profiles[Int(Mode.full.rawValue)]
            c.beginScan()
            await TestSync.drain(c) { !c.state.discovered.isEmpty }
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected && c.state.stickKin != nil }
            #expect(c.state.settings.mode == .full, label)
            #expect(c.configurations.isEmpty && store.saveCount == 0, label)
            #expect(!defaults.bool(forKey: TempoController.Keys.hasSeeded), label)
            #expect(c.state.settings.profiles[Int(Mode.full.rawValue)] == ownFull, label)

            c.disconnect()
            fake.refreshCharacteristicList()
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { !c.configurations.isEmpty }
            #expect(c.configurations.map(\.name) == ["Putt", "Wedge", "Full swing"], label)
            #expect(c.configurations.map(\.mode) == [.putt, .wedge, .full], label)
            let wedge = try #require(c.configurations.first { $0.mode == .wedge })
            let p = wedge.profile
            #expect([p.backswingMs, p.downswingMs, p.swingDeg, p.release] == [700, 280, 181, 0], label)
            #expect(c.configurations.first { $0.mode == .full }?.profile == ownFull, label)
            #expect(c.activeConfigID == wedge.id && store.saveCount == 1, label)
        }
    }

    /// Through a stale list, a stick left in the Wedge shot serves the Wedge's profile while the app
    /// shows its own full swing: a per-mode edit is held (nothing sent, the value does not move) until
    /// the app writes the mode on this link, and global settings still go. The later seed carries the
    /// stick's own Wedge. Once the app has written the mode, the stick serves that mode's profile and
    /// edits go to it.
    @Test func aStaleListHoldsPerModeEditsUntilTheAppWritesTheMode() async throws {
        let defaults = Self.freshDefaults()
        let store = FakeConfigurationStore()
        let fake = FakeTransport(scenario: .staleGattCache)
        fake.setStoredMode(.wedge)
        for (p, v) in [(Param.backswingMs, 700), (.downswingMs, 280), (.swingDeg, 181), (.release, 0)] {
            fake.setStored(p, v, for: .wedge)
        }
        let c = Self.launch(defaults, store, fake)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected && c.state.stickKin != nil }
        let shown = c.state.settings.active.release
        let start = fake.receivedCommands.count
        c.commit(.release, shown - 5)
        c.drag(.backswingMs, 900)
        c.commit(.brightness, 100)
        #expect(Self.writes(fake, from: start) == ["brightness:100"] as [String], "only the global goes")
        #expect(c.state.settings.active.release == shown && c.state.settings.active.backswingMs != 900)
        #expect(fake.stored(.release, for: .wedge) == 0)

        c.disconnect()
        fake.refreshCharacteristicList()
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { !c.configurations.isEmpty }
        let wedge = try #require(c.configurations.first { $0.mode == .wedge })
        #expect([wedge.profile.backswingMs, wedge.profile.release] == [700, 0] as [Int], "the stick's own Wedge")

        let next = FakeTransport(scenario: .staleGattCache)
        next.setStoredMode(.wedge)
        let d = Self.launch(Self.freshDefaults(), FakeConfigurationStore(), next)
        d.beginScan()
        await TestSync.drain(d) { !d.state.discovered.isEmpty }
        d.connect(FakeTransport.deviceID)
        await TestSync.drain(d) { d.state.connection == .connected && d.state.stickKin != nil }
        d.setMode(.full)                                                      // 000a = 1: the stick is in full swing
        await TestSync.drain(d) { d.state.pending.isEmpty }
        let mark = next.receivedCommands.count
        d.commit(.release, 40)
        #expect(Self.writes(next, from: mark) == ["release:40"] as [String])
        #expect(next.stored(.release, for: .full) == 40 && next.stored(.release, for: .wedge) == 0)
    }

    /// The sequence that once undid the seed: an old stick in full swing on the old default, a first
    /// connect, then an unrelated edit. The active configuration keeps the new values through the edit
    /// and the save, and the same library connected to the reflashed (current) stick writes the new
    /// values, never the old default.
    @Test func aSeededConfigurationSurvivesAnEditAndReachesTheReflashedStick() async throws {
        let defaults = Self.freshDefaults()
        let store = FakeConfigurationStore()
        let (c, _, _) = await Self.firstConnectInFullSwing(.kin2NoSwing, defaults, store)
        await TestSync.drainReadBack(c)
        c.commit(.brightness, 100)
        c.flushPendingConfigSave()
        let edited = try #require(c.configurations.first { $0.mode == .full })
        #expect(Self.fullValues(edited.profile) == [842, 253, 100])
        #expect(edited.global.brightness == 100)
        #expect(store.saved.first { $0.mode == .full }.map { Self.fullValues($0.profile) } == [842, 253, 100])

        let reflashed = FakeTransport(scenario: .normal)
        let next = Self.launch(defaults, store, reflashed)
        next.beginScan()
        await TestSync.drain(next) { !next.state.discovered.isEmpty }
        next.connect(FakeTransport.deviceID)
        await TestSync.drain(next) { next.state.connection == .connected }
        let w = Self.writes(reflashed, from: 0)
        #expect(w.first == "shot:1", "a stick with 001a never hears 000a")
        #expect(["backswingMs:842", "downswingMs:253", "release:100"].allSatisfy(w.contains), "\(w)")
        #expect(!w.contains { $0 == "backswingMs:800" || $0 == "downswingMs:267" || $0 == "release:55" }, "\(w)")
    }
}
