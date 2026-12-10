//
//  PuttPreset.swift
//  OSSTempo
//
//  Putt-length presets: "I am practising a 10 ft putt" → how far back to take the putter.
//
//  The physics is Grober's distance-control result ("Resonance as a Means of Distance Control in
//  Putting", arXiv:1103.2827): a resonant stroke keeps its TIME fixed for every putt and controls
//  distance with backswing LENGTH alone, with
//
//      head speed at impact = backswing length / (0.62 × downswing time)          (his eq. 15)
//      roll distance ∝ (head speed)²  ⇒  roll distance ∝ (backswing length)²      (his eq. 16)
//
//  The square law is his and is solid: four times the putt needs twice the backswing. Turning it
//  into centimetres needs two things he deliberately leaves out, because they vary by green and
//  putter, so the numbers below are a sensible STARTING POINT, not a measurement:
//    - green speed: a Stimpmeter releases the ball at 1.83 m/s and reads how many feet it rolls;
//    - how much faster the ball leaves than the putter head arrives.
//  That is why every preset can be overridden and saved by the golfer, and reset to the suggestion.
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

nonisolated enum PuttDistance {

    /// The lengths every golfer starts with.
    static let standardFeet: [Double] = [5, 10, 15, 20, 30]
    /// What a custom length is clamped to. The upper end is roughly where the strip runs out.
    static let feetRange: ClosedRange<Double> = 1...60

    // Assumptions behind the suggested lengths (see the file header).
    static let stimpFeet = 10.0                 // a medium-speed green
    static let stimpReleaseSpeed = 1.83         // m/s: the ball's speed leaving a Stimpmeter
    static let ballPerHeadSpeed = 1.6           // ball launch speed ÷ putter head speed at impact
    /// Average ÷ impact head speed over a resonant downswing, 9√3/(8π) ≈ 0.62 (Grober eq. 14).
    static let averageOverImpactSpeed = 9.0 * 3.0.squareRoot() / (8.0 * Double.pi)

    /// Suggested backswing length, in LEDs, for a putt of `feet` at the given downswing time.
    /// It depends on the tempo because a quicker stroke reaches the same head speed over less distance.
    static func suggestedReachLeds(feet: Double, downswingMs: Int) -> Int {
        let ballSpeed = stimpReleaseSpeed * (max(feet, 0) / stimpFeet).squareRoot()        // m/s
        let headSpeed = ballSpeed / ballPerHeadSpeed
        let meters = averageOverImpactSpeed * (Double(downswingMs) / 1000.0) * headSpeed
        let leds = (meters * 100.0 / StrokeKinematics.cmPerLed).rounded()
        return Int(leds).clamped(to: Param.reachLeds.clampRange)
    }

    static func label(feet: Double) -> String {
        feet == feet.rounded() ? "\(Int(feet)) ft" : String(format: "%.1f ft", feet)
    }

    /// The starting library: the standard lengths, all on their suggested backswing.
    static func standardPresets() -> [PuttPreset] { standardFeet.map { PuttPreset(feet: $0) } }
}
