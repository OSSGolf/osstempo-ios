//
//  Drill.swift
//  OSSTempo
//
//  Training drills: putts at set distances, so many at each, the list played for some rounds.
//  "10 at 3 ft, 10 at 5, 10 at 10, 10 at 15" is one; "5 at 15 ft then 5 at 3, three times" is
//  another. Each putt is one stroke with the backswing set for its distance
//  (`PuttDistance.suggestedReachLeds`), so the drill is app-side only: the stick just plays the
//  strokes it is sent. Mirrors the web page's Training tab (`web/index.html`), clamps included.
//

import Foundation

/// One distance in a drill and how many putts to hit from it.
nonisolated struct DrillSet: Codable, Equatable, Sendable {
    var feet: Double
    var reps: Int
}

nonisolated struct Drill: Codable, Equatable, Sendable {
    var name: String
    var sets: [DrillSet]
    /// How many times the whole list is played.
    var rounds: Int
    /// Mix each round's putts into a random order, closer to the course.
    var shuffle: Bool
    /// Extra seconds to move where the distance changes, on top of the Rest gap. The drill never
    /// stops to be tapped: the golfer is on the green, not at the phone.
    var breakSeconds: Int

    // Limits, the same as the web page's.
    static let maxSets = 20
    static let repsRange = 1...50
    static let roundsRange = 1...20
    static let breakChoices = [0, 5, 10, 20, 30]
    static let maxNameLength = 40

    /// The drills every golfer starts with.
    static let builtIn: [Drill] = [
        Drill(name: "Ladder: 3, 5, 10, 15 ft",
              sets: [DrillSet(feet: 3, reps: 10), DrillSet(feet: 5, reps: 10),
                     DrillSet(feet: 10, reps: 10), DrillSet(feet: 15, reps: 10)],
              rounds: 1, shuffle: false, breakSeconds: 5),
        Drill(name: "Lag and tap-in: 15 then 3 ft",
              sets: [DrillSet(feet: 15, reps: 5), DrillSet(feet: 3, reps: 5)],
              rounds: 3, shuffle: false, breakSeconds: 5),
    ]

    /// Every drill, built in, stored or edited, goes through here, so the rest of the app can trust
    /// its shape: distances in half-foot steps inside `PuttDistance.feetRange`, counts in range, at
    /// least one distance, and a break from the offered choices.
    func cleaned() -> Drill {
        let kept = sets.prefix(Self.maxSets).map {
            DrillSet(feet: Self.cleanFeet($0.feet), reps: $0.reps.clamped(to: Self.repsRange))
        }
        return Drill(name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength)),
                     sets: kept.isEmpty ? [DrillSet(feet: 3, reps: 10)] : kept,
                     rounds: rounds.clamped(to: Self.roundsRange),
                     shuffle: shuffle,
                     breakSeconds: Self.breakChoices.contains(breakSeconds) ? breakSeconds : 0)
    }

    /// Same drill once both are cleaned: what decides whether an edited drill is still a saved one.
    func matches(_ other: Drill) -> Bool { cleaned() == other.cleaned() }

    static func cleanFeet(_ feet: Double) -> Double {
        guard feet.isFinite else { return PuttDistance.feetRange.lowerBound }
        let half = (feet * 2).rounded() / 2
        return min(max(half, PuttDistance.feetRange.lowerBound), PuttDistance.feetRange.upperBound)
    }

    var puttCount: Int { sets.reduce(0) { $0 + $1.reps } * rounds }

    /// The drill as a flat list of putts, in the order they will be played. Shuffling is per round,
    /// so every round still holds every putt once.
    func queue<R: RandomNumberGenerator>(using rng: inout R) -> [DrillPutt] {
        var out: [DrillPutt] = []
        for round in 0..<rounds {
            var putts: [DrillPutt] = []
            for (set, s) in sets.enumerated() {
                for rep in 0..<s.reps {
                    putts.append(DrillPutt(feet: s.feet, set: set, rep: rep, reps: s.reps, round: round,
                                           inRound: 0, roundLength: 0))
                }
            }
            if shuffle { putts.shuffle(using: &rng) }
            for i in putts.indices { putts[i].inRound = i; putts[i].roundLength = putts.count }
            out += putts
        }
        return out
    }

    func queue() -> [DrillPutt] {
        var rng = SystemRandomNumberGenerator()
        return queue(using: &rng)
    }

    /// Roughly how long the drill takes: every putt's stroke and Rest gap, plus the break at each
    /// change of distance. Shuffled drills change distance at random, so this is the in-order count.
    func estimatedDuration(strokeSeconds: Double, restSeconds: Double) -> TimeInterval {
        var plain = self
        plain.shuffle = false
        let q = plain.queue()
        let moves = zip(q, q.dropFirst()).filter { $0.feet != $1.feet }.count
        return Double(q.count) * (strokeSeconds + restSeconds) + Double(moves * breakSeconds)
    }

    /// "3 ft ×10, 5 ft ×10, 3 rounds, shuffled".
    var summary: String {
        var parts = sets.map { "\(PuttDistance.label(feet: $0.feet)) ×\($0.reps)" }.joined(separator: ", ")
        if rounds > 1 { parts += ", \(rounds) rounds" }
        if shuffle { parts += ", shuffled" }
        return parts
    }
}

/// One putt of a running drill, with where it sits in the drill for the progress display.
nonisolated struct DrillPutt: Equatable, Sendable {
    var feet: Double
    var set: Int            // index into `Drill.sets`
    var rep: Int            // 0-based within its set
    var reps: Int           // putts in its set
    var round: Int          // 0-based
    var inRound: Int        // 0-based position within its round (the order played, shuffled or not)
    var roundLength: Int    // putts in a round
}
