//
//  WedgeDistance.swift
//  OSSTempo
//
//  The Wedge shot's carry chain (docs/swing-model.md, section 8; model version 1): a carry in
//  yards, the club's loft and a trajectory give the swing length and release whose comet plays the
//  head speed that carry needs, at the golfer's own downswing time (the tempo is never changed).
//  The physics is SI (m, m/s); yards meet it at one place, `carryYd * metresPerYard` in `need`.
//
//      δ      = delivery(C)                    degrees the shot delivers below a full swing's loft
//      φ      = (loft − 1 − δ) + T             spin loft (face against path); T the trajectory step
//      α      = −8 + 3·min(δ, 8)/8             attack angle, degrees
//      smash, launch = impact(φ, α)            rigid-body impact per unit head speed
//      vBall  = ballSpeed(launch, C in m)      the embedded flight table
//      vNeed  = cal·vBall/smash                head speed the carry needs, m/s
//      S*     : modelSpeed(S*, r(S*), T_d) = vNeed, by 64 halvings of [1, 247]
//
//  REPRODUCIBILITY. This is a port of the web page's chain (`web/index.html`, "the Wedge carry
//  chain") and must reproduce the shared `wedge_distance_vectors.json`: vNeed, S*, carry and cal to
//  1e-9 relative; swing, release, the flags and the shown yards and percent exactly
//  (WedgeDistanceVectorTests). So every expression is the page's, in IEEE doubles, with its
//  operation order and parenthesisation: every interpolation is y0 + (y1 − y0)·((x − x0)/(x1 − x0)),
//  degrees go to radians as `x * radPerDeg` and back as `/ radPerDeg`, the bisections are a fixed
//  64 halvings, the smash is `sqrt(vn·vn + vt·vt)` (never `hypot`), and the roundings are
//  JavaScript's `Math.round` (`jsRounded`) and `Math.floor`. Only `cos`, `sin` and `atan2` (all in `impact`) may
//  differ from the page's in the last bit; section 8 explains why no rounded answer depends on it.
//  Nothing here reads a mode, the profile or any setting: every function reads only its arguments.
//

import Foundation

nonisolated enum WedgeDistance {

    /// The chain's version (the page's `WEDGE_MODEL_VERSION`): bumped whenever it answers
    /// differently; the shared vectors' `model`. A calibration from another version is dropped.
    static let modelVersion = 1

    /// The shot's trajectory: a step on the spin loft, the ±5° band (about ±3.3° of launch).
    enum Trajectory: String, CaseIterable, Codable, Sendable {
        case low, standard, high

        /// The step added to the spin loft, degrees.
        var spinLoftStepDeg: Double {
            switch self {
            case .low: return -5
            case .standard: return 0
            case .high: return 5
            }
        }
    }

    // MARK: Constants (section 8)

    /// Metres per yard, exact by definition.
    static let metresPerYard = 0.9144
    private static let radPerDeg = Double.pi / 180

    /// Delivery δ (deg) against carry (yd), piecewise linear and held outside: 15 yd from Rice 2018's
    /// chip (smash 0.95 with a 58°); 30 / 51 / 72 yd fitted so the pitch presets' 134 / 156 / 181°
    /// come back at release 0; 114.59 yd the full 56° delivery, at the carry a full PW-speed swing reaches.
    static let deliveryKnots: [(x: Double, y: Double)] = [(15, 3.886), (30, 8.433), (51, 13.331), (72, 14.256), (114.59, 8.038)]

    /// Impact: head and ball mass (kg) and the coefficient of restitution.
    static let headKg = 0.295, ballKg = 0.04593, cor = 0.78
    /// The normal impulse's effective mass share.
    private static let massShare = headKg / (headKg + ballKg)
    /// The tangential share for a rolling ball.
    private static let tangentialShare = 1 / (3.5 + ballKg / headKg)

    /// The flight table's rows (launch, deg) and columns (carry, m).
    static let tableLaunchDeg: [Double] = [16, 20, 24, 28, 32, 36, 40]
    static let tableCarryM: [Double] = [1, 2, 3, 4, 6, 8, 10, 13, 16, 20, 25, 30, 35, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130]
    /// Ball speed (m/s) a carry needs, by launch (rows) and carry (columns): a 2-D point-mass
    /// integration (Smits & Smith 1994 coefficients scaled to TrackMan averages, 2 ms step), rounded to
    /// 0.01. The page's literal table, digit for digit.
    static let ballSpeedTable: [[Double]] = [
        [4.31, 6.09, 7.44, 8.58, 10.48, 12.08, 13.45, 15.25, 16.82, 18.66, 20.64, 22.36, 23.91, 25.37, 28.07, 30.58, 32.97, 35.29, 37.59, 39.91, 42.29, 44.76, 47.37],
        [3.92, 5.54, 6.77, 7.82, 9.57, 11.04, 12.34, 14.04, 15.55, 17.34, 19.3, 21.03, 22.59, 24.03, 26.71, 29.23, 31.67, 34.06, 36.47, 38.92, 41.46, 44.15, 47.02],
        [3.65, 5.15, 6.31, 7.29, 8.93, 10.32, 11.55, 13.19, 14.64, 16.38, 18.33, 20.08, 21.66, 23.12, 25.82, 28.38, 30.88, 33.37, 35.9, 38.52, 41.27, 44.24, 47.44],
        [3.45, 4.88, 5.98, 6.91, 8.48, 9.81, 10.99, 12.57, 13.98, 15.7, 17.64, 19.4, 21.01, 22.51, 25.29, 27.92, 30.52, 33.14, 35.84, 38.67, 41.71, 45.06, 48.73],
        [3.32, 4.69, 5.75, 6.65, 8.17, 9.46, 10.6, 12.14, 13.53, 15.23, 17.17, 18.95, 20.6, 22.14, 25.03, 27.77, 30.51, 33.32, 36.25, 39.39, 42.84, 46.71, 51.08],
        [3.23, 4.57, 5.6, 6.48, 7.96, 9.22, 10.35, 11.86, 13.24, 14.93, 16.89, 18.71, 20.4, 22, 25.02, 27.92, 30.86, 33.92, 37.18, 40.76, 44.83, 49.49, 55.15],
        [3.17, 4.49, 5.51, 6.37, 7.84, 9.09, 10.21, 11.72, 13.09, 14.8, 16.8, 18.66, 20.42, 22.09, 25.28, 28.39, 31.6, 35.01, 38.77, 43.06, 48.13, 54.47, 62.46],
    ]
    private static let tableLaunchStep = 4.0
    /// The table's carry knots with the (0, 0) knot in front, their square roots, and the rows to match.
    private static let knotM: [Double] = [0] + tableCarryM
    private static let knotRoot: [Double] = knotM.map { sqrt($0) }
    private static let knotV: [[Double]] = ballSpeedTable.map { [0] + $0 }

    /// The club width W (m) a swing length (deg) plays at, piecewise linear and held outside: each pitch
    /// anchor's measured E2 width (You & Lee 2016) and the pitching wedge's 1.08 (Madrid 2020).
    static let widthKnots: [(x: Double, y: Double)] = [(134, 1.01), (156, 1.04), (181, 1.07), (247, 1.08)]

    /// Every reader of the swing length clamps it to the firmware's 1...300 (`clampSwing`).
    private static let swingClampMin = 1, swingClampMax = 300
    /// The solve's bracket: 1° to the full PW's 247° (release 100).
    static let swingMinDeg = 1.0, swingFullDeg = 247.0
    /// `carryFor`'s bracket top, yd.
    static let carryTopYd = 175.0
    /// Every bisection is exactly this many halvings.
    static let halvings = 64

    // The card's limits.
    /// The carry stepper, yd.
    static let carryRangeYd: ClosedRange<Double> = 1...140
    /// The loft stepper, degrees.
    static let loftRangeDeg: ClosedRange<Double> = 46...60
    /// A suggestion above this share of a full swing's speed is near full.
    static let nearFullShare = 0.95
    /// An estimated carry above this is shown as "more than 160 yd".
    static let shownMaxYd = 160.0
    /// The carries a calibration accepts, yd.
    static let carriedRangeYd: ClosedRange<Double> = 10...160
    /// The calibration factor's range (the putt's).
    static let calRange: ClosedRange<Double> = 0.75...1.35

    // MARK: Results

    /// The head speed a carry needs, and the links behind it.
    struct Need: Equatable, Sendable {
        /// Head speed the carry needs, m/s.
        let vNeed: Double
        /// Ball speed the carry needs, m/s.
        let vBall: Double
        /// Ball speed over head speed.
        let smash: Double
        /// Launch angle, degrees.
        let launch: Double
        /// Spin loft (face against path), degrees.
        let spinLoft: Double
        /// Attack angle, degrees.
        let attack: Double
        /// Degrees the shot delivers below a full swing's loft.
        let delivery: Double
    }

    /// The card's suggestion for a carry.
    struct Suggestion: Equatable, Sendable {
        /// Head speed the carry needs, m/s.
        let vNeed: Double
        /// The swing length whose comet plays `vNeed`, unrounded, degrees.
        let sStar: Double
        /// `sStar` rounded: what the stick is given. Nil when out of reach (nothing is written).
        let swing: Int?
        /// The release rule at `swing`, 0...100. Nil when out of reach.
        let release: Int?
        /// More than a full swing reaches at this tempo (the page's `out`).
        let outOfReach: Bool
        /// In reach, but above 95% of a full swing's speed (the page's `warn`); false when out of reach.
        let nearFull: Bool
    }

    /// The carry a played swing reaches.
    struct Carry: Equatable, Sendable {
        /// The carry, yd, unrounded.
        let carryYd: Double
        /// The whole yards the card shows; nil above 160 yd ("more than 160 yd").
        let shownYd: Int?
    }

    /// A new calibration factor.
    struct Calibration: Equatable, Sendable {
        /// The factor, inside `calRange`.
        let cal: Double
        /// The raw factor was outside `calRange`; `cal` is the nearest bound.
        let clamped: Bool
        /// The whole percent shown, |cal − 1|·100 rounded (more speed when cal > 1).
        let pct: Int
    }

    // MARK: The chain

    /// δ (deg) for a carry (yd).
    static func delivery(carryYd: Double) -> Double { knots(deliveryKnots, carryYd) }

    /// The club width W (m) a swing length (deg) plays at.
    static func width(swingDeg: Double) -> Double { knots(widthKnots, swingDeg) }

    /// The Wedge release rule r(S), 0...1: 0 up to 181° (chips and pitches are one lever), rising
    /// linearly to 1, the full PW, at 247°; on the knots of the Wedge c, so the speed is continuous and
    /// strictly increasing in S.
    static func releaseRule(swingDeg swing: Double) -> Double {
        swing <= 181 ? 0 : swing < 247 ? (swing - 181) / 66 : 1
    }

    /// The Wedge release law c(S) in doubles (section 3.3): 0 up to 181°, 0.030 at 247° and on.
    static func releaseC(swingDeg S: Double) -> Double {
        if S <= 181 { return 0 }
        if S < 247 { return 0.030 * ((S - 181) / 66) }
        return 0.030
    }

    /// Smash (ball over head speed) and launch (deg) for a spin loft and attack angle (deg): normal
    /// (1 + e)·MF·cos φ, tangential TF·sin φ.
    static func impact(spinLoftDeg: Double, attackDeg: Double) -> (smash: Double, launch: Double) {
        let p = spinLoftDeg * radPerDeg
        let vn = ((1 + cor) * massShare) * cos(p), vt = tangentialShare * sin(p)
        return (sqrt(vn * vn + vt * vt), (spinLoftDeg + attackDeg) - atan2(vt, vn) / radPerDeg)
    }

    /// Ball speed (m/s) a carry (m) needs at a launch (deg), from the table: the carry segment is the
    /// first knot at or past it (the last one past 130 m, extended), each bracketing launch row is read
    /// in √carry, then the two are blended in launch (clamped to 16...40).
    static func ballSpeed(launchDeg: Double, carryM: Double) -> Double {
        let first = tableLaunchDeg[0], last = tableLaunchDeg[tableLaunchDeg.count - 1]
        let L = launchDeg < first ? first : launchDeg > last ? last : launchDeg
        guard L.isFinite else { return .nan }                  // the page throws here; nothing reaches it
        let i = min(tableLaunchDeg.count - 2, Int(((L - first) / tableLaunchStep).rounded(.down)))
        let f = (L - tableLaunchDeg[i]) / tableLaunchStep
        var j = 1
        while j < knotM.count - 1 && carryM > knotM[j] { j += 1 }
        let t = (sqrt(carryM) - knotRoot[j - 1]) / (knotRoot[j] - knotRoot[j - 1])
        let lo = knotV[i], hi = knotV[i + 1]
        let a = lo[j - 1] + (lo[j] - lo[j - 1]) * t, b = hi[j - 1] + (hi[j] - hi[j - 1]) * t
        return a + (b - a) * f
    }

    /// The head speed a carry of `carryYd` needs with a `loftDeg` club on `trajectory`, scaled by the
    /// golfer's factor `cal` (1 uncalibrated).
    static func need(carryYd: Double, loftDeg: Double, trajectory: Trajectory, cal: Double) -> Need {
        let delta = delivery(carryYd: carryYd)
        let spinLoft = ((loftDeg - 1) - delta) + trajectory.spinLoftStepDeg
        let attack = -8 + (3 * min(delta, 8)) / 8
        let (smash, launch) = impact(spinLoftDeg: spinLoft, attackDeg: attack)
        let vBall = ballSpeed(launchDeg: launch, carryM: carryYd * metresPerYard)
        return Need(vNeed: (cal * vBall) / smash, vBall: vBall, smash: smash, launch: launch,
                    spinLoft: spinLoft, attack: attack, delivery: delta)
    }

    /// The comet's impact speed as a real club's (m/s): v = (1 − c)·(2 + 0.25 r)·W(S)·S (rad) / T_d (s),
    /// for a swing length (deg), a release `release01` 0...1 and a downswing time (ms). Strictly
    /// increasing in S at r(S).
    static func modelSpeed(swingDeg swing: Double, release01 r: Double, downswingMs: Int) -> Double {
        ((((1 - releaseC(swingDeg: swing)) * (2 + 0.25 * r)) * width(swingDeg: swing)) * swing) * radPerDeg
            / (Double(downswingMs) / 1000)
    }

    /// The card's suggestion for a carry (callers hold it to `carryRangeYd` and the loft to
    /// `loftRangeDeg`) at the golfer's downswing time.
    static func suggest(carryYd: Double, loftDeg: Double, trajectory: Trajectory, cal: Double,
                        downswingMs: Int) -> Suggestion {
        let vNeed = need(carryYd: carryYd, loftDeg: loftDeg, trajectory: trajectory, cal: cal).vNeed
        let vFull = modelSpeed(swingDeg: swingFullDeg, release01: 1, downswingMs: downswingMs)
        let sStar = halve(swingMinDeg, swingFullDeg) {
            modelSpeed(swingDeg: $0, release01: releaseRule(swingDeg: $0), downswingMs: downswingMs) < vNeed
        }
        let out = vNeed > vFull
        let swing = out ? nil : Int(sStar.jsRounded)
        return Suggestion(vNeed: vNeed, sStar: sStar, swing: swing,
                          release: swing.map { Int((100 * releaseRule(swingDeg: Double($0))).jsRounded) },
                          outOfReach: out, nearFull: !out && vNeed > nearFullShare * vFull)
    }

    /// The carry a played swing reaches: the chain's inverse, by 64 halvings of [0, 175] yd. `swing`
    /// (deg) and `release` (0...100) as the profile holds them, whatever set them.
    static func carryFor(swing: Int, release: Int, downswingMs: Int, loftDeg: Double,
                         trajectory: Trajectory, cal: Double) -> Carry {
        let v = modelSpeed(swingDeg: clampSwing(swing), release01: Double(release) / 100, downswingMs: downswingMs)
        let carryYd = halve(0, carryTopYd) {
            need(carryYd: $0, loftDeg: loftDeg, trajectory: trajectory, cal: cal).vNeed < v
        }
        return Carry(carryYd: carryYd, shownYd: carryYd > shownMaxYd ? nil : Int(carryYd.jsRounded))
    }

    /// The out-of-reach line's "about {max} yd": the most a full swing (247°, release 100) reaches at
    /// this tempo, in whole yards rounded DOWN, so it never names a carry the card refuses.
    static func aboutYd(downswingMs: Int, loftDeg: Double, trajectory: Trajectory, cal: Double) -> Int {
        let full = carryFor(swing: Int(swingFullDeg), release: 100, downswingMs: downswingMs,
                            loftDeg: loftDeg, trajectory: trajectory, cal: cal)
        return Int(full.carryYd.rounded(.down))
    }

    /// Calibration: what the played swing (`swing` and `release` as the profile holds them) carried,
    /// `carriedYd`, against what the uncalibrated chain needs there:
    /// cal = v(played) / vNeed(carried, cal 1), clamped to `calRange`. It replaces the old factor
    /// (never accumulates). Nil when `carriedYd` is not a carry in `carriedRangeYd`.
    static func calibrate(swing: Int, release: Int, downswingMs: Int, loftDeg: Double,
                          trajectory: Trajectory, carriedYd: Double) -> Calibration? {
        guard carriedYd >= carriedRangeYd.lowerBound && carriedYd <= carriedRangeYd.upperBound else { return nil }
        let raw = modelSpeed(swingDeg: clampSwing(swing), release01: Double(release) / 100, downswingMs: downswingMs)
            / need(carryYd: carriedYd, loftDeg: loftDeg, trajectory: trajectory, cal: 1).vNeed
        let cal = min(calRange.upperBound, max(calRange.lowerBound, raw))
        return Calibration(cal: cal, clamped: cal != raw, pct: Int((100 * abs(cal - 1)).jsRounded))
    }

    // MARK: Helpers

    /// Piecewise linear through `knots` (x increasing), held at the end values outside.
    private static func knots(_ knots: [(x: Double, y: Double)], _ x: Double) -> Double {
        if x <= knots[0].x { return knots[0].y }
        for i in 1..<knots.count {
            let (x1, y1) = knots[i]
            if x <= x1 {
                let (x0, y0) = knots[i - 1]
                return y0 + (y1 - y0) * ((x - x0) / (x1 - x0))
            }
        }
        return knots[knots.count - 1].y
    }

    /// Exactly `halvings` halvings of [lo, hi]: `lo` moves while `below(mid)`. The midpoint of the last bracket.
    private static func halve(_ lo: Double, _ hi: Double, below: (Double) -> Bool) -> Double {
        var lo = lo, hi = hi
        for _ in 0..<halvings {
            let mid = (lo + hi) / 2
            if below(mid) { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// The swing length as every reader plays it: 1...300, so a zero plays as 1.
    private static func clampSwing(_ swing: Int) -> Double {
        Double(swing < swingClampMin ? swingClampMin : swing > swingClampMax ? swingClampMax : swing)
    }}
