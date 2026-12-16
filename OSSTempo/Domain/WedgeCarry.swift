//
//  WedgeCarry.swift
//  OSSTempo
//
//  The Carry card's state (docs/swing-model.md, section 8): the asked carry, the club's loft, the
//  trajectory and the golfer's calibration, which are app settings stored on the phone and never on
//  the stick, plus how the Wedge profile's swing length and release came to be. Pure: the
//  controller calls the transitions and writes what `suggestion` says while the card follows.
//

import Foundation

nonisolated struct WedgeCarry: Equatable, Sendable {

    /// What the card asks: whole yards 1...140, whole degrees 46...60, a trajectory, and a
    /// calibration factor in 0.75...1.35 (1 uncalibrated).
    struct Inputs: Equatable, Sendable {
        var carryYd: Int
        var loftDeg: Int
        var trajectory: WedgeDistance.Trajectory
        var cal: Double

        /// The first-launch card: the Wedge default, Pitch · 51 yd, whose suggestion at 270 ms is that
        /// preset's own swing.
        static let `default` = Inputs(carryYd: 51, loftDeg: 56, trajectory: .standard, cal: 1)

        /// Held to the card's ranges.
        func cleaned() -> Inputs {
            Inputs(carryYd: carryYd.clamped(to: WedgeCarry.carryRange),
                   loftDeg: loftDeg.clamped(to: WedgeCarry.loftRange),
                   trajectory: trajectory,
                   cal: cal.isFinite ? cal.clamped(to: WedgeDistance.calRange) : 1)
        }
    }

    /// How the Wedge profile's swing length and release came to be. Only `following` is ever written
    /// by the card.
    enum Source: Equatable, Sendable {
        /// The card's suggestion for the asked carry, moving with every change to it.
        case following
        /// The golfer's own swing length or release: a slider, a strip drag.
        case byHand
        /// A preset, a configuration or the stick's own values.
        case set
    }

    static let carryRange = Int(WedgeDistance.carryRangeYd.lowerBound)...Int(WedgeDistance.carryRangeYd.upperBound)
    static let loftRange = Int(WedgeDistance.loftRangeDeg.lowerBound)...Int(WedgeDistance.loftRangeDeg.upperBound)

    private(set) var inputs: Inputs
    private(set) var source: Source = .following
    /// A typed carry held to the stepper's range says so beside the result, until the next change.
    private(set) var notice: String?

    init(inputs: Inputs = .default) { self.inputs = inputs.cleaned() }

    // MARK: Readings

    /// The suggestion for the asked carry at the golfer's downswing time.
    func suggestion(downswingMs: Int) -> WedgeDistance.Suggestion {
        WedgeDistance.suggest(carryYd: Double(inputs.carryYd), loftDeg: Double(inputs.loftDeg),
                              trajectory: inputs.trajectory, cal: inputs.cal, downswingMs: downswingMs)
    }

    /// What the swing a profile holds carries, with the release it plays.
    func estimate(_ p: Profile) -> WedgeDistance.Carry {
        WedgeDistance.carryFor(swing: p.swingDeg, release: p.release, downswingMs: p.downswingMs,
                               loftDeg: Double(inputs.loftDeg), trajectory: inputs.trajectory, cal: inputs.cal)
    }

    /// The most a full swing reaches at this downswing, whole yards rounded down.
    func aboutYd(downswingMs: Int) -> Int {
        WedgeDistance.aboutYd(downswingMs: downswingMs, loftDeg: Double(inputs.loftDeg),
                              trajectory: inputs.trajectory, cal: inputs.cal)
    }

    /// Whether the profile plays the card's current suggestion: an out-of-reach carry has none.
    func playsSuggestion(_ p: Profile) -> Bool {
        let s = suggestion(downswingMs: p.downswingMs)
        return !s.outOfReach && p.swingDeg == s.swing && p.release == s.release
    }

    /// Calibrate is unavailable while the card follows a carry out of reach: it shows no swing.
    func calibrationBlocked(downswingMs: Int) -> Bool {
        source == .following && suggestion(downswingMs: downswingMs).outOfReach
    }

    // MARK: Transitions

    /// One path for every change to the inputs. Asking for a carry (`ask`, the stepper, a typed carry,
    /// "Suggest again") follows again; a loft, trajectory or calibration change keeps the source.
    /// Returns whether the inputs changed (and so are to be stored).
    @discardableResult
    mutating func change(to next: Inputs, ask: Bool) -> Bool {
        notice = nil
        let cleaned = next.cleaned()
        let changed = cleaned != inputs
        inputs = cleaned
        if ask { source = .following }
        return changed
    }

    /// A typed carry, rounded to whole yards and held to the stepper's range, which the card then
    /// says. Nil (nothing changes) for anything that is not a positive number of yards.
    mutating func askTyped(yards: Double) -> Bool? {
        guard yards > 0, yards.isFinite else { return nil }
        let rounded = yards.jsRounded
        let whole = rounded > Double(Self.carryRange.upperBound) ? Self.carryRange.upperBound + 1 : Int(rounded)
        var next = inputs
        next.carryYd = whole
        let changed = change(to: next, ask: true)
        notice = whole > Self.carryRange.upperBound ? "The card goes up to \(Self.carryRange.upperBound) yd."
            : whole < Self.carryRange.lowerBound ? "The card starts at \(Self.carryRange.lowerBound) yd." : nil
        return changed
    }

    /// The Wedge swing length or release set by hand.
    mutating func handEdit() { source = .byHand; notice = nil }

    /// A preset pick, before its values are committed.
    mutating func stop() { source = .set; notice = nil }

    /// The Wedge profile has just been read from the stick or loaded from a configuration: a followed
    /// carry stops when it holds something else. It never starts following: only the golfer does that.
    /// An asked carry out of reach has no suggestion to compare, so the card keeps saying so.
    mutating func adopt(_ p: Profile) {
        guard source == .following, !suggestion(downswingMs: p.downswingMs).outOfReach, !playsSuggestion(p) else { return }
        source = .set
    }

    /// After a preset pick: the preset's loft at the standard trajectory, and the carry stepper at the
    /// preset's estimated carry (`played`, its profile), held to the stepper's range. Returns whether
    /// the inputs changed.
    @discardableResult
    mutating func pickedPreset(loftDeg: Int, played: Profile) -> Bool {
        let before = inputs
        inputs.loftDeg = loftDeg
        inputs.trajectory = .standard
        inputs = inputs.cleaned()
        inputs.carryYd = Int(estimate(played).carryYd.jsRounded).clamped(to: Self.carryRange)
        return inputs != before
    }

    // MARK: Storage

    /// The stored form, UserDefaults `wedgeCarry.v1`: `{ carryYd, loftDeg, trajectory, cal, model }`,
    /// the web page's own. A calibration belongs to the chain that made it: one from another
    /// `WedgeDistance.modelVersion` is dropped, and the golfer's other inputs are kept.
    func encoded() -> Data? {
        try? JSONEncoder().encode(Stored(carryYd: Double(inputs.carryYd), loftDeg: Double(inputs.loftDeg),
                                         trajectory: inputs.trajectory.rawValue, cal: inputs.cal,
                                         model: WedgeDistance.modelVersion))
    }

    /// The stored card, whatever it holds: anything missing, of the wrong type or out of range takes
    /// the default or its nearest limit, as the web page's `cleanCarry`.
    static func decoded(_ data: Data?) -> WedgeCarry {
        let d = Inputs.default
        guard let data, let s = try? JSONDecoder().decode(Stored.self, from: data) else { return WedgeCarry() }
        func whole(_ v: Double?, _ range: ClosedRange<Int>, _ fallback: Int) -> Int {
            guard let v, v.isFinite else { return fallback }
            return Int(v.jsRounded.clamped(to: Double(range.lowerBound)...Double(range.upperBound)))
        }
        let cal = s.model == WedgeDistance.modelVersion ? s.cal ?? d.cal : d.cal    // cleaned: finite, in range
        return WedgeCarry(inputs: Inputs(carryYd: whole(s.carryYd, carryRange, d.carryYd),
                                         loftDeg: whole(s.loftDeg, loftRange, d.loftDeg),
                                         trajectory: s.trajectory.flatMap(WedgeDistance.Trajectory.init) ?? d.trajectory,
                                         cal: cal))
    }

    /// Every field optional and read leniently, so one bad field costs only itself.
    private struct Stored: Codable {
        var carryYd: Double?
        var loftDeg: Double?
        var trajectory: String?
        var cal: Double?
        var model: Int?

        init(carryYd: Double, loftDeg: Double, trajectory: String, cal: Double, model: Int) {
            self.carryYd = carryYd; self.loftDeg = loftDeg; self.trajectory = trajectory; self.cal = cal; self.model = model
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            carryYd = try? c.decodeIfPresent(Double.self, forKey: .carryYd)
            loftDeg = try? c.decodeIfPresent(Double.self, forKey: .loftDeg)
            trajectory = try? c.decodeIfPresent(String.self, forKey: .trajectory)
            cal = try? c.decodeIfPresent(Double.self, forKey: .cal)
            model = try? c.decodeIfPresent(Int.self, forKey: .model)
        }
    }
}
