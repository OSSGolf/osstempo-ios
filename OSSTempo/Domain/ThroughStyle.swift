//
//  ThroughStyle.swift
//  OSSTempo
//
//  The through-swing styles and the rules for what shows and what a stick is sent.
//

import Foundation

/// The through-swing (…0016): which styles each mode offers, in order, which one shows as selected
/// for a stored value, and what a stick is sent for it. Pure, so the rules are unit-tested; the same
/// rules as the web page's `shownThrough`. What a pick writes and the picker's words are the UI's
/// (`TempoCard.swift`).
nonisolated enum ThroughStyle: Int, CaseIterable, Identifiable, Sendable {
    case tour = 2, pendulum = 0, constant = 1        // raw values are the characteristic's
    var id: Int { rawValue }

    /// The putt offers all three, the tour finish first. The full swing offers two, its measured finish
    /// (value 0, shown as `.pendulum`) and constant speed: it plays a 2 as its measured finish and has
    /// no tour finish of its own.
    static func choices(for mode: Mode) -> [ThroughStyle] {
        mode == .putt ? [.tour, .pendulum, .constant] : [.pendulum, .constant]
    }

    /// The style shown selected for the stored value: what the stick plays in `mode`.
    static func shown(throughMode: Int, mode: Mode) -> ThroughStyle {
        let style = ThroughStyle(rawValue: throughMode) ?? .pendulum
        return mode.isSwing && style == .tour ? .pendulum : style
    }

    /// The value a stick on kinematics `stickKin` (nil: not answered yet) is sent for the stored
    /// `throughMode`, on every write. Firmware before kinematics 2 has no tour finish and stores a 2 as
    /// constant speed, so it is sent 0, the pendulum, which is also what a 2 plays in the swing modes;
    /// the configuration keeps 2, which the stick plays once reflashed. A stick not answered yet is given
    /// the value as it is (a write waits for the answer).
    static func written(_ throughMode: Int, stickKin: Int?) -> Int {
        guard throughMode == ThroughStyle.tour.rawValue, let stickKin,
              stickKin < StrokeKinematics.puttKinematicsSince else { return throughMode }
        return ThroughStyle.pendulum.rawValue
    }
}
