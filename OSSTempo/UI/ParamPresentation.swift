//
//  ParamPresentation.swift
//  OSSTempo
//
//  UI copy and imagery for each tunable: the plain-language caption, the mini strip
//  glyph aspect, and any end labels. Kept in the UI layer so Domain/Param stays a
//  pure Foundation registry. Copy converged with a PGA teaching pro (succinct,
//  golfer-first). Do not pad these lines.
//

import SwiftUI

extension Param {
    /// One-line, golfer-facing description of what the value changes.
    var caption: String {
        switch self {
        case .backswingMs: return "Time from the ball to the top of the backswing."
        case .downswingMs: return "Time from the top down to impact. This sets your tempo."
        case .followMs:    return "Carry on past the ball to the finish, leaving at the speed the stroke had at impact."
        case .reachLeds:   return "Backswing length, how far the aim dot sits from the ball."
        case .release:     return "How the downswing gathers speed at the same tempo. 0 builds it evenly; 100 is the shape "
                                + "fitted to elite full swings, which arrives turning about 12% faster."
        case .topHoldMs:   return "Measured swings show no pause at the top; some players, like Matsuyama, hold one. "
                                + "Add one to rehearse the transition."
        case .getReadyMs:  return "Countdown before each rep. The ball pulses once a second."
        case .holdMs:      return "How long the finish stays lit before the rest."
        case .restMs:      return "Dark pause between reps."
        case .brightness:  return "Overall strip brightness."
        case .railsLit:    return "Keep the impact and aim dots lit during the stroke."
        case .aim2Enabled: return "A purple dot on the target side to cue your weight shift and hitting down (full swing)."
        case .aim2Led:     return "Where the purple dot sits. It skips the ball, top, and end dots."
        case .aim2When:    return "When the purple dot appears. It stays lit until the next rep."
        case .through:     return "After the ball: a pendulum finish, a tour finish that coasts and then slows over a longer way, or constant speed. The stroke is the same up to impact."
        case .tail:        return "Length of the fading trail behind the moving light. 0 is a crisp dot with no trail."
        case .flip:        return "Runs the stroke the other way down the stick. For left-handers, or when the stick is lying the other way round."
        case .rollingStart: return "The light rolls in from the target side and straight through the green dot without stopping, so you can see it coming and pick it up on the way back."
        case .autoOff:     return "Turns the stick off after a set time. The countdown runs on the stick, so it still happens with the app closed."
        case .swingDeg:    return "How far the club turns back: 90 is the shaft parallel to the ground, 180 the shaft pointing up. "
                                + "The default, 268, fits measured elite driver timing (a model, not a measurement)."
        case .control, .mode, .shot: return ""
        }
    }

    /// The caption in `mode`, where a swing mode reads differently (the web page's words): the
    /// follow-through, which there slows and holds at the finish whichever style is chosen, and the
    /// rolling start, which there is a drill. Every other value reads the same in every mode.
    /// The Wedge shot also has its own swing length and release captions: its default swing is the
    /// 51 yd pitch, and its release says what the wedge presets and the Carry card choose.
    func caption(in mode: Mode) -> String {
        guard mode.isSwing else { return caption }
        switch self {
        case .followMs:     return "Carries on past the ball and holds at the finish; the choice below sets how it slows."
        case .rollingStart: return caption + " In a full swing or a wedge shot this is a drill: the backswing's shape is not the measured one."
        case .swingDeg where mode == .wedge:
            return "How far the club turns back: 90 is the shaft parallel to the ground, 180 the shaft pointing up. "
                + "The default, 156, is the 51 yd pitch, estimated from ball flight (a model, not a measurement)."
        case .release where mode == .wedge:
            return caption + " No study has measured it for a chip or a pitch: the wedge presets and the carry card use 0 "
                + "up to the 72 yd pitch and rise to 100 at a full swing (a model choice)."
        default:            return caption
        }
    }

    /// Which mini strip legend illustrates this value.
    var glyphAspect: StripAspect {
        switch self {
        case .backswingMs: return .backswing
        case .downswingMs, .tail: return .downswing
        case .followMs, .through: return .followThrough
        case .release:     return .release
        case .topHoldMs:   return .topHold
        case .getReadyMs, .rollingStart: return .getReady
        case .holdMs:      return .finishHold
        case .restMs:      return .rest
        case .brightness:  return .brightness
        case .railsLit:    return .rails
        case .aim2Enabled, .aim2Led, .aim2When: return .aimDot
        // The backswing glyph is the right picture for orientation: it draws the ball and an arrow
        // out to the amber, and it mirrors with the toggle — so it shows the new direction directly.
        // The swing length sets where the top of the backswing lands, which is what that glyph shows.
        case .flip, .reachLeds, .swingDeg, .control, .mode, .shot, .autoOff: return .backswing
        }
    }

    /// Extreme labels for a 0...100 feel value in `mode` (only Release has them, shown in a swing
    /// mode): the Wedge shot's release tops out at "Elite swing".
    func endLabels(in mode: Mode) -> (String, String)? {
        switch self {
        case .release: return ("Even", mode == .wedge ? "Elite swing" : "Elite full swing")
        default:       return nil
        }
    }
}
