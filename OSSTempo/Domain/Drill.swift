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
//  Each distance also has a tempo (`DrillTempo`): Auto (Scheffler's short-putt tempo at 5 ft and
//  under, his long-putt tempo beyond), the golfer's own, or any putt pro tempo. A putt plays its
//  row's tempo exactly, and its backswing length is suggested from that tempo's downswing.
//

import Foundation

/// The two times a drill putt is played at, written to the stick exactly (no ratio coupling).
nonisolated struct DrillStrokeTempo: Equatable, Sendable {
    var backswingMs: Int
    var downswingMs: Int

    /// "475 / 300 ms".
    var numbers: String { ProTempo.numbers(backswingMs, downswingMs) }
}

/// Which tempo a drill distance is putted at. Stored as a string id ("auto", "mine" or a putt
/// `ProTempo` id); anything else, a full-swing id included, reads as Auto, so an older or
/// hand-edited store always loads.
nonisolated enum DrillTempo: Hashable, Sendable {
    /// Scheffler's short-putt tempo at `autoShortMaxFeet` and under, his long-putt tempo beyond.
    case auto
    /// The golfer's own putt tempo, taken when the drill starts.
    case mine
    /// A putt pro tempo (never a full-swing one: `cleaned()` turns that into Auto).
    case preset(ProTempo)

    /// The longest putt Auto plays at the short-putt tempo.
    static let autoShortMaxFeet = 5.0

    /// The pro tempo Auto plays a putt of `feet` at.
    static func autoPreset(feet: Double) -> ProTempo {
        feet <= autoShortMaxFeet ? .schefflerShort : .schefflerLong
    }

    /// The pro tempo this plays a putt of `feet` at; nil for the golfer's own.
    func preset(feet: Double) -> ProTempo? {
        switch self {
        case .auto:          return Self.autoPreset(feet: feet)
        case .mine:          return nil
        case .preset(let p): return p
        }
    }

    /// The times a putt of `feet` plays at, `mine` being the golfer's own.
    func resolved(feet: Double, mine: DrillStrokeTempo) -> DrillStrokeTempo {
        guard let p = preset(feet: feet) else { return mine }
        return DrillStrokeTempo(backswingMs: p.backswingMs, downswingMs: p.downswingMs)
    }

    /// A putt preset stays; a full-swing one cannot be putted at, so it becomes Auto.
    func cleaned() -> DrillTempo {
        if case .preset(let p) = self, p.mode != .putt { return .auto }
        return self
    }

    // MARK: Labels (shared with the web page's Training tab, so keep them exact)

    static let mineName = "My tempo"
    /// Auto's menu entry and, under it, what it resolves to (the web page's "Auto (5 ft and under:
    /// Scheffler short; longer: Scheffler long)", split so an iOS menu does not truncate it).
    static let autoMenuTitle = "Auto"
    static let autoMenuDetail = "5 ft and under: Scheffler short; longer: Scheffler long"

    /// "My tempo · 650 / 325 ms".
    static func mineLabel(_ mine: DrillStrokeTempo) -> String { mineName + " · " + mine.numbers }

    /// The editor's line for a distance, after "Tempo: ": "Auto · Scheffler short · 475 / 300 ms",
    /// "Tiger Woods 1 · 660 / 300 ms" or "My tempo · 650 / 325 ms".
    func editorLabel(feet: Double, mine: DrillStrokeTempo) -> String {
        switch self {
        case .auto:
            let p = Self.autoPreset(feet: feet)
            let short = p == .schefflerShort ? "Scheffler short" : "Scheffler long"
            return "Auto · " + short + " · " + ProTempo.numbers(p.backswingMs, p.downswingMs)
        case .mine:          return Self.mineLabel(mine)
        case .preset(let p): return p.label
        }
    }

    /// The run screen's line for the putt in play: the pro's label ("Scottie Scheffler, short putts ·
    /// 475 / 300 ms", no "Auto"), or "My tempo · 650 / 325 ms".
    func runLabel(feet: Double, mine: DrillStrokeTempo) -> String {
        preset(feet: feet)?.label ?? Self.mineLabel(mine)
    }

    // MARK: Stored form

    var id: String {
        switch self {
        case .auto:          return "auto"
        case .mine:          return "mine"
        case .preset(let p): return p.rawValue
        }
    }

    /// The tempo stored as `id`; unknown and full-swing ids read as Auto.
    init(id: String) {
        switch id {
        case "mine": self = .mine
        default:
            if let p = ProTempo(rawValue: id), p.mode == .putt { self = .preset(p) } else { self = .auto }
        }
    }
}

nonisolated extension DrillTempo: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = (try? c.decode(String.self)).map(DrillTempo.init(id:)) ?? .auto
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(id)
    }
}

/// One distance in a drill, how many putts to hit from it, and the tempo they are putted at.
nonisolated struct DrillSet: Equatable, Sendable {
    var feet: Double
    var reps: Int
    var tempo: DrillTempo = .auto
}

nonisolated extension DrillSet: Codable {
    private enum CodingKeys: String, CodingKey { case feet, reps, tempo }

    /// Drills saved before tempos existed have no `tempo`: they load as Auto.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feet = try c.decode(Double.self, forKey: .feet)
        reps = try c.decode(Int.self, forKey: .reps)
        tempo = try c.decodeIfPresent(DrillTempo.self, forKey: .tempo) ?? .auto
    }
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
            DrillSet(feet: Self.cleanFeet($0.feet), reps: $0.reps.clamped(to: Self.repsRange), tempo: $0.tempo.cleaned())
        }
        return Drill(name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength)),
                     sets: kept.isEmpty ? [DrillSet(feet: 3, reps: 10)] : kept,
                     rounds: rounds.clamped(to: Self.roundsRange),
                     shuffle: shuffle,
                     breakSeconds: Self.breakChoices.contains(breakSeconds) ? breakSeconds : 0)
    }

    /// Same drill once both are cleaned: what decides whether an edited drill is still a saved one.
    /// Every distance's tempo counts, so a changed tempo reads as an edit like any other.
    func matches(_ other: Drill) -> Bool { cleaned() == other.cleaned() }

    static func cleanFeet(_ feet: Double) -> Double {
        guard feet.isFinite else { return PuttDistance.feetRange.lowerBound }
        let half = (feet * 2).rounded() / 2
        return min(max(half, PuttDistance.feetRange.lowerBound), PuttDistance.feetRange.upperBound)
    }

    var puttCount: Int { sets.reduce(0) { $0 + $1.reps } * rounds }

    /// The drill as a flat list of putts, in the order they will be played. Shuffling is per round,
    /// so every round still holds every putt once, each with its own distance's tempo.
    func queue<R: RandomNumberGenerator>(using rng: inout R) -> [DrillPutt] {
        var out: [DrillPutt] = []
        for round in 0..<rounds {
            var putts: [DrillPutt] = []
            for (set, s) in sets.enumerated() {
                for rep in 0..<s.reps {
                    putts.append(DrillPutt(feet: s.feet, tempo: s.tempo, set: set, rep: rep, reps: s.reps,
                                           round: round, inRound: 0, roundLength: 0))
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

    /// Roughly how long the drill takes: every putt's stroke (`strokeSeconds`, at that putt's own
    /// tempo) and Rest gap, plus the break at each change of distance. Shuffled drills change
    /// distance at random, so this is the in-order count.
    func estimatedDuration(restSeconds: Double, strokeSeconds: (DrillPutt) -> Double) -> TimeInterval {
        var plain = self
        plain.shuffle = false
        let q = plain.queue()
        let moves = zip(q, q.dropFirst()).filter { $0.feet != $1.feet }.count
        return q.reduce(0) { $0 + strokeSeconds($1) + restSeconds } + Double(moves * breakSeconds)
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
    var tempo: DrillTempo   // its distance's, wherever a shuffle puts it
    var set: Int            // index into `Drill.sets`
    var rep: Int            // 0-based within its set
    var reps: Int           // putts in its set
    var round: Int          // 0-based
    var inRound: Int        // 0-based position within its round (the order played, shuffled or not)
    var roundLength: Int    // putts in a round
}
