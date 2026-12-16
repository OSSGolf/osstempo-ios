//
//  GreenTests.swift
//  OSSTempoTests
//
//  The green and the personal calibration (osstempo plan "Putt model v2", 3.2, 3.3 and 3.5): the
//  calibration maths, the stored green and the launch that puts it back on the level, and
//  `TempoController.setGreen`, the one path every change takes. Over FakeTransport +
//  ManualScheduler; nothing reads the real clock.
//

import Testing
import Foundation
@testable import OSSTempo

// MARK: - Calibration maths

@Suite struct CalibrationTests {

    private static func calibrate(feet: Double = 10, downswingMs: Int = 317, release: Int = 0,
                                  green: GreenConditions = .default, rollFt: Double) -> PuttDistance.Calibration? {
        PuttDistance.calibrate(feet: feet, downswingMs: downswingMs, release: release, green: green, rollFt: rollFt)
    }

    /// The roll the model predicts for the reach the stick plays: target × (reach / ideal)².
    private static func predictedRoll(feet: Double, green: GreenConditions = .default, downswingMs: Int = 317,
                                      release: Int = 0) -> Double {
        let s = PuttDistance.suggest(feet: feet, downswingMs: downswingMs, release: release, green: green)
        let a = 1.83 * 1.83 / (2 * green.stimp * 0.3048)
        let aEff = max(a + (5.0 / 7.0) * 9.81 * green.slopePct / 100, a / 4)
        let played = Double(s.reach) / s.ideal
        return (feet + green.pastIn / 12 * a / aEff) * played * played
    }

    /// 10 ft on the default green aims for 11 ft (10 + 12 in past); the stick plays 31 of 31.478
    /// LEDs, so a golfer whose stroke is the model's rolls 11 × (31 / 31.478)² = 10.67 ft.
    @Test func aRollTheModelPredictsKeepsTheCalibration() throws {
        let roll = Self.predictedRoll(feet: 10)
        #expect(abs(roll - 10.6686) < 1e-4)
        let same = try #require(Self.calibrate(rollFt: roll))
        #expect(abs(same.cal - 1) < 1e-12 && !same.clamped)
        var calibrated = GreenConditions.default
        calibrated.cal = 1.1                                   // 34.63 LEDs, plays 35
        let kept = try #require(Self.calibrate(green: calibrated, rollFt: Self.predictedRoll(feet: 10, green: calibrated)))
        #expect(abs(kept.cal - 1.1) < 1e-12)
    }

    /// A ball that rolls short needs more backswing: roll goes as the square of the stroke.
    @Test func aShortRollAddsBackswingAndALongOneTakesItAway() throws {
        let s = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0, green: .default)
        let short = try #require(Self.calibrate(rollFt: 9))
        #expect(abs(short.cal - Double(s.reach) / s.ideal * (11.0 / 9).squareRoot()) < 1e-12)
        #expect(abs(short.cal - 1.08876) < 1e-5 && !short.clamped)
        let eightPercent = try #require(Self.calibrate(rollFt: Self.predictedRoll(feet: 10) / (1.08 * 1.08)))
        #expect(abs(eightPercent.cal - 1.08) < 1e-12)
        #expect(try #require(Self.calibrate(rollFt: 13)).cal < 1)
    }

    /// On a slope the roll aimed for is D + past × a / a_eff (the roll past is valued on the level).
    @Test func onASlopeTheTargetIsTheLengthPlusThePastAtTheSlopesDeceleration() throws {
        var uphill = GreenConditions.default
        uphill.slopePct = 2
        let roll = Self.predictedRoll(feet: 15, green: uphill)
        #expect(roll < 15 + 1)                                 // uphill, the ball finishes closer
        let same = try #require(Self.calibrate(feet: 15, green: uphill, rollFt: roll))
        #expect(abs(same.cal - 1) < 1e-12)
    }

    @Test func theRangeHoldsTheCalibrationAndSaysSo() throws {
        let tooShort = try #require(Self.calibrate(rollFt: 1))
        #expect(tooShort.cal == 1.35 && tooShort.clamped)
        let tooLong = try #require(Self.calibrate(rollFt: 150))
        #expect(tooLong.cal == 0.75 && tooLong.clamped)
        let atTheBound = try #require(Self.calibrate(rollFt: Self.predictedRoll(feet: 10) / (1.35 * 1.35)))
        #expect(abs(atTheBound.cal - 1.35) < 1e-12)
        var high = GreenConditions.default
        high.cal = 1.3
        #expect(Self.calibrate(green: high, rollFt: 9) == PuttDistance.Calibration(cal: 1.35, clamped: true))
    }

    @Test func aRollOutsideOneToOneHundredFiftyFeetIsNotOne() {
        for roll in [0, -5, 0.99, 150.01, .nan, .infinity, -.infinity] {
            #expect(Self.calibrate(rollFt: roll) == nil, "roll \(roll)")
        }
        #expect(Self.calibrate(rollFt: 1) != nil && Self.calibrate(rollFt: 150) != nil)
    }
}

// MARK: - The words

@Suite struct GreenCopyTests {

    private static func green(stimp: Double = 10, slopePct: Double = 0, pastIn: Double = 12,
                              cal: Double = 1) -> GreenConditions {
        GreenConditions(stimp: stimp, slopePct: slopePct, pastIn: pastIn, cal: cal)
    }

    @Test func theControlsReadoutsAndSpokenValues() {
        #expect(GreenCopy.stimpText(10) == "Stimp 10")
        #expect(GreenCopy.stimpText(10.5) == "Stimp 10.5")
        #expect(GreenCopy.spokenSpeed(10) == "Stimp 10, medium")
        #expect(GreenCopy.spokenSpeed(8) == "Stimp 8, slow")
        #expect(GreenCopy.spokenSpeed(12) == "Stimp 12, fast")
        #expect(GreenCopy.spokenSpeed(11.5) == "Stimp 11.5")          // no named speed is selected
        #expect(GreenCopy.speedName(11.5) == nil)
        #expect(GreenCopy.slopeText(0) == "Level")
        #expect(GreenCopy.slopeText(2) == "Uphill 2%")
        #expect(GreenCopy.slopeText(-1) == "Downhill 1%")
        #expect(GreenConditions.pastChoices.map(GreenCopy.pastText) == ["At the hole", "6 in", "12 in", "18 in"])
    }

    /// The status lines repeat what differs from the default green; never the calibration.
    @Test func theConditionsInWords() {
        #expect(GreenCopy.words(.default) == "")
        #expect(GreenCopy.words(Self.green(cal: 1.2)) == "")
        #expect(GreenCopy.words(Self.green(stimp: 12, slopePct: -2)) == "Stimp 12, downhill 2%")
        #expect(GreenCopy.words(Self.green(slopePct: 3)) == "Uphill 3%")
        #expect(GreenCopy.words(Self.green(stimp: 8, pastIn: 6)) == "Stimp 8, 6 in past")
        #expect(GreenCopy.words(Self.green(pastIn: 0)) == "At the hole")
    }

    @Test func theSteepNoteNamesTheGreensLimit() {
        #expect(GreenCopy.steepText(Self.green(slopePct: -3)) == nil)              // limit 3.9% at Stimp 10
        #expect(GreenCopy.steepText(Self.green(slopePct: -4))
                == "Steep for this green: past 3.9% downhill the suggested length is less reliable. Treat it as a guide.")
        #expect(GreenCopy.steepText(Self.green(stimp: 14, slopePct: -3))?.contains("past 2.8% downhill") == true)
        #expect(GreenCopy.steepText(Self.green(stimp: 6, slopePct: 4)) == nil)     // uphill is never steep
    }

    @Test func theCalibrationInWords() {
        #expect(GreenCopy.calibrationText(1) == "Your stroke: matches the model")
        #expect(GreenCopy.calibrationText(1.004) == "Your stroke: matches the model")
        #expect(GreenCopy.calibrationText(1.08) == "Your stroke: +8% backswing")
        #expect(GreenCopy.calibrationText(0.92) == "Your stroke: \u{2212}8% backswing")
        #expect(GreenCopy.calibrationText(1.35) == "Your stroke: +35% backswing")
    }

    @Test func thePuttLengthStatusLine() {
        let ten = PuttPreset(feet: 10)
        let s = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0, green: .default)
        #expect(PuttLengthCopy.status(preset: ten, reachLeds: 31, suggestion: s, green: .default) == "Suggested for 10 ft")
        let fast = Self.green(stimp: 12, slopePct: -2, cal: 1.1)
        let sf = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0, green: fast)
        #expect(PuttLengthCopy.status(preset: ten, reachLeds: sf.reach, suggestion: sf, green: fast)
                == "Suggested for 10 ft · Stimp 12, downhill 2%")
        let past = Self.green(pastIn: 18)
        let sp = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0, green: past)
        #expect(PuttLengthCopy.status(preset: ten, reachLeds: sp.reach, suggestion: sp, green: past)
                == "Suggested for 10 ft · 18 in past")
        #expect(PuttLengthCopy.status(preset: ten, reachLeds: 33, suggestion: s, green: .default) == "Not the suggested length")
        let saved = PuttPreset(feet: 10, savedReachLeds: 33)
        #expect(PuttLengthCopy.status(preset: saved, reachLeds: 33, suggestion: s, green: .default)
                == "Your length for 10 ft. It does not change with the green. Suggested here: 22 cm.")
        #expect(PuttLengthCopy.status(preset: saved, reachLeds: 35, suggestion: s, green: .default) == "Not the suggested length")
        #expect(PuttLengthCopy.readout(reachLeds: 23) == "Backswing 16.0 cm")
        #expect(PuttLengthCopy.useSuggested(s) == "Use suggested (22 cm)")
        #expect(PuttLengthCopy.save(reachLeds: 33, preset: ten) == "Save 23 cm for 10 ft")
    }

    /// 60 ft on the default green needs 51.48 cm (74.1 LEDs); the strip's longest is 71 LEDs, 49 cm.
    @Test func theStripLimitIsInlineAndArticleFree() {
        let sixty = PuttPreset(feet: 60)
        let s = PuttDistance.suggest(feet: 60, downswingMs: 317, release: 0, green: .default)
        #expect(PuttLengthCopy.stripLimit(preset: sixty, reachLeds: 71, suggestion: s)
                == "60 ft on this green needs 51 cm. The strip shows its longest, 49 cm: take the putter back past the amber dot.")
        let eight = PuttPreset(feet: 8)
        let slow = PuttDistance.suggest(feet: 8, downswingMs: 900, release: 0, green: .default)
        #expect(PuttLengthCopy.stripLimit(preset: eight, reachLeds: 71, suggestion: slow)?.hasPrefix("8 ft on this green needs") == true)
        #expect(PuttLengthCopy.stripLimit(preset: sixty, reachLeds: 60, suggestion: s) == nil)          // not following
        #expect(PuttLengthCopy.stripLimit(preset: PuttPreset(feet: 60, savedReachLeds: 71), reachLeds: 71, suggestion: s) == nil)
        let ten = PuttDistance.suggest(feet: 10, downswingMs: 317, release: 0, green: .default)
        #expect(PuttLengthCopy.stripLimit(preset: PuttPreset(feet: 10), reachLeds: 31, suggestion: ten) == nil)
    }
}

// MARK: - The calibration sheet

@Suite struct CalibrationEntryTests {

    @Test func theRollIsReadWithTheLocalesDecimalSeparator() {
        let us = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        #expect(CalibrationEntry.number("9.5", locale: us) == 9.5)
        #expect(CalibrationEntry.number(" 12 ", locale: us) == 12)
        #expect(CalibrationEntry.number("9,5", locale: de) == 9.5)
        for junk in ["", "   ", "abc", "9 ft", "9.5.1", "--3"] {
            #expect(CalibrationEntry.number(junk, locale: us) == nil, "'\(junk)'")
        }
    }

    /// Nothing is said for an empty field until Apply; anything that is not a roll says so; a roll
    /// shows the result before it is applied, with the clamp note when the range holds it back.
    @Test func theMessageUnderTheField() {
        #expect(CalibrationEntry.message(for: nil, text: "", insist: false) == "")
        #expect(CalibrationEntry.message(for: nil, text: "", insist: true) == "Enter the roll in feet")
        #expect(CalibrationEntry.message(for: nil, text: "abc", insist: false) == "Enter the roll in feet")
        #expect(CalibrationEntry.message(for: nil, text: "0", insist: false) == "Enter the roll in feet")
        let short = PuttDistance.calibrate(feet: 10, downswingMs: 317, release: 0, green: .default, rollFt: 9)
        #expect(CalibrationEntry.message(for: short, text: "9", insist: false) == "Your stroke: +9% backswing")
        let clamped = PuttDistance.calibrate(feet: 10, downswingMs: 317, release: 0, green: .default, rollFt: 1)
        #expect(CalibrationEntry.message(for: clamped, text: "1", insist: false)
                == "Your stroke: +35% backswing. That is more than calibration can correct. Check the green speed first.")
        #expect(CalibrationEntry.instructions(feet: 10)
                == "On a level part of the green, with no hole in the way, putt the 10 ft length a few times, matching the light. How far did the ball roll, on average?")
    }

    @Test func whyCalibrateIsUnavailable() {
        #expect(GreenCopy.reason(.tooShort) == "Pick 10 ft to calibrate")
        #expect(GreenCopy.reason(.notLevel) == "Set the slope to Level to calibrate")
        #expect(GreenCopy.reason(.notSuggested) == "Calibration uses the suggested length")
        #expect(GreenCopy.reason(.drillRunning) == "Finish the drill first")
    }
}

// MARK: - The stored green, the controller

@MainActor
private final class SilentCues: DrillCues {
    func say(_ text: String) {}
    func stopSpeaking() {}
    func keepAwake(_ on: Bool) {}
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct GreenControllerTests {

    // MARK: Harness

    /// What survives a relaunch: the defaults suite and the configuration library.
    private struct World {
        let defaults: UserDefaults
        let store: FakeConfigurationStore
    }

    /// A fresh install, or one with `configs` stored (on putt model 2) and `active` loaded.
    private func world(_ configs: [Configuration] = [], active: UUID? = nil) -> World {
        let suite = "green-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        if !configs.isEmpty {
            defaults.set(PuttDistance.modelVersion, forKey: TempoController.Keys.puttModelVersion)
            defaults.set(true, forKey: TempoController.Keys.hasSeeded)
        }
        if let active { defaults.set(active.uuidString, forKey: TempoController.Keys.activeConfigID) }
        return World(defaults: defaults, store: FakeConfigurationStore(configs))
    }

    private func launch(_ w: World) -> (TempoController, FakeTransport, ManualScheduler) {
        let fake = FakeTransport()
        let scheduler = ManualScheduler()
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: w.defaults, store: w.store,
                                testMode: true, now: { scheduler.date })
        return (c, fake, scheduler)
    }

    /// Connect and let the active configuration's re-apply (or the first-run seed) land.
    private func connect(_ c: TempoController) async {
        let reapplies = c.activeConfiguration != nil          // a first-run seed issues no read-back
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        if reapplies { await TestSync.drainReadBack(c) }
    }

    private func connected(_ w: World) async -> (TempoController, FakeTransport, ManualScheduler) {
        let (c, fake, sch) = launch(w)
        await connect(c)
        return (c, fake, sch)
    }

    private static func putt(_ back: Int = 670, _ down: Int = 317, reach: Int, name: String = "Putt",
                             sortIndex: Int = 0) -> Configuration {
        Configuration(name: name, mode: .putt, profile: Profile(back, down, reach, 0, 0, 350),
                      global: GlobalSettings(throughMode: 2), sortIndex: sortIndex)
    }

    private static func fullSwing(sortIndex: Int = 1) -> Configuration {
        Configuration(name: "Full swing", mode: .full, profile: .fullDefault, global: GlobalSettings(throughMode: 2),
                      sortIndex: sortIndex)
    }

    private static func green(stimp: Double = 10, slopePct: Double = 0, pastIn: Double = 12,
                              cal: Double = 1) -> GreenConditions {
        GreenConditions(stimp: stimp, slopePct: slopePct, pastIn: pastIn, cal: cal)
    }

    private static func suggested(_ feet: Double, _ green: GreenConditions, downswingMs: Int = 317) -> Int {
        PuttDistance.suggest(feet: feet, downswingMs: downswingMs, release: 0, green: green).reach
    }

    /// The commands sent from `start` on, as "param:value" writes.
    private func writes(_ fake: FakeTransport, from start: Int) -> [String] {
        fake.receivedCommands[start...].compactMap { cmd in
            if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }
            return nil
        }
    }

    private func reachWrites(_ fake: FakeTransport, from start: Int) -> [Int] {
        fake.receivedCommands[start...].compactMap { cmd in
            if case .write(.reachLeds, let v, _) = cmd { return v }
            return nil
        }
    }

    private func preset(_ c: TempoController, _ feet: Double) -> PuttPreset { c.puttPresets.first { $0.feet == feet }! }

    private func drillRig(_ w: World) -> (TempoController, FakeTransport, ManualScheduler, DrillRunner) {
        let (c, fake, sch) = launch(w)
        let runner = DrillRunner(controller: c, scheduler: sch, defaults: w.defaults, cues: SilentCues(),
                                 now: { sch.date })
        return (c, fake, sch, runner)
    }

    // MARK: setGreen

    /// The default green and tempo: 5 ft 23, 10 ft 31; Stimp 12: 21 and 29 (plan 3.1).
    @Test func aFasterGreenMovesAFollowingLengthWithOneWrite() async {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 10).id)
        #expect(c.state.settings.active.reachLeds == 31)
        let start = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12))
        #expect(c.green == Self.green(stimp: 12))
        #expect(c.state.settings.active.reachLeds == 29)
        #expect(writes(fake, from: start) == ["reachLeds:29"])
        #expect(c.isOnSuggestedPuttReach)
        let again = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12))                         // the same green: nothing at all
        #expect(fake.receivedCommands.count == again)
    }

    @Test func inFullSwingItSendsNoWriteAndLeavesTheFullSwingConfigurationAlone() async throws {
        let full = Self.fullSwing()
        let w = world([Self.putt(reach: 23), full], active: full.id)
        let (c, fake, _) = await connected(w)
        #expect(c.state.settings.mode == .full)
        let start = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12))
        #expect(writes(fake, from: start).isEmpty)
        #expect(try #require(c.configurations.first { $0.id == full.id }) == full)
        #expect(c.state.settings.active == full.profile)
    }

    @Test func withAFullSwingConfigurationActiveTheStoredPuttConfigurationFollowsWithNoWrite() async throws {
        let putt = Self.putt(reach: 23), full = Self.fullSwing()
        let w = world([putt, full], active: full.id)
        let (c, fake, _) = await connected(w)
        let saves = w.store.saveCount
        let start = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12))
        #expect(writes(fake, from: start).isEmpty)
        #expect(try #require(c.configurations.first { $0.id == putt.id }).profile.reachLeds == 21)
        #expect(try #require(w.store.saved.first { $0.id == putt.id }).profile.reachLeds == 21)   // saved at once
        #expect(w.store.saveCount == saves + 1)
        // The putt settings the app holds move too: drills and "following" read them.
        #expect(c.state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds == 21)
        #expect(c.isOnSuggestedPuttReach)
    }

    @Test func aSecondPuttConfigurationThatWasFollowingFollowsAndANudgedOneDoesNot() async throws {
        let active = Self.putt(reach: 23)
        let slower = Self.putt(760, 360, reach: Self.suggested(5, .default, downswingMs: 360), name: "Slow", sortIndex: 1)
        let nudged = Self.putt(reach: 25, name: "Nudged", sortIndex: 2)
        let full = Self.fullSwing(sortIndex: 3)
        let w = world([active, slower, nudged, full], active: active.id)
        let (c, fake, _) = await connected(w)
        let start = fake.receivedCommands.count
        let fast = Self.green(stimp: 12)
        c.setGreen(fast)
        func reach(_ config: Configuration) throws -> Int {
            try #require(w.store.saved.first { $0.id == config.id }).profile.reachLeds
        }
        #expect(try reach(active) == 21)
        #expect(try reach(slower) == Self.suggested(5, fast, downswingMs: 360))      // at its own tempo
        #expect(try reach(slower) != slower.profile.reachLeds)
        #expect(try reach(nudged) == 25)
        #expect(try #require(w.store.saved.first { $0.id == full.id }) == full)
        #expect(reachWrites(fake, from: start) == [21])           // only the one on the stick is written
    }

    @Test func aSavedLengthStaysPut() async throws {
        let w = world()
        let (c, fake, _) = await connected(w)                     // seeds Putt + Full swing
        c.selectPuttPreset(preset(c, 10).id)
        c.commit(.reachLeds, 37)
        c.savePuttReachToActivePreset()
        c.flushPendingConfigSave()
        let start = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12, cal: 1.2))
        #expect(c.state.settings.active.reachLeds == 37)
        #expect(reachWrites(fake, from: start).isEmpty)
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == 37)
        #expect(preset(c, 10).savedReachLeds == 37)
        c.selectPuttPreset(preset(c, 5).id)                       // a length with no saved one does follow
        #expect(c.state.settings.active.reachLeds == Self.suggested(5, Self.green(stimp: 12, cal: 1.2)))
    }

    @Test func anUnsavedNudgeStaysPut() async throws {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 10).id)
        c.commit(.reachLeds, 33)                                  // dragged, not saved
        c.flushPendingConfigSave()
        let start = fake.receivedCommands.count
        c.setGreen(Self.green(stimp: 12))
        #expect(c.state.settings.active.reachLeds == 33)
        #expect(reachWrites(fake, from: start).isEmpty)
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == 33)
        #expect(c.puttReachIsUnsaved)
    }

    @Test func disconnectedItMovesTheLengthLocallyAndSendsNothing() async throws {
        let putt = Self.putt(reach: 23)
        let w = world([putt], active: putt.id)
        let (c, fake, _) = launch(w)
        c.setGreen(Self.green(stimp: 12))
        #expect(c.state.settings.active.reachLeds == 21)
        #expect(writes(fake, from: 0).isEmpty)
        #expect(try #require(w.store.saved.first).profile.reachLeds == 21)
        await connect(c)                                          // and it reaches the stick on connect
        #expect(c.state.settings.active.reachLeds == 21)
    }

    /// Eight quick taps from Stimp 10 to 14 on a 30 ft putt: one write each time the LED count
    /// changes, none for a tap that leaves it where it was.
    @Test func quickTapsWriteAtMostOncePerLEDChange() async {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 30).id)
        let start = fake.receivedCommands.count
        var expected: [Int] = []
        var shown = c.state.settings.active.reachLeds
        for tap in 1...8 {
            var g = c.green
            g.stimp += 0.5
            c.setGreen(g)
            let reach = Self.suggested(30, Self.green(stimp: 10 + 0.5 * Double(tap)))
            if reach != shown { expected.append(reach); shown = reach }
        }
        #expect(c.green.stimp == 14)
        let sent = reachWrites(fake, from: start)
        #expect(sent == expected)
        #expect(sent.count < 8)                                   // some taps did not move it a whole LED
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $0 != $1 })
    }

    // MARK: A followed putt length changed while the stick is in full swing (owed)

    /// A full-swing configuration active on a connected stick, the putt settings on 5 ft.
    private func connectedInFullSwing() async -> (TempoController, FakeTransport, World) {
        let full = Self.fullSwing()
        let w = world([Self.putt(reach: 23), full], active: full.id)
        let (c, fake, _) = await connected(w)
        #expect(c.state.settings.mode == .full)
        #expect(c.state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds == 23)
        return (c, fake, w)
    }

    /// Switch to putt, run `meanwhile` before the read-back is processed, and let the read-back (and
    /// any write it leads to) land and be acknowledged. The stick's putt `aim2When`, the read-back's
    /// last value, is first set to one the app does not hold, so its arrival marks the end.
    private func switchToPutt(_ c: TempoController, _ fake: FakeTransport, meanwhile: () -> Void = {}) async {
        let marker = (c.state.settings.profiles[Int(Mode.putt.rawValue)].aim2When + 1) % 4
        fake.setStored(.aim2When, marker, for: .putt)
        c.setMode(.putt)
        meanwhile()
        await TestSync.drain(c) { c.state.settings.active.aim2When == marker }
        await TestSync.drain(c) { c.state.pending.isEmpty }
    }

    /// Review finding 2: the stick still held the old putt length, and the read-back at the mode
    /// switch replaced the followed one with it. The length is written instead, for the suggestion
    /// at the tempo the stick just reported.
    @Test func aGreenChangeInFullSwingReachesTheStickAtTheNextSwitchToPutt() async throws {
        let (c, fake, _) = await connectedInFullSwing()
        fake.setStored(.backswingMs, 800, for: .putt)             // a tempo set from elsewhere
        fake.setStored(.downswingMs, 400, for: .putt)
        let fast = Self.green(stimp: 12)
        c.setGreen(fast)
        #expect(c.state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds == 21)
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake)
        let expected = Self.suggested(5, fast, downswingMs: 400)
        #expect(expected != 23 && expected != 21)
        #expect(c.state.settings.active.downswingMs == 400)
        #expect(reachWrites(fake, from: start) == [expected])
        #expect(c.state.settings.active.reachLeds == expected)
        #expect(c.isOnSuggestedPuttReach)
        let preset = try #require(c.activePuttPreset)
        #expect(PuttLengthCopy.status(preset: preset, reachLeds: c.state.settings.active.reachLeds,
                                      suggestion: c.puttSuggestion(for: preset), green: c.green)
                == "Suggested for 5 ft · Stimp 12")
        // Written once: the next switch back to putt reads it and writes nothing.
        let again = fake.receivedCommands.count
        c.setMode(.full)
        await switchToPutt(c, fake)
        #expect(reachWrites(fake, from: again).isEmpty)
        #expect(c.state.settings.active.reachLeds == expected)
    }

    /// Nothing is owed for a change made with no stick connected: the stick wins at connect. Its own
    /// length then shows truthfully as not the suggestion, with the suggestion offered.
    @Test func aChangeMadeDisconnectedIsNotOwedAndTheSticksLengthShowsAsItsOwn() async throws {
        let full = Self.fullSwing()
        let w = world([Self.putt(reach: 23), full], active: full.id)
        let (c, fake, _) = launch(w)
        c.setGreen(Self.green(stimp: 12))
        #expect(c.state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds == 21)
        await connect(c)
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake)
        #expect(reachWrites(fake, from: start).isEmpty)
        #expect(c.state.settings.active.reachLeds == 23)
        #expect(!c.isOnSuggestedPuttReach)
        #expect(c.puttReachIsUnsaved)
        let preset = try #require(c.activePuttPreset)
        let suggestion = c.puttSuggestion(for: preset)
        #expect(PuttLengthCopy.status(preset: preset, reachLeds: 23, suggestion: suggestion, green: c.green)
                == "Not the suggested length")
        #expect(PuttLengthCopy.useSuggested(suggestion) == "Use suggested (15 cm)")
        c.resetActivePuttPresetToSuggested()                      // and taking it writes the suggestion
        #expect(c.state.settings.active.reachLeds == 21)
        #expect(reachWrites(fake, from: start) == [21])
    }

    @Test func aLengthPickedBeforeTheReadBackWinsOverTheOwedLength() async {
        let (c, fake, _) = await connectedInFullSwing()
        let fast = Self.green(stimp: 12)
        c.setGreen(fast)
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake) { c.selectPuttPreset(preset(c, 10).id) }
        #expect(reachWrites(fake, from: start) == [Self.suggested(10, fast)])
        #expect(c.state.settings.active.reachLeds == Self.suggested(10, fast))
    }

    @Test func aReachSetByHandBeforeTheReadBackWinsOverTheOwedLength() async {
        let (c, fake, _) = await connectedInFullSwing()
        c.setGreen(Self.green(stimp: 12))
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake) { c.commit(.reachLeds, 30) }
        #expect(reachWrites(fake, from: start) == [30])
        #expect(c.state.settings.active.reachLeds == 30)
    }

    @Test func aDisconnectDropsWhatIsOwed() async {
        let (c, fake, _) = await connectedInFullSwing()
        c.setGreen(Self.green(stimp: 12))
        c.disconnect()
        await connect(c)
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake)
        #expect(reachWrites(fake, from: start).isEmpty)
        #expect(c.state.settings.active.reachLeds == 23)
    }

    @Test func nothingOwedIsWrittenWhileADrillRuns() async {
        let (c, fake, _) = await connectedInFullSwing()
        c.setGreen(Self.green(stimp: 12))
        _ = c.beginDrill()
        let start = fake.receivedCommands.count
        await switchToPutt(c, fake)
        #expect(reachWrites(fake, from: start).isEmpty)
        #expect(c.state.settings.active.reachLeds == 23)
    }

    // MARK: The stored green

    @Test func theGreenSurvivesARelaunch() throws {
        let w = world()
        let (first, _, _) = launch(w)
        let chosen = Self.green(stimp: 11.5, pastIn: 6, cal: 1.08)
        first.setGreen(chosen)
        let data = try #require(w.defaults.data(forKey: "greenConditions.v1"))
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["stimp", "slopePct", "pastIn", "cal"])
        let (second, _, _) = launch(w)
        #expect(second.green == chosen)
        // and the putt it opens on is that green's 5 ft suggestion, before any stick says otherwise
        #expect(second.state.settings.active.reachLeds == Self.suggested(5, chosen))
        #expect(second.isOnSuggestedPuttReach)
    }

    @Test func aCorruptOrOutOfRangeStoredGreenIsClamped() {
        let w = world()
        func stored(_ json: String) -> GreenConditions {
            w.defaults.set(Data(json.utf8), forKey: "greenConditions.v1")
            return launch(w).0.green
        }
        #expect(stored(#"{"stimp":99,"slopePct":0,"pastIn":40,"cal":0.1}"#) == Self.green(stimp: 14, pastIn: 18, cal: 0.75))
        #expect(stored(#"{"stimp":10.3,"pastIn":"far","cal":1.07}"#) == Self.green(stimp: 10.5, cal: 1.07))
        #expect(stored(#"{"stimp":2}"#) == Self.green(stimp: 6))
        #expect(stored("not json") == .default)
        #expect(stored("[]") == .default)
        w.defaults.set(5, forKey: "greenConditions.v1")         // not even data
        #expect(launch(w).0.green == .default)
    }

    /// A slope left from last time cannot shorten every putt: the launch puts the green back on the
    /// level, and a length that followed the slope follows the level again.
    @Test func theSlopeIsLevelAfterARelaunchAndALengthThatFollowedItFollowsTheLevel() async throws {
        let w = world()
        let (first, _, _) = await connected(w)                    // seeds Putt + Full swing, 5 ft
        let uphill = Self.green(stimp: 12, slopePct: 2)
        first.setGreen(uphill)
        let followed = Self.suggested(5, uphill)
        #expect(first.state.settings.active.reachLeds == followed)
        first.stop()
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == followed)

        let (second, _, _) = await connected(w)
        #expect(second.green == Self.green(stimp: 12))
        #expect(second.green.slopePct == 0)
        let level = Self.suggested(5, Self.green(stimp: 12))
        #expect(level != followed)
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == level)
        #expect(second.state.settings.active.reachLeds == level)
        #expect(second.isOnSuggestedPuttReach)
        let preset = try #require(second.activePuttPreset)
        #expect(PuttLengthCopy.status(preset: preset, reachLeds: second.state.settings.active.reachLeds,
                                      suggestion: second.puttSuggestion(for: preset), green: .default) == "Suggested for 5 ft")
        #expect(PuttLengthCopy.status(preset: preset, reachLeds: second.state.settings.active.reachLeds,
                                      suggestion: second.puttSuggestion(for: preset), green: second.green)
                == "Suggested for 5 ft · Stimp 12")
        let data = try #require(w.defaults.data(forKey: "greenConditions.v1"))
        #expect(try JSONDecoder().decode(GreenConditions.self, from: data).slopePct == 0)
    }

    // MARK: The standard lengths are stored from the first launch

    /// A golfer who only ever tapped the standard chips: the list is stored at the first launch, so
    /// the active length's id still means 10 ft at the next one.
    @Test func aRelaunchOnTenFeetStaysOnTenFeet() async throws {
        let w = world()
        let (first, _, _) = await connected(w)                    // seeds Putt + Full swing
        let ids = first.puttPresets.map(\.id)
        #expect(w.defaults.data(forKey: TempoController.Keys.puttPresets) != nil, "stored before any edit")
        first.selectPuttPreset(preset(first, 10).id)
        #expect(first.state.settings.active.reachLeds == 31)
        first.stop()

        let (second, _, _) = launch(w)
        #expect(second.puttPresets.map(\.id) == ids)
        #expect(second.activePuttPreset?.feet == 10)
        #expect(second.state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds == 31)
        await connect(second)
        #expect(second.state.settings.active.reachLeds == 31)
        #expect(second.isOnSuggestedPuttReach)
        second.stop()
    }

    /// Review finding 1: the launch's return to Level judged a sloped 10 ft against 5 ft, so the
    /// downhill length survived the relaunch as "Not the suggested length".
    @Test func aRelaunchAfterASlopeOnTenFeetReturnsToTheLevelTenFeetSuggestion() async throws {
        let w = world()
        let (first, _, _) = await connected(w)
        first.selectPuttPreset(preset(first, 10).id)
        let downhill = Self.green(slopePct: -2)
        first.setGreen(downhill)
        #expect(first.state.settings.active.reachLeds == Self.suggested(10, downhill))
        #expect(Self.suggested(10, downhill) != 31)
        first.stop()

        let (second, _, _) = await connected(w)
        #expect(second.green == .default)
        #expect(second.activePuttPreset?.feet == 10)
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == 31)
        #expect(second.state.settings.active.reachLeds == 31)
        let preset = try #require(second.activePuttPreset)
        #expect(PuttLengthCopy.status(preset: preset, reachLeds: second.state.settings.active.reachLeds,
                                      suggestion: second.puttSuggestion(for: preset), green: second.green)
                == "Suggested for 10 ft")
        second.stop()
    }

    /// The same inference on model 2, for a stored list whose active id is lost on a later launch:
    /// the length is read off the active putt configuration on the stored green before the return
    /// to Level, which then moves it.
    @Test func aLostActiveLengthIsInferredOnTheStoredGreenBeforeTheReturnToLevel() throws {
        let sloped = Self.green(stimp: 12, slopePct: -2)
        let putt = Self.putt(reach: Self.suggested(15, sloped))
        let w = world([putt], active: putt.id)
        w.defaults.set(try JSONEncoder().encode(PuttDistance.standardPresets()), forKey: TempoController.Keys.puttPresets)
        w.defaults.set(UUID().uuidString, forKey: TempoController.Keys.activePuttPresetID)   // matches nothing
        w.defaults.set(try JSONEncoder().encode(sloped), forKey: TempoController.Keys.greenConditions)
        let (c, _, _) = launch(w)
        #expect(c.activePuttPreset?.feet == 15)
        #expect(w.defaults.string(forKey: TempoController.Keys.activePuttPresetID) == c.activePuttPresetID?.uuidString)
        #expect(c.configurations[0].profile.reachLeds == Self.suggested(15, Self.green(stimp: 12)))
        c.stop()
    }

    // MARK: Calibration

    @Test func calibrateIsNotOfferedWithASavedLengthBelowEightFeetOnASlopeOrDuringADrill() async {
        let w = world()
        let (c, _, _, runner) = drillRig(w)
        await connect(c)
        #expect(c.calibrationBlock == .tooShort)                  // 5 ft
        c.selectPuttPreset(preset(c, 10).id)
        #expect(c.calibrationBlock == nil)
        c.commit(.reachLeds, 33)
        #expect(c.calibrationBlock == .notSuggested)              // a nudge
        c.savePuttReachToActivePreset()
        #expect(c.calibrationBlock == .notSuggested)              // a saved length
        #expect(c.calibration(rollFt: 10) == nil)
        c.resetActivePuttPresetToSuggested()
        #expect(c.calibrationBlock == nil)
        c.setGreen(Self.green(slopePct: -1))
        #expect(c.calibrationBlock == .notLevel)
        #expect(c.calibration(rollFt: 10) == nil)
        c.setGreen(.default)
        c.addPuttPreset(feet: 7.5)
        #expect(c.calibrationBlock == .tooShort)
        c.addPuttPreset(feet: 8)
        #expect(c.calibrationBlock == nil)                        // the shortest length offered
        runner.start()
        #expect(c.calibrationBlock == .drillRunning)
        #expect(c.calibration(rollFt: 10) == nil)
        runner.end()
        #expect(c.calibrationBlock == nil)
    }

    @Test func applyingACalibrationMovesAFollowingLengthWithOneCommitAndLeavesASavedOne() async throws {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 15).id)
        c.commit(.reachLeds, 44); c.savePuttReachToActivePreset()
        c.selectPuttPreset(preset(c, 10).id)
        let start = fake.receivedCommands.count
        let result = try #require(c.applyCalibration(rollFt: 9))
        #expect(abs(result.cal - 1.08876) < 1e-5 && !result.clamped)
        #expect(c.green == Self.green(cal: result.cal))
        let reach = Self.suggested(10, Self.green(cal: result.cal))
        #expect(reach == 34)
        #expect(writes(fake, from: start) == ["reachLeds:34"])
        #expect(w.store.saved.first { $0.mode == .putt }?.profile.reachLeds == 34)
        #expect(preset(c, 15).savedReachLeds == 44)
        c.selectPuttPreset(preset(c, 15).id)
        #expect(c.state.settings.active.reachLeds == 44)
    }

    @Test func aClampedCalibrationAppliesTheBound() async throws {
        let w = world()
        let (c, _, _) = await connected(w)
        c.selectPuttPreset(preset(c, 10).id)
        let result = try #require(c.applyCalibration(rollFt: 1))
        #expect(result == PuttDistance.Calibration(cal: 1.35, clamped: true))
        #expect(c.green.cal == 1.35)
    }

    @Test func resetReturnsToOneAndFollowsAgain() async throws {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 10).id)
        try #require(c.applyCalibration(rollFt: 9) != nil)
        #expect(c.state.settings.active.reachLeds == 34)
        let start = fake.receivedCommands.count
        c.resetCalibration()
        #expect(c.green.cal == 1)
        #expect(c.state.settings.active.reachLeds == 31)
        #expect(writes(fake, from: start) == ["reachLeds:31"])
        #expect(c.isOnSuggestedPuttReach)
    }

    @Test func anInvalidRollChangesNothing() async {
        let w = world()
        let (c, fake, _) = await connected(w)
        c.selectPuttPreset(preset(c, 10).id)
        let start = fake.receivedCommands.count
        for roll in [0, -3, 0.5, 151, .nan, .infinity] {
            #expect(c.applyCalibration(rollFt: roll) == nil, "roll \(roll)")
        }
        #expect(c.green == .default)
        #expect(w.defaults.data(forKey: "greenConditions.v1") == nil)
        #expect(fake.receivedCommands.count == start)
    }

    // MARK: Drills

    @Test func theGreenIsLockedFromStartToCloseOfADrill() async {
        let w = world()
        let (c, fake, sch, runner) = drillRig(w)
        runner.edit { $0 = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 1)], rounds: 1, shuffle: false, breakSeconds: 0) }
        #expect(!c.isDrillActive)
        runner.start()
        #expect(c.isDrillActive)
        c.setGreen(Self.green(stimp: 12))
        #expect(c.green == .default)
        runner.pause()
        #expect(c.isDrillActive)
        c.resetCalibration(); c.setGreen(Self.green(pastIn: 0))
        #expect(c.green == .default)
        runner.resume()
        await TestSync.fire(sch, .drillWait)                      // the putt is played (offline: timed here)
        await TestSync.fire(sch, .drillStroke)
        await TestSync.until("the drill to finish") { runner.run?.phase == .done }
        #expect(c.isDrillActive)                                  // the finished screen still holds it
        c.setGreen(Self.green(stimp: 12))
        #expect(c.green == .default)
        #expect(w.defaults.data(forKey: "greenConditions.v1") == nil)
        #expect(!fake.receivedCommands.contains { if case .write = $0 { return true } else { return false } })
        runner.end()
        #expect(!c.isDrillActive)
        c.setGreen(Self.green(stimp: 12))
        #expect(c.green == Self.green(stimp: 12))
    }

    /// 30 ft plays a capped tour finish, so its stroke time, and the drill's, depend on the reach.
    @Test func drillReachesAndTheTimeEstimateFollowTheGreen() async {
        let w = world()
        let (c, fake, _, runner) = drillRig(w)
        await connect(c)
        let drill = Drill(name: "t", sets: [DrillSet(feet: 10, reps: 1), DrillSet(feet: 30, reps: 2)],
                          rounds: 1, shuffle: false, breakSeconds: 0)
        runner.edit { $0 = drill }
        let tempo = DrillTempo.auto.resolved(feet: 30, mine: runner.ownTempo)
        let before = runner.estimatedDuration(of: runner.library.current)
        let slow = Self.green(stimp: 8)
        c.setGreen(slow)
        #expect(c.drillReach(feet: 30, downswingMs: tempo.downswingMs) == Self.suggested(30, slow, downswingMs: tempo.downswingMs))
        #expect(c.drillReach(feet: 30, downswingMs: tempo.downswingMs) != Self.suggested(30, .default, downswingMs: tempo.downswingMs))
        #expect(runner.estimatedDuration(of: runner.library.current) != before)
        let ten = DrillTempo.auto.resolved(feet: 10, mine: runner.ownTempo)
        let start = fake.receivedCommands.count
        runner.start()                                            // the first putt's Set point
        #expect(reachWrites(fake, from: start) == [Self.suggested(10, slow, downswingMs: ten.downswingMs)])
        runner.end()
    }

    @Test func theTrainingBackswingLineIsEachDistanceOnTheGreen() async {
        let w = world()
        let (c, _, _, runner) = drillRig(w)
        let drill = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 2), DrillSet(feet: 10, reps: 1, tempo: .mine),
                                            DrillSet(feet: 3, reps: 1), DrillSet(feet: 60, reps: 1, tempo: .mine)],
                          rounds: 1, shuffle: false, breakSeconds: 0)
        func cm(_ feet: Double, _ down: Int) -> Int {
            Int((Double(c.drillReach(feet: feet, downswingMs: down)) * StrokeKinematics.cmPerLed).rounded())
        }
        let three = DrillTempo.auto.resolved(feet: 3, mine: runner.ownTempo).downswingMs
        #expect(runner.backswingLine(of: drill)
                == "Backswing: 3 ft \(cm(3, three)) cm · 10 ft \(cm(10, 317)) cm · 60 ft 49 cm (strip limit)")
        c.setGreen(Self.green(stimp: 12))
        #expect(runner.backswingLine(of: drill).contains("10 ft \(Int((29 * StrokeKinematics.cmPerLed).rounded())) cm"))
    }
}
