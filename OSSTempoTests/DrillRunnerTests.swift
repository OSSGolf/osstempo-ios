//
//  DrillRunnerTests.swift
//  OSSTempoTests
//
//  The drill runner over FakeTransport + ManualScheduler: putts advance on the stick's own
//  "stroke done" report, a change of distance carries on by itself (no tap), the strip shows the
//  next putt's Set point between putts, each putt plays its distance's tempo, and a drill hands the
//  stick back to the saved setup.
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
private final class RecordingCues: DrillCues {
    var said: [String] = []
    var awake = false
    func say(_ text: String) { said.append(text) }
    func stopSpeaking() {}
    func keepAwake(_ on: Bool) { awake = on }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct DrillRunnerTests {

    // MARK: Harness

    private struct Rig {
        let controller: TempoController
        let fake: FakeTransport
        let scheduler: ManualScheduler
        let runner: DrillRunner
        let cues: RecordingCues
        let defaults: UserDefaults
    }

    private func makeRig(_ scenario: FakeTransport.Scenario = .normal) -> Rig {
        let fake = FakeTransport(scenario: scenario)
        let scheduler = ManualScheduler()
        let suite = "drill-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        // One virtual clock for timers and dates alike, so a phase's end is exact and moves only
        // with `advance(by:)`.
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true, now: { scheduler.date })
        let cues = RecordingCues()
        let runner = DrillRunner(controller: c, scheduler: scheduler, defaults: defaults, cues: cues,
                                 now: { scheduler.date })
        // A small drill that still changes distance: 3 ft ×2, 5 ft ×1, two rounds, 5 s to move.
        runner.edit {
            $0 = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 2), DrillSet(feet: 5, reps: 1)],
                       rounds: 2, shuffle: false, breakSeconds: 5)
        }
        return Rig(controller: c, fake: fake, scheduler: scheduler, runner: runner, cues: cues, defaults: defaults)
    }

    private func connectedRig(_ scenario: FakeTransport.Scenario = .normal) async -> Rig {
        let rig = makeRig(scenario)
        rig.controller.beginScan()
        await TestSync.drain(rig.controller) { !rig.controller.state.discovered.isEmpty }
        rig.controller.connect(FakeTransport.deviceID)
        await TestSync.drain(rig.controller) { rig.controller.state.connection == .connected }
        return rig
    }

    /// Fire whatever the runner is waiting for (its gap / move wait or offline stroke clock), and wait
    /// until it has acted on it: every such timer moves the drill to another phase or putt.
    /// Returns how far virtual time moved.
    @discardableResult
    private func tick(_ rig: Rig, sourceLocation: SourceLocation = #_sourceLocation) async -> Double {
        let before = (rig.runner.run?.phase, rig.runner.run?.index)
        let step = await TestSync.fire(rig.scheduler, .drillWait, .drillStroke, sourceLocation: sourceLocation)
        await TestSync.until("the drill to move on", sourceLocation: sourceLocation) {
            (rig.runner.run?.phase, rig.runner.run?.index) != before
        }
        return step
    }

    /// The stick finishes the stroke in play and says so on `control`.
    private func strokeDone(_ rig: Rig) async {
        rig.fake.completeStroke()
        await TestSync.drain(rig.controller) { rig.runner.run?.phase != .stroke }
    }

    /// The per-value writes sent since `from`, in order.
    private func writes(_ fake: FakeTransport, from: Int = 0) -> [(Param, Int)] {
        fake.receivedCommands.dropFirst(from).compactMap { if case .write(let p, let v, _) = $0 { return (p, v) }; return nil }
    }

    private static let short = DrillStrokeTempo(backswingMs: 475, downswingMs: 300)   // Scheffler, short putts
    private static let long = DrillStrokeTempo(backswingMs: 640, downswingMs: 320)    // Scheffler, long putts

    /// What the stick was last sent for a putt: backswing, downswing, backswing length.
    private func lastPutt(_ fake: FakeTransport) -> (DrillStrokeTempo, Int)? {
        guard let b = lastWrite(fake, .backswingMs), let d = lastWrite(fake, .downswingMs),
              let r = lastWrite(fake, .reachLeds) else { return nil }
        return (DrillStrokeTempo(backswingMs: b, downswingMs: d), r)
    }

    private func lastWrite(_ fake: FakeTransport, _ param: Param) -> Int? {
        fake.receivedCommands.reversed().lazy.compactMap { cmd -> Int? in
            if case .write(let p, let v, _) = cmd, p == param { return v }
            return nil
        }.first
    }

    // MARK: Tests

    @Test func offlineDrillRunsToTheEndOnTheScreen() async {
        let rig = makeRig()
        rig.runner.start()
        #expect(rig.runner.run?.phase == .move)
        #expect(rig.cues.awake && rig.cues.said == ["3 feet"])
        var steps = 0
        while rig.runner.run?.phase != .done, steps < 50 { await tick(rig); steps += 1 }
        let run = rig.runner.run
        #expect(run?.phase == .done)
        #expect(run?.hit == 6 && run?.skipped == 0 && run?.progress == 1)
        #expect(rig.cues.said == ["3 feet", "5 feet", "3 feet", "5 feet", "Drill complete"])
        #expect(!rig.cues.awake)
        #expect(rig.fake.receivedCommands.allSatisfy { if case .write = $0 { return false }; return true })
    }

    @Test func connectedPuttsAdvanceOnTheSticksReport() async {
        let rig = await connectedRig()
        let reach3 = rig.controller.drillReach(feet: 3, downswingMs: Self.short.downswingMs)
        rig.runner.start()
        // Waiting for the first putt: its Set point is on the stick, at Auto's short-putt tempo.
        #expect(rig.controller.state.control == .preview)
        #expect(lastWrite(rig.fake, .reachLeds) == reach3)
        #expect(lastPutt(rig.fake)?.0 == Self.short)
        await tick(rig)
        #expect(rig.runner.run?.phase == .stroke)
        #expect(lastWrite(rig.fake, .control) == Int(Control.single.rawValue))
        // No clock moves a connected drill on: only the stick's report does.
        rig.scheduler.advance(by: 120)
        await TestSync.quiesce()
        #expect(rig.runner.run?.phase == .stroke && rig.runner.run?.index == 0)
        await strokeDone(rig)
        #expect(rig.runner.run?.phase == .gap && rig.runner.run?.index == 1 && rig.runner.run?.hit == 1)
        #expect(rig.controller.state.control == .preview)       // the next putt's Set point, not an idle dot
    }

    @Test func aNewDistanceCarriesOnByItself() async {
        let rig = await connectedRig()
        let rest = Double(rig.controller.state.settings.global.restMs) / 1000
        rig.runner.start()
        for _ in 0..<2 { await tick(rig); await strokeDone(rig) }   // both 3 ft putts
        let run = rig.runner.run!
        #expect(run.phase == .move && run.putt.feet == 5)
        #expect(lastWrite(rig.fake, .reachLeds) == rig.controller.drillReach(feet: 5, downswingMs: Self.short.downswingMs))
        // The wait is the Rest gap plus the break, and then the putt plays with no tap.
        #expect(run.phaseEndsAt == rig.scheduler.date.addingTimeInterval(rest + 5))
        #expect(abs(await tick(rig) - (rest + 5)) < 1e-9)
        #expect(rig.runner.run?.phase == .stroke && rig.runner.run?.putt.feet == 5)
        #expect(rig.cues.said == ["3 feet", "5 feet"])
    }

    @Test func pauseResumeAndSkip() async {
        let rig = await connectedRig()
        rig.runner.start()
        await tick(rig)                                         // first putt playing
        rig.runner.pause()
        #expect(rig.runner.run?.phase == .paused && rig.controller.state.control == .idle)
        rig.runner.skip()                                       // paused: moves on, stays paused
        #expect(rig.runner.run?.phase == .paused && rig.runner.run?.index == 1 && rig.runner.run?.skipped == 1)
        rig.runner.resume()
        #expect(rig.runner.run?.phase == .gap && rig.controller.state.control == .preview)
        await tick(rig)
        rig.runner.skip()                                       // mid-stroke: the stroke stops, next lined up
        #expect(rig.runner.run?.index == 2 && rig.runner.run?.phase == .move)
        #expect(rig.runner.run?.hit == 0 && rig.runner.run?.skipped == 2)
    }

    @Test func theGolfersOwnTapOrALostLinkPausesTheDrill() async {
        let rig = await connectedRig()
        rig.runner.start()
        await tick(rig)
        rig.controller.setControl(.loop)                        // Run on the transport bar
        #expect(rig.runner.run?.phase == .paused && rig.runner.run?.pauseReason == .userTransport)
        #expect(rig.controller.state.control == .loop)
        rig.runner.resume()
        rig.fake.dropLink()
        await TestSync.drain(rig.controller) { rig.runner.run?.phase == .paused }
        #expect(rig.runner.run?.pauseReason == .linkLost)
    }

    @Test func endHandsTheStickBackToTheSavedSetup() async {
        let rig = await connectedRig()
        let id = rig.controller.addConfiguration(mode: .putt)
        rig.controller.activate(id)
        let saved = rig.controller.configurations.first { $0.id == id }!
        rig.runner.start()
        await tick(rig)
        #expect(lastPutt(rig.fake)?.0 == Self.short)            // the drill's tempo is on the stick
        // The drill's tempo and backswing never leak into the saved configuration.
        #expect(rig.controller.configurations.first { $0.id == id } == saved)
        rig.runner.end()
        #expect(rig.runner.run == nil && !rig.cues.awake)
        #expect(rig.controller.state.control == .idle)
        #expect(lastWrite(rig.fake, .backswingMs) == saved.profile.backswingMs)
        #expect(lastWrite(rig.fake, .downswingMs) == saved.profile.downswingMs)
        #expect(lastWrite(rig.fake, .reachLeds) == saved.profile.reachLeds)
        #expect(rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)] == saved.profile)
        #expect(rig.controller.configurations.first { $0.id == id } == saved)
    }

    @Test func endPutsThePuttSettingsBackUnderAFullSwingSetup() async {
        // A full-swing configuration holds no putt settings, so re-loading it alone would leave the
        // drill's last putt in the stick's putt profile (and in the next drill's "My tempo").
        let rig = await connectedRig()
        let full = rig.controller.configurations.first { $0.mode == .full }!
        rig.controller.activate(full.id)
        // Let the stick's read-back of the full swing land first, so it cannot arrive mid-drill.
        await TestSync.drainReadBack(rig.controller)
        let puttBefore = rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)]
        rig.runner.start()
        #expect(rig.runner.run?.mine == DrillStrokeTempo(backswingMs: puttBefore.backswingMs, downswingMs: puttBefore.downswingMs))
        await tick(rig)
        await strokeDone(rig)
        let mark = rig.fake.receivedCommands.count
        rig.runner.end()
        #expect(rig.controller.state.settings.mode == .full)
        #expect(rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)] == puttBefore)
        #expect(rig.controller.configurations.first { $0.id == full.id } == full)
        // On the stick: the putt values go back while it is in putt mode, then the full swing loads.
        var mode = Mode.putt
        var puttWrites: [Param: Int] = [:]
        for (p, v) in writes(rig.fake, from: mark) {
            if p == .mode || p == .shot { mode = Mode(rawValue: UInt8(v)) ?? mode }   // a current stick hears 001a
            else if mode == .putt { puttWrites[p] = v }
        }
        #expect(puttWrites[.backswingMs] == puttBefore.backswingMs)
        #expect(puttWrites[.downswingMs] == puttBefore.downswingMs)
        #expect(puttWrites[.reachLeds] == puttBefore.reachLeds)
        #expect(lastWrite(rig.fake, .shot) == Int(Mode.full.rawValue))
        #expect(lastWrite(rig.fake, .mode) == nil, "a stick with 001a never hears 000a")
    }

    /// With no configuration, a drill started in the Wedge shot hands the stick back in it: the
    /// last mode the stick hears is the shot.
    @Test func endPutsTheWedgeShotBackWithNoConfiguration() async {
        let rig = await connectedRig()
        for config in rig.controller.configurations {
            rig.controller.deleteConfiguration(config.id)                  // each loads the next one
            if rig.controller.activeConfigID != nil { await TestSync.drainReadBack(rig.controller) }
        }
        #expect(rig.controller.activeConfigID == nil)
        rig.fake.setStored(.aim2When, 2, for: .wedge)                       // so the read-back is seen to land
        rig.controller.setMode(.wedge)
        await TestSync.drain(rig.controller) {
            rig.controller.state.settings.active.aim2When == 2 && rig.controller.state.pending.isEmpty
        }
        rig.runner.start()
        await tick(rig)
        await strokeDone(rig)
        #expect(lastWrite(rig.fake, .shot) == Int(Mode.putt.rawValue), "the drill plays putts")
        rig.runner.end()
        #expect(rig.controller.state.settings.mode == .wedge)
        #expect(lastWrite(rig.fake, .shot) == Int(Mode.wedge.rawValue))
        #expect(lastWrite(rig.fake, .mode) == nil)
    }

    @Test func eachPuttPlaysItsDistancesTempoAndTheLadderSwitchesAtTenFeet() async {
        let rig = await connectedRig()
        let config = rig.controller.activeConfiguration
        let release = rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)].release
        rig.runner.pick(.builtIn(0))
        rig.runner.edit { d in for i in d.sets.indices { d.sets[i].reps = 1 } }   // one putt at 3, 5, 10, 15 ft
        rig.runner.start()
        var seen: [(Double, DrillStrokeTempo, Int)] = []
        var order: [Param] = []
        while let run = rig.runner.run, run.phase != .done {
            let mark = rig.fake.receivedCommands.count
            await tick(rig)                                     // the putt plays
            if let sent = lastPutt(rig.fake) { seen.append((run.putt.feet, sent.0, sent.1)) }
            await strokeDone(rig)                               // and the next one is lined up
            if run.putt.feet == 5 { order = writes(rig.fake, from: mark).map(\.0) }
        }
        #expect(seen.map(\.0) == [3, 5, 10, 15])
        #expect(seen.map(\.1) == [Self.short, Self.short, Self.long, Self.long])
        #expect(seen.map(\.2) == seen.map { rig.controller.drillReach(feet: $0.0, downswingMs: $0.1.downswingMs) })
        // 5 ft to 10 ft: the new tempo goes on before the length it was computed with, then the Set point.
        let after5 = order.filter { $0 != .control }
        #expect(Array(after5.suffix(3)) == [.backswingMs, .downswingMs, .reachLeds])
        #expect(order.last == .control)
        // Exact, not ratio-coupled, and release and the saved setup left alone.
        #expect(rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)].release == release)
        #expect(!writes(rig.fake).contains { $0.0 == .release })
        #expect(rig.controller.activeConfiguration == config)
    }

    @Test func aPresetRowAndMyTempoRowPlayTheirOwnTimes() async {
        let rig = await connectedRig()
        rig.controller.commit(.downswingMs, 300)                // the golfer's own putt: 670 / 300
        let mine = DrillStrokeTempo(backswingMs: 670, downswingMs: 300)
        #expect(rig.controller.ownPuttTempo == mine)
        rig.runner.edit {
            $0 = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 1, tempo: .preset(.roberts)),
                                         DrillSet(feet: 10, reps: 1, tempo: .mine)],
                       rounds: 1, shuffle: false, breakSeconds: 0)
        }
        rig.runner.start()
        #expect(rig.runner.run?.mine == mine)
        #expect(rig.runner.run?.tempoLabel == "Loren Roberts · 977 / 444 ms")
        let roberts = DrillStrokeTempo(backswingMs: 977, downswingMs: 444)
        #expect(lastPutt(rig.fake)?.0 == roberts)
        #expect(lastPutt(rig.fake)?.1 == rig.controller.drillReach(feet: 3, downswingMs: 444))
        await tick(rig)
        await strokeDone(rig)
        #expect(rig.runner.run?.tempoLabel == "My tempo · 670 / 300 ms")
        #expect(lastPutt(rig.fake)?.0 == mine)
        #expect(lastPutt(rig.fake)?.1 == rig.controller.drillReach(feet: 10, downswingMs: 300))
        rig.runner.end()
        #expect(rig.controller.ownPuttTempo == mine)
    }

    @Test func offlineStrokesAreTimedAtThePuttsTempo() async {
        let rig = makeRig()
        rig.runner.edit {
            $0 = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 1, tempo: .preset(.roberts))],
                       rounds: 1, shuffle: false, breakSeconds: 0)
        }
        let roberts = DrillStrokeTempo(backswingMs: 977, downswingMs: 444), own = rig.runner.ownTempo
        let slow = rig.runner.strokeSeconds(roberts, reachLeds: rig.controller.drillReach(feet: 3, downswingMs: 444))
        #expect(slow > rig.runner.strokeSeconds(own, reachLeds: rig.controller.drillReach(feet: 3, downswingMs: own.downswingMs)))
        rig.runner.start()
        await tick(rig)
        #expect(rig.runner.run?.phase == .stroke)
        // The stroke clock must be running before time moves, or the advance would miss it.
        await TestSync.until("the offline stroke clock") { rig.scheduler.remaining([.drillStroke]) != nil }
        #expect(abs((rig.scheduler.remaining([.drillStroke]) ?? -1) - slow) < 1e-9)
        rig.scheduler.advance(by: slow - 0.05)
        await TestSync.quiesce()
        #expect(rig.runner.run?.phase == .stroke)               // the golfer's quicker stroke would be over
        #expect(abs(await tick(rig) - 0.05) < 1e-9)
        #expect(rig.runner.run?.phase == .done)
    }

    /// One putt of `feet` at `tempo`, timed with the backswing length the drill plays it at.
    private func stroke(_ rig: Rig, _ feet: Double, _ tempo: DrillStrokeTempo) -> Double {
        rig.runner.strokeSeconds(tempo, reachLeds: rig.controller.drillReach(feet: feet, downswingMs: tempo.downswingMs))
    }

    @Test func theEstimateTimesEachPuttAtItsTempo() {
        let rig = makeRig()
        let rest = rig.runner.restSeconds
        let ladder = Drill.builtIn[0]                           // 10 each at 3, 5, 10 and 15 ft
        let expected = 10 * (stroke(rig, 3, Self.short) + stroke(rig, 5, Self.short)
                             + stroke(rig, 10, Self.long) + stroke(rig, 15, Self.long) + 4 * rest)
            + 3 * Double(ladder.breakSeconds)
        #expect(abs(rig.runner.estimatedDuration(of: ladder) - expected) < 1e-9)
        var mine = ladder
        for i in mine.sets.indices { mine.sets[i].tempo = .mine }
        let o = rig.runner.ownTempo
        let own = 10 * (stroke(rig, 3, o) + stroke(rig, 5, o) + stroke(rig, 10, o) + stroke(rig, 15, o) + 4 * rest)
            + 3 * Double(ladder.breakSeconds)
        #expect(abs(rig.runner.estimatedDuration(of: mine) - own) < 1e-9)
        #expect(rig.runner.estimatedDuration(of: mine) != rig.runner.estimatedDuration(of: ladder))
    }

    /// The tour finish of a long putt is shortened to stay on the strip, and so is its time: the
    /// offline stroke clock and the estimate use the backswing length the putt is played at.
    @Test func aCappedTourFinishIsTimedAtItsOwnLength() {
        let rig = makeRig()
        rig.controller.commit(.through, StrokeKinematics.throughTour)
        let tempo = DrillStrokeTempo(backswingMs: 670, downswingMs: 317)
        let fits = rig.runner.strokeSeconds(tempo, reachLeds: 40), capped = rig.runner.strokeSeconds(tempo, reachLeds: 71)
        let g = rig.controller.state.settings.global
        #expect(abs(fits - Double(g.getReadyMs + 670 + 317 + 504 + g.holdMs) / 1000) < 1e-12)
        #expect(abs(capped - Double(g.getReadyMs + 670 + 317 + 285 + g.holdMs) / 1000) < 1e-12)
        let long = Drill(name: "t", sets: [DrillSet(feet: 30, reps: 1, tempo: .preset(.tourAverage))],
                         rounds: 1, shuffle: false, breakSeconds: 0)
        let reach = rig.controller.drillReach(feet: 30, downswingMs: 317)
        #expect(reach > 40)                                     // past where the tour finish fits
        #expect(abs(rig.runner.estimatedDuration(of: long)
                    - (rig.runner.strokeSeconds(tempo, reachLeds: reach) + rig.runner.restSeconds)) < 1e-12)
        #expect(rig.runner.strokeSeconds(tempo, reachLeds: reach) < fits)
    }

    /// A stick without the through-swing setting holds impact speed after the ball whatever the app
    /// holds (`AppState.playedSettings`), so a drill is timed at what that stick plays.
    @Test func onAStickWithoutTheThroughSettingTheEstimateTimesWhatItPlays() async {
        let rig = await connectedRig(.missingTail)
        #expect(rig.controller.state.unsupportedParams.contains(.through))
        #expect(rig.controller.state.settings.global.throughMode == StrokeKinematics.throughTour)
        let tempo = DrillStrokeTempo(backswingMs: 670, downswingMs: 317)
        let g = rig.controller.state.settings.global
        let played = Double(g.getReadyMs + 670 + 317 + 158 + g.holdMs) / 1000      // ⌊317 / 2⌋, constant speed
        #expect(abs(rig.runner.strokeSeconds(tempo, reachLeds: 23) - played) < 1e-12)
        let one = Drill(name: "t", sets: [DrillSet(feet: 5, reps: 1, tempo: .preset(.tourAverage))],
                        rounds: 1, shuffle: false, breakSeconds: 0)
        #expect(rig.controller.drillReach(feet: 5, downswingMs: 317) == 23)
        #expect(abs(rig.runner.estimatedDuration(of: one) - (played + rig.runner.restSeconds)) < 1e-12)
    }

    @Test func drillsUseTheSuggestedLengthLikeTheWebPage() async {
        let rig = makeRig()
        let ten = rig.controller.puttPresets.first { $0.feet == 10 }!
        rig.controller.selectPuttPreset(ten.id)
        rig.controller.commit(.reachLeds, 50)
        rig.controller.savePuttReachToActivePreset()
        for feet in [3.0, 10] {
            #expect(rig.controller.drillReach(feet: feet, downswingMs: 320)
                    == PuttDistance.suggest(feet: feet, downswingMs: 320, release: 0, green: .default).reach)
        }
        #expect(rig.controller.drillReach(feet: 10, downswingMs: 320) != 50)   // the saved 10 ft length is not used
    }

    @Test func libraryEditsArePersisted() throws {
        let rig = makeRig()
        rig.runner.edit { $0.rounds = 4 }
        try rig.runner.saveCurrent(as: "Four rounds")
        rig.runner.setSpeak(false)
        let again = DrillRunner(controller: rig.controller, scheduler: rig.scheduler,
                                defaults: rig.defaults, cues: RecordingCues(), now: { rig.scheduler.date })
        #expect(again.library.current.rounds == 4)
        #expect(again.library.saved.map(\.name) == ["Four rounds"])
        #expect(!again.library.speak)
    }
}
