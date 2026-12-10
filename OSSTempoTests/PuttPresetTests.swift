//
//  PuttPresetTests.swift
//  OSSTempoTests
//
//  The putt-length model: Grober's square law, the suggested lengths at the default tempo, and
//  the firmware default being the 5 ft suggestion.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct PuttPresetTests {

    private let down = Profile.puttDefault.downswingMs       // 325 ms

    @Test func suggestedLengthsAtTheDefaultTempo() {
        let leds = PuttDistance.standardFeet.map { PuttDistance.suggestedReachLeds(feet: $0, downswingMs: down) }
        #expect(leds == [23, 33, 41, 47, 58])                // 5 / 10 / 15 / 20 / 30 ft
        #expect(PuttDistance.suggestedReachLeds(feet: 3, downswingMs: down) == 18)
    }

    @Test func firmwareDefaultIsTheFiveFootSuggestion() {
        #expect(Profile.puttDefault.reachLeds == PuttDistance.suggestedReachLeds(feet: 5, downswingMs: down))
    }

    @Test func rollDistanceGoesWithTheSquareOfBackswingLength() {
        // Grober eq. 16: four times the putt needs twice the backswing (within LED rounding).
        let five = Double(PuttDistance.suggestedReachLeds(feet: 5, downswingMs: down))
        let twenty = Double(PuttDistance.suggestedReachLeds(feet: 20, downswingMs: down))
        #expect(abs(twenty / five - 2.0) < 0.06)
    }

    @Test func aQuickerStrokeNeedsLessBackswingForTheSamePutt() {
        // Head speed = length / (0.62 × downswing time): halve the time, halve the length.
        let slow = PuttDistance.suggestedReachLeds(feet: 10, downswingMs: 400)
        let fast = PuttDistance.suggestedReachLeds(feet: 10, downswingMs: 200)
        #expect(abs(Double(slow) / Double(fast) - 2.0) < 0.06)
    }

    @Test func suggestionsStayOnTheStrip() {
        #expect(PuttDistance.suggestedReachLeds(feet: 500, downswingMs: 1500) == Param.reachLeds.clampRange.upperBound)
        #expect(PuttDistance.suggestedReachLeds(feet: 0, downswingMs: down) == Param.reachLeds.clampRange.lowerBound)
    }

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
