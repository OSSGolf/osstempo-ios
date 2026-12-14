//
//  DrillRunner.swift
//  OSSTempo
//
//  Runs a training drill (Drill.swift) on the stick. Each putt is ONE single stroke (control 2):
//  the runner sets that putt's tempo and the backswing for its distance at that tempo, shows it as
//  the Set point while the golfer gets ready, plays the stroke, and moves on only when the stick reports the stroke done
//  (`control` NOTIFY back to Stop). So the count follows what the stick actually played. With no
//  stick connected it times the stroke itself and the drill runs on the on-screen strip.
//
//  It never stops to be tapped: between putts it waits the Rest gap, and where the distance changes
//  the Rest gap plus the drill's break, so the golfer has time to move. Mirrors the web page's
//  Training tab (`web/index.html`, "drill runner").
//
//  Its own object rather than more of TempoController: the controller only gains the small hooks
//  in `DrillHooks` and the `beginDrill` / `playDrillStep` / `idleForDrill` / `endDrill` intents.
//

import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import UIKit
#endif

/// What the controller tells a running drill.
@MainActor
struct DrillHooks {
    enum Interruption: Equatable { case userTransport, stickOff, linkLost }
    /// The stick finished a single stroke and settled on Stop.
    var strokeEnded: () -> Void
    /// Something took the stick away from the drill: the golfer's own transport or power tap,
    /// loading a configuration, the stick turning itself off, or the link dropping.
    var interrupted: (Interruption) -> Void
}

/// The drill's cues beyond the strip: spoken distances and keeping the screen awake.
@MainActor
protocol DrillCues: AnyObject {
    func say(_ text: String)
    func stopSpeaking()
    /// Keep the screen on for the drill: a sleeping phone suspends the app and its Bluetooth link.
    func keepAwake(_ on: Bool)
}

@MainActor
@Observable
final class DrillRunner {

    /// gap: the Rest gap before a putt · move: Rest gap plus the break, at a new distance ·
    /// stroke: the stick is playing the putt · paused · done.
    enum Phase: Equatable { case gap, move, stroke, paused, done }

    struct Run: Equatable {
        var drill: Drill
        var queue: [DrillPutt]
        /// The golfer's own putt tempo when the drill started: what "My tempo" plays.
        var mine: DrillStrokeTempo
        var index: Int = 0
        var phase: Phase = .move
        /// When the current wait ends (gap / move); nil otherwise. Drives the on-screen countdown.
        var phaseEndsAt: Date?
        var startedAt: Date
        var endedAt: Date?
        var hit = 0
        var skipped = 0
        /// Why the drill paused itself, if it did, for the screen to say.
        var pauseReason: DrillHooks.Interruption?

        /// The putt in play, or about to be (the last one once the drill is done).
        var putt: DrillPutt { queue[min(index, queue.count - 1)] }
        var progress: Double { phase == .done ? 1 : Double(index) / Double(max(queue.count, 1)) }
        /// Driving the stick: a putt in play, or its Set point shown before it.
        var driving: Bool { phase == .gap || phase == .move || phase == .stroke }

        /// The times `putt` is played at.
        func tempo(of putt: DrillPutt) -> DrillStrokeTempo { putt.tempo.resolved(feet: putt.feet, mine: mine) }
        /// The run screen's tempo line for the putt in play: "Scottie Scheffler, short putts · 475 / 300 ms".
        var tempoLabel: String { putt.tempo.runLabel(feet: putt.feet, mine: mine) }
    }

    /// The drill in play, nil when none is. Observed by the Training screen.
    private(set) var run: Run?

    /// The golfer's drills. Every change is saved.
    private(set) var library: DrillLibrary

    /// Time allowed after Start to put the phone down and walk to the ball.
    static let firstPuttMinimum: Double = 5

    @ObservationIgnored private let controller: TempoController
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cues: DrillCues
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(controller: TempoController, scheduler: Scheduler, defaults: UserDefaults = .standard,
         cues: DrillCues, now: @escaping () -> Date = { Date() }) {
        self.controller = controller
        self.scheduler = scheduler
        self.defaults = defaults
        self.cues = cues
        self.now = now
        self.library = DrillLibrary.load(defaults)
        controller.drillHooks = DrillHooks(
            strokeEnded: { [weak self] in self?.strokeEnded() },
            interrupted: { [weak self] why in self?.interrupt(why) })
    }

    // MARK: Library

    func pick(_ pick: DrillLibrary.Pick) {
        switch pick {
        case .builtIn(let i) where Drill.builtIn.indices.contains(i): library.current = Drill.builtIn[i]
        case .saved(let i) where library.saved.indices.contains(i):  library.current = library.saved[i]
        default: return
        }
        persist()
    }

    /// Edit the drill on screen; the result is cleaned, so the editor can hand over anything.
    func edit(_ change: (inout Drill) -> Void) {
        var d = library.current
        change(&d)
        library.current = d.cleaned()
        persist()
    }

    func saveCurrent(as name: String) throws(DrillLibrary.SaveError) {
        try library.saveCurrent(as: name)
        persist()
    }

    func deleteCurrent() {
        if library.deleteCurrent() { persist() }
    }

    func setSpeak(_ on: Bool) {
        library.speak = on
        persist()
    }

    private func persist() { library.save(defaults) }

    // MARK: Running

    func start() {
        let drill = library.current.cleaned()
        var r = Run(drill: drill, queue: drill.queue(), mine: controller.beginDrill(), startedAt: now())
        r.phase = .move
        run = r
        cues.keepAwake(true)
        say(feet: r.putt.feet)
        wait(max(Self.firstPuttMinimum, restSeconds + Double(drill.breakSeconds)), .move)
    }

    /// Pause from the screen: the stick goes idle, and a putt in play is played again on resume.
    func pause() {
        guard var r = run, r.driving else { return }
        timer?.cancel()
        r.phase = .paused
        r.phaseEndsAt = nil
        r.pauseReason = nil
        run = r
        controller.idleForDrill()
    }

    func resume() {
        guard run?.phase == .paused else { return }
        run?.pauseReason = nil
        wait(restSeconds, .gap)                 // takes the stick back from whatever ran meanwhile
    }

    func skip() {
        guard var r = run, r.phase != .done else { return }
        r.skipped += 1
        if r.phase == .paused {                 // stays paused, one putt further on
            r.index += 1
            run = r
            if r.index >= r.queue.count { finish() }
            return
        }
        timer?.cancel()
        let stroking = r.phase == .stroke
        run = r
        if stroking { controller.idleForDrill() }
        advance()
    }

    /// Leave the drill (End, or Close once done) and hand the stick back: the active configuration,
    /// with the golfer's own putt tempo and backswing length.
    func end() {
        guard run != nil else { return }
        timer?.cancel()
        run = nil
        cues.keepAwake(false)
        cues.stopSpeaking()
        controller.endDrill()
    }

    // MARK: Driven by the controller

    private func strokeEnded() {
        guard var r = run, r.phase == .stroke else { return }
        timer?.cancel()                         // the offline stroke clock, if it was running
        r.hit += 1
        run = r
        advance()
    }

    /// Pause where something else took the stick. Leaves the stick alone: whoever interrupted is
    /// already changing it.
    private func interrupt(_ why: DrillHooks.Interruption) {
        guard var r = run, r.driving else { return }
        timer?.cancel()
        r.phase = .paused
        r.phaseEndsAt = nil
        r.pauseReason = why
        run = r
    }

    // MARK: Steps

    /// Line up the current putt (its Set point on the stick), wait `seconds` in `phase`, then play it.
    private func wait(_ seconds: Double, _ phase: Phase) {
        guard var r = run else { return }
        timer?.cancel()
        r.phase = phase
        r.phaseEndsAt = now().addingTimeInterval(seconds)
        run = r
        controller.playDrillStep(feet: r.putt.feet, tempo: r.tempo(of: r.putt), control: .preview)
        timer = Task { [weak self, scheduler] in
            do { try await scheduler.sleep(seconds, as: .drillWait) } catch { return }
            self?.playPutt()
        }
    }

    private func playPutt() {
        guard var r = run, r.phase == .gap || r.phase == .move else { return }
        r.phase = .stroke
        r.phaseEndsAt = nil
        run = r
        controller.playDrillStep(feet: r.putt.feet, tempo: r.tempo(of: r.putt), control: .single)
        // A connected stick reports the end of the stroke; with none, the on-screen one is timed here.
        guard !controller.isTrainerConnected else { return }
        let tempo = r.tempo(of: r.putt)
        let stroke = strokeSeconds(tempo, reachLeds: controller.drillReach(feet: r.putt.feet, downswingMs: tempo.downswingMs))
        timer = Task { [weak self, scheduler] in
            do { try await scheduler.sleep(stroke, as: .drillStroke) } catch { return }
            guard let self else { return }
            self.controller.idleForDrill()
            self.strokeEnded()
        }
    }

    /// Move past the current putt: the Rest gap at the same distance, the Rest gap plus the break
    /// at a new one, or the end.
    private func advance() {
        guard var r = run else { return }
        let previous = r.putt
        r.index += 1
        run = r
        guard r.index < r.queue.count else { finish(); return }
        if r.putt.feet == previous.feet {
            wait(restSeconds, .gap)
        } else {
            say(feet: r.putt.feet)
            wait(restSeconds + Double(r.drill.breakSeconds), .move)
        }
    }

    private func finish() {
        guard var r = run else { return }
        timer?.cancel()
        r.phase = .done
        r.phaseEndsAt = nil
        r.endedAt = now()
        run = r
        cues.keepAwake(false)
        if library.speak { cues.say("Drill complete") }
    }

    // MARK: Helpers

    private var settings: TempoSettings { controller.state.settings }
    /// The wait between putts: the Rest gap of the settings on the stick.
    var restSeconds: Double { Double(settings.global.restMs) / 1000 }

    /// The golfer's own putt tempo as it stands: what "My tempo" would play if the drill started now.
    var ownTempo: DrillStrokeTempo { controller.ownPuttTempo }

    /// Roughly how long `drill` takes with each putt at its own tempo, at the current Rest gap.
    func estimatedDuration(of drill: Drill) -> TimeInterval {
        let mine = ownTempo
        return drill.estimatedDuration(restSeconds: restSeconds) { putt in
            let tempo = putt.tempo.resolved(feet: putt.feet, mine: mine)
            return strokeSeconds(tempo, reachLeds: controller.drillReach(feet: putt.feet, downswingMs: tempo.downswingMs))
        }
    }

    /// "Backswing: 3 ft 13 cm · 5 ft 16 cm · 10 ft 22 cm", each distance at its own tempo on the
    /// current green, "(strip limit)" after one the strip cannot hold, a repeated row once. As the
    /// web page's Training tab.
    func backswingLine(of drill: Drill) -> String {
        let mine = ownTempo
        var rows: [String] = []
        for set in drill.sets {
            let tempo = set.tempo.resolved(feet: set.feet, mine: mine)
            let s = controller.drillSuggestion(feet: set.feet, downswingMs: tempo.downswingMs)
            let cm = Int((Double(s.reach) * StrokeKinematics.cmPerLed).rounded())
            let row = "\(PuttDistance.label(feet: set.feet)) \(cm) cm" + (s.exceedsStrip ? " (strip limit)" : "")
            if !rows.contains(row) { rows.append(row) }
        }
        return "Backswing: " + rows.joined(separator: " · ")
    }

    /// One single stroke on the stick at `tempo` with a `reachLeds` backswing: the whole cycle less
    /// the rest gap, in putt mode. The reach matters because a tour finish past reach 40 is shortened
    /// to stay on the strip, and takes less time with it. Timed as the stick plays it
    /// (`playedSettings`: a stick without the through-swing setting holds impact speed after the
    /// ball); with no stick connected that is the app's own settings.
    func strokeSeconds(_ tempo: DrillStrokeTempo, reachLeds: Int) -> Double {
        var s = controller.state.playedSettings
        s.mode = .putt
        s.profiles[Int(Mode.putt.rawValue)].backswingMs = tempo.backswingMs
        s.profiles[Int(Mode.putt.rawValue)].downswingMs = tempo.downswingMs
        s.profiles[Int(Mode.putt.rawValue)].reachLeds = reachLeds
        return Double(StrokeKinematics.cycleMs(s)) / 1000
    }

    private func say(feet: Double) {
        guard library.speak else { return }
        cues.say(feet == 1 ? "1 foot" : "\(PuttDistance.label(feet: feet).replacingOccurrences(of: " ft", with: "")) feet")
    }
}

/// The live cues: the system speech synthesizer and the idle timer.
@MainActor
final class SystemDrillCues: DrillCues {
    #if canImport(AVFoundation)
    private let synth = AVSpeechSynthesizer()
    #endif

    func say(_ text: String) {
        #if canImport(AVFoundation)
        synth.stopSpeaking(at: .immediate)
        synth.speak(AVSpeechUtterance(string: text))
        #endif
    }

    func stopSpeaking() {
        #if canImport(AVFoundation)
        synth.stopSpeaking(at: .immediate)
        #endif
    }

    func keepAwake(_ on: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}
