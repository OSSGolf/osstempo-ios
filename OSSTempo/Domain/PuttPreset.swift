//
//  PuttPreset.swift
//  OSSTempo
//
//  Putt-length presets: "I am practising a 10 ft putt" → how far back to take the putter.
//
//  The suggested length is distance model 2 (osstempo plan "Putt model v2", 3.1), the same chain
//  as the web page. The stroke keeps its TIME for every putt and controls distance with backswing
//  LENGTH. From the putt's length to the backswing:
//
//      a      = vs² / (2 · Stimp · 0.3048)              green deceleration; a Stimpmeter releases at 1.83 m/s
//      a_eff  = max(a + (5/7) g · slope, a / 4)          rolling ball on a slope (uphill +)
//      v_roll = √(2 · a_eff · D + 2 · a · past)          launch speed to stop `past` beyond the hole
//      v_head = v_roll · 1.20 / 1.67                     skid factor over ball-to-head speed
//      ideal  = cal · Td · v_head / (sigma · cm per LED) backswing = average downswing speed × time,
//                                                        and the average is impact speed / sigma
//
//  The chain is a STARTING POINT, not a measurement (the model checks within roughly -8 / +13 % of
//  measured strokes, see the plan's 3.4): every preset can be overridden and saved by the golfer,
//  and reset to the suggestion. The green inputs and the personal calibration are `GreenConditions`.
//

import Foundation

/// One putt length the golfer practises, with an optional backswing length of their own.
nonisolated struct PuttPreset: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    /// The putt's length in feet.
    var feet: Double
    /// The golfer's own backswing length for this putt, in LEDs. Nil = use the suggested length.
    var savedReachLeds: Int?

    init(id: UUID = UUID(), feet: Double, savedReachLeds: Int? = nil) {
        self.id = id
        self.feet = feet
        self.savedReachLeds = savedReachLeds
    }

    /// "5 ft", "7.5 ft".
    var label: String { PuttDistance.label(feet: feet) }
}

/// The green a suggested length is for, and the golfer's personal calibration. App settings, not
/// stick settings. Field names as in the web page and the shared vectors.
nonisolated struct GreenConditions: Equatable, Codable, Sendable {
    /// Green speed: feet a Stimpmeter ball rolls. 6…14 in half-foot steps.
    var stimp: Double
    /// Slope along the line of the putt, in percent, uphill positive. −4…+4 in whole percent.
    var slopePct: Double
    /// How far past the hole the putt is aimed to finish, in inches, valued on a level green: 0, 6, 12 or 18.
    var pastIn: Double
    /// Personal calibration, a factor on the backswing. 0.75…1.35.
    var cal: Double

    static let `default` = GreenConditions(stimp: 10, slopePct: 0, pastIn: 12, cal: 1.0)

    static let stimpRange: ClosedRange<Double> = 6...14
    static let slopeRange: ClosedRange<Double> = -4...4
    static let pastChoices: [Double] = [0, 6, 12, 18]
    static let pastRange: ClosedRange<Double> = 0...18
    static let calRange: ClosedRange<Double> = 0.75...1.35

    init(stimp: Double, slopePct: Double, pastIn: Double, cal: Double) {
        self.stimp = stimp
        self.slopePct = slopePct
        self.pastIn = pastIn
        self.cal = cal
    }

    private enum CodingKeys: String, CodingKey { case stimp, slopePct, pastIn, cal }

    /// Field by field, like the web page's `cleanGreen`: a field that is missing or not a number
    /// takes the default's, so one bad field in a stored green does not throw away the rest.
    /// Callers clamp the result.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        func field(_ key: CodingKeys, _ fallback: Double) -> Double {
            ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil) ?? fallback
        }
        self.init(stimp: field(.stimp, d.stimp), slopePct: field(.slopePct, d.slopePct),
                  pastIn: field(.pastIn, d.pastIn), cal: field(.cal, d.cal))
    }

    /// The same green on the level: what every launch starts on (plan 3.2).
    var level: GreenConditions {
        var g = self
        g.slopePct = 0
        return g
    }

    /// Inside the ranges and on the steps above, as the web page's `cleanGreen` and `clampSlope`
    /// round them: to the nearest step, half-way upward (`Math.round`), so a roll past of 3, 9 or
    /// 15 in goes to 6, 12 or 18 and a slope of −2.5 % to −2 %. A value that is not finite takes the
    /// default's.
    func clamped() -> GreenConditions {
        let d = Self.default
        func finite(_ x: Double, _ fallback: Double) -> Double { x.isFinite ? x : fallback }
        let stimp = (Self.roundHalfUp(finite(stimp, d.stimp) * 2) / 2).clamped(to: Self.stimpRange)
        let slope = Self.roundHalfUp(finite(slopePct, d.slopePct)).clamped(to: Self.slopeRange)
        let past = (Self.roundHalfUp(finite(pastIn, d.pastIn) / 6) * 6).clamped(to: Self.pastRange)
        return GreenConditions(stimp: stimp, slopePct: slope, pastIn: past,
                               cal: finite(cal, d.cal).clamped(to: Self.calRange))
    }

    /// JavaScript's `Math.round` for a finite value: the nearest integer, half-way toward +∞, and
    /// +0 rather than −0 (`floor(x + 0.5)` is wrong just below a half). For the web page's roundings.
    static func roundHalfUp(_ x: Double) -> Double {
        let f = x.rounded(.down)
        return x - f >= 0.5 ? f + 1 : f + 0                    // + 0 turns −0 into +0
    }
}

nonisolated enum PuttDistance {

    /// The lengths every golfer starts with.
    static let standardFeet: [Double] = [5, 10, 15, 20, 30]
    /// What a custom length is clamped to. The upper end is roughly where the strip runs out.
    static let feetRange: ClosedRange<Double> = 1...60

    /// The distance model the suggestions follow. `puttModelVersion` in UserDefaults records the one
    /// the stored configurations were last migrated to (`PuttModelMigration`).
    static let modelVersion = 2

    // Distance model 2 (file header).
    static let stimpReleaseSpeed = 1.83         // m/s: the ball's speed leaving a Stimpmeter
    static let gravity = 9.81                   // m/s²
    static let rollingFraction = 5.0 / 7.0      // of g along the slope, for a ball rolling without slipping
    static let skidFactor = 1.20                // ball launch speed over its speed once rolling
    static let ballPerHeadSpeed = 1.67          // ball launch speed over putter head speed at impact
    private static let metresPerFoot = 0.3048
    private static let metresPerInch = 0.0254

    /// One suggested backswing, the contract the web page and the shared vectors use.
    struct Suggestion: Equatable, Sendable {
        /// The backswing in LEDs, unrounded.
        let ideal: Double
        /// `ideal` rounded and kept on the strip: what the stick is given.
        let reach: Int
        /// The putt needs more backswing than the strip has; `reach` is the longest it shows.
        let exceedsStrip: Bool
        /// Downhill steep enough that gravity cancels more than half the green's friction, where
        /// the suggestion is less reliable.
        let steep: Bool
        /// The downhill slope, in percent, where `steep` starts on this green.
        let steepLimitPct: Double
    }

    /// The suggested backswing for a putt of `feet` (callers keep it in `feetRange`; 0 is accepted)
    /// with a `downswingMs` downswing at `release` (0…100) on `green` (clamped by the caller).
    /// Every expression is the web page's `suggest`, operation for operation and in its order, so the
    /// two agree bit for bit (PuttDistanceVectorTests compares `ideal` exactly).
    static func suggest(feet: Double, downswingMs: Int, release: Int, green: GreenConditions) -> Suggestion {
        let (a, aEff) = deceleration(green)
        let d = (feet.isFinite ? max(feet, 0) : 0) * metresPerFoot
        let vRoll = (2 * aEff * d + 2 * a * (green.pastIn * metresPerInch)).squareRoot()
        let vHead = vRoll * skidFactor / ballPerHeadSpeed
        let k = 1 / StrokeKinematics.puttSigma(release01: Double(release) / 100)
        let ideal = green.cal * k * (Double(downswingMs) / 1000) * vHead / (0.01 * StrokeKinematics.cmPerLed)
        let range = Param.reachLeds.clampRange
        let rounded = ideal.rounded()
        let reach = rounded.isNaN ? range.lowerBound
            : Int(min(max(rounded, Double(range.lowerBound)), Double(range.upperBound)))
        return Suggestion(ideal: ideal, reach: reach,
                          exceedsStrip: rounded > Double(range.upperBound),
                          steep: rollingFraction * gravity * (-green.slopePct / 100) > a / 2,
                          steepLimitPct: 100 * a / (2 * rollingFraction * gravity))
    }

    /// The green's rolling deceleration on the level (`a`) and along the line of the putt (`aEff`,
    /// floored at a quarter of `a`), in m/s². The web page's `greenDecel`.
    private static func deceleration(_ green: GreenConditions) -> (a: Double, aEff: Double) {
        let a = stimpReleaseSpeed * stimpReleaseSpeed / (2 * green.stimp * metresPerFoot)
        return (a, max(a + rollingFraction * gravity * (green.slopePct / 100), a / 4))
    }

    // MARK: Personal calibration (plan 3.3)

    /// The rolls, in feet, a calibration accepts.
    static let calibrationRollRange: ClosedRange<Double> = 1...150
    /// The shortest putt length a calibration is offered on: the chain runs low on short putts (plan 3.4).
    static let calibrationMinFeet: Double = 8

    /// A new personal calibration, and whether the range held it back.
    struct Calibration: Equatable, Sendable {
        /// The new `GreenConditions.cal`, inside `GreenConditions.calRange`.
        let cal: Double
        /// The roll asked for more than the range allows; `cal` is the nearest bound.
        let clamped: Bool
    }

    /// The calibration that makes the suggestion for a `feet` putt on `green` (its `cal` the one in
    /// use) roll the golfer's ball as far as the model aims, from `rollFt`, how far it actually
    /// rolled. The same contract as the web page's `calibrate`:
    ///
    ///     target  = D + past · a / a_eff      the roll aimed for (D + past on a level green), in feet
    ///     played  = reach / ideal              the stick plays the rounded reach, not the ideal
    ///     cal_new = clamp(cal · played · √(target / roll), 0.75, 1.35)
    ///
    /// Roll goes as the square of the stroke, hence the square root. Nil when `rollFt` is not a roll
    /// in `calibrationRollRange`.
    static func calibrate(feet: Double, downswingMs: Int, release: Int, green: GreenConditions,
                          rollFt: Double) -> Calibration? {
        guard rollFt.isFinite, calibrationRollRange.contains(rollFt) else { return nil }
        let (a, aEff) = deceleration(green)
        let s = suggest(feet: feet, downswingMs: downswingMs, release: release, green: green)
        let target = feet + (green.pastIn / 12) * a / aEff
        let raw = green.cal * (Double(s.reach) / s.ideal) * (target / rollFt).squareRoot()
        let cal = raw.clamped(to: GreenConditions.calRange)
        return Calibration(cal: cal, clamped: cal != raw)
    }

    /// Distance model 1's suggestion (Grober's resonant stroke, 0.62 average over impact speed,
    /// ball 1.6 × head, Stimp 10, ball stopping at the hole), exactly as it was stored. Kept only so
    /// `PuttModelMigration` can tell which stored configurations were following it; nothing else
    /// may call it. Its own 0.6944 cm per LED is part of reproducing the stored numbers.
    static func legacySuggestedReachLeds(feet: Double, downswingMs: Int) -> Int {
        let ballSpeed = 1.83 * (max(feet, 0) / 10.0).squareRoot()                        // m/s
        let headSpeed = ballSpeed / 1.6
        let meters = 9.0 * 3.0.squareRoot() / (8.0 * Double.pi) * (Double(downswingMs) / 1000.0) * headSpeed
        let leds = (meters * 100.0 / 0.6944).rounded()
        return Int(leds).clamped(to: Param.reachLeds.clampRange)
    }

    static func label(feet: Double) -> String {
        feet == feet.rounded() ? "\(Int(feet)) ft" : String(format: "%.1f ft", feet)
    }

    /// The starting library: the standard lengths, all on their suggested backswing.
    static func standardPresets() -> [PuttPreset] { standardFeet.map { PuttPreset(feet: $0) } }
}
