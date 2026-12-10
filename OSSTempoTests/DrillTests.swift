//
//  DrillTests.swift
//  OSSTempoTests
//
//  The drill model and its library: the order putts are played in, what cleaning guarantees, the
//  built-in drills the golfer asked for, and saving / deleting / persisting drills.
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
        let t = Drill.builtIn[0].estimatedDuration(strokeSeconds: 4, restSeconds: 3)
        #expect(t == 40 * 7 + 3 * 5)
        // Lag and tap-in: 30 putts; 15→3, 3→15, 15→3, 3→15, 15→3 is 5 changes.
        #expect(Drill.builtIn[1].estimatedDuration(strokeSeconds: 4, restSeconds: 3) == 30 * 7 + 5 * 5)
    }

    @Test func summaryReadsLikeTheWebPage() {
        #expect(Drill.builtIn[1].summary == "15 ft ×5, 3 ft ×5, 3 rounds")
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
        try lib.saveCurrent(as: "Saved one")
        lib.save(defaults)
        #expect(DrillLibrary.load(defaults) == lib)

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
