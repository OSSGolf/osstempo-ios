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
        case .followMs:    return "Time from impact out to the finish."
        case .reachLeds:   return "Backswing length, how far the aim dot sits from the ball."
        case .release:     return "Shapes how the downswing gathers speed, from a smooth pendulum to a late lag that snaps through impact. Tempo stays the same."
        case .topHoldMs:   return "Pause at the top before the downswing starts."
        case .getReadyMs:  return "Countdown before each rep. The ball pulses once a second."
        case .holdMs:      return "How long the finish stays lit before the rest."
        case .restMs:      return "Dark pause between reps."
        case .brightness:  return "Overall strip brightness."
        case .railsLit:    return "Keep the impact and aim dots lit during the stroke."
        case .aim2Enabled: return "A purple dot on the target side to cue your weight shift and hitting down (full swing)."
        case .aim2Led:     return "Where the purple dot sits. It skips the ball, top, and end dots."
        case .aim2When:    return "When the purple dot appears. It stays lit until the next rep."
        case .flip:        return "Runs the stroke the other way down the stick. For left-handers, or when the stick is lying the other way round."
        case .control, .mode: return ""
        }
    }

    /// Which mini strip legend illustrates this value.
    var glyphAspect: StripAspect {
        switch self {
        case .backswingMs: return .backswing
        case .downswingMs: return .downswing
        case .followMs:    return .followThrough
        case .release:     return .release
        case .topHoldMs:   return .topHold
        case .getReadyMs:  return .getReady
        case .holdMs:      return .finishHold
        case .restMs:      return .rest
        case .brightness:  return .brightness
        case .railsLit:    return .rails
        case .aim2Enabled, .aim2Led, .aim2When: return .aimDot
        // The backswing glyph is the right picture for orientation: it draws the ball and an arrow
        // out to the amber, and it mirrors with the toggle — so it shows the new direction directly.
        case .flip, .reachLeds, .control, .mode: return .backswing
        }
    }

    /// Extreme labels for a 0...100 feel value (only Release uses them).
    var endLabels: (String, String)? {
        switch self {
        case .release: return ("Smooth pendulum", "Late lag")
        default:       return nil
        }
    }
}
