//
//  PuttPresetTests.swift
//  OSSTempoTests
//
//  The putt-length model (distance model 2): the suggested lengths at the default tempo and green,
//  pinned by hand and once more from a plainly written chain; how they scale with the putt, the
//  tempo, the release, the green and the calibration; the strip and steep flags; the green inputs'
//  clamps; and model 1's formula, kept for the migration.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct PuttPresetTests {

    private let down = Profile.puttDefault.downswingMs       // 317 ms

    private func suggest(_ feet: Double, _ downswingMs: Int = 317, release: Int = 0,
                         green: GreenConditions = .default) -> PuttDistance.Suggestion {
        PuttDistance.suggest(feet: feet, downswingMs: downswingMs, release: release, green: green)
    }

    private func green(stimp: Double = 10, slopePct: Double = 0, pastIn: Double = 12, cal: Double = 1) -> GreenConditions {
        GreenConditions(stimp: stimp, slopePct: slopePct, pastIn: pastIn, cal: cal)
    }

    // MARK: The suggested lengths (Stimp 10, level, 12 in past, cal 1, release 0)

    @Test func suggestedLengthsAtTheDefaultTempo() {
        #expect(down == 317)
        #expect(PuttDistance.standardFeet.map { suggest($0).reach } == [23, 31, 38, 43, 53])   // 5 / 10 / 15 / 20 / 30 ft
        #expect(suggest(3).reach == 19)
        #expect(abs(suggest(5).ideal - 23.25) < 0.01)
        #expect(abs(suggest(10).ideal - 31.48) < 0.01)
        for feet in [3.0, 5, 10, 15, 20, 30] {
            let s = suggest(feet)
            #expect(!s.exceedsStrip && !s.steep)
            #expect(s.reach == Int(s.ideal.rounded()))
        }
    }

    /// The 10 ft length worked from the definitions, in a different order from the app's chain.
    @Test func tenFeetFromFirstPrinciples() {
        // A Stimpmeter ball leaves at 1.83 m/s and stops 10 ft (3.048 m) away, so the green slows a
        // rolling ball at v² / 2d.
        let decel = 1.83 * 1.83 / (2 * 3.048)
        // To roll the 10 ft and 12 in (0.3048 m) on past the hole, the ball starts at √(2 · decel · s).
        let launch = (2 * decel * (3.048 + 0.3048)).squareRoot()
        // It skids first, so it leaves 1.20 × faster than it rolls, and 1.67 × faster than the head.
        let head = launch * 1.20 / 1.67
        // Uniform acceleration from the top: the downswing's average speed is half the impact speed,
        // and it covers the backswing in 0.317 s.
        let backswingMetres = head / 2 * 0.317
        // 144 LEDs to the metre.
        let leds = backswingMetres * 144
        #expect(abs(suggest(10).ideal - leds) < 1e-9)
        #expect(abs(leds - 31.478) < 0.001)
    }

    @Test func firmwareDefaultIsTheFiveFootSuggestion() {
        #expect(Profile.puttDefault.reachLeds == suggest(5, down).reach)
        #expect(Profile.puttDefault.release == 0)
    }

    @Test func itIsModelTwo() {
        #expect(PuttDistance.modelVersion == 2)
    }

    // MARK: How it scales

    /// On a level green the ball needs launch speed² ∝ the roll, putt plus the distance past.
    @Test func backswingGoesWithTheSquareRootOfTheRoll() {
        let five = suggest(5).ideal, twenty = suggest(20).ideal
        #expect(abs(twenty / five - ((20 + 1) / (5 + 1.0)).squareRoot()) < 1e-12)
        let atTheHole = green(pastIn: 0)
        #expect(abs(suggest(20, green: atTheHole).ideal / suggest(5, green: atTheHole).ideal - 2) < 1e-12)
    }

    @Test func aQuickerStrokeNeedsLessBackswingForTheSamePutt() {
        // Same head speed over half the time: half the length.
        #expect(abs(suggest(10, 400).ideal / suggest(10, 200).ideal - 2) < 1e-12)
        #expect(suggest(10, 300).reach == 30)                                 // 29.79
    }

    /// Release raises impact speed over the average (sigma = 2 + 2·release), so the same head speed
    /// needs less backswing.
    @Test func releaseShortensTheBackswing() {
        #expect(abs(suggest(10, release: 30).ideal / suggest(10).ideal - 2 / 2.6) < 1e-12)
        #expect(abs(suggest(10, release: 100).ideal / suggest(10).ideal - 0.5) < 1e-12)
    }

    @Test func calibrationScalesTheBackswing() {
        #expect(abs(suggest(10, green: green(cal: 1.2)).ideal / suggest(10).ideal - 1.2) < 1e-12)
        #expect(abs(suggest(10, green: green(cal: 0.75)).ideal / suggest(10).ideal - 0.75) < 1e-12)
    }

    @Test func greenSpeedAndSlope() {
        #expect(suggest(10, green: green(stimp: 12)).reach < suggest(10).reach)       // faster green: shorter
        #expect(suggest(10, green: green(stimp: 8)).reach > suggest(10).reach)
        #expect(suggest(10, green: green(slopePct: 2)).ideal > suggest(10).ideal)     // uphill: longer
        #expect(suggest(10, green: green(slopePct: -2)).ideal < suggest(10).ideal)
        // The roll past is valued level: only the putt itself feels the slope.
        let a = 1.83 * 1.83 / (2 * 10 * 0.3048), aEff = a + (5.0 / 7.0) * 9.81 * 0.02
        let launch = (2 * aEff * 3.048 + 2 * a * 0.3048).squareRoot()
        #expect(abs(suggest(10, green: green(slopePct: 2)).ideal - launch * 1.2 / 1.67 / 2 * 0.317 * 144) < 1e-9)
    }

    /// Past where gravity would cancel 3/4 of the friction, a guard holds the deceleration at a / 4.
    /// The UI's slopes never get there; the function is still safe if called with one.
    @Test func aSteepDownhillIsFlooredAtAQuarterOfTheFriction() {
        let steep20 = suggest(10, green: green(slopePct: -20)), steep30 = suggest(10, green: green(slopePct: -30))
        #expect(steep20.ideal == steep30.ideal)
        let a = 1.83 * 1.83 / (2 * 10 * 0.3048)
        let launch = (2 * (a / 4) * 3.048 + 2 * a * 0.3048).squareRoot()
        #expect(abs(steep20.ideal - launch * 1.2 / 1.67 / 2 * 0.317 * 144) < 1e-9)
        #expect(steep20.steep)
    }

    // MARK: Flags

    @Test func steepIsWhereGravityCancelsHalfTheFriction() {
        let limits = [6.0, 8, 10, 12, 14].map { suggest(10, green: green(stimp: $0)).steepLimitPct }
        for (got, want) in zip(limits, [6.5, 4.9, 3.9, 3.3, 2.8]) { #expect(abs(got - want) < 0.05) }
        #expect(abs(suggest(10).steepLimitPct - 3.92) < 0.005)
        #expect(!suggest(10, green: green(slopePct: -3)).steep)
        #expect(suggest(10, green: green(slopePct: -4)).steep)
        #expect(!suggest(10, green: green(slopePct: 4)).steep)                       // uphill never is
        #expect(suggest(10, green: green(stimp: 14, slopePct: -3)).steep)            // limit 2.8 there
        #expect(suggest(10, green: green(slopePct: -4)).steepLimitPct == suggest(10).steepLimitPct)
    }

    @Test func aPuttLongerThanTheStripIsFlaggedAndShowsTheLongest() {
        let fiftySix = suggest(56)                                               // 71.65 LEDs
        #expect(fiftySix.exceedsStrip && fiftySix.reach == 71)
        #expect(abs(fiftySix.ideal - 71.65) < 0.01)
        let fiftyFive = suggest(55)
        #expect(!fiftyFive.exceedsStrip && fiftyFive.reach <= 71)
        let far = suggest(60, green: green(cal: 1.35))
        #expect(far.exceedsStrip && far.reach == Param.reachLeds.clampRange.upperBound && far.ideal > 100)
    }

    @Test func suggestionsStayOnTheStrip() {
        #expect(suggest(500, 1500).reach == Param.reachLeds.clampRange.upperBound)
        #expect(suggest(0, green: green(pastIn: 0)).ideal == 0)
        #expect(suggest(0, green: green(pastIn: 0)).reach == Param.reachLeds.clampRange.lowerBound)
        #expect(suggest(0).reach == 9)                                         // the 12 in past alone: 9.49
        #expect(suggest(-3) == suggest(0))
        #expect(suggest(.nan) == suggest(0))
        let noTime = suggest(10, 0)
        #expect(noTime.ideal == 0 && noTime.reach == 1 && !noTime.exceedsStrip)
    }

    // MARK: Green conditions

    @Test func greenConditionsDefault() {
        #expect(GreenConditions.default == GreenConditions(stimp: 10, slopePct: 0, pastIn: 12, cal: 1.0))
        #expect(GreenConditions.default.clamped() == .default)
    }

    @Test func greenConditionsClampAndSnap() {
        let snapped = green(stimp: 10.3, slopePct: 2.6, pastIn: 8, cal: 1.1).clamped()
        #expect(snapped == green(stimp: 10.5, slopePct: 3, pastIn: 6, cal: 1.1))
        #expect(green(stimp: 10.2).clamped().stimp == 10)
        #expect(green(stimp: 3).clamped().stimp == 6)
        #expect(green(stimp: 20).clamped().stimp == 14)
        #expect(green(slopePct: -7).clamped().slopePct == -4)
        #expect(green(slopePct: 9).clamped().slopePct == 4)
        #expect(green(pastIn: 10).clamped().pastIn == 12)
        // Half-way rounds up, as the web page's cleanGreen (Math.round(x / 6) * 6): 3, 9, 15 go long.
        #expect(green(pastIn: 3).clamped().pastIn == 6)
        #expect(green(pastIn: 9).clamped().pastIn == 12)
        #expect(green(pastIn: 15).clamped().pastIn == 18)
        #expect(green(pastIn: 2.9).clamped().pastIn == 0)
        // and the slope as its clampSlope (Math.round): half-way toward uphill.
        #expect(green(slopePct: -2.5).clamped().slopePct == -2)
        #expect(green(slopePct: 2.5).clamped().slopePct == 3)
        #expect(green(slopePct: -0.5).clamped().slopePct == 0)
        #expect(green(pastIn: -5).clamped().pastIn == 0)
        #expect(green(pastIn: 40).clamped().pastIn == 18)
        #expect(green(cal: 0.5).clamped().cal == 0.75)
        #expect(green(cal: 2).clamped().cal == 1.35)
        #expect(green(cal: 1.234).clamped().cal == 1.234)                         // not snapped
        let broken = GreenConditions(stimp: .nan, slopePct: .infinity, pastIn: -.infinity, cal: .nan).clamped()
        #expect(broken == .default)
    }

    @Test func greenConditionsRoundTripThroughJSONWithTheSharedFieldNames() throws {
        let g = green(stimp: 11.5, slopePct: -2, pastIn: 18, cal: 1.08)
        let data = try JSONEncoder().encode(g)
        #expect(try JSONDecoder().decode(GreenConditions.self, from: data) == g)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["stimp", "slopePct", "pastIn", "cal"])
        let web = Data(#"{"stimp":12,"slopePct":-1,"pastIn":6,"cal":1}"#.utf8)
        #expect(try JSONDecoder().decode(GreenConditions.self, from: web) == green(stimp: 12, slopePct: -1, pastIn: 6))
    }

    // MARK: Model 1, kept for the migration only

    @Test func legacySuggestionIsModelOneExactly() {
        let leds = PuttDistance.standardFeet.map { PuttDistance.legacySuggestedReachLeds(feet: $0, downswingMs: 325) }
        #expect(leds == [23, 33, 41, 47, 58])                // 5 / 10 / 15 / 20 / 30 ft at the old 650 / 325
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 3, downswingMs: 325) == 18)
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 10, downswingMs: 300) == 31)
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 500, downswingMs: 1500) == 71)
        #expect(PuttDistance.legacySuggestedReachLeds(feet: 0, downswingMs: 325) == 1)
    }

    // MARK: Presets

    @Test func labels() {
        #expect(PuttDistance.label(feet: 5) == "5 ft")
        #expect(PuttDistance.label(feet: 7.5) == "7.5 ft")
        #expect(PuttPreset(feet: 30).label == "30 ft")
    }

    @Test func presetsRoundTripThroughJSON() throws {
        let presets = [PuttPreset(feet: 5), PuttPreset(feet: 12, savedReachLeds: 40)]
        let back = try JSONDecoder().decode([PuttPreset].self, from: JSONEncoder().encode(presets))
        #expect(back == presets)
    }
}
