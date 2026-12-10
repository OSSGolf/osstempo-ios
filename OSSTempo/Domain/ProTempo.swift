//
//  ProTempo.swift
//  OSSTempo
//
//  Measured professional putting tempos, and the backswing → downswing coupling a putt uses.
//
//  `ProTempo` is a quick-set: picking one writes its backswing and downswing exactly (not snapped to
//  the 10 ms step). Which one is "selected" is never stored. It is derived from the putt profile's
//  current values, so a nudge afterwards reads as Custom and loading a configuration that happens
//  to hold a pro's numbers shows that pro. Not to be confused with `PuttPreset` (putt LENGTHS).
//
//  `PuttTempo` is the ratio coupling: when the backswing time changes, the downswing follows at the
//  ratio the stroke already had, snapped to one decimal so the default 2:1 stays exactly 2:1 and a
//  stepper hold cannot drift it.
//

import Foundation

nonisolated enum ProTempo: String, CaseIterable, Identifiable, Sendable {
    case tourAverage, woods, roberts, normanShort, normanLong

    var id: String { rawValue }

    /// Who, without the numbers.
    var name: String {
        switch self {
        case .tourAverage: return "Tour average"
        case .woods:       return "Tiger Woods"
        case .roberts:     return "Loren Roberts"
        case .normanShort: return "Greg Norman, short putts"
        case .normanLong:  return "Greg Norman, long putts"
        }
    }

    /// Takeaway to the top, in ms.
    var backswingMs: Int {
        switch self {
        case .tourAverage: return 670
        case .woods:       return 660
        case .roberts:     return 977
        case .normanShort: return 620
        case .normanLong:  return 630
        }
    }

    /// Top to impact, in ms.
    var downswingMs: Int {
        switch self {
        case .tourAverage: return 317
        case .woods:       return 300
        case .roberts:     return 444
        case .normanShort: return 300
        case .normanLong:  return 290
        }
    }

    /// "Tiger Woods · 660 / 300 ms". Shared with the web page, so keep it exact.
    var label: String { "\(name) · \(backswingMs) / \(downswingMs) ms" }

    /// The entry whose numbers these are exactly, if any.
    static func matching(backswing: Int, downswing: Int) -> ProTempo? {
        allCases.first { $0.backswingMs == backswing && $0.downswingMs == downswing }
    }

    /// What the picker shows when the putt matches no entry: "Custom · 670 / 305 ms".
    static func customLabel(backswing: Int, downswing: Int) -> String {
        "Custom · \(backswing) / \(downswing) ms"
    }

    /// The picker's label for a putt tempo: the matching entry, else Custom with the live numbers.
    static func pickerLabel(backswing: Int, downswing: Int) -> String {
        matching(backswing: backswing, downswing: downswing)?.label
            ?? customLabel(backswing: backswing, downswing: downswing)
    }

    /// Attribution shown under the picker. Woods' and Roberts' downswings are derived from their
    /// published 2.2 ratio, and the caption says so.
    static let sourceCaption = "Measured pro putting strokes: backswing / time to impact. Tour average (99 tour players), "
        + "Woods and Roberts: SAM PuttLab tour data (Marquardt 2007; Woods' and Roberts' downswings from "
        + "their 2.2 ratio). Norman: measured by Dr Ralph Mann at 4 ft and 32 ft."
}

nonisolated enum PuttTempo {

    /// The ratio a putt's downswing follows its backswing at: backswing ÷ downswing, rounded to one
    /// decimal (670 / 317 = 2.11 → 2.1; 650 / 325 → 2.0). Floored at 0.1 so a downswing far longer
    /// than the backswing (100 / 5000) cannot round to a zero divisor.
    static func ratio(backswing: Int, downswing: Int) -> Double {
        let r = (Double(backswing) / Double(max(downswing, 1)) * 10).rounded() / 10
        return max(r, 0.1)
    }

    /// The downswing for a new backswing at `ratio`, rounded to whole ms and clamped to the firmware's range.
    static func downswingMs(forBackswing ms: Int, ratio: Double) -> Int {
        Int((Double(ms) / ratio).rounded()).clamped(to: Param.downswingMs.clampRange)
    }
}
