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

    /// The ball's LED, round(71.5). Absolute indices map to `ledFromCenter` by subtracting it.
    private static let ballLed = Int(StrokeKinematics.center.rounded())

    /// The amber marker's absolute LED, firmware `amberIdxFor`: the reach behind the ball in a putt,
    /// where the swing length's top lands in a full swing.
    static func amberLed(_ s: TempoSettings) -> Int { StrokeKinematics.amberLed(s.active, mode: s.mode) }

    /// The markers in the order the stick paints them, so a later one wins where two share an LED.
    /// Putt: ball, amber (no red). Full swing: ball, both red ends, amber (after red, so it wins where
    /// the top lands on a strip end, swing lengths 84 to 98), then the purple aiming dot when enabled.
    /// This is the still picture (the stick's preview map): the aiming dot is on whenever enabled.
    static func referenceDots(_ s: TempoSettings) -> [RefDot] {
        let top = RefDot(role: .top, ledFromCenter: amberLed(s) - ballLed)
        switch s.mode {
        case .putt:
            return [RefDot(role: .impact, ledFromCenter: 0), top]
        case .full, .wedge:
            let extent = Int(StrokeKinematics.half)   // 71
            var dots = [RefDot(role: .impact, ledFromCenter: 0),
                        RefDot(role: .extentNear, ledFromCenter: extent),
                        RefDot(role: .extentFar, ledFromCenter: -extent),
                        top]
            if s.active.aim2Enabled != 0 {
                dots.append(RefDot(role: .aim2, ledFromCenter: s.active.aim2Led - ballLed))   // aim2Led is absolute
            }
            return dots
        }
    }

    /// The markers of the frame at cycle time `u` ms, the time the comet is drawn at (a swing mode's
    /// grid time): the purple aiming dot only from its moment on, as the stick lights it.
    static func referenceDots(_ s: TempoSettings, atMs u: Double) -> [RefDot] {
        referenceDots(s).filter { $0.role != .aim2 || aim2Lit(atMs: u, s) }
    }

    /// Whether the purple aiming dot is lit at cycle time `u` ms, firmware `aim2LitAt`: from address
    /// (the end of get-ready), the top, the start of the downswing or impact, by `aim2When`, until the
    /// cycle ends. Only in a full swing with the dot enabled.
    static func aim2Lit(atMs u: Double, _ s: TempoSettings) -> Bool {
        let p = s.active, ready = Double(s.global.getReadyMs)
        guard s.mode.isSwing, p.aim2Enabled != 0 else { return false }
        let top = ready + Double(p.backswingMs), down = top + Double(p.topHoldMs), impact = down + Double(p.downswingMs)
        switch p.aim2When {
        case 0:  return u >= ready
        case 1:  return u >= top
        case 2:  return u >= down
        case 3:  return u >= impact
        default: return false
        }
    }

    /// The LEDs the aiming dot must not sit on (the ball, the amber and both strip ends), as absolute
    /// indices on a 144-LED strip, firmware `aim2Occupied`.
    static func occupiedLeds(_ s: TempoSettings) -> Set<Int> {
        [ballLed, amberLed(s), 0, StrokeKinematics.ledCount - 1]
    }

    /// Where a full swing's top lands, in words: "top of backswing 26 LEDs past the ball", "… behind
    /// the ball", or "… on the ball" for a top on the ball's LED (whose amber marker moves one LED).
    /// LEDs only: the swing strip is a scale drawing, so centimetres would mislead.
    static func swingTopWords(_ swingDeg: Int) -> String {
        let off = StrokeKinematics.swingTopLed(swingDeg) - ballLed, n = abs(off)
        let leds = "\(n) LED" + (n == 1 ? "" : "s")
        return "top of backswing " + (off < 0 ? leds + " past the ball" : off > 0 ? leds + " behind the ball" : "on the ball")
    }

    static func reduceMotionDiagram(_ s: TempoSettings) -> DiagramLayout {
        DiagramLayout(dots: referenceDots(s), ratioText: ratioText(s), reachLeds: s.active.reachLeds)
    }

    /// e.g. "2.1 : 1" (670/317) or "3.0 : 1" (900/300).
    static func ratioText(_ s: TempoSettings) -> String {
        String(format: "%.1f : 1", s.tempoRatio)
    }

    /// `flipped` is spoken because the mirror is the one piece of state a VoiceOver user cannot
    /// perceive from the visualizer at all.
    /// The putt names its reach; a full swing its swing length and where the top lands.
    /// The mode's name as the app says it: "Putt", "Full swing", "Wedge".
    static func modeName(_ mode: Mode) -> String {
        switch mode {
        case .putt:  return "Putt"
        case .full:  return "Full swing"
        case .wedge: return "Wedge"
        }
    }

    static func accessibilitySummary(_ s: TempoSettings, _ control: Control, flipped: Bool = false) -> String {
        let shape: String
        switch s.mode {
        case .putt:
            let reach = s.active.reachLeds
            let cm = Int((Double(reach) * StrokeKinematics.cmPerLed).rounded())
            shape = "Reach \(reach) LEDs, \(cm) centimeters."
        case .full, .wedge:
            let swing = StrokeKinematics.clampSwing(s.active.swingDeg)
            shape = "Swing \(swing) degrees, " + swingTopWords(swing) + "."
        }
        let modeName = modeName(s.mode)
        let stateText: String
        switch control {
        case .idle:    stateText = "Stopped"
        case .loop:    stateText = "Running"
        case .single:  stateText = "Single stroke"
        case .preview: stateText = "Aiming"
        case .off:     stateText = "Stick off"
        }
        let orientation = flipped ? " Strip reversed." : ""
        return "\(modeName) mode. Tempo \(ratioText(s)). \(shape) \(stateText).\(orientation)"
    }
}
