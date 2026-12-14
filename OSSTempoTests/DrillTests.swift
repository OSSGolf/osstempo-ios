//
//  DrillTests.swift
//  OSSTempoTests
//
//  The drill model and its library: the order putts are played in, what cleaning guarantees, the
//  built-in drills the golfer asked for, each distance's tempo, and saving / deleting / persisting drills.
//

import Testing
import Foundation
@testable import OSSTempo

/// Deterministic generator so shuffled queues are reproducible.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite struct DrillTests {

    @Test func ladderIsTenAtEachDistanceInOrder() {
        let ladder = Drill.builtIn[0]
        let q = ladder.queue()
        #expect(q.count == 40)
        #expect(q.map(\.feet) == Array(repeating: 3.0, count: 10) + Array(repeating: 5.0, count: 10)
                               + Array(repeating: 10.0, count: 10) + Array(repeating: 15.0, count: 10))
        #expect(q[0].rep == 0 && q[9].rep == 9 && q[10].set == 1 && q[10].rep == 0)
    }

    @Test func lagAndTapInIsFifteenThenThreeThreeTimes() {
        let q = Drill.builtIn[1].queue()
        let round = Array(repeating: 15.0, count: 5) + Array(repeating: 3.0, count: 5)
        #expect(q.map(\.feet) == round + round + round)
        #expect(q.map(\.round) == Array(repeating: 0, count: 10) + Array(repeating: 1, count: 10) + Array(repeating: 2, count: 10))
        #expect(q.allSatisfy { $0.roundLength == 10 })
        #expect(q[10].inRound == 0 && q[19].inRound == 9)
    }

    @Test func builtInDrillsCarryOnByThemselves() {
        // The golfer asked for no tap-to-continue step: each built-in allows a few seconds to move.
        #expect(Drill.builtIn.allSatisfy { $0.breakSeconds > 0 && Drill.breakChoices.contains($0.breakSeconds) })
        #expect(Drill.builtIn.allSatisfy { $0 == $0.cleaned() })
    }

    @Test func shuffleMixesWithinEachRoundOnly() {
        var d = Drill.builtIn[1]
        d.shuffle = true
        var rng = SplitMix64(state: 42)
        let q = d.queue(using: &rng)
        #expect(q.count == 30)
        for r in 0..<3 {
            let round = q.filter { $0.round == r }
            #expect(round.map(\.feet).sorted() == [3, 3, 3, 3, 3, 15, 15, 15, 15, 15])
            #expect(round.map(\.inRound) == Array(0..<10))
        }
        #expect(q.map(\.feet) != Drill.builtIn[1].queue().map(\.feet))   // seed 42 does reorder
        var again = SplitMix64(state: 42)
        #expect(d.queue(using: &again) == q)                             // and reproducibly
    }

    @Test func cleaningClampsEverything() {
        let wild = Drill(name: "  \(String(repeating: "x", count: 60))  ",
                         sets: [DrillSet(feet: 0.2, reps: 0), DrillSet(feet: 7.3, reps: 99), DrillSet(feet: .nan, reps: 5)],
                         rounds: 0, shuffle: true, breakSeconds: 7)
        let c = wild.cleaned()
        #expect(c.name.count == Drill.maxNameLength)
        #expect(c.sets == [DrillSet(feet: 1, reps: 1), DrillSet(feet: 7.5, reps: 50), DrillSet(feet: 1, reps: 5)])
        #expect(c.rounds == 1 && c.breakSeconds == 0 && c.shuffle)
        #expect(Drill(name: "", sets: [], rounds: 3, shuffle: false, breakSeconds: 5).cleaned().sets == [DrillSet(feet: 3, reps: 10)])
        let many = Drill(name: "m", sets: Array(repeating: DrillSet(feet: 4, reps: 1), count: 30), rounds: 1, shuffle: false, breakSeconds: 0)
        #expect(many.cleaned().sets.count == Drill.maxSets)
    }

    @Test func estimateCountsStrokesRestsAndMoves() {
        // Ladder: 40 putts and 3 changes of distance.
        let t = Drill.builtIn[0].estimatedDuration(restSeconds: 3) { _ in 4 }
        #expect(t == 40 * 7 + 3 * 5)
        // Lag and tap-in: 30 putts; 15→3, 3→15, 15→3, 3→15, 15→3 is 5 changes.
        #expect(Drill.builtIn[1].estimatedDuration(restSeconds: 3) { _ in 4 } == 30 * 7 + 5 * 5)
    }

    @Test func estimateTimesEachPuttAtItsOwnTempo() {
        // The stroke time handed in depends on the putt's tempo: 4 s short, 6 s long.
        let ladder = Drill.builtIn[0]
        let t = ladder.estimatedDuration(restSeconds: 3) { (putt: DrillPutt) -> Double in
            putt.tempo.preset(feet: putt.feet) == .schefflerShort ? 4 : 6
        }
        let expected: Double = 20 * 7 + 20 * 9 + 3 * 5          // 3 and 5 ft short, 10 and 15 ft long
        #expect(t == expected)
    }

    @Test func summaryReadsLikeTheWebPage() {
        #expect(Drill.builtIn[1].summary == "15 ft ×5, 3 ft ×5, 3 rounds")
    }

    // MARK: Tempo

    private let mine = DrillStrokeTempo(backswingMs: 650, downswingMs: 325)

    @Test func autoIsSchefflerShortToFiveFeetAndLongBeyond() {
        #expect(DrillTempo.auto.preset(feet: 3) == .schefflerShort)
        #expect(DrillTempo.auto.preset(feet: 5) == .schefflerShort)            // exactly 5 ft is short
        #expect(DrillTempo.auto.preset(feet: 5.5) == .schefflerLong)
        #expect(DrillTempo.auto.preset(feet: 15) == .schefflerLong)
        #expect(DrillTempo.auto.resolved(feet: 5, mine: mine) == DrillStrokeTempo(backswingMs: 475, downswingMs: 300))
        #expect(DrillTempo.auto.resolved(feet: 5.5, mine: mine) == DrillStrokeTempo(backswingMs: 640, downswingMs: 320))
        #expect(DrillTempo.mine.resolved(feet: 3, mine: mine) == mine)
        #expect(DrillTempo.preset(.woods).resolved(feet: 30, mine: mine) == DrillStrokeTempo(backswingMs: 660, downswingMs: 300))
    }

    @Test func builtInsAreAutoOnEveryRow() {
        #expect(Drill.builtIn.allSatisfy { $0.sets.allSatisfy { $0.tempo == .auto } })
        let ladder = Drill.builtIn[0].sets.map { DrillTempo.auto.preset(feet: $0.feet) }
        #expect(ladder == [.schefflerShort, .schefflerShort, .schefflerLong, .schefflerLong])
        let lag = Drill.builtIn[1].sets.map { DrillTempo.auto.preset(feet: $0.feet) }
        #expect(lag == [.schefflerLong, .schefflerShort])
    }

    @Test func labelsReadLikeTheSpec() {
        #expect(DrillTempo.auto.editorLabel(feet: 3, mine: mine) == "Auto · Scheffler short · 475 / 300 ms")
        #expect(DrillTempo.auto.editorLabel(feet: 10, mine: mine) == "Auto · Scheffler long · 640 / 320 ms")
        #expect(DrillTempo.preset(.woods).editorLabel(feet: 3, mine: mine) == "Tiger Woods 1 · 660 / 300 ms")
        #expect(DrillTempo.mine.editorLabel(feet: 3, mine: mine) == "My tempo · 650 / 325 ms")
        #expect(DrillTempo.auto.runLabel(feet: 3, mine: mine) == "Scottie Scheffler, short putts · 475 / 300 ms")
        #expect(DrillTempo.mine.runLabel(feet: 3, mine: mine) == "My tempo · 650 / 325 ms")
        #expect(DrillTempo.preset(.roberts).runLabel(feet: 3, mine: mine) == ProTempo.roberts.label)
    }

    @Test func storedIdsRoundTripAndOnlyPuttPresetsSurvive() throws {
        let all: [DrillTempo] = [.auto, .mine] + ProTempo.entries(for: .putt).map { .preset($0) }
        for t in all {
            #expect(DrillTempo(id: t.id) == t)
            let data = try JSONEncoder().encode(t)
            #expect(try JSONDecoder().decode(DrillTempo.self, from: data) == t)
        }
        #expect(DrillTempo(id: "nobody") == .auto)
        #expect(DrillTempo(id: ProTempo.eliteDriver.rawValue) == .auto)        // full swing cannot be putted at
        #expect(DrillTempo.preset(.eliteDriver).cleaned() == .auto)
        #expect(DrillTempo.preset(.woods).cleaned() == .preset(.woods))
    }

    @Test func oldSavedSetsLoadAsAuto() throws {
        let old = Data(#"{"feet": 7.5, "reps": 4}"#.utf8)
        #expect(try JSONDecoder().decode(DrillSet.self, from: old) == DrillSet(feet: 7.5, reps: 4, tempo: .auto))
        let odd = Data((#"[{"feet": 3, "reps": 2, "tempo": "nobody"}, {"feet": 4, "reps": 2, "tempo": 12},"#
                        + #" {"feet": 5, "reps": 2, "tempo": null}, {"feet": 6, "reps": 2, "tempo": "woods"}]"#).utf8)
        let sets = try JSONDecoder().decode([DrillSet].self, from: odd)
        #expect(sets.map(\.tempo) == [.auto, .auto, .auto, .preset(.woods)])
    }

    @Test func cleaningKeepsEachRowsTempo() {
        let d = Drill(name: "t", sets: [DrillSet(feet: 3, reps: 1, tempo: .mine),
                                        DrillSet(feet: 7.3, reps: 1, tempo: .preset(.roberts)),
                                        DrillSet(feet: 9, reps: 1, tempo: .preset(.tempo21))],
                      rounds: 1, shuffle: false, breakSeconds: 0).cleaned()
        #expect(d.sets.map(\.tempo) == [.mine, .preset(.roberts), .auto])
    }

    @Test func aShuffledPuttKeepsItsRowsTempo() {
        var d = Drill.builtIn[1]
        d.sets[0].tempo = .preset(.roberts)                     // 15 ft
        d.sets[1].tempo = .mine                                 // 3 ft
        d.shuffle = true
        var rng = SplitMix64(state: 7)
        let q = d.queue(using: &rng)
        #expect(q.allSatisfy { $0.tempo == ($0.feet == 15 ? .preset(.roberts) : .mine) })
        #expect(q.allSatisfy { $0.tempo == d.sets[$0.set].tempo })
    }
}

@Suite struct DrillLibraryTests {

    private func freshDefaults() -> UserDefaults {
        let name = "DrillLibraryTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func startsOnTheLadderWithCallOutsOn() {
        let lib = DrillLibrary.load(freshDefaults())
        #expect(lib == .default)
        #expect(lib.pick == .builtIn(0))
        #expect(lib.speak)
    }

    @Test func editingABuiltInMakesItEditedUntilSaved() throws {
        var lib = DrillLibrary.default
        lib.current.sets[0].reps = 12
        #expect(lib.pick == .edited)
        try lib.saveCurrent(as: "My ladder")
        #expect(lib.pick == .saved(0))
        #expect(lib.saved.map(\.name) == ["My ladder"])
        // Saving again under the same name replaces, not duplicates.
        lib.current.rounds = 2
        try lib.saveCurrent(as: "My ladder")
        #expect(lib.saved.count == 1 && lib.saved[0].rounds == 2)
    }

    @Test func refusesEmptyAndBuiltInNames() {
        var lib = DrillLibrary.default
        func saveError(_ name: String) -> DrillLibrary.SaveError? {
            do { try lib.saveCurrent(as: name); return nil } catch { return error }
        }
        #expect(saveError("   ") == .emptyName)
        #expect(saveError(Drill.builtIn[1].name) == .builtInName)
        #expect(lib.saved.isEmpty)
    }

    @Test func aChangedTempoIsAnEditAndIsSaved() throws {
        var lib = DrillLibrary.default
        lib.current.sets[2].tempo = .preset(.woods)
        #expect(lib.current != Drill.builtIn[0])
        #expect(lib.pick == .edited)
        try lib.saveCurrent(as: "Woods ladder")
        #expect(lib.pick == .saved(0))
        lib.current.sets[2].tempo = .mine
        #expect(lib.pick == .edited)                            // differs from the saved one only by tempo
        var tempoOnly = Drill.builtIn[0]
        tempoOnly.sets[0].tempo = .preset(.schefflerShort)      // what Auto plays there, but chosen
        #expect(!tempoOnly.matches(Drill.builtIn[0]))
    }

    @Test func oldLibrariesLoadWithAutoTempos() {
        // A store written before tempos existed: no "tempo" on any set.
        let defaults = freshDefaults()
        let json = #"{"current":{"name":"Mine","sets":[{"feet":3,"reps":10},{"feet":12,"reps":5}],"rounds":2,"#
            + #""shuffle":false,"breakSeconds":5},"saved":[{"name":"Old","sets":[{"feet":4,"reps":3}],"rounds":1,"#
            + #""shuffle":true,"breakSeconds":0}],"speak":true}"#
        defaults.set(Data(json.utf8), forKey: DrillLibrary.defaultsKey)
        let lib = DrillLibrary.load(defaults)
        #expect(lib.current.name == "Mine" && lib.current.sets.map(\.feet) == [3, 12])
        #expect(lib.current.sets.allSatisfy { $0.tempo == .auto })
        #expect(lib.saved.map(\.name) == ["Old"] && lib.saved[0].sets[0].tempo == .auto)
    }

    @Test func deleteKeepsTheDrillOnScreen() throws {
        var lib = DrillLibrary.default
        try lib.saveCurrent(as: "Keep")
        #expect(lib.canDeleteCurrent)
        let deleted = lib.deleteCurrent()
        #expect(deleted)
        #expect(lib.saved.isEmpty && lib.current.name == "Keep" && !lib.canDeleteCurrent)
        let deletedAgain = lib.deleteCurrent()
        #expect(!deletedAgain)
    }

    @Test func roundTripsAndCleansWhatItLoads() throws {
        let defaults = freshDefaults()
        var lib = DrillLibrary.default
        lib.speak = false
        lib.current.sets[0].tempo = .preset(.roberts)
        lib.current.sets[1].tempo = .mine
        try lib.saveCurrent(as: "Saved one")
        lib.save(defaults)
        #expect(DrillLibrary.load(defaults) == lib)
        #expect(DrillLibrary.load(defaults).saved[0].sets.map(\.tempo) == [.preset(.roberts), .mine, .auto, .auto])

        // A store with junk in it loads clean: bad values clamped, nameless and duplicate saves dropped.
        var junk = lib
        junk.current.rounds = 500
        junk.saved = [Drill(name: "", sets: [], rounds: 1, shuffle: false, breakSeconds: 0), lib.saved[0], lib.saved[0]]
        junk.save(defaults)
        let loaded = DrillLibrary.load(defaults)
        #expect(loaded.current.rounds == Drill.roundsRange.upperBound)
        #expect(loaded.saved.map(\.name) == ["Saved one"])

        defaults.set(Data("not json".utf8), forKey: DrillLibrary.defaultsKey)
        #expect(DrillLibrary.load(defaults) == .default)
    }
}
