//
//  VisualizerModel.swift
//  OSSTempo
//
//  Pure presentation logic for the hero strip: which visual mode to show, the
//  reference-dot layout, the Reduce-Motion diagram, and the VoiceOver summary.
//  Extracted from the SwiftUI Canvas so all branching/layout is unit-testable;
//  `StripView` is a thin renderer over this.
//

import Foundation

nonisolated struct RefDot: Equatable, Sendable {
    enum Role: Equatable, Sendable { case impact, top, extentNear, extentFar, aim2 }
    var role: Role
    var ledFromCenter: Int   // + = right of center (toward the strip's far/near end)
}

nonisolated struct DiagramLayout: Equatable, Sendable {
    var dots: [RefDot]
    var ratioText: String
    var reachLeds: Int
}

nonisolated enum VisualizerMode: Equatable, Sendable {
    case staticBall                       // idle / Stop
    case staticDotMap(reachLeds: Int)     // preview / Set point (and live during a reach drag)
    case staticDiagram(DiagramLayout)     // loop|single while Reduce Motion is on
    case animate                          // loop|single, motion allowed
    case dark                             // stick off: nothing lit
}

nonisolated enum VisualizerModel {

    static func mode(control: Control, reduceMotion: Bool, _ s: TempoSettings) -> VisualizerMode {
        switch control {
        case .off:     return .dark
        case .idle:    return .staticBall
        case .preview: return .staticDotMap(reachLeds: s.active.reachLeds)
        case .loop, .single:
            return reduceMotion ? .staticDiagram(reduceMotionDiagram(s)) : .animate
        }
    }

    /// Putt = impact + top (no red). Full = impact + top + both extents.
    static func referenceDots(_ s: TempoSettings) -> [RefDot] {
        let reach = s.active.reachLeds
        let extent = Int(StrokeKinematics.half)   // 71
        switch s.mode {
        case .putt:
            return [RefDot(role: .impact, ledFromCenter: 0),
                    RefDot(role: .top, ledFromCenter: reach)]
        case .full:
            var dots = [RefDot(role: .impact, ledFromCenter: 0),
                        RefDot(role: .top, ledFromCenter: reach),
                        RefDot(role: .extentNear, ledFromCenter: extent),
                        RefDot(role: .extentFar, ledFromCenter: -extent)]
            if s.active.aim2Enabled != 0 {
                // aim2Led is an absolute index; 72 is the center LED (round(71.5)).
                dots.append(RefDot(role: .aim2, ledFromCenter: s.active.aim2Led - 72))
            }
            return dots
        }
    }

    /// LED index occupied by a full-mode reference dot the aiming dot must not overlap
    /// (impact, amber, both red extents), as absolute indices on a 144-LED strip.
    static func occupiedLeds(_ s: TempoSettings) -> Set<Int> {
        let center = 72
        return [center, center + s.active.reachLeds, 0, StrokeKinematics.ledCount - 1]
    }

    static func reduceMotionDiagram(_ s: TempoSettings) -> DiagramLayout {
        DiagramLayout(dots: referenceDots(s), ratioText: ratioText(s), reachLeds: s.active.reachLeds)
    }

    /// e.g. "2.0 : 1" (650/325) or "3.0 : 1" (900/300).
    static func ratioText(_ s: TempoSettings) -> String {
        String(format: "%.1f : 1", s.tempoRatio)
    }

    /// `flipped` is spoken because the mirror is the one piece of state a VoiceOver user cannot
    /// perceive from the visualizer at all.
    static func accessibilitySummary(_ s: TempoSettings, _ control: Control, flipped: Bool = false) -> String {
        let modeName = s.mode == .putt ? "Putt" : "Full swing"
        let reach = s.active.reachLeds
        let cm = Int((Double(reach) * StrokeKinematics.cmPerLed).rounded())
        let stateText: String
        switch control {
        case .idle:    stateText = "Stopped"
        case .loop:    stateText = "Running"
        case .single:  stateText = "Single stroke"
        case .preview: stateText = "Aiming"
        case .off:     stateText = "Stick off"
        }
        let orientation = flipped ? " Strip reversed." : ""
        return "\(modeName) mode. Tempo \(ratioText(s)). Reach \(reach) LEDs, \(cm) centimeters. \(stateText).\(orientation)"
    }
}
