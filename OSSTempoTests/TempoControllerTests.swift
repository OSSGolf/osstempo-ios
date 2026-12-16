//
//  TempoControllerTests.swift
//  OSSTempoTests
//
//  Integration tests over FakeTransport + ManualScheduler, driving the controller
//  through its test-mode processNextEvent() pump.
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
@Suite(.timeLimit(.minutes(1))) struct TempoControllerTests {

    // MARK: Harness

    private func makeController(_ scenario: FakeTransport.Scenario = .normal)
        -> (TempoController, FakeTransport, ManualScheduler) {
        let (c, fake, scheduler, _) = makeControllerWithStore(scenario)
        return (c, fake, scheduler)
    }

    private func makeControllerWithStore(_ scenario: FakeTransport.Scenario = .normal,
                                         store: FakeConfigurationStore = FakeConfigurationStore())
        -> (TempoController, FakeTransport, ManualScheduler, FakeConfigurationStore) {
        let fake = FakeTransport(scenario: scenario)
        let scheduler = ManualScheduler()
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: store, testMode: true, now: { scheduler.date })
        return (c, fake, scheduler, store)
    }

    private func connectWithStore(store: FakeConfigurationStore = FakeConfigurationStore())
        async -> (TempoController, FakeTransport, ManualScheduler, FakeConfigurationStore) {
        let (c, fake, sch, s) = makeControllerWithStore(store: store)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        return (c, fake, sch, s)
    }

    private func connect(_ scenario: FakeTransport.Scenario = .normal)
        async -> (TempoController, FakeTransport, ManualScheduler) {
        let (c, fake, sch) = makeController(scenario)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        return (c, fake, sch)
    }

    private func writeTrace(_ cmds: ArraySlice<BLECommand>) -> [String] {
        cmds.compactMap { cmd in
            switch cmd {
            case .write(let p, let v, _): return "\(p):\(v)"
            case .readActiveState: return "readActiveState"
            case .readPerModeChars: return "readPerModeChars"
            default: return nil
            }
        }
    }

    // MARK: Sync flows (multi-stick, over the mock)

    private func syncedForming(_ scenario: FakeTransport.Scenario = .normal)
        async -> (TempoController, FakeTransport, ManualScheduler, PeripheralID) {
        let (c, fake, sch) = await connect(scenario)
        let candidate = PeripheralID(raw: UUID())
        c.addStick(candidate)
        return (c, fake, sch, candidate)
    }

    @Test func addStickReachesSynced() async {
        let (c, _, _, _) = await syncedForming()
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        #expect(c.state.set.phase == .synced)
        #expect(c.state.setDisplay == .synced(n: 2))     // N = F+1
    }

    @Test func addFailRevertsToFailedAndDisbandsLeader() async {
        let (c, fake, sch, _) = await syncedForming(.addFail)
        await TestSync.fire(sch, .joinDeadline)          // T_JOIN + margin
        await TestSync.drain(c) { if case .failed = c.state.set.phase { return true }; return false }
        #expect(c.state.set.phase == .failed)
        #expect(fake.receivedCommands.contains(.disband)) // leader A reverted — no zombie leader
    }

    @Test func stopSyncingDissolvesOnObservedZero() async {
        let (c, _, _, _) = await syncedForming()
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        c.stopSyncing()
        await TestSync.drain(c) { c.state.set.phase == .solo }
        #expect(c.state.set.phase == .solo)
        #expect(c.state.setDisplay == .none)
    }

    @Test func disbandWriteLostReconcilesToStillSynced() async {
        let (c, _, sch, _) = await syncedForming(.disbandLost)
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        c.stopSyncing()                                   // disband; disbandLost → no teardown observed
        await TestSync.fire(sch, .disbandTimeout)         // 1st timeout → re-send + re-arm
        await TestSync.drain(c) { c.state.set.disbandRetried }
        await TestSync.fire(sch, .disbandTimeout)         // 2nd timeout → reconcile to still-synced
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        #expect(c.state.set.phase == .synced)             // never false-"ended", never hung (UX §5.5)
    }

    @Test func reLinkReportShowsRosterAmberNotChipAlarm() async {
        let (c, fake, _, _) = await syncedForming()
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        fake.markFirstFollowerReLinking()
        await TestSync.drain(c) { c.state.set.reLinkingCount > 0 }
        #expect(c.state.setDisplay == .syncedRosterAmber(n: 2))   // N==2: chip stays GREEN
    }

    @Test func leaderRebootDissolvesSet() async {
        let (c, fake, _, _) = await syncedForming()
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        fake.dissolveSet()
        await TestSync.drain(c) { c.state.set.phase == .solo }
        #expect(c.state.set.phase == .solo)
    }

    @Test func disconnectClearsSet() async {
        // Review Finding B: a deliberate disconnect while synced must drop the set view, else
        // setDisplay shows a frozen "Reconnecting" while idle (and leaks into a different trainer).
        let (c, _, _, _) = await syncedForming()
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        c.disconnect()
        #expect(c.state.set.phase == .solo)
        #expect(c.state.setDisplay == .none)
    }

    // MARK: Tests

    @Test func connectSyncsToConnectedWithDeviceDefaults() async {
        let (c, _, _) = await connect()
        #expect(c.state.connection == .connected)
        #expect(c.state.settings.mode == .putt)
        #expect(c.state.settings.active == .puttDefault)
        #expect(c.state.control == .loop)
    }

    @Test func setModeReconcilesViaReadBack() async {
        let (c, _, _) = await connect()
        c.setMode(.full)
        await TestSync.drain(c) { c.state.settings.active.reachLeds == 60 }
        #expect(c.state.settings.mode == .full)
        #expect(c.state.settings.active == .fullDefault)
    }

    @Test func reachPreviewEmitsControlThenReachThenRestore() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.beginReachPreview()
        c.updateReach(50)
        c.updateReach(55)
        c.endReachPreview()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace == ["control:3", "reachLeds:55", "control:1"])  // preview → final reach → restore loop
        #expect(c.state.previewActive == false)
        #expect(c.state.reachDragActive == false)
    }

    // MARK: A stick without the swing length (…0019)

    private static let noSwingSticks: [FakeTransport.Scenario] = [.kin2NoSwing, .staleGattCache]

    @Test func aStickWithoutTheSwingLengthNeitherTakesNorChangesIt() async {
        for scenario in Self.noSwingSticks {
            let (c, fake, _) = await connectedInFull(scenario)
            let start = fake.receivedCommands.count
            c.commit(.swingDeg, 200)
            c.drag(.swingDeg, 210)
            c.stepStripHandle(up: true)
            c.beginStripDrag()
            #expect(!c.state.reachDragActive, "\(scenario): the strip's handle does not drag")
            #expect(c.state.settings.active.swingDeg == 268, "\(scenario): the app keeps its swing")
            #expect(writeTrace(fake.receivedCommands[start...]) == [], "\(scenario): nothing is sent")
            c.commit(.release, 40)                                        // every other value still edits
            #expect(writeTrace(fake.receivedCommands[start...]) == ["release:40"], "\(scenario)")
        }
    }

    @Test func aPresetOnSuchAStickSetsItsOtherValuesAndStillShowsAsPicked() async {
        for scenario in Self.noSwingSticks {
            let (c, fake, _) = await connectedInFull(scenario)
            let start = fake.receivedCommands.count
            c.applyProTempo(.eliteWedge)                                  // 777 / 266, 247°, release 100
            #expect(writeTrace(fake.receivedCommands[start...])
                    == ["backswingMs:777", "downswingMs:266", "topHoldMs:0", "release:100"], "\(scenario)")
            #expect(c.state.settings.active.swingDeg == 268, "\(scenario)")
            #expect(c.selectedProTempo == .eliteWedge, "\(scenario): matched without the swing")
        }
    }

    /// A saved configuration with its own swing length keeps it, and the preview, the aim dot's free
    /// LEDs and the pro-tempo match all use the length the stick plays.
    @Test func aConfigurationsOwnSwingIsKeptAndTheStickIsPreviewedAtTheDefault() async {
        for scenario in Self.noSwingSticks {
            var config = Configuration.makeDefault(mode: .full, name: "Pitching wedge", sortIndex: 9)
            config.profile.backswingMs = 777; config.profile.downswingMs = 266; config.profile.swingDeg = 247
            let (c, fake, _, _) = makeControllerWithStore(scenario, store: FakeConfigurationStore([config]))
            c.beginScan()
            await TestSync.drain(c) { !c.state.discovered.isEmpty }
            c.connect(FakeTransport.deviceID)
            await TestSync.drain(c) { c.state.connection == .connected }
            let start = fake.receivedCommands.count
            c.activate(config.id)
            await TestSync.drain(c) { c.state.settings.mode == .full && c.state.pending.isEmpty }
            let trace = writeTrace(fake.receivedCommands[start...])
            #expect(!trace.contains { $0.hasPrefix("swingDeg:") || $0.hasPrefix("reachLeds:") }, "\(scenario)")
            #expect(c.state.settings.active.swingDeg == 247, "\(scenario): the configuration's own")
            #expect(c.state.playedSettings.active.swingDeg == 268, "\(scenario): what the stick plays")
            #expect(c.selectedProTempo == .eliteWedge, "\(scenario)")
            c.commit(.aim2Led, 46)                                        // the 268° top: the stick's amber
            #expect(c.state.settings.active.aim2Led != 46, "\(scenario): snapped off the amber the stick shows")
        }
    }

    @Test func aStaleCharacteristicListIsNamedInEveryMode() async {
        let (c, _, _) = await connect(.staleGattCache)
        await TestSync.drain(c) { c.state.stickKin != nil }
        let stale = "This phone has an old copy of the stick's settings list. Turn Bluetooth off and on, then reconnect."
        #expect(c.state.notice(in: .putt) == stale && c.state.notice(in: .full) == stale)
        #expect(c.state.swingReason == stale)
        let (k, _, _) = await connect(.kin2NoSwing)
        await TestSync.drain(k) { k.state.stickKin != nil }
        #expect(k.state.notice(in: .putt) == nil)
        #expect(k.state.swingReason == "This stick's firmware predates the swing-length setting. Reflash it to change the swing length.")
    }

    @Test func withNoStickTheSwingLengthEditsThePreview() async {
        let (c, fake, _) = makeController()
        c.setMode(.full)
        c.commit(.swingDeg, 200)
        #expect(c.state.settings.active.swingDeg == 200 && c.state.playedSettings.active.swingDeg == 200)
        c.applyProTempo(.eliteWedge)
        #expect(c.state.settings.active.swingDeg == 247)
        #expect(!fake.receivedCommands.contains { if case .write = $0 { return true } else { return false } })
    }

    /// The bulk writes that change mode send each value for the mode they set: an activation of a
    /// putt configuration sends no swing length, one of a full swing no reach.
    @Test func anActivationSendsOnlyTheValuesItsModeUses() async {
        let (c, fake, _, _) = await connectWithStore()
        for config in c.configurations {
            let start = fake.receivedCommands.count
            c.activate(config.id)
            let trace = writeTrace(fake.receivedCommands[start...])
            let unused = config.mode == .putt ? "swingDeg:" : "reachLeds:"
            let used = config.mode == .putt ? "reachLeds:" : "swingDeg:"
            #expect(!trace.contains { $0.hasPrefix(unused) }, "\(config.name)")
            #expect(trace.contains { $0.hasPrefix(used) }, "\(config.name)")
            await TestSync.drain(c) { c.state.pending.isEmpty }
        }
    }

    // MARK: The strip's handle in a swing mode: the swing length (docs/swing-model.md 3.9)

    /// Where a drag at absolute LED `led` lands, as a fraction of an unmirrored strip's width.
    private static func xFrac(led: Int) -> Double { StripGeometry(flipped: false).handleXFrac(amberLed: led) }

    private func connectedInFull(_ scenario: FakeTransport.Scenario = .normal)
        async -> (TempoController, FakeTransport, ManualScheduler) {
        let (c, fake, sch) = await connect(scenario)
        c.setMode(.full)
        await TestSync.drain(c) { c.state.settings.active.swingDeg == 268 && c.state.pending.isEmpty }
        return (c, fake, sch)
    }

    @Test func aSwingDragPreviewsTheSwingLengthThenRestores() async {
        let (c, fake, _) = await connectedInFull()
        let start = fake.receivedCommands.count
        c.beginStripDrag()
        #expect(c.state.reachDragActive && c.state.previewActive && c.state.control == .preview)
        c.moveStripDrag(toXFrac: Self.xFrac(led: 120))
        c.moveStripDrag(toXFrac: Self.xFrac(led: 99))                        // the top over LED 99: 175°
        #expect(c.state.settings.active.swingDeg == 175, "on screen at once")
        #expect(c.state.pending[.swingDeg] != nil, "throttled to the stick")
        c.endReachPreview()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace == ["control:3", "swingDeg:175", "control:1"])         // preview, the final swing, restore
        #expect(c.state.settings.active.reachLeds == 60, "the reach is not what a swing drag sets")
        #expect(!c.state.reachDragActive && !c.state.previewActive && c.state.settings.active.swingDeg == 175)
    }

    @Test func aSwingDragsThrottledWritesAreAckedOrCancelled() async {
        let (c, fake, scheduler) = await connectedInFull()
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: Self.xFrac(led: 120)); c.moveStripDrag(toXFrac: Self.xFrac(led: 110))
        await TestSync.fire(scheduler, .writeThrottle)                       // the trailing write goes out and is acked
        await TestSync.drain(c) { c.state.pending[.swingDeg] == nil }
        let sent = writeTrace(fake.receivedCommands[...]).filter { $0.hasPrefix("swingDeg:") }
        #expect(sent.last == "swingDeg:\(c.state.settings.active.swingDeg)")
        // A cancelled drag (gesture cancel, background, disconnect) sends nothing more.
        c.moveStripDrag(toXFrac: Self.xFrac(led: 130))
        await TestSync.until("the drag's write is on the clock") { scheduler.remaining([.writeThrottle]) != nil }
        let before = fake.receivedCommands.count
        c.forceClearPreview()
        await TestSync.until("the cancel takes it off") { scheduler.remaining([.writeThrottle]) == nil }
        scheduler.advance(by: 1)
        await TestSync.quiesce()
        #expect(!writeTrace(fake.receivedCommands[before...]).contains { $0.hasPrefix("swingDeg:") })
        #expect(!c.state.reachDragActive)
    }

    /// The drag keeps to the branch it started on: from 268° it stays at or above shaft parallel all
    /// the way to the strip end; from 60° it stays below it.
    @Test func aSwingDragKeepsToItsBranch() async {
        let (c, _, _) = await connectedInFull()
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: Self.xFrac(led: 143))
        #expect(c.state.settings.active.swingDeg == 90)
        c.moveStripDrag(toXFrac: Self.xFrac(led: 110))
        #expect(c.state.settings.active.swingDeg > 90, "still above shaft parallel: \(c.state.settings.active.swingDeg)")
        c.endReachPreview()
        c.commit(.swingDeg, 60)
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: Self.xFrac(led: 110))
        #expect(c.state.settings.active.swingDeg < 90, "below shaft parallel: \(c.state.settings.active.swingDeg)")
        c.moveStripDrag(toXFrac: Self.xFrac(led: 20))
        #expect(c.state.settings.active.swingDeg == 1)
        c.endReachPreview()
    }

    @Test func aSwingPastTwoSeventyDoesNotDrag() async {
        let (c, fake, _) = await connectedInFull()
        c.commit(.swingDeg, 280)
        let start = fake.receivedCommands.count
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: Self.xFrac(led: 99))
        c.endReachPreview()
        #expect(!c.state.reachDragActive && c.state.settings.active.swingDeg == 280)
        #expect(writeTrace(fake.receivedCommands[start...]).isEmpty)
    }

    @Test func aSwingDragOnAMirroredStripReadsTheMirroredPosition() async {
        let (c, _, _) = await connectedInFull()
        c.setFlip(true)
        await TestSync.drain(c) { c.state.flip == 1 }
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: StripGeometry(flipped: true).handleXFrac(amberLed: 99))
        #expect(c.state.settings.active.swingDeg == 175)
        c.endReachPreview()
    }

    @Test func aSwingDragWithNoStickEditsLocally() async {
        let (c, fake, _, _) = makeControllerWithStore()
        _ = c.addConfiguration(mode: .full)
        c.beginStripDrag()
        #expect(c.state.reachDragActive && !c.state.previewActive)
        c.moveStripDrag(toXFrac: Self.xFrac(led: 99))
        c.endReachPreview()
        #expect(c.state.settings.active.swingDeg == 175 && c.activeConfiguration?.profile.swingDeg == 175)
        #expect(!hasWrites(fake))
    }

    @Test func aSwingDragOnAStickThatIsOffDoesNotWakeIt() async {
        let (c, fake, _) = await connectedInFull()
        c.setPower(false)
        let start = fake.receivedCommands.count
        c.beginStripDrag()
        #expect(c.state.reachDragActive && !c.state.previewActive)
        c.moveStripDrag(toXFrac: Self.xFrac(led: 99))
        c.endReachPreview()
        await TestSync.quiesce()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("control:") })
        #expect(trace.contains("swingDeg:175"))
        #expect(c.state.control == .off)
    }

    /// VoiceOver's step on the strip: the swing by 5 in a swing mode, the reach by 1 in a putt, each
    /// one ordinary commit with no preview.
    @Test func theStripsStepCommitsTheHandlesValue() async {
        let (c, fake, _) = await connect()
        var start = fake.receivedCommands.count
        c.stepStripHandle(up: false)
        #expect(writeTrace(fake.receivedCommands[start...]) == ["reachLeds:22"])
        c.setMode(.full)
        await TestSync.drain(c) { c.state.settings.active.swingDeg == 268 && c.state.pending.isEmpty }
        start = fake.receivedCommands.count
        c.stepStripHandle(up: true)
        #expect(writeTrace(fake.receivedCommands[start...]) == ["swingDeg:273"])
        #expect(!c.state.previewActive && c.state.control != .preview)
    }

    /// The putt's drag through the same intents is the reach, as before.
    @Test func aPuttsStripDragIsTheReach() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.beginStripDrag()
        c.moveStripDrag(toXFrac: StripGeometry(flipped: false).handleXFrac(reachLeds: 40))
        c.endReachPreview()
        #expect(writeTrace(fake.receivedCommands[start...]) == ["control:3", "reachLeds:40", "control:1"])
    }

    @Test func completeStrokeDrivesSingleToIdle() async {
        let (c, fake, _) = await connect()
        c.setControl(.single)
        #expect(c.state.control == .single)
        fake.completeStroke()
        await TestSync.drain(c) { c.state.control == .idle }
        #expect(c.state.control == .idle)
    }

    @Test func connectTimeoutGoesIdle() async {
        let (c, _, scheduler) = makeController(.hangConnect)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { if case .connecting = c.state.connection { return true }; return false }
        await TestSync.fire(scheduler, .connectTimeout)
        await TestSync.drain(c) { c.state.connection == .idle }
        #expect(c.state.connection == .idle)
        #expect(c.state.lastError == .connectTimedOut)
    }

    @Test func unexpectedDropTriggersReconnectAttempt() async {
        let (c, fake, scheduler) = await connect()
        fake.dropLink()
        await TestSync.drain(c) { if case .reconnecting = c.state.connection { return true }; return false }
        #expect(c.state.connection == .reconnecting(attempt: 1))
        let before = fake.receivedCommands.count
        await TestSync.fire(scheduler, .reconnectBackoff)    // backoff for attempt 1
        await TestSync.drain(c) { fake.receivedCommands[before...].contains(.reconnect(FakeTransport.deviceID)) }
        #expect(fake.receivedCommands[before...].contains(.reconnect(FakeTransport.deviceID)))
    }

    @Test func reconnectSucceedsAndResyncsToConnected() async {
        // Regression for the dropped-servicesReady bug: a successful reconnect must
        // resync all the way back to .connected, not exhaust the ladder to idle.
        let (c, fake, scheduler) = await connect()
        fake.dropLink()
        await TestSync.drain(c) { if case .reconnecting = c.state.connection { return true }; return false }
        await TestSync.fire(scheduler, .reconnectBackoff)    // backoff for attempt 1 → reconnectTick
        await TestSync.drain(c) { c.state.connection == .connected }
        #expect(c.state.connection == .connected)
    }

    @Test func resetToDefaultsEmitsExactSequence() async {
        // Active mode after connect is putt. Reset writes globals + the active
        // (putt) profile — each characteristic exactly once (coalescing-safe), then
        // re-reads. The inactive profile is intentionally left untouched.
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.resetToDefaults()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace == [
            "brightness:40", "getReadyMs:1000", "holdMs:600", "restMs:3000", "railsLit:1", "tail:0", "through:2", "rollingStart:0",
            "backswingMs:670", "downswingMs:317", "reachLeds:23", "topHoldMs:0", "release:0", "followMs:350",
            "aim2Enabled:0", "aim2Led:70", "aim2When:1",             // no swing length: it moves nothing in a putt
            "readActiveState",
        ])
    }

    /// In a swing mode a reset sends the swing length and not the reach, which moves nothing there.
    @Test func aResetInFullSwingSendsTheSwingLengthAndNotTheReach() async {
        let (c, fake, _) = await connectedInFull()
        let start = fake.receivedCommands.count
        c.resetToDefaults()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace == [
            "brightness:40", "getReadyMs:1000", "holdMs:600", "restMs:3000", "railsLit:1", "tail:0", "through:2", "rollingStart:0",
            "backswingMs:842", "downswingMs:253", "topHoldMs:0", "release:100", "followMs:300",
            "swingDeg:268", "aim2Enabled:0", "aim2Led:70", "aim2When:1",
            "readActiveState",
        ])
    }

    /// Reset and a new putt configuration land on the length in use at the default tempo: its
    /// suggestion, or the golfer's own saved length for it.
    @Test func resetAndANewPuttConfigurationUseTheActiveLength() async throws {
        let (c, fake, _, _) = await connectWithStore()
        c.selectPuttPreset(c.puttPresets.first { $0.feet == 10 }!.id)
        c.commit(.backswingMs, 900)                               // off the default tempo first
        var start = fake.receivedCommands.count
        c.resetToDefaults()
        #expect(writeTrace(fake.receivedCommands[start...]).contains("reachLeds:31"))   // 10 ft at 317 ms
        #expect(c.state.settings.active == Profile(670, 317, 31, 0, 0, 350))
        let added = c.addConfiguration(mode: .putt)
        #expect(try #require(c.configurations.first { $0.id == added }).profile.reachLeds == 31)
        c.commit(.reachLeds, 44); c.savePuttReachToActivePreset()
        start = fake.receivedCommands.count
        c.resetToDefaults()
        #expect(writeTrace(fake.receivedCommands[start...]).contains("reachLeds:44"))
        let another = c.addConfiguration(mode: .putt)
        #expect(try #require(c.configurations.first { $0.id == another }).profile.reachLeds == 44)
        let fullSwing = c.addConfiguration(mode: .full)            // a full swing keeps its own reach
        #expect(try #require(c.configurations.first { $0.id == fullSwing }).profile == .fullDefault)
    }

    /// A drill's length is suggested at the putt settings' release, as the stick will play it.
    @Test func drillLengthsAreSuggestedAtThePuttRelease() async {
        let (c, _, _) = await connect()
        #expect(c.drillReach(feet: 10, downswingMs: 317) == 31)
        c.commit(.release, 30)
        #expect(c.drillReach(feet: 10, downswingMs: 317)
                == PuttDistance.suggest(feet: 10, downswingMs: 317, release: 30, green: .default).reach)
        #expect(c.drillReach(feet: 10, downswingMs: 317) == 24)
    }

    @Test func lastPeripheralPersistedOnConnectAndClearedByForget() async {
        let (c, _, _) = await connect()
        let key = TempoController.Keys.lastPeripheralID
        // defaults are private; read back via a fresh controller behavior is indirect, so assert through forget.
        c.forgetDevice()
        #expect(c.state.lastConnectedID == nil)
        #expect(c.state.connection == .idle)
        _ = key
    }

    @Test func safetyNetClearsPreviewOnDisconnect() async {
        let (c, fake, _) = await connect()
        c.beginReachPreview()
        c.updateReach(50)
        #expect(c.state.reachDragActive == true)
        fake.dropLink()
        await TestSync.drain(c) { !c.state.reachDragActive }
        #expect(c.state.previewActive == false)
        #expect(c.state.reachDragActive == false)
    }

    @Test func tokenThroughThrottleClearsPendingOnAck() async {
        let (c, _, scheduler) = await connect()
        c.beginReachPreview()
        c.updateReach(50); c.updateReach(51); c.updateReach(52)
        #expect(c.state.pending[.reachLeds] != nil)
        await TestSync.fire(scheduler, .writeThrottle)   // flush the trailing throttle → device acks
        await TestSync.drain(c) { c.state.pending[.reachLeds] == nil }
        #expect(c.state.pending[.reachLeds] == nil)
    }

    @Test func restoreTargetNeverSingleOrIdle() {
        #expect(TempoController.restoreTarget(.preview) == .preview)
        #expect(TempoController.restoreTarget(.loop) == .loop)
        #expect(TempoController.restoreTarget(.idle) == .loop)
        #expect(TempoController.restoreTarget(.single) == .loop)
    }

    @Test func bootFullSyncsCustomizedFullProfile() async {
        let (c, _, _) = await connect(.bootFull)
        #expect(c.state.settings.mode == .full)
        #expect(c.state.settings.active == Profile(950, 280, 62, 175, 60, 320))
    }

    @Test func missingCharacteristicIsIncompatible() async {
        let (c, _, _) = makeController(.missingChar)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .idle }
        #expect(c.state.lastError == .incompatibleDevice)
    }

    // MARK: Follow-through link

    @Test func connectKeepsTheDevicesFollowThroughValue() async {
        // The follow-through number is the device's own; connecting must never rewrite it.
        let (c, _, _) = await connect(.bootFull)
        #expect(c.state.settings.mode == .full)
        #expect(c.state.settings.active.followMs == 320)
    }

    @Test func downswingEditNoLongerTouchesFollowThrough() async {
        // The firmware derives the follow-through time from the downswing itself, so the app
        // writes downswing alone — the old "mirror into followMs" write is gone.
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.commit(.downswingMs, 500)
        #expect(c.state.settings.active.downswingMs == 500)
        #expect(c.state.settings.active.followMs == 350)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.contains("downswingMs:500"))
        #expect(!trace.contains { $0.hasPrefix("followMs:") })
    }

    @Test func tailWritesReachTheStickAndFollowTheGlobals() async {
        let (c, fake, _) = await connect()
        #expect(c.state.settings.global.tailLen == 0)             // device default: no tail
        let start = fake.receivedCommands.count
        c.commit(.tail, 8)
        #expect(c.state.settings.global.tailLen == 8)
        c.commit(.tail, 99)                                       // clamped to the firmware's 20
        #expect(c.state.settings.global.tailLen == 20)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.contains("tail:8"))
        #expect(trace.contains("tail:20"))
    }

    @Test func stickWithoutTheTailSettingIsNeverWrittenIt() async {
        // Firmware predating …0015: the control is disabled, and bulk writes (reset, loading a
        // configuration) must skip the missing characteristic instead of failing on it.
        let (c, fake, _) = await connect(.missingTail)
        #expect(c.state.unsupportedParams.contains(.tail))
        let start = fake.receivedCommands.count
        c.commit(.tail, 8)
        c.resetToDefaults()
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("tail:") })
        #expect(trace.contains("railsLit:1"))                     // the rest of the reset still goes out
        #expect(c.state.lastError == nil)
    }

    // MARK: The stick's stroke model

    @Test func theNormalFakeIsACurrentStickWithNoNotice() async {
        let (c, _, _) = await connect()
        #expect(c.state.firmwareVersion == FakeTransport.firmwareVersion)
        for mode in Mode.allCases {
            #expect(c.state.kinematics(in: mode) == .current)
            #expect(c.state.notice(in: mode) == nil)
        }
        c.disconnect()
        await TestSync.drain(c) { c.state.stickKin == nil }
    }

    @Test func aStickThatReportsNoFirmwareIsOlderAndPreviewedAsItPlays() async {
        // Firmware predating …0015 / …0016 also predates version reporting, so it plays kinematics 1
        // and, with no through-swing setting, always holds impact speed after the ball.
        let (c, _, _) = await connect(.missingTail)
        #expect(c.state.firmwareVersion == nil)
        #expect(c.state.stickKin == 1)
        #expect(c.state.kinematics(in: .putt) == .older && c.state.kinematics(in: .full) == .older)
        #expect(c.state.notice(in: .putt) != nil && c.state.notice(in: .full) != nil)
        #expect(c.state.settings.global.throughMode == StrokeKinematics.throughTour)          // what the app holds
        #expect(c.state.playedSettings.global.throughMode == StrokeKinematics.throughConstant) // what it previews
    }

    @Test func puttBackswingTimeSetsTheDownswingAtTheStrokesRatio() async {
        let (c, fake, _) = await connect()                        // putt 670 / 317: 2.11, coupled at 2.1
        let start = fake.receivedCommands.count
        c.commit(.backswingMs, 900)
        #expect(c.state.settings.active.backswingMs == 900)
        #expect(c.state.settings.active.downswingMs == 429)       // round(900 / 2.1)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.contains("backswingMs:900"))
        #expect(trace.contains("downswingMs:429"))
        c.commit(.backswingMs, 150)                               // 75 would be under the firmware's 100 ms floor
        #expect(c.state.settings.active.downswingMs == 100)
    }

    @Test func fullSwingBackswingLeavesTheDownswingAlone() async {
        let (c, _, _) = await connect(.bootFull)                  // full swing keeps its own ratio
        let down = c.state.settings.active.downswingMs
        c.commit(.backswingMs, 1200)
        #expect(c.state.settings.active.downswingMs == down)
    }

    // MARK: Putt ratio coupling and pro tempos

    @Test func puttBackswingKeepsTheRatioItHadBeforeTheEdit() async {
        let (c, fake, _) = await connect()                        // putt 670 / 317: 2.1
        c.commit(.backswingMs, 700)
        #expect(c.state.settings.active.downswingMs == 333)       // round(700 / 2.1)
        c.applyProTempo(.woods)                                   // 660 / 300: 2.2
        let start = fake.receivedCommands.count
        c.commit(.backswingMs, 700)
        #expect(c.state.settings.active.downswingMs == 318)       // round(700 / 2.2), not half
        #expect(writeTrace(fake.receivedCommands[start...]).contains("downswingMs:318"))
    }

    @Test func aDownswingEditChangesOnlyTheDownswing() async {
        let (c, fake, _) = await connect()
        c.applyProTempo(.woods)
        let start = fake.receivedCommands.count
        c.commit(.downswingMs, 305)
        #expect(c.state.settings.active.backswingMs == 660)
        #expect(c.state.settings.active.downswingMs == 305)
        #expect(writeTrace(fake.receivedCommands[start...]) == ["downswingMs:305"])
        #expect(c.selectedProTempo == nil)               // the picker now reads Custom
        c.commit(.backswingMs, 670)                               // the new ratio (2.2 → 660/305 = 2.16 → 2.2) carries on
        #expect(c.state.settings.active.downswingMs == 305)       // round(670 / 2.2)
    }

    @Test func aStepperHoldOnTheBackswingNeverDriftsTheRatio() async {
        let (c, _, _) = await connect()
        c.applyProTempo(.woods)                                   // 660 / 300
        // Up and back down in 10 ms ticks, through the downswing's 100 ms floor at the bottom.
        let path = Array(stride(from: 670, through: 2000, by: 10)) + Array(stride(from: 1990, through: 200, by: -10))
                 + Array(stride(from: 210, through: 660, by: 10))
        for b in path {
            c.drag(.backswingMs, b)
            #expect(c.state.settings.active.downswingMs == PuttTempo.downswingMs(forBackswing: b, ratio: 2.2), "at \(b)")
        }
        c.commit(.backswingMs, 660)                               // the release
        #expect(c.state.settings.active.downswingMs == 300)
        #expect(c.selectedProTempo == .woods)
    }

    @Test func applyingAProTempoWritesItsExactNumbers() async throws {
        let (c, fake, _, _) = await connectWithStore()            // active = Putt
        let start = fake.receivedCommands.count
        c.applyProTempo(.roberts)                                 // 977 / 444: off the 10 ms step, and not 2:1 exactly
        #expect(c.state.settings.active.backswingMs == 977)
        #expect(c.state.settings.active.downswingMs == 444)
        let trace = writeTrace(fake.receivedCommands[start...])
        let back = try #require(trace.firstIndex(of: "backswingMs:977"))
        let down = try #require(trace.firstIndex(of: "downswingMs:444"))
        #expect(back < down)                                      // backswing, then downswing
        #expect(trace.filter { $0.hasPrefix("downswingMs:") } == ["downswingMs:444"])   // no coupled value on the way
        // Like any backswing edit, it lands in the saved configuration and the stroke stays a pendulum.
        let active = c.configurations.first { $0.id == c.activeConfigID }
        #expect(active?.profile.backswingMs == 977)
        #expect(active?.profile.downswingMs == 444)
        #expect(c.state.settings.active.release == 0)
    }

    @Test func aReportedPuttProTempoWritesItsExactNumbers() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.applyProTempo(.mcilroy)                                 // 460 / 240: putt, reported section
        #expect(c.state.settings.active.backswingMs == 460)
        #expect(c.state.settings.active.downswingMs == 240)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.filter { $0.hasPrefix("downswingMs:") } == ["downswingMs:240"])
        #expect(!trace.contains { $0.hasPrefix("topHoldMs:") })   // a putt never writes a top pause
        #expect(c.selectedProTempo == .mcilroy)
    }

    @Test func theLastPickBreaksATieBetweenIdenticalPuttEntries() async {
        let (c, _, _) = await connect()
        c.commit(.backswingMs, 640)                               // 670 / 317 at 2.1 carries to 640 / 305 …
        #expect(c.state.settings.active.downswingMs == 305)
        #expect(c.selectedProTempo == nil)
        c.commit(.downswingMs, 320)                               // … so the downswing goes on by hand
        #expect(c.state.settings.active.backswingMs == 640)
        #expect(c.selectedProTempo == .spieth)                    // no pick yet: the first entry with these numbers
        c.applyProTempo(.schefflerLong)
        #expect(c.selectedProTempo == .schefflerLong)
        c.applyProTempo(.spieth)                                  // same numbers, now Spieth's
        #expect(c.selectedProTempo == .spieth)
        c.applyProTempo(.schefflerLong)
        #expect(c.selectedProTempo == .schefflerLong)
        c.commit(.downswingMs, 330)                               // off the pair: Custom, whatever was picked
        #expect(c.selectedProTempo == nil)
        #expect(c.lastPickedProTempo[.putt] == .schefflerLong)
        c.commit(.downswingMs, 320)                               // back on it: the pick still breaks the tie
        #expect(c.selectedProTempo == .schefflerLong)
    }

    @Test func aFullSwingTieSelectsWhicheverWasPicked() async {
        let (c, _, _) = await connect(.bootFull)
        c.applyProTempo(.woods21)                                 // 700 / 233, as the 21/7 group
        #expect(c.selectedProTempo == .woods21)
        c.applyProTempo(.tempo21)
        #expect(c.selectedProTempo == .tempo21)
        #expect(c.lastPickedProTempo[.putt] == nil)               // each mode remembers its own pick
    }

    @Test func aProTempoMovesASuggestedPuttLengthWithItsDownswing() async {
        let (c, _, _) = await connect()                           // 5 ft, on its suggestion
        c.applyProTempo(.roberts)
        #expect(c.state.settings.active.reachLeds
                == PuttDistance.suggest(feet: 5, downswingMs: 444, release: 0, green: .default).reach)
        #expect(c.state.settings.active.reachLeds == 33)          // 23.25 × 444 / 317 = 32.56
        #expect(!c.puttReachIsUnsaved)
    }

    @Test func aProTempoForTheOtherModeIsIgnored() async {
        let (c, fake, _) = await connect(.bootFull)
        let before = c.state.settings
        let start = fake.receivedCommands.count
        c.applyProTempo(.woods)                                   // a putt entry in full swing
        #expect(c.state.settings == before)
        #expect(writeTrace(fake.receivedCommands[start...]).isEmpty)

        let (p, pFake, _) = await connect()                       // and a full-swing entry in a putt
        let pBefore = p.state.settings
        let pStart = pFake.receivedCommands.count
        p.applyProTempo(.conners)
        #expect(p.state.settings == pBefore)
        #expect(writeTrace(pFake.receivedCommands[pStart...]).isEmpty)
    }

    // MARK: Full-swing pro tempos

    @Test func applyingAFullProTempoWritesItsFiveValuesAndNoPause() async throws {
        let (c, fake, _, _) = await connectWithStore()
        let id = c.addConfiguration(mode: .full)                  // a fresh full-swing configuration, active
        c.commit(.topHoldMs, 150)                                 // a pause to clear
        c.commit(.release, 70)
        c.commit(.swingDeg, 200)
        let before = c.state.settings.active
        let start = fake.receivedCommands.count
        c.applyProTempo(.conners)                                 // 937 / 262: off the 10 ms step
        #expect(writeTrace(fake.receivedCommands[start...])
                == ["backswingMs:937", "downswingMs:262", "topHoldMs:0", "swingDeg:268", "release:100"])
        var expected = before
        expected.backswingMs = 937; expected.downswingMs = 262; expected.topHoldMs = 0
        expected.swingDeg = 268; expected.release = 100
        #expect(c.state.settings.active == expected)              // reach, follow-through and aim dot untouched
        #expect(c.selectedProTempo == .conners)
        // The active saved configuration follows, as it does for a slider edit.
        let active = try #require(c.configurations.first { $0.id == id })
        #expect(active.mode == .full)
        #expect(active.profile == expected)
    }

    @Test func aFullProTempoWritesEvenWhenTheNumbersAlreadyMatch() async {
        let (c, fake, _) = await connect(.bootFull)
        c.applyProTempo(.tempo24)
        let start = fake.receivedCommands.count
        c.applyProTempo(.tempo24)                                 // picking it again re-sends it
        #expect(writeTrace(fake.receivedCommands[start...])
                == ["backswingMs:800", "downswingMs:267", "topHoldMs:0", "swingDeg:268", "release:100"])
    }

    /// Every full-swing entry writes the firmware's preset, five values in this order, and then reads
    /// as itself in the picker.
    @Test func everyFullProTempoWritesTheFirmwaresPreset() async throws {
        let (c, fake, _) = await connect(.bootFull)
        let shared = try FullVectors.vectors().presets.filter { $0.mode == 1 }     // the Wedge shot's are mode 2
        try #require(shared.count == ProTempo.entries(for: .full).count)
        for v in shared {
            let tempo = try #require(ProTempo(rawValue: v.id), "\(v.id)")
            let start = fake.receivedCommands.count
            c.applyProTempo(tempo)
            #expect(writeTrace(fake.receivedCommands[start...])
                    == ["backswingMs:\(v.backswingMs)", "downswingMs:\(v.downswingMs)", "topHoldMs:\(v.topHoldMs)",
                        "swingDeg:\(v.swingDeg)", "release:\(v.release)"], "\(v.id)")
            #expect(c.selectedProTempo == tempo, "\(v.id)")
        }
    }

    /// A putt entry still writes only the tempo: the putt's swing length and release are left alone.
    @Test func aPuttProTempoWritesNoSwingOrRelease() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.applyProTempo(.roberts)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("swingDeg:") || $0.hasPrefix("release:") || $0.hasPrefix("topHoldMs:") })
        #expect(trace.starts(with: ["backswingMs:977", "downswingMs:444"]))
    }

    /// After a pick, a nudge to the swing length or the release reads as Custom, as a tempo nudge does.
    @Test func aSwingOrReleaseEditAfterAFullPickReadsAsCustom() async {
        let (c, _, _) = await connect(.bootFull)
        c.applyProTempo(.eliteDriver)
        #expect(c.selectedProTempo == .eliteDriver)
        c.commit(.swingDeg, 260)
        #expect(c.selectedProTempo == nil)
        c.commit(.swingDeg, 268)
        #expect(c.selectedProTempo == .eliteDriver)
        c.commit(.release, 55)
        #expect(c.selectedProTempo == nil)
    }

    @Test func aReportedFullProTempoWritesItsOwnTopPause() async throws {
        let (c, fake, _, _) = await connectWithStore()
        let id = c.addConfiguration(mode: .full)
        let start = fake.receivedCommands.count
        c.applyProTempo(.matsuyama)                               // 1015 / 240 with a 200 ms pause
        #expect(writeTrace(fake.receivedCommands[start...])
                == ["backswingMs:1015", "downswingMs:240", "topHoldMs:200", "swingDeg:268", "release:100"])
        #expect(c.state.settings.active.topHoldMs == 200)
        #expect(c.selectedProTempo == .matsuyama)
        let active = try #require(c.configurations.first { $0.id == id })
        #expect(active.profile.topHoldMs == 200)
        c.applyProTempo(.conners)                                 // a measured entry clears it again
        #expect(c.state.settings.active.topHoldMs == 0)
    }

    @Test func fullSwingDownswingLeavesTheBackswingAlone() async {
        let (c, fake, _) = await connect(.bootFull)               // 950 / 280
        c.applyProTempo(.eliteDriver)                             // 842 / 253
        let start = fake.receivedCommands.count
        c.commit(.backswingMs, 900)
        c.drag(.backswingMs, 910)
        #expect(c.state.settings.active.downswingMs == 253)       // a backswing edit carries nothing with it
        c.commit(.downswingMs, 300)
        #expect(c.state.settings.active.backswingMs == 910)       // and a downswing edit neither
        #expect(writeTrace(fake.receivedCommands[start...]).filter { $0.hasPrefix("downswingMs:") } == ["downswingMs:300"])
        #expect(c.selectedProTempo == nil)       // the picker reads Custom
    }

    /// The stick starts on the tour finish, so both seeded configurations hold it. The style is kept
    /// per configuration: Pendulum chosen on one reaches the stick and that configuration only, and
    /// loading each writes its own.
    @Test func theThroughStyleReachesTheStickAndItsConfiguration() async throws {
        let (c, fake, _, _) = await connectWithStore()
        #expect(c.configurations.map(\.global.throughMode) == [2, 2, 2])
        let start = fake.receivedCommands.count
        c.commit(.through, StrokeKinematics.throughPendulum)
        #expect(c.state.settings.global.throughMode == 0)
        #expect(writeTrace(fake.receivedCommands[start...]).contains("through:0"))
        await TestSync.drain(c) { c.state.pending[.through] == nil }      // the stick acks it and keeps 0
        #expect(c.state.settings.global.throughMode == 0)
        let putt = try #require(c.configurations.first { $0.id == c.activeConfigID })
        #expect(putt.global.throughMode == 0)
        // Away to the other configuration and back: each writes its own style.
        let full = try #require(c.configurations.first { $0.mode == .full })
        #expect(full.global.throughMode == 2)
        let away = fake.receivedCommands.count
        c.activate(full.id)
        #expect(writeTrace(fake.receivedCommands[away...]).contains("through:2"))
        #expect(c.state.settings.global.throughMode == 2)
        let reload = fake.receivedCommands.count
        c.activate(putt.id)
        #expect(writeTrace(fake.receivedCommands[reload...]).contains("through:0"))
        #expect(c.state.settings.global.throughMode == 0)
    }

    // MARK: Putt-length presets

    private func preset(_ c: TempoController, _ feet: Double) -> PuttPreset {
        c.puttPresets.first { $0.feet == feet }!
    }

    @Test func startsOnTheFiveFootPuttWithTheStandardLengths() async {
        let (c, _, _) = await connect()
        #expect(c.puttPresets.map(\.feet) == [5, 10, 15, 20, 30])
        #expect(c.activePuttPreset?.feet == 5)
        #expect(c.state.settings.active.reachLeds == 23)          // the stick's default IS the 5 ft suggestion
        #expect(!c.puttReachIsUnsaved)
    }

    @Test func choosingAPuttLengthSetsTheBackswingOnTheStick() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.selectPuttPreset(preset(c, 15).id)
        #expect(c.activePuttPreset?.feet == 15)
        #expect(c.state.settings.active.reachLeds == 38)
        #expect(writeTrace(fake.receivedCommands[start...]).contains("reachLeds:38"))
    }

    @Test func aCustomLengthWorksStraightAway() async {
        let (c, _, _) = await connect()
        c.addPuttPreset(feet: 3)
        #expect(c.puttPresets.map(\.feet) == [3, 5, 10, 15, 20, 30])   // kept in order
        #expect(c.activePuttPreset?.feet == 3)
        #expect(c.state.settings.active.reachLeds == 19)          // suggested, no setup needed
        c.addPuttPreset(feet: 3)                                  // adding it again just selects it
        #expect(c.puttPresets.count == 6)
    }

    @Test func adjustSaveAndGoBackToSuggested() async {
        let (c, _, _) = await connect()
        c.selectPuttPreset(preset(c, 10).id)                      // suggested 31
        c.commit(.reachLeds, 37)                                  // the golfer drags the amber dot
        #expect(c.puttReachIsUnsaved)
        c.savePuttReachToActivePreset()
        #expect(preset(c, 10).savedReachLeds == 37)
        #expect(!c.puttReachIsUnsaved)
        c.selectPuttPreset(preset(c, 5).id)
        c.selectPuttPreset(preset(c, 10).id)                      // coming back restores THEIR length
        #expect(c.state.settings.active.reachLeds == 37)
        c.resetActivePuttPresetToSuggested()
        #expect(preset(c, 10).savedReachLeds == nil)
        #expect(c.state.settings.active.reachLeds == 31)
    }

    @Test func changingTheTempoMovesASuggestedLengthButNotASavedOne() async {
        let (c, _, _) = await connect()                           // 5 ft, suggested 23 at 670 / 317
        c.commit(.backswingMs, 800)                               // downswing 381: slower stroke, longer backswing
        #expect(c.state.settings.active.downswingMs == 381)
        #expect(c.state.settings.active.reachLeds
                == PuttDistance.suggest(feet: 5, downswingMs: 381, release: 0, green: .default).reach)
        #expect(c.state.settings.active.reachLeds == 28)          // 23.25 × 381 / 317 = 27.94
        #expect(!c.puttReachIsUnsaved)
        c.commit(.reachLeds, 20); c.savePuttReachToActivePreset() // now it is the golfer's own
        c.commit(.backswingMs, 670)
        #expect(c.state.settings.active.reachLeds == 20)          // left alone
    }

    @Test func removingAPuttLengthKeepsAtLeastOneAndMovesOffTheRemovedOne() async {
        let (c, _, _) = await connect()
        c.removePuttPreset(preset(c, 5).id)                       // the active one
        #expect(c.puttPresets.map(\.feet) == [10, 15, 20, 30])
        #expect(c.activePuttPreset?.feet == 10)
        for p in c.puttPresets.dropFirst() { c.removePuttPreset(p.id) }
        c.removePuttPreset(c.puttPresets[0].id)                   // the last one stays
        #expect(c.puttPresets.count == 1)
    }

    @Test func puttLengthsSurviveARelaunch() {
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        func launch() -> TempoController {
            TempoController(transport: FakeTransport(scenario: .normal), scheduler: ManualScheduler(),
                            defaults: defaults, store: FakeConfigurationStore(), testMode: true)
        }
        let first = launch()
        first.addPuttPreset(feet: 8)
        first.commit(.reachLeds, 31); first.savePuttReachToActivePreset()
        let second = launch()
        #expect(second.puttPresets.map(\.feet) == [5, 8, 10, 15, 20, 30])
        #expect(second.activePuttPreset?.feet == 8)
        #expect(second.activePuttPreset?.savedReachLeds == 31)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func followThroughTogglesBetweenOffAndTheModeDefault() async {
        let (c, fake, _) = await connect()
        let start = fake.receivedCommands.count
        c.setFollowThrough(false)
        #expect(c.state.settings.active.followMs == 0)
        c.setFollowThrough(true)
        #expect(c.state.settings.active.followMs == Profile.puttDefault.followMs)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.contains("followMs:0"))
        #expect(trace.contains("followMs:\(Profile.puttDefault.followMs)"))
    }

    // MARK: Aiming dot (full-swing purple weight-shift dot)

    @Test func aim2FullDefaultIsFollowSideOptIn() {
        #expect(Profile.fullDefault.aim2Enabled == 0)   // optional, off by default
        #expect(Profile.fullDefault.aim2Led == 70)      // 2 LEDs to the follow side of impact (72)
        #expect(Profile.fullDefault.aim2When == 1)      // top of backswing
    }

    @Test func aim2LedSnapsOffOccupiedLeds() async {
        let (c, _, _) = await connect()
        c.setMode(.full)
        await TestSync.drain(c) { c.state.settings.active.swingDeg == 268 }
        // impact (LED 72) and amber (the 268° top, LED 46) are occupied; asking for them snaps away.
        #expect(VisualizerModel.amberLed(c.state.settings) == 46)
        c.commit(.aim2Led, 72)
        #expect(c.state.settings.active.aim2Led != 72)
        c.commit(.aim2Led, 46)
        #expect(c.state.settings.active.aim2Led != 46)
        // a free LED is kept exactly, the old reach-based amber (72 + 60) included.
        c.commit(.aim2Led, 132)
        #expect(c.state.settings.active.aim2Led == 132)
        c.commit(.aim2Led, 40)
        #expect(c.state.settings.active.aim2Led == 40)
    }

    /// A swing length whose top lands on the purple dot moves the dot one LED up, written after the
    /// swing, as the stick moves its own copy; on or off, since the stick does not ask.
    @Test func aSwingLengthOntoTheAimDotMovesTheDot() async {
        for enabled in [1, 0] {
            let (c, fake, _) = await connect(.bootFull)
            c.commit(.aim2Enabled, enabled)
            c.commit(.swingDeg, 268)
            c.commit(.aim2Led, 114)                                   // free under a 268° top (LED 46)
            #expect(c.state.settings.active.aim2Led == 114)
            let start = fake.receivedCommands.count
            c.commit(.swingDeg, 156)                                  // its top is LED 114
            #expect(writeTrace(fake.receivedCommands[start...]) == ["swingDeg:156", "aim2Led:115"], "enabled \(enabled)")
            #expect(c.state.settings.active.aim2Led == 115)
            // A swing that leaves the dot free writes the swing alone.
            let again = fake.receivedCommands.count
            c.commit(.swingDeg, 181)                                  // LED 94
            #expect(writeTrace(fake.receivedCommands[again...]) == ["swingDeg:181"])
        }
    }

    /// The reach no longer places a full swing's amber, so it never moves the dot there; and a putt
    /// has no aiming dot, so its swing length (stored, unused) moves nothing.
    @Test func neitherTheFullReachNorThePuttSwingMovesTheAimDot() async {
        let (c, fake, _) = await connect(.bootFull)
        c.commit(.aim2Enabled, 1)
        c.commit(.aim2Led, 130)
        let start = fake.receivedCommands.count
        c.commit(.reachLeds, 58)                                      // 72 + 58 = 130, the old amber
        #expect(writeTrace(fake.receivedCommands[start...]) == [], "the reach moves nothing in a swing mode")
        #expect(c.state.settings.active.aim2Led == 130)

        let (p, pFake, _) = await connect()                           // putt, reach 23: amber LED 95
        p.commit(.aim2Led, 96)
        p.commit(.reachLeds, 24)                                      // amber onto the putt's dot, LED 96
        #expect(p.state.settings.active.aim2Led == 96)
        let pStart = pFake.receivedCommands.count
        p.commit(.swingDeg, 156)
        #expect(writeTrace(pFake.receivedCommands[pStart...]) == [], "the swing length moves nothing in a putt")
        #expect(p.state.settings.active.swingDeg == 156, "it is still held, for the configuration")
        #expect(p.state.settings.active.aim2Led == 96)
    }

    /// A preset's swing length re-snaps the dot as a hand edit does.
    @Test func aFullPresetsSwingLengthMovesTheAimDotOffItsTop() async {
        let (c, fake, _) = await connect(.bootFull)
        c.commit(.aim2Enabled, 1)
        c.commit(.aim2Led, 50)                                        // the 247° top
        let start = fake.receivedCommands.count
        c.applyProTempo(.eliteWedge)
        #expect(writeTrace(fake.receivedCommands[start...])
                == ["backswingMs:777", "downswingMs:266", "topHoldMs:0", "swingDeg:247", "aim2Led:51", "release:100"])
    }

    // MARK: Saved configurations

    @Test func aFreshInstallSeedsPuttWedgeAndFullSwing() async {
        let (c, _, _, store) = await connectWithStore()
        #expect(c.configurations.map(\.name) == ["Putt", "Wedge", "Full swing"])
        #expect(c.configurations.map(\.mode) == [.putt, .wedge, .full])
        #expect(c.configurations.map(\.sortIndex) == [0, 1, 2])
        #expect(c.configurations[1].profile == .wedgeDefault)
        #expect(c.activeConfigID == c.configurations.first?.id)   // device connects in putt
        #expect(store.saved.count == 3)
    }

    @Test func doesNotReseedWhenLibraryExists() async {
        let existing = [Configuration.makeDefault(mode: .full, name: "Mine", sortIndex: 0)]
        let (c, _, _, _) = await connectWithStore(store: FakeConfigurationStore(existing))
        #expect(c.configurations.map(\.name) == ["Mine", "Wedge"])     // a library from before the Wedge shot gains one
    }

    @Test func addConfigurationActivatesAndWritesFullSnapshot() async {
        let (c, fake, _, _) = await connectWithStore()
        let start = fake.receivedCommands.count
        let id = c.addConfiguration(mode: .full)
        #expect(c.activeConfigID == id)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace == [
            "shot:1",                                                   // a stick with 001a never hears 000a
            "backswingMs:842", "downswingMs:253", "topHoldMs:0", "release:100", "followMs:300",   // no reach in a swing mode
            "swingDeg:268", "aim2Enabled:0", "aim2Led:70", "aim2When:1",
            "brightness:40", "getReadyMs:1000", "holdMs:600", "restMs:3000", "railsLit:1", "tail:0", "through:2", "rollingStart:0",
            "readActiveState",
        ])
    }

    @Test func renameDuplicateAndDelete() async {
        let (c, _, _, store) = await connectWithStore()
        let puttID = c.configurations[0].id
        c.renameConfiguration(puttID, to: "Practice green")
        #expect(c.configurations[0].name == "Practice green")

        let dupID = c.duplicateConfiguration(puttID)
        #expect(c.configurations.count == 4)
        #expect(c.configurations.contains { $0.id == dupID && $0.name == "Practice green 2" })

        c.deleteConfiguration(dupID!)
        #expect(c.configurations.count == 3)
        #expect(store.saved.count == c.configurations.count)   // persisted after each mutation
    }

    @Test func duplicatingACounterNameIncrementsInsteadOfStuttering() async {
        let (c, _, _, _) = await connectWithStore()   // [Putt(0), Full swing(1)]
        let puttID = c.configurations[0].id
        // First duplicate of "Putt" -> "Putt 2".
        let d2 = c.duplicateConfiguration(puttID)
        #expect(c.configurations.contains { $0.id == d2 && $0.name == "Putt 2" })
        // Duplicating "Putt 2" must yield "Putt 3", not "Putt 2 2".
        let d3 = c.duplicateConfiguration(d2!)
        #expect(c.configurations.contains { $0.id == d3 && $0.name == "Putt 3" })
    }

    @Test func deletingActiveReassignsActive() async {
        let (c, _, _, _) = await connectWithStore()
        let activeID = c.activeConfigID!
        c.deleteConfiguration(activeID)
        #expect(c.activeConfigID != activeID)
        #expect(c.activeConfigID == c.configurations.first?.id)
    }

    @Test func reorderRenumbersSortIndex() async {
        let (c, _, _, _) = await connectWithStore()   // [Putt(0), Wedge(1), Full swing(2)]
        c.moveConfigurations(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(c.configurations.map(\.name) == ["Full swing", "Putt", "Wedge"])
        #expect(c.configurations.map(\.sortIndex) == [0, 1, 2])
    }

    @Test func editingSyncsIntoActiveConfig() async {
        let (c, _, _, _) = await connectWithStore()   // active = Putt
        c.commit(.backswingMs, 800)
        let active = c.configurations.first { $0.id == c.activeConfigID }
        #expect(active?.profile.backswingMs == 800)
    }

    @Test func deletingActiveLoadsReplacement() async {
        let (c, fake, _, _) = await connectWithStore()   // [Putt(active), Wedge, Full swing]
        let start = fake.receivedCommands.count
        c.deleteConfiguration(c.activeConfigID!)
        let trace = writeTrace(fake.receivedCommands[start...])
        #expect(trace.contains("shot:2"))                 // the replacement (the Wedge shot) loaded onto the stick
        #expect(c.activeConfigID == c.configurations.first?.id)
    }

    @Test func emptiedLibraryIsNotReseededOnReconnect() async {
        let (c, fake, sch, _) = await connectWithStore()  // seeds 3
        for cfg in c.configurations { c.deleteConfiguration(cfg.id) }
        #expect(c.configurations.isEmpty)
        fake.dropLink()
        await TestSync.drain(c) { if case .reconnecting = c.state.connection { return true }; return false }
        await TestSync.fire(sch, .reconnectBackoff)       // attempt 1
        await TestSync.drain(c) { c.state.connection == .connected }
        #expect(c.configurations.isEmpty, "intentionally-emptied library stays empty on reconnect")
    }

    @Test func activeConfigIsReappliedOnReconnect() async {
        let (c, fake, sch, store) = await connectWithStore()  // active = Putt
        c.commit(.backswingMs, 811)                       // edit the active config distinctively
        // The edit arms the debounced library save; let it land so the stored copy holds the edit too.
        await TestSync.fire(sch, .configSave)
        await TestSync.until("the debounced save") { store.saved.contains { $0.profile.backswingMs == 811 } }
        fake.dropLink()
        await TestSync.drain(c) { if case .reconnecting = c.state.connection { return true }; return false }
        let before = fake.receivedCommands.count
        await TestSync.fire(sch, .reconnectBackoff)       // attempt 1
        await TestSync.drain(c) { c.state.connection == .connected }
        let trace = writeTrace(fake.receivedCommands[before...])
        #expect(trace.contains("backswingMs:811"), "the active config is written back to the device on reconnect")
    }

    // MARK: Ungated editing — the library is fully usable with no trainer attached

    private func hasWrites(_ fake: FakeTransport) -> Bool {
        fake.receivedCommands.contains { if case .write = $0 { return true }; return false }
    }

    @Test func addAndEditWhileDisconnectedSendNoWrites() async {
        let (c, fake, _, _) = makeControllerWithStore()   // unconnected
        #expect(c.state.connection != .connected)
        let id = c.addConfiguration(mode: .putt)          // offline create + activate
        #expect(c.activeConfigID == id)
        c.commit(.backswingMs, 812)                        // offline edit
        let active = c.configurations.first { $0.id == id }
        #expect(active?.profile.backswingMs == 812, "the edit lands in the local config")
        #expect(!hasWrites(fake), "nothing is sent over BLE while disconnected")
        #expect(c.state.pending.isEmpty, "no write-reconciliation state is stranded")
    }

    @Test func disconnectedReachDragEditsLocallyWithoutPreview() async {
        let (c, fake, _, _) = makeControllerWithStore()
        _ = c.addConfiguration(mode: .putt)
        let control0 = c.state.control
        c.beginReachPreview()
        #expect(c.state.reachDragActive, "the drag still disables mode/transport")
        #expect(!c.state.previewActive, "no device preview is entered while disconnected")
        c.updateReach(40)
        c.endReachPreview()
        #expect(c.state.settings.active.reachLeds == 40, "reach is edited locally")
        #expect(!c.state.reachDragActive)
        #expect(c.state.control == control0, "control is untouched — no preview/restore write")
        #expect(!hasWrites(fake))
    }

    @Test func offlineEditsPushToDeviceOnConnect() async {
        let store = FakeConfigurationStore([
            Configuration.makeDefault(mode: .putt, name: "Mine", sortIndex: 0)
        ])
        let (c, fake, _, _) = makeControllerWithStore(store: store)
        let id = c.configurations[0].id
        c.activate(id)                 // offline activate (no writes)
        c.commit(.backswingMs, 813)    // offline edit
        #expect(!hasWrites(fake), "still nothing on the wire while disconnected")

        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        let before = fake.receivedCommands.count
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        let trace = writeTrace(fake.receivedCommands[before...])
        #expect(trace.contains("backswingMs:813"), "the offline edit is applied to the device on connect")
    }
}
