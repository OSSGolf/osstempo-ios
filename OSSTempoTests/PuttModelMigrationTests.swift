//
//  PuttModelMigrationTests.swift
//  OSSTempoTests
//
//  The one-time move of stored configurations to putt model 2 (`PuttModelMigration`, rules 1-3),
//  the reach rebase it is built on (`PuttReachRebase`), and the launch gate in `TempoController`:
//  runs once, saves only a change, never writes a file for an empty first launch, and leaves what
//  the golfer chooses afterwards alone.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct PuttModelMigrationTests {

    // MARK: Fixtures

    static let presets = PuttDistance.standardPresets()                     // 5 / 10 / 15 / 20 / 30 ft
    static func preset(_ feet: Double) -> PuttPreset { presets.first { $0.feet == feet }! }

    static func putt(_ back: Int, _ down: Int, reach: Int, release: Int = 0, through: Int = 0,
                     name: String = "Putt", sortIndex: Int = 0) -> Configuration {
        Configuration(name: name, mode: .putt, profile: Profile(back, down, reach, 0, release, 350),
                      global: GlobalSettings(throughMode: through), sortIndex: sortIndex)
    }

    static func full(through: Int, back: Int = 800, down: Int = 267, reach: Int = 60) -> Configuration {
        var p = Profile.fullDefault
        p.backswingMs = back; p.downswingMs = down; p.reachLeds = reach
        return Configuration(name: "Full swing", mode: .full, profile: p,
                             global: GlobalSettings(throughMode: through), sortIndex: 1)
    }

    private func migrate(_ configs: [Configuration], active feet: Double?,
                         presets: [PuttPreset] = presets) -> [Configuration] {
        PuttModelMigration.migrate(configs: configs, presets: presets,
                                   activePresetID: feet.flatMap { f in presets.first { $0.feet == f }?.id })
    }

    // MARK: Rule 1: the old default tempo

    @Test func theOldDefaultFollowingTenFeetBecomesTheNewDefaultAtItsNewLength() {
        let old = Self.putt(650, 325, reach: 33)                             // model 1's 10 ft at 325 ms
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 10, downswingMs: 325) == 33)
        let new = migrate([old], active: 10)[0]
        #expect(new.profile.backswingMs == 670 && new.profile.downswingMs == 317)
        #expect(new.profile.reachLeds == 31)
        #expect(new.global.throughMode == StrokeKinematics.throughTour)
        // Nothing else about it moves.
        #expect(new.id == old.id && new.name == old.name && new.sortIndex == old.sortIndex)
        var expected = old
        expected.profile.backswingMs = 670; expected.profile.downswingMs = 317; expected.profile.reachLeds = 31
        expected.global.throughMode = 2
        #expect(new == expected)
    }

    @Test func theOldDefaultOnFiveFeetStaysOnTwentyThree() {
        let new = migrate([Self.putt(650, 325, reach: 23)], active: 5)[0]
        #expect(new.profile == Profile(670, 317, 23, 0, 0, 350))
    }

    @Test func anotherTempoKeepsItsTempoAndFollowsAtIt() {
        // Woods' 660 / 300 on model 1's 10 ft (31): model 2's 10 ft at 300 ms is 30.
        let woods = migrate([Self.putt(660, 300, reach: 31)], active: 10)[0]
        #expect(woods.profile.backswingMs == 660 && woods.profile.downswingMs == 300)
        #expect(woods.profile.reachLeds == 30)
        // The old default numbers with a release are not the old default: the tempo stays.
        let released = migrate([Self.putt(650, 325, reach: 33, release: 20)], active: 10)[0]
        #expect(released.profile.backswingMs == 650 && released.profile.downswingMs == 325)
        #expect(released.profile.reachLeds
                == PuttDistance.suggest(feet: 10, downswingMs: 325, release: 20, green: .default).reach)
    }

    // MARK: Rule 3: only a length that was following moves

    @Test func aNudgedLengthIsKept() {
        let new = migrate([Self.putt(650, 325, reach: 35)], active: 10)[0]
        #expect(new.profile.backswingMs == 670 && new.profile.downswingMs == 317)
        #expect(new.profile.reachLeds == 35)
    }

    /// Following is judged at the configuration's OWN tempo before rule 1 moves it: 32 is model 1's
    /// 10 ft at 317 ms but not at 325, so a 650 / 325 setup at 32 was the golfer's and stays 32.
    @Test func followingIsJudgedBeforeTheTempoMoves() {
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 10, downswingMs: 317) == 32)
        let new = migrate([Self.putt(650, 325, reach: 32)], active: 10)[0]
        #expect(new.profile.downswingMs == 317 && new.profile.reachLeds == 32)
    }

    @Test func aSavedLengthBlocksTheRebase() {
        var presets = Self.presets
        presets[1].savedReachLeds = 40                                       // 10 ft: the golfer's own
        let new = migrate([Self.putt(650, 325, reach: 33)], active: 10, presets: presets)[0]
        #expect(new.profile.backswingMs == 670 && new.profile.downswingMs == 317)
        #expect(new.profile.reachLeds == 33)
    }

    @Test func withNoActiveLengthNothingIsFollowing() {
        let new = migrate([Self.putt(650, 325, reach: 33)], active: nil)[0]
        #expect(new.profile.reachLeds == 33 && new.profile.downswingMs == 317)
    }

    @Test func everyFollowingPuttConfigurationMoves() {
        let configs = [Self.putt(650, 325, reach: 33, name: "A"),
                       Self.putt(700, 350, reach: PuttDistance.legacySuggestedReachLeds(feet: 10, downswingMs: 350),
                                 name: "B", sortIndex: 1),
                       Self.putt(700, 350, reach: 50, name: "C", sortIndex: 2)]
        let new = migrate(configs, active: 10)
        #expect(new.map(\.profile.reachLeds) == [31, PuttDistance.suggest(feet: 10, downswingMs: 350, release: 0,
                                                                          green: .default).reach, 50])
    }

    // MARK: Rule 2: the through-swing

    @Test func aFullSwingConfigurationTakesTheTourFinishAndKeepsItsStroke() {
        // A full swing on 650 / 325 at model 1's 10 ft length: neither rule 1 nor 3 is for it.
        let old = Self.full(through: 0, back: 650, down: 325, reach: 33)
        let new = migrate([old], active: 10)[0]
        #expect(new.global.throughMode == StrokeKinematics.throughTour)
        #expect(new.profile == old.profile)
        #expect(new.global.brightness == old.global.brightness && new.global.holdMs == old.global.holdMs)
        // The full swing plays the tour finish as the pendulum, so its stroke is the same.
        let before = Configuration.makeDefault(mode: .full, name: "x", sortIndex: 0).applied(to: TempoSettings())
        var pendulum = before, tour = before
        pendulum.global.throughMode = 0; tour.global.throughMode = 2
        #expect(StrokeKinematics.cycleMs(pendulum) == StrokeKinematics.cycleMs(tour))
    }

    @Test func constantSpeedAndTheTourFinishAreLeftAlone() {
        let new = migrate([Self.putt(700, 350, reach: 50, through: 1), Self.full(through: 1),
                           Self.putt(700, 350, reach: 50, through: 2)], active: 10)
        #expect(new.map(\.global.throughMode) == [1, 1, 2])
    }

    @Test func anUntouchedNewDefaultIsLeftAlone() {
        let configs = [Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0),
                       Configuration.makeDefault(mode: .full, name: "Full swing", sortIndex: 1)]
        #expect(migrate(configs, active: 5) == configs)
        #expect(migrate([], active: 5).isEmpty)
    }

    // MARK: The rebase helper

    @Test func rebaseMovesOnlyFollowingPuttConfigurations() {
        let ten = Self.preset(10)
        let fast = PuttSuggestionModel.v2(GreenConditions(stimp: 12, slopePct: 0, pastIn: 12, cal: 1))
        let following = Self.putt(670, 317, reach: 31, through: 2)
        let nudged = Self.putt(670, 317, reach: 33, through: 2, sortIndex: 1)
        let fullSwing = Self.full(through: 2, reach: 31)
        let out = PuttReachRebase.rebase([following, nudged, fullSwing], preset: ten, from: .v2(.default), to: fast)
        let fastTen = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0,
                                           green: GreenConditions(stimp: 12, slopePct: 0, pastIn: 12, cal: 1)).reach
        #expect(fastTen < 31)
        #expect(out.map(\.profile.reachLeds) == [fastTen, 33, 31])
        #expect(PuttReachRebase.followers([following, nudged, fullSwing], preset: ten, model: .v2(.default))
                == [following.id])
        var saved = ten; saved.savedReachLeds = 31
        #expect(PuttReachRebase.rebase([following], preset: saved, from: .v2(.default), to: fast) == [following])
        #expect(PuttReachRebase.rebase([following], preset: nil, from: .v2(.default), to: fast) == [following])
    }

    @Test func theModelsSuggestTheirOwnLengths() {
        #expect(PuttSuggestionModel.v1.reach(feet: 10, downswingMs: 325, release: 50) == 33)     // v1 has no release
        #expect(PuttSuggestionModel.v2(.default).reach(feet: 10, downswingMs: 317, release: 0) == 31)
    }
}

/// The launch gate in `TempoController`.
@MainActor
@Suite(.throwawayDefaults, .timeLimit(.minutes(1))) struct PuttModelMigrationLaunchTests {

    /// A throwaway suite on putt model 1 whose full-swing model is already current, so only the putt
    /// migration runs (the full-swing one has its own tests, and the combined case below sets both).
    private static func freshDefaults() -> UserDefaults {
        let defaults = ThrowawayDefaults.make()
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        defaults.set(FullModelMigration.currentVersion, forKey: TempoController.Keys.fullModelVersion)
        return defaults
    }

    /// The standard presets stored, with `feet` as the active length, as a model 1 install has them.
    private static func storePresets(_ defaults: UserDefaults, active feet: Double) {
        let presets = PuttModelMigrationTests.presets
        defaults.set(try! JSONEncoder().encode(presets), forKey: TempoController.Keys.puttPresets)
        defaults.set(presets.first { $0.feet == feet }!.id.uuidString, forKey: TempoController.Keys.activePuttPresetID)
    }

    private static func launch(_ defaults: UserDefaults, _ store: ConfigurationStore,
                               transport: FakeTransport = FakeTransport(scenario: .normal),
                               scheduler: ManualScheduler = ManualScheduler()) -> TempoController {
        TempoController(transport: transport, scheduler: scheduler, defaults: defaults,
                        store: store, testMode: true, now: { scheduler.date })
    }

    @Test func itRunsOnceAndSavesOnlyItsChange() {
        let defaults = Self.freshDefaults()
        Self.storePresets(defaults, active: 10)
        let putt = PuttModelMigrationTests.putt(650, 325, reach: 33)
        let full = PuttModelMigrationTests.full(through: 0)
        let store = FakeConfigurationStore([putt, full])
        #expect(defaults.object(forKey: TempoController.Keys.puttModelVersion) == nil)   // model 1

        let first = Self.launch(defaults, store)
        #expect(first.configurations.map(\.profile.backswingMs) == [670, 800])
        #expect(first.configurations[0].profile.reachLeds == 31)
        #expect(first.configurations.map(\.global.throughMode) == [2, 2])
        #expect(store.saveCount == 1 && store.saved == first.configurations)
        #expect(defaults.integer(forKey: TempoController.Keys.puttModelVersion) == 2)

        let second = Self.launch(defaults, store)                           // a relaunch changes nothing
        #expect(second.configurations == first.configurations)
        #expect(store.saveCount == 1)
    }

    /// Both migrations pending at one launch: the putt rules and the full-swing rules each move their
    /// own configuration, in one save, and both versions are recorded. Read by mode, not by position or
    /// count, so a configuration added to the library at the same launch does not move it.
    @Test func bothMigrationsAtOneLaunchSaveOnce() throws {
        let defaults = Self.freshDefaults()
        defaults.removeObject(forKey: TempoController.Keys.fullModelVersion)            // full model 2 as well
        Self.storePresets(defaults, active: 10)
        var full = PuttModelMigrationTests.full(through: 0)                               // 800 / 267
        full.profile.release = 55
        let store = FakeConfigurationStore([PuttModelMigrationTests.putt(650, 325, reach: 33), full])

        let c = Self.launch(defaults, store)
        let putt = try #require(c.configurations.first { $0.mode == .putt })
        let swing = try #require(c.configurations.first { $0.mode == .full })
        let puttMoved: [Int] = [putt.profile.backswingMs, putt.profile.downswingMs, putt.profile.reachLeds]
        let fullMoved: [Int] = [swing.profile.backswingMs, swing.profile.downswingMs, swing.profile.release]
        #expect(puttMoved == [670, 317, 31])
        #expect(fullMoved == [842, 253, 100])
        #expect(putt.global.throughMode == 2 && swing.global.throughMode == 2)
        #expect(store.saveCount == 1 && store.saved == c.configurations)
        #expect(defaults.integer(forKey: TempoController.Keys.puttModelVersion) == PuttDistance.modelVersion)
        #expect(defaults.integer(forKey: TempoController.Keys.fullModelVersion) == FullModelMigration.currentVersion)
        _ = Self.launch(defaults, store)                                                 // a relaunch changes nothing
        #expect(store.saveCount == 1)
    }

    /// The first connect seeds the Putt configuration from the stick. A stick older than kinematics 2
    /// (the first firmware with …0016 names no kin word) has not run the firmware's own version 2 rules
    /// and will at its next reflash, so the seed takes them now (650 / 325 at release 0 becomes
    /// 670 / 317, the pendulum the tour finish) and, being the active configuration, is applied to the
    /// stick, so the reflashed stick is never put back on the old values. That firmware has no tour
    /// finish and would store a 2 as constant speed, so it is sent the pendulum it plays now. A
    /// kinematics 2 stick's 650 / 325 and pendulum are its golfer's: seeded as they are, nothing written.
    @Test func aPuttSeededFromAStickBeforeKinematicsTwoTakesItsRules() async throws {
        // (stick, its putt tempo, what the seed holds: back, down, through; the through the stick then
        // plays). The third case moves only the through-swing, a global setting, which alone still has
        // to reach the stick.
        let cases: [(FakeTransport.Scenario, back: Int, down: Int, want: [Int], plays: Int)] = [
            (.kin1Through, 650, 325, [670, 317, 2], 0), (.kin2NoSwing, 650, 325, [650, 325, 0], 0),
            (.kin1Through, 700, 350, [700, 350, 2], 0),
        ]
        for (scenario, back, down, want, plays) in cases {
            let migrated = want != [back, down, 0]
            let defaults = Self.freshDefaults()
            defaults.set(true, forKey: TempoController.Keys.hasSeeded)            // the first visit seeds nothing
            let fake = FakeTransport(scenario: scenario)
            fake.setStored(.backswingMs, back, for: .putt)
            fake.setStored(.downswingMs, down, for: .putt)
            let store = FakeConfigurationStore()
            let c = Self.launch(defaults, store, transport: fake)
            c.beginScan()
            await TestSync.drain(c) { !c.state.discovered.isEmpty }
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }
            c.commit(.through, StrokeKinematics.throughPendulum)                  // the stick on the pendulum
            c.disconnect()
            defaults.removeObject(forKey: TempoController.Keys.hasSeeded)        // now as a first connect
            let start = fake.receivedCommands.count
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }
            if migrated { await TestSync.drainReadBack(c) }

            let putt = try #require(c.configurations.first { $0.mode == .putt }, "\(scenario)")
            #expect(c.activeConfigID == putt.id, "\(scenario)")
            let seeded: [Int] = [putt.profile.backswingMs, putt.profile.downswingMs, putt.global.throughMode]
            let played: [Int] = [c.state.settings.active.backswingMs, c.state.settings.active.downswingMs,
                                 c.state.playedSettings.global.throughMode]
            #expect(seeded == want, "\(scenario)")
            #expect(played == [want[0], want[1], plays], "\(scenario): the stick and the preview")
            #expect(c.configurations.first { $0.mode == .full }?.global.throughMode == want[2], "\(scenario)")
            let writes = fake.receivedCommands[start...].compactMap { cmd -> String? in
                if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }
                return nil
            }
            if migrated {
                #expect(writes.first == "mode:0", "\(scenario)")
                #expect(["backswingMs:\(want[0])", "downswingMs:\(want[1])", "through:0"].allSatisfy(writes.contains),
                        "\(writes)")
                #expect(!writes.contains("through:2"), "\(writes)")
            } else {
                #expect(writes.isEmpty, "\(scenario): \(writes)")
            }
        }
    }

    /// A stick before kinematics 2 is sent the pendulum for the tour finish and reads it back. That 0
    /// agrees with the 2 held: the preview shows the pendulum the stick plays, an unrelated edit saves
    /// the configuration still on 2, and the same library sends 2 to the reflashed stick. A Pendulum
    /// the golfer picks is theirs, and is saved as 0.
    @Test func aTourFinishHeldForAStickBeforeKinematicsTwoSurvivesItsReadBack() async throws {
        let defaults = Self.freshDefaults()
        defaults.set(2, forKey: TempoController.Keys.puttModelVersion)
        let putt = Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0)
        #expect(putt.global.throughMode == StrokeKinematics.throughTour)
        defaults.set(putt.id.uuidString, forKey: TempoController.Keys.activeConfigID)
        let store = FakeConfigurationStore([putt])
        let connected = { (fake: FakeTransport) async -> TempoController in
            let c = Self.launch(defaults, store, transport: fake)
            c.beginScan()
            await TestSync.drain(c) { !c.state.discovered.isEmpty }
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }
            await TestSync.drainReadBack(c)
            return c
        }
        let old = FakeTransport(scenario: .kin1Through)
        let c = await connected(old)
        #expect(old.receivedCommands.contains { if case .write(.through, 0, _) = $0 { return true }; return false })
        #expect(c.state.settings.global.throughMode == StrokeKinematics.throughTour)
        #expect(c.state.playedSettings.global.throughMode == StrokeKinematics.throughPendulum, "what the stick plays")
        c.commit(.brightness, 100)
        c.flushPendingConfigSave()
        #expect(store.saved.first?.global.throughMode == StrokeKinematics.throughTour)

        let reflashed = FakeTransport(scenario: .normal)
        _ = await connected(reflashed)
        let through = reflashed.receivedCommands.compactMap { cmd -> Int? in
            if case .write(.through, let v, _) = cmd { return v }; return nil
        }
        #expect(through == [StrokeKinematics.throughTour])

        let picked = await connected(FakeTransport(scenario: .kin1Through))
        picked.commit(.through, ThroughStyle.value(picking: .pendulum, for: picked.state))
        picked.flushPendingConfigSave()
        #expect(store.saved.first?.global.throughMode == StrokeKinematics.throughPendulum)
    }

    /// The through-swing a stick is sent depends on its stroke model, so a write of it waits for the
    /// stick's version. The connect's activation of a configuration on the tour finish, in either order
    /// of version and sync: a stick before kinematics 2 is sent the pendulum and never the 2, the others
    /// the 2, each exactly once, and every other write is the same in both orders.
    @Test func theThroughSwingWaitsForTheSticksStrokeModel() async throws {
        let sticks: [(FakeTransport.Scenario, sent: Int)] = [
            (.kin1Through, StrokeKinematics.throughPendulum), (.kin2NoSwing, StrokeKinematics.throughTour),
            (.normal, StrokeKinematics.throughTour),
        ]
        for (scenario, sent) in sticks {
            var traces: [[String]] = []
            for late in [false, true] {
                let label: Comment = "\(scenario), version \(late ? "after" : "before") the sync"
                let defaults = Self.freshDefaults()
                defaults.set(2, forKey: TempoController.Keys.puttModelVersion)
                let putt = Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0)
                defaults.set(putt.id.uuidString, forKey: TempoController.Keys.activeConfigID)
                let fake = FakeTransport(scenario: scenario, revisionAfterSync: late)
                let c = Self.launch(defaults, FakeConfigurationStore([putt]), transport: fake)
                c.beginScan()
                await TestSync.drain(c) { !c.state.discovered.isEmpty }
                c.connect(FakeTransport.deviceID)
                await TestSync.drain(c) { c.state.connection == .connected }
                await TestSync.drain(c) { c.state.stickKin != nil && c.state.pending.isEmpty }
                let writes = fake.receivedCommands.compactMap { cmd -> String? in
                    if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }; return nil
                }
                #expect(writes.filter { $0.hasPrefix("through:") } == ["through:\(sent)"], label)
                #expect(c.state.settings.global.throughMode == StrokeKinematics.throughTour, label)
                traces.append(writes.filter { !$0.hasPrefix("through:") }.sorted())
            }
            #expect(traces[0] == traces[1], "\(scenario)")
        }
    }

    /// A through-swing write waiting for the stick's version is dropped with the link: nothing is sent
    /// on the next one but what that connect sends itself.
    @Test func aWaitingThroughSwingWriteIsDroppedWithTheLink() async throws {
        let defaults = Self.freshDefaults()
        defaults.set(true, forKey: TempoController.Keys.hasSeeded)
        let fake = FakeTransport(scenario: .kin1Through, revisionAfterSync: true)
        let c = Self.launch(defaults, FakeConfigurationStore(), transport: fake)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        #expect(c.state.stickKin == nil)
        c.commit(.through, StrokeKinematics.throughTour)
        let isThrough = { (cmd: BLECommand) -> Bool in if case .write(.through, _, _) = cmd { return true }; return false }
        #expect(!fake.receivedCommands.contains(where: isThrough), "it waits")
        c.disconnect()
        await TestSync.drain(c) { c.state.connection == .idle }
        let mark = fake.receivedCommands.count
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        await TestSync.drain(c) { c.state.stickKin != nil }
        await TestSync.quiesce()
        #expect(!fake.receivedCommands[mark...].contains(where: isThrough))
    }

    @Test func nothingToMoveSavesNothing() {
        let defaults = Self.freshDefaults()
        let configs = [Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0)]
        let store = FakeConfigurationStore(configs)
        let c = Self.launch(defaults, store)
        #expect(c.configurations == configs && store.saveCount == 0)
        #expect(defaults.integer(forKey: TempoController.Keys.puttModelVersion) == 2)
    }

    @Test func anInstallAlreadyOnModelTwoIsNotMigrated() {
        let defaults = Self.freshDefaults()
        defaults.set(2, forKey: TempoController.Keys.puttModelVersion)
        let chosen = [PuttModelMigrationTests.putt(650, 325, reach: 33)]       // chosen on model 2
        let store = FakeConfigurationStore(chosen)
        #expect(Self.launch(defaults, store).configurations == chosen)
        #expect(store.saveCount == 0)
    }

    /// Pendulum (and 650 / 325) chosen after the migration are the golfer's: a relaunch keeps them.
    @Test func aPendulumChosenAfterTheMigrationSurvivesARelaunch() async {
        let defaults = Self.freshDefaults()
        Self.storePresets(defaults, active: 10)
        let store = FakeConfigurationStore([PuttModelMigrationTests.putt(650, 325, reach: 33)])
        let scheduler = ManualScheduler()
        let first = Self.launch(defaults, store, scheduler: scheduler)
        let id = first.configurations[0].id
        first.activate(id, haptic: false)
        first.commit(.through, StrokeKinematics.throughPendulum)
        first.commit(.backswingMs, 650); first.commit(.downswingMs, 325)    // and back to the old numbers
        #expect(first.state.settings.active.backswingMs == 650 && first.state.settings.active.downswingMs == 325)
        await TestSync.fire(scheduler, .configSave)
        await TestSync.until("the debounced save") { store.saved.first?.global.throughMode == 0 }
        #expect(store.saved[0].profile.backswingMs == 650 && store.saved[0].profile.downswingMs == 325)
        let saves = store.saveCount

        let second = Self.launch(defaults, store)
        #expect(second.configurations[0].global.throughMode == StrokeKinematics.throughPendulum)
        #expect(second.configurations[0].profile.backswingMs == 650 && second.configurations[0].profile.downswingMs == 325)
        #expect(store.saveCount == saves)
        first.stop(); second.stop()
    }

    // MARK: An upgrade that never stored its lengths

    /// What the model 1 app left behind for a golfer who only tapped the standard chips: no stored
    /// list (it was rebuilt with fresh ids at every launch) and an active id that matches nothing.
    private static func storeLostActiveLength(_ defaults: UserDefaults, activeConfig: UUID) {
        defaults.set(UUID().uuidString, forKey: TempoController.Keys.activePuttPresetID)
        defaults.set(activeConfig.uuidString, forKey: TempoController.Keys.activeConfigID)
        defaults.set(true, forKey: TempoController.Keys.hasSeeded)
    }

    /// The active length is read off the active putt configuration (model 1's 10 ft at 325 ms is 33),
    /// so the migration moves that follower to model 2's 10 ft at its new tempo, and the list is
    /// stored so the length survives the next launch too.
    @Test func anUpgradeWithNoStoredLengthsFindsTheFollowedLengthAndMigratesIt() {
        let defaults = Self.freshDefaults()
        let putt = PuttModelMigrationTests.putt(650, 325, reach: 33)
        let full = PuttModelMigrationTests.full(through: 0)
        Self.storeLostActiveLength(defaults, activeConfig: putt.id)
        let store = FakeConfigurationStore([putt, full])

        let c = Self.launch(defaults, store)
        #expect(c.activePuttPreset?.feet == 10)
        let migrated = c.configurations[0].profile
        #expect(migrated.backswingMs == 670 && migrated.downswingMs == 317)
        #expect(migrated.reachLeds == PuttSuggestionModel.v2(.default).reach(feet: 10, downswingMs: 317, release: 0))
        #expect(migrated.reachLeds == 31)
        #expect(store.saved == c.configurations)
        #expect(defaults.data(forKey: TempoController.Keys.puttPresets) != nil)
        #expect(defaults.string(forKey: TempoController.Keys.activePuttPresetID) == c.activePuttPresetID?.uuidString)

        let again = Self.launch(defaults, store)                            // and it is still 10 ft
        #expect(again.activePuttPreset?.id == c.activePuttPresetID)
        #expect(again.activePuttPreset?.feet == 10)
        c.stop(); again.stop()
    }

    /// A full-swing configuration active: the first putt configuration says which length was followed.
    @Test func withAFullSwingActiveTheFirstPuttConfigurationNamesTheLength() {
        let defaults = Self.freshDefaults()
        let full = PuttModelMigrationTests.full(through: 0)
        let putt = PuttModelMigrationTests.putt(650, 325, reach: 41, sortIndex: 1)   // model 1's 15 ft
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 15, downswingMs: 325) == 41)
        Self.storeLostActiveLength(defaults, activeConfig: full.id)
        let c = Self.launch(defaults, FakeConfigurationStore([full, putt]))
        #expect(c.activePuttPreset?.feet == 15)
        #expect(c.configurations[1].profile.reachLeds
                == PuttSuggestionModel.v2(.default).reach(feet: 15, downswingMs: 317, release: 0))
        c.stop()
    }

    /// A length that is no standard length's model 1 suggestion was the golfer's own: it stays, on 5 ft.
    @Test func anUpgradeWhoseLengthMatchesNoStandardLengthIsLeftAlone() {
        let defaults = Self.freshDefaults()
        #expect(!PuttDistance.standardFeet.contains { PuttDistance.legacySuggestedReachLeds(feet: $0, downswingMs: 325) == 36 })
        let putt = PuttModelMigrationTests.putt(650, 325, reach: 36)
        Self.storeLostActiveLength(defaults, activeConfig: putt.id)
        let c = Self.launch(defaults, FakeConfigurationStore([putt]))
        #expect(c.activePuttPreset?.feet == 5)
        #expect(c.configurations[0].profile.reachLeds == 36)
        #expect(c.configurations[0].profile.backswingMs == 670)               // rule 1 still applies
        c.stop()
    }

    // MARK: On disk

    private static func scratchDir() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cfg-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func anEmptyFirstLaunchWritesNoFile() {
        let defaults = Self.freshDefaults()
        let dir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("configurations.json")
        let c = Self.launch(defaults, JSONConfigurationStore(url: url))
        #expect(c.configurations.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(defaults.integer(forKey: TempoController.Keys.puttModelVersion) == 2)
    }

    /// A configuration saved before the through-swing style existed played constant speed: it decodes
    /// as 1, the migration leaves it there, and the file is not rewritten.
    @Test func aConfigurationWithNoThroughStyleDecodesAsConstantSpeedAndIsNotRewritten() throws {
        let defaults = Self.freshDefaults()
        Self.storePresets(defaults, active: 10)
        let dir = Self.scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("configurations.json")
        let json = #"""
        {"version":1,"configs":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old putt","mode":0,"sortIndex":0,
        "profile":{"backswingMs":700,"downswingMs":350,"reachLeds":50,"topHoldMs":0,"release":0,"followMs":350},
        "global":{"brightness":40,"getReadyMs":1000,"holdMs":600,"restMs":3000,"railsLit":1}}]}
        """#
        let bytes = Data(json.utf8)
        try bytes.write(to: url)
        let c = Self.launch(defaults, JSONConfigurationStore(url: url))
        #expect(c.configurations.count == 1)
        #expect(c.configurations.first?.global.throughMode == StrokeKinematics.throughConstant)
        #expect(c.configurations.first?.profile.backswingMs == 700)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(defaults.integer(forKey: TempoController.Keys.puttModelVersion) == 2)
    }
}
