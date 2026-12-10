//
//  DrillRunnerTests.swift
//  OSSTempoTests
//
//  The drill runner over FakeTransport + ManualScheduler: putts advance on the stick's own
//  "stroke done" report, a change of distance carries on by itself (no tap), the strip shows the
//  next putt's Set point between putts, and a drill hands the stick back to the saved setup.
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
@Suite struct DrillRunnerTests {

    // MARK: Harness

    private struct Rig {
        let controller: TempoController
        let fake: FakeTransport
        let scheduler: ManualScheduler
        let runner: DrillRunner
        let cues: RecordingCues
        let defaults: UserDefaults
    }

    private func makeRig() -> Rig {
        let fake = FakeTransport()
        let scheduler = ManualScheduler()
        let suite = "drill-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true)
        let cues = RecordingCues()
        let runner = DrillRunner(controller: c, scheduler: scheduler, defaults: defaults, cues: cues)
        // A small drill that still changes distance: 3 ft ×2, 5 ft ×1, two rounds, 5 s to move.
        runner.edit {
            $0 = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 2), DrillSet(feet: 5, reps: 1)],
                       rounds: 2, shuffle: false, breakSeconds: 5)
        }
        return Rig(controller: c, fake: fake, scheduler: scheduler, runner: runner, cues: cues, defaults: defaults)
    }

    private func connectedRig() async -> Rig {
        let rig = makeRig()
        rig.controller.beginScan()
        await drain(rig.controller) { !rig.controller.state.discovered.isEmpty }
        rig.controller.connect(FakeTransport.deviceID)
        await drain(rig.controller) { rig.controller.state.connection == .connected }
        return rig
    }

    private func settle(_ n: Int = 20) async { for _ in 0..<n { await Task.yield() } }

    private func drain(_ c: TempoController, max: Int = 80, until cond: () -> Bool) async {
        var i = 0
        while !cond() && i < max { await c.processNextEvent(); i += 1 }
    }

    /// Fire whatever the runner is waiting for (its gap / move / offline stroke clock).
    private func tick(_ rig: Rig, by seconds: Double = 120) async {
        await settle()                          // let the runner's timer task reach its sleep first
        rig.scheduler.advance(by: seconds)
        await settle()
    }

    /// The stick finishes the stroke in play and says so on `control`.
    private func strokeDone(_ rig: Rig) async {
        rig.fake.completeStroke()
        await drain(rig.controller) { rig.runner.run?.phase != .stroke }
    }

    private func controlWrites(_ fake: FakeTransport) -> [Int] {
        fake.receivedCommands.compactMap { if case .write(.control, let v, _) = $0 { return v }; return nil }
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
        let reach3 = rig.controller.drillReach(feet: 3)
        rig.runner.start()
        // Waiting for the first putt: its Set point is on the stick.
        #expect(rig.controller.state.control == .preview)
        #expect(lastWrite(rig.fake, .reachLeds) == reach3)
        await tick(rig)
        #expect(rig.runner.run?.phase == .stroke)
        #expect(lastWrite(rig.fake, .control) == Int(Control.single.rawValue))
        // No clock moves a connected drill on: only the stick's report does.
        await tick(rig)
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
        #expect(lastWrite(rig.fake, .reachLeds) == rig.controller.drillReach(feet: 5))
        // The wait is the Rest gap plus the break, and then the putt plays with no tap.
        let wait = run.phaseEndsAt!.timeIntervalSince(Date())
        #expect(abs(wait - (rest + 5)) < 1)
        await tick(rig, by: rest + 5 + 0.1)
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
        await drain(rig.controller) { rig.runner.run?.phase == .paused }
        #expect(rig.runner.run?.pauseReason == .linkLost)
    }

    @Test func endHandsTheStickBackToTheSavedSetup() async {
        let rig = await connectedRig()
        let id = rig.controller.addConfiguration(mode: .putt)
        rig.controller.activate(id)
        let saved = rig.controller.configurations.first { $0.id == id }!
        rig.runner.start()
        await tick(rig)
        // The drill's backswing never leaks into the saved configuration.
        #expect(rig.controller.configurations.first { $0.id == id } == saved)
        rig.runner.end()
        #expect(rig.runner.run == nil && !rig.cues.awake)
        #expect(rig.controller.state.control == .idle)
        #expect(lastWrite(rig.fake, .reachLeds) == saved.profile.reachLeds)
        #expect(rig.controller.configurations.first { $0.id == id } == saved)
    }

    @Test func drillsUseTheSuggestedLengthLikeTheWebPage() async {
        let rig = makeRig()
        let ten = rig.controller.puttPresets.first { $0.feet == 10 }!
        rig.controller.selectPuttPreset(ten.id)
        rig.controller.commit(.reachLeds, 50)
        rig.controller.savePuttReachToActivePreset()
        let down = rig.controller.state.settings.profiles[Int(Mode.putt.rawValue)].downswingMs
        for feet in [3.0, 10] {
            #expect(rig.controller.drillReach(feet: feet) == PuttDistance.suggestedReachLeds(feet: feet, downswingMs: down))
        }
        #expect(rig.controller.drillReach(feet: 10) != 50)       // the saved 10 ft length is not used
    }

    @Test func libraryEditsArePersisted() throws {
        let rig = makeRig()
        rig.runner.edit { $0.rounds = 4 }
        try rig.runner.saveCurrent(as: "Four rounds")
        rig.runner.setSpeak(false)
        let again = DrillRunner(controller: rig.controller, scheduler: rig.scheduler,
                                defaults: rig.defaults, cues: RecordingCues())
        #expect(again.library.current.rounds == 4)
        #expect(again.library.saved.map(\.name) == ["Four rounds"])
        #expect(!again.library.speak)
    }
}
