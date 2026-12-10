//
//  PowerTests.swift
//  OSSTempoTests
//
//  Turning the stick off and on, and the auto-off timer (…0017), on the app side: the registry
//  and encoding, the reducer's handling of an off state it is told about, and the controller
//  intents. The thread running through all of it is that the app never wakes a stick that is off
//  unless the golfer asked it to.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct PowerDomainTests {

    @Test func offIsControlValueFour() {
        #expect(Control.off.rawValue == 4)
        #expect(Control(rawValue: 4) == .off)
        #expect(Control(rawValue: 5) == nil)
        #expect(Param.control.clampRange == 0...4)
        #expect(GATTCodec.encode(.control, Int(Control.off.rawValue)) == Data([0x04]))
    }

    @Test func timerRegistryMatchesTheFirmware() {
        #expect(Param.autoOff.tail == "0017")
        #expect(Param.autoOff.uuid == "6e400017-b5a3-f393-e0a9-e50e24dcca9e")
        #expect(Param.autoOff.width == .u16)
        #expect(Param.autoOff.scope == .runtime)        // never persisted, like control
        #expect(Param.autoOff.clampRange == 0...600)
        #expect(!Param.autoOff.notifies)                // expiry is announced on control, not here
    }

    @Test func timerIsOptionalSoOlderFirmwareStillConnects() {
        #expect(Param.optionalParams.contains(.autoOff))
        #expect(!Param.requiredParams.contains(.autoOff))
        #expect(Param.requiredParams.contains(.control))
    }

    @Test func timerEncodesAsLittleEndianMinutes() {
        #expect(GATTCodec.encode(.autoOff, 5) == Data([0x05, 0x00]))
        #expect(GATTCodec.encode(.autoOff, 300) == Data([0x2C, 0x01]))
        #expect(GATTCodec.encode(.autoOff, 600) == Data([0x58, 0x02]))
        #expect(GATTCodec.encode(.autoOff, 0) == Data([0x00, 0x00]))        // cancel
        #expect(GATTCodec.encode(.autoOff, 601) == Data([0x58, 0x02]))      // clamped to ten hours
        #expect(GATTCodec.encode(.autoOff, -1) == Data([0x00, 0x00]))
        #expect(GATTCodec.decode(.autoOff, Data([0x2C, 0x01])) == 300)
    }

    /// The timer is runtime state on the stick. `TempoSettings` is what a `Configuration`
    /// snapshots, so it must neither hold the value nor answer for it.
    @Test func timerLivesOutsideTheSavedSettings() throws {
        var s = TempoSettings()
        s.apply(30, for: .autoOff)
        #expect(s == TempoSettings())
        #expect(s.value(for: .autoOff, control: .loop, flip: 0, autoOff: 30) == 30)
        #expect(s.value(for: .control, control: .off, flip: 0, autoOff: 30) == 4)
        #expect(GlobalSettings.default.value(for: .autoOff) == nil)
        #expect(Profile.puttDefault.value(for: .autoOff) == nil)

        let config = Configuration.snapshot(of: s, name: "Putt", sortIndex: 0)
        let json = try #require(String(data: try JSONEncoder().encode(config), encoding: .utf8)).lowercased()
        #expect(!json.contains("autooff") && !json.contains("control"), "runtime state leaked into the saved shape: \(json)")
    }

    @Test func turningOnReturnsToWhatTheStickWasDoing() {
        #expect(Control.afterPowerOn(from: .loop) == .loop)
        #expect(Control.afterPowerOn(from: .idle) == .idle)
        #expect(Control.afterPowerOn(from: .preview) == .preview)
        #expect(Control.afterPowerOn(from: nil) == .loop)       // unknown: run
        #expect(Control.afterPowerOn(from: .off) == .loop)      // never "on" into off
        #expect(Control.afterPowerOn(from: .single) == .idle)   // a finished stroke is not replayed
    }

    @Test func offStickDrawsADarkStrip() {
        let s = TempoSettings()
        #expect(VisualizerModel.mode(control: .off, reduceMotion: false, s) == .dark)
        #expect(VisualizerModel.mode(control: .off, reduceMotion: true, s) == .dark)
        #expect(VisualizerModel.accessibilitySummary(s, .off).contains("Stick off"))
    }

    @Test func customDurationIsWholeMinutesInRange() {
        #expect(AutoOff.quickPicks == [5, 10, 15, 25, 30])
        #expect(AutoOff.customMinutes(from: "45") == 45)
        #expect(AutoOff.customMinutes(from: " 1 ") == 1)
        #expect(AutoOff.customMinutes(from: "600") == 600)
        #expect(AutoOff.customMinutes(from: "0") == nil)        // 0 would cancel, not set
        #expect(AutoOff.customMinutes(from: "601") == nil)
        #expect(AutoOff.customMinutes(from: "2.5") == nil)
        #expect(AutoOff.customMinutes(from: "") == nil)
    }

    @Test func countdownText() {
        #expect(AutoOff.countdownText(secondsLeft: 754) == "12:34")
        #expect(AutoOff.countdownText(secondsLeft: 59) == "0:59")
        #expect(AutoOff.countdownText(secondsLeft: 0) == "0:00")
        #expect(AutoOff.countdownText(secondsLeft: -3) == "0:00")
        #expect(AutoOff.countdownText(secondsLeft: 3723) == "1:02:03")
        #expect(AutoOff.spokenText(secondsLeft: 754) == "12 minutes 34 seconds")
        #expect(AutoOff.spokenText(secondsLeft: 60) == "1 minute")
        #expect(AutoOff.spokenText(secondsLeft: 0) == "0 seconds")

        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(AutoOff.secondsLeft(until: now.addingTimeInterval(753.2), now: now) == 754)   // rounds up
        #expect(AutoOff.secondsLeft(until: now.addingTimeInterval(-5), now: now) == 0)
    }
}

@Suite struct PowerReducerTests {

    private let id = PeripheralID(raw: UUID())

    private func base(_ connection: ConnectionState) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: id)
        s.connection = connection
        s.lastConnectedID = id
        return s
    }

    private func sends(_ effects: [Effect]) -> [BLECommand] {
        effects.compactMap { if case .send(let c) = $0 { return c } else { return nil } }
    }

    @Test func offNotifyShowsOffAndRemembersWhatWasRunning() {
        var start = base(.connected)
        start.control = .preview
        let (s, effects) = AppReducer.reduce(start, .ble(.value(.control, 4)))
        #expect(s.control == .off)
        #expect(s.controlBeforeOff == .preview)
        #expect(sends(effects).isEmpty, "being told the stick is off must not write anything back")
    }

    @Test func offNotifyClearsARunningTimer() {
        var start = base(.connected)
        start.autoOffMinutes = 15
        start.autoOffPick = 15
        let (s, effects) = AppReducer.reduce(start, .ble(.value(.control, 4)))
        #expect(s.control == .off)
        #expect(s.autoOffMinutes == 0)
        #expect(s.autoOffPick == nil)
        #expect(effects.contains(.cancelAutoOff))
    }

    @Test func repeatedOffKeepsTheRememberedState() {
        var start = base(.connected)
        start.control = .off
        start.controlBeforeOff = .idle
        let (s, _) = AppReducer.reduce(start, .ble(.value(.control, 4)))
        #expect(s.controlBeforeOff == .idle)        // not overwritten with .off
    }

    /// Connecting to a stick that is already off: the app shows it as off and sends nothing that
    /// would wake it. What it was doing before is unknown, whatever this app last displayed.
    @Test func connectWhileOffIsReflectedNotOverridden() {
        var start = base(.syncing)
        start.control = .idle                       // left over from an earlier session
        var (s, effects) = AppReducer.reduce(start, .ble(.value(.control, 4)))
        #expect(s.control == .off)
        #expect(s.controlBeforeOff == nil)
        #expect(sends(effects).isEmpty)
        (s, effects) = AppReducer.reduce(s, .ble(.syncComplete))
        #expect(s.connection == .connected)
        #expect(s.control == .off)
        #expect(!sends(effects).contains { if case .write = $0 { return true } else { return false } })
    }

    @Test func everyOtherControlValueOnConnectIsReflectedAsBefore() {
        for control in [Control.idle, .loop, .single, .preview] {
            let (s, effects) = AppReducer.reduce(base(.syncing), .ble(.value(.control, Int(control.rawValue))))
            #expect(s.control == control)
            #expect(effects.isEmpty)
        }
    }

    @Test func minutesLeftReadOnConnectStartTheCountdown() {
        let (s, effects) = AppReducer.reduce(base(.syncing), .ble(.value(.autoOff, 12)))
        #expect(s.autoOffMinutes == 12)
        #expect(s.autoOffPick == nil)               // found running: no chip is the one that set it
        #expect(effects == [.syncAutoOff(minutes: 12)])
    }

    @Test func zeroMinutesReadClearsTheCountdown() {
        var start = base(.connected)
        start.autoOffMinutes = 10
        start.autoOffPick = 10
        let (s, effects) = AppReducer.reduce(start, .ble(.value(.autoOff, 0)))
        #expect(s.autoOffMinutes == 0)
        #expect(s.autoOffPick == nil)
        #expect(effects == [.cancelAutoOff])
        // Nothing armed, nothing to cancel: a plain connect to an idle timer emits no effect.
        #expect(AppReducer.reduce(base(.syncing), .ble(.value(.autoOff, 0))).1.isEmpty)
    }

    @Test func reReadOfARunningTimerKeepsTheChosenDuration() {
        var start = base(.connected)
        start.autoOffMinutes = 15
        start.autoOffPick = 15
        let (s, effects) = AppReducer.reduce(start, .ble(.value(.autoOff, 13)))
        #expect(s.autoOffMinutes == 13)
        #expect(s.autoOffPick == 15)
        #expect(effects == [.syncAutoOff(minutes: 13)])
    }

    @Test func staleReadDoesNotClobberATimerBeingWritten() {
        var start = base(.connected)
        start.autoOffMinutes = 30
        start.autoOffPick = 30
        start.pending[.autoOff] = WriteToken(raw: 1)
        let (s, effects) = AppReducer.reduce(start, .ble(.value(.autoOff, 0)))
        #expect(s.autoOffMinutes == 30)
        #expect(effects.isEmpty)
    }

    @Test func localExpiryShowsOffAndClearsTheTimer() {
        var start = base(.connected)
        start.control = .loop
        start.autoOffMinutes = 5
        start.autoOffPick = 5
        let (s, effects) = AppReducer.reduce(start, .timer(.autoOffExpired))
        #expect(s.control == .off)
        #expect(s.controlBeforeOff == .loop)
        #expect(s.autoOffMinutes == 0)
        #expect(s.autoOffPick == nil)
        #expect(sends(effects).isEmpty)             // the stick turns itself off; no write
        // The stick's own notify then lands on a state that is already off.
        let (after, _) = AppReducer.reduce(s, .ble(.value(.control, 4)))
        #expect(after.control == .off)
        #expect(after.controlBeforeOff == .loop)
    }

    @Test func expiryIsIgnoredWithoutALinkOrATimer() {
        var unarmed = base(.connected)
        unarmed.control = .loop
        #expect(AppReducer.reduce(unarmed, .timer(.autoOffExpired)).0.control == .loop)
        var blind = base(.reconnecting(attempt: 1))
        blind.control = .loop
        blind.autoOffMinutes = 5
        #expect(AppReducer.reduce(blind, .timer(.autoOffExpired)).0.control == .loop)
    }

    @Test func failedTimerWriteAsksTheStickRatherThanGuessing() {
        var start = base(.connected)
        start.autoOffMinutes = 5
        start.autoOffPick = 5
        start.lastConfirmed[.autoOff] = 30          // minutes left when last read: long out of date
        start.pending[.autoOff] = WriteToken(raw: 9)
        let (s, effects) = AppReducer.reduce(start, .ble(.writeFailed(.autoOff, token: WriteToken(raw: 9))))
        #expect(s.autoOffMinutes == 0)
        #expect(s.autoOffPick == nil)
        #expect(s.lastError == .writeFailed(.autoOff))
        #expect(effects.contains(.cancelAutoOff))
        #expect(sends(effects) == [.read(.autoOff)])
    }

    /// Off and the timer are things seen over the link. When it drops they are not held on
    /// screen; the next connect reads them back.
    @Test func disconnectForgetsPowerStateItCanNoLongerSee() {
        var start = base(.connected)
        start.control = .off
        start.controlBeforeOff = .idle
        let (s, _) = AppReducer.reduce(start, .ble(.disconnected(reason: nil)))
        #expect(s.control == .idle)

        var timed = base(.connected)
        timed.autoOffMinutes = 10
        timed.autoOffPick = 10
        let (out, effects) = AppReducer.reduce(timed, .ble(.disconnected(reason: nil)))
        #expect(out.autoOffMinutes == 0)
        #expect(out.autoOffPick == nil)
        #expect(effects.contains(.cancelAutoOff))
    }

    @Test func powerNeedsAConnectedStickWithTheTimerCharacteristic() {
        #expect(base(.connected).canPower)
        #expect(!base(.idle).canPower)
        #expect(!base(.syncing).canPower)
        var old = base(.connected)
        old.unsupportedParams = [.autoOff]
        #expect(!old.canPower)
    }
}

@MainActor
@Suite struct PowerControllerTests {

    /// A clock the test moves by hand, for the countdown deadline.
    private final class Clock {
        var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private struct Rig {
        let c: TempoController
        let fake: FakeTransport
        let scheduler: ManualScheduler
        let clock: Clock
    }

    private func connect(_ scenario: FakeTransport.Scenario = .normal,
                         deviceControl: Control = .loop, deviceAutoOff: Int = 0) async -> Rig {
        let fake = FakeTransport(scenario: scenario, deviceControl: deviceControl, deviceAutoOff: deviceAutoOff)
        let scheduler = ManualScheduler()
        let clock = Clock()
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true, now: { clock.date })
        c.beginScan()
        await drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await drain(c) { c.state.connection == .connected }
        return Rig(c: c, fake: fake, scheduler: scheduler, clock: clock)
    }

    private func drain(_ c: TempoController, max: Int = 80, until cond: () -> Bool) async {
        var i = 0
        while !cond() && i < max { await c.processNextEvent(); i += 1 }
    }

    /// Pump until a `readActiveState` issued by `activate` / `resetToDefaults` has fully landed.
    /// Both clear `lastConfirmed` first, and the last value the read-back delivers is the final
    /// per-mode characteristic.
    private func drainReadBack(_ c: TempoController) async {
        await drain(c, max: 400) { c.state.lastConfirmed[Param.perModeParams.last!] != nil }
    }

    private func settle(_ n: Int = 12) async { for _ in 0..<n { await Task.yield() } }

    private func writeTrace(_ cmds: ArraySlice<BLECommand>) -> [String] {
        cmds.compactMap { cmd in
            if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }
            return nil
        }
    }

    // MARK: Off / on

    @Test func turnOffWritesFourAndTurnOnRestoresWhatWasRunning() async {
        let r = await connect()
        r.c.setControl(.preview)
        let start = r.fake.receivedCommands.count
        r.c.setPower(false)
        #expect(r.c.state.control == .off)
        r.c.setPower(true)
        #expect(r.c.state.control == .preview)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["control:4", "control:3"])
    }

    @Test func turnOnAfterStopReturnsToStop() async {
        let r = await connect()
        r.c.setControl(.idle)
        r.c.setPower(false)
        r.c.setPower(true)
        #expect(r.c.state.control == .idle)
    }

    @Test func powerIntentsAreIdempotent() async {
        let r = await connect()
        let start = r.fake.receivedCommands.count
        r.c.setPower(true)                          // already on
        #expect(writeTrace(r.fake.receivedCommands[start...]).isEmpty)
        r.c.setPower(false)
        r.c.setPower(false)                         // already off: must not forget what was running
        r.c.setPower(true)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["control:4", "control:1"])
    }

    @Test func offThroughTheTransportIntentTakesThePowerPath() async {
        let r = await connect()
        r.c.setControl(.idle)
        r.c.setControl(.off)
        #expect(r.c.state.control == .off)
        #expect(r.c.state.controlBeforeOff == .idle)
    }

    /// Connecting to a stick that was turned off earlier: nothing the app does on connect (the
    /// read-back, seeding the library from it) may write `control`.
    @Test func connectingToAnOffStickDoesNotWakeIt() async {
        let r = await connect(deviceControl: .off)
        #expect(r.c.state.control == .off)
        #expect(!writeTrace(r.fake.receivedCommands[...]).contains { $0.hasPrefix("control:") })
        // Unknown what it was doing before, so turning it on runs it.
        r.c.setPower(true)
        #expect(r.c.state.control == .loop)
        #expect(writeTrace(r.fake.receivedCommands[...]).filter { $0.hasPrefix("control:") } == ["control:1"])
    }

    @Test func everyOtherStateOnConnectIsLeftAsFound() async {
        for control in [Control.idle, .loop, .preview] {
            let r = await connect(deviceControl: control)
            #expect(r.c.state.control == control)
            #expect(!writeTrace(r.fake.receivedCommands[...]).contains { $0.hasPrefix("control:") })
        }
    }

    /// Dragging reach normally nudges the stick into preview and restores it afterwards. Both of
    /// those are control writes, and either would turn an off stick back on.
    @Test func reachDragWhileOffSetsReachWithoutWakingTheStick() async {
        let r = await connect()
        r.c.setPower(false)
        let start = r.fake.receivedCommands.count
        r.c.beginReachPreview()
        #expect(r.c.state.reachDragActive)
        #expect(!r.c.state.previewActive)
        r.c.updateReach(40)
        r.c.endReachPreview()
        await settle()
        let trace = writeTrace(r.fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("control:") })
        #expect(trace.contains("reachLeds:40"))     // the edit itself still reaches the stick
        #expect(r.c.state.control == .off)
        #expect(!r.c.state.reachDragActive)
    }

    @Test func stickTurningItselfOffMidDragIsNotWokenByTheRestore() async {
        let r = await connect()
        r.c.setControl(.idle)
        r.c.beginReachPreview()                     // holds the stick in preview
        r.c.updateReach(40)
        r.fake.expireAutoOff()
        await drain(r.c) { r.c.state.control == .off }
        let start = r.fake.receivedCommands.count
        r.c.endReachPreview()
        #expect(!writeTrace(r.fake.receivedCommands[start...]).contains { $0.hasPrefix("control:") })
        #expect(r.c.state.control == .off)
        // It returns to what the drag interrupted, not to the drag's own preview.
        r.c.setPower(true)
        #expect(r.c.state.control == .idle)
    }

    @Test func loadingAConfigurationOrResettingNeverTouchesPower() async {
        let r = await connect()
        r.c.setPower(false)
        let id = r.c.addConfiguration(mode: .full)
        let start = r.fake.receivedCommands.count
        r.c.activate(id)
        r.c.resetToDefaults()
        let trace = writeTrace(r.fake.receivedCommands[start...])
        #expect(!trace.contains { $0.hasPrefix("control:") || $0.hasPrefix("autoOff:") })
        await drainReadBack(r.c)
        #expect(r.c.state.control == .off, "the read-back after loading a configuration woke the display")
    }

    // MARK: Auto-off timer

    @Test func pickingADurationWritesItAndStartsTheCountdown() async {
        let r = await connect()
        let start = r.fake.receivedCommands.count
        r.c.toggleAutoOff(minutes: 15)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["autoOff:15"])
        #expect(r.c.state.autoOffMinutes == 15)
        #expect(r.c.state.autoOffPick == 15)
        #expect(r.c.autoOffDeadline == r.clock.date.addingTimeInterval(15 * 60))
        await drain(r.c) { r.c.state.pending[.autoOff] == nil }
        #expect(r.c.state.lastConfirmed[.autoOff] == 15)
    }

    @Test func pickingTheRunningDurationAgainCancelsIt() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 10)
        let start = r.fake.receivedCommands.count
        r.c.toggleAutoOff(minutes: 10)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["autoOff:0"])
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.state.autoOffPick == nil)
        #expect(r.c.autoOffDeadline == nil)
    }

    @Test func pickingADifferentDurationReplacesTheTimer() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 10)
        r.c.toggleAutoOff(minutes: 30)
        #expect(r.c.state.autoOffPick == 30)
        #expect(r.c.autoOffDeadline == r.clock.date.addingTimeInterval(30 * 60))
    }

    @Test func customDurationIsClampedToTheFirmwareRange() async {
        let r = await connect()
        let start = r.fake.receivedCommands.count
        r.c.setAutoOff(minutes: 9_999)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["autoOff:600"])
        #expect(r.c.state.autoOffPick == 600)
    }

    @Test func cancelWritesZero() async {
        let r = await connect()
        r.c.setAutoOff(minutes: 25)
        let start = r.fake.receivedCommands.count
        r.c.setAutoOff(minutes: 0)
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["autoOff:0"])
        #expect(r.c.autoOffDeadline == nil)
    }

    @Test func stickExpiryNotifyShowsOffAndClearsTheTimer() async {
        let r = await connect()
        r.c.setControl(.idle)
        r.c.toggleAutoOff(minutes: 5)
        await drain(r.c) { r.c.state.pending[.autoOff] == nil }
        r.fake.expireAutoOff()
        await drain(r.c) { r.c.state.control == .off }
        #expect(r.c.state.control == .off)
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.state.autoOffPick == nil)
        #expect(r.c.autoOffDeadline == nil)
        r.c.setPower(true)
        #expect(r.c.state.control == .idle)         // back to what it was doing when the timer fired
    }

    /// The countdown reaching zero here shows off without waiting for the stick's notify, and
    /// without writing: the stick does this for itself.
    @Test func localCountdownReachingZeroShowsOff() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 5)
        await drain(r.c) { r.c.state.pending[.autoOff] == nil }
        let start = r.fake.receivedCommands.count
        await settle()
        r.scheduler.advance(by: 5 * 60)
        await drain(r.c) { r.c.state.control == .off }
        #expect(r.c.state.control == .off)
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.autoOffDeadline == nil)
        #expect(writeTrace(r.fake.receivedCommands[start...]).isEmpty)
    }

    @Test func turningOffByHandEndsTheTimer() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 30)
        let start = r.fake.receivedCommands.count
        r.c.setPower(false)
        // No separate cancel write: the firmware clears the timer when it is turned off.
        #expect(writeTrace(r.fake.receivedCommands[start...]) == ["control:4"])
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.state.autoOffPick == nil)
        #expect(r.c.autoOffDeadline == nil)
    }

    @Test func timerCannotBeSetWhileTheStickIsOff() async {
        let r = await connect()
        r.c.setPower(false)
        let start = r.fake.receivedCommands.count
        r.c.toggleAutoOff(minutes: 10)
        #expect(writeTrace(r.fake.receivedCommands[start...]).isEmpty)
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.autoOffDeadline == nil)
    }

    @Test func runningTimerIsReadBackOnConnect() async {
        let r = await connect(deviceAutoOff: 12)
        #expect(r.c.state.autoOffMinutes == 12)
        #expect(r.c.state.autoOffPick == nil)
        #expect(r.c.autoOffDeadline == r.clock.date.addingTimeInterval(12 * 60))
        #expect(!writeTrace(r.fake.receivedCommands[...]).contains { $0.hasPrefix("autoOff:") })
    }

    /// Loading a configuration re-reads the stick, which reports whole minutes rounded up. A
    /// countdown already running here must not jump back up to that round minute.
    @Test func reReadingTheStickDoesNotResetARunningCountdown() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 15)
        let deadline = r.c.autoOffDeadline
        await drain(r.c) { r.c.state.pending[.autoOff] == nil }
        r.clock.date.addTimeInterval(20)            // 14:40 left; the stick would report 15
        r.c.activate(r.c.addConfiguration(mode: .putt))
        await drainReadBack(r.c)
        #expect(r.c.autoOffDeadline == deadline)
        #expect(r.c.state.autoOffPick == 15)
    }

    @Test func droppedLinkStopsShowingTheTimer() async {
        let r = await connect()
        r.c.toggleAutoOff(minutes: 10)
        r.fake.dropLink()
        await drain(r.c) { r.c.state.connection != .connected }
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.autoOffDeadline == nil)
    }

    // MARK: Older firmware, and no stick

    @Test func olderFirmwareConnectsWithPowerAndTimerInert() async {
        let r = await connect(.missingAutoOff)
        #expect(r.c.state.connection == .connected, "an older stick must not be rejected as incompatible")
        #expect(r.c.state.unsupportedParams == [.autoOff])
        #expect(!r.c.state.canPower)
        let start = r.fake.receivedCommands.count
        // It reads control 4 as Set point, so "off" must never be sent to it.
        r.c.setPower(false)
        r.c.setControl(.off)
        r.c.toggleAutoOff(minutes: 10)
        #expect(writeTrace(r.fake.receivedCommands[start...]).isEmpty)
        #expect(r.c.state.control == .loop)
        #expect(r.c.state.autoOffMinutes == 0)
        #expect(r.c.autoOffDeadline == nil)
        #expect(r.c.state.lastError == nil)
    }

    @Test func powerAndTimerDoNothingWhileDisconnected() async {
        let r = await connect()
        r.c.disconnect()
        await drain(r.c) { r.c.state.connection != .connected }
        let start = r.fake.receivedCommands.count
        r.c.setPower(false)
        r.c.toggleAutoOff(minutes: 10)
        #expect(writeTrace(r.fake.receivedCommands[start...]).isEmpty)
        #expect(r.c.state.control == .loop, "no claim about a stick that was never told")
        #expect(r.c.autoOffDeadline == nil)
    }
}
