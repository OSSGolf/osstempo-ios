//
//  ProTempo.swift
//  OSSTempo
//
//  Pro tempos for each mode, and the backswing → downswing coupling a putt uses.
//
//  `ProTempo` is a quick-set: picking one writes its backswing and downswing exactly (not snapped to
//  the 10 ms step), and a full-swing one also sets the top pause to 0. Each entry belongs to one mode
//  and one section of that mode's picker. Which one is "selected" is never stored. It is derived from
//  the active profile's current values, so a nudge afterwards reads as Custom and loading a
//  configuration that happens to hold a pro's numbers shows that pro. Not to be confused with
//  `PuttPreset` (putt LENGTHS).
//
//  `PuttTempo` is the ratio coupling: when the backswing time changes, the downswing follows at the
//  ratio the stroke already had, snapped to one decimal so the default 2:1 stays exactly 2:1 and a
//  stepper hold cannot drift it. Full swing has no coupling: its backswing and downswing are independent.
//

import Foundation

nonisolated enum ProTempo: String, CaseIterable, Identifiable, Sendable {
    // Putt (measured pro putting strokes).
    case tourAverage, woods, roberts, normanShort, normanLong
    // Full swing, measured. Listed through the bag, wedge to driver, the way a golfer reads it (the
    // case order is the menu order); Conners last, since his club is not stated.
    case eliteWedge, elite5Iron, eliteDriver, tourDriver, eliteWomenDriver, conners
    // Full swing, Tour Tempo coaching frame counts (21/7, 24/8, 27/9 frames at 30 fps).
    case tempo21, tempo24, tempo27

    /// A group of entries in one mode's picker. A mode with a single, untitled section shows a flat list.
    enum Section: CaseIterable, Sendable {
        case putt, fullMeasured, tourTempo

        var mode: Mode { self == .putt ? .putt : .full }

        /// The `Menu` section header; nil for a list shown flat.
        var title: String? {
            switch self {
            case .putt:         return nil
            case .fullMeasured: return "Measured"
            case .tourTempo:    return "Tour Tempo (coaching frame counts)"
            }
        }

        var entries: [ProTempo] { ProTempo.allCases.filter { $0.section == self } }
    }

    var id: String { rawValue }

    var section: Section {
        switch self {
        case .tourAverage, .woods, .roberts, .normanShort, .normanLong:                      return .putt
        case .tourDriver, .eliteDriver, .elite5Iron, .eliteWedge, .eliteWomenDriver, .conners: return .fullMeasured
        case .tempo21, .tempo24, .tempo27:                                                   return .tourTempo
        }
    }

    var mode: Mode { section.mode }

    /// Who, without the numbers.
    var name: String {
        switch self {
        case .tourAverage:      return "Tour average"
        case .woods:            return "Tiger Woods"
        case .roberts:          return "Loren Roberts"
        case .normanShort:      return "Greg Norman, short putts"
        case .normanLong:       return "Greg Norman, long putts"
        case .tourDriver:       return "Tour average · driver"
        case .eliteDriver:      return "Elite · driver"
        case .elite5Iron:       return "Elite · 5-iron"
        case .eliteWedge:       return "Elite · wedge"          // doubles as the chip/pitch option
        case .eliteWomenDriver: return "Elite women · driver"
        case .conners:          return "Corey Conners"
        case .tempo21:          return "Jack Nicklaus, Ben Hogan, Gary Player"
        case .tempo24:          return "Tiger Woods, Ernie Els, Fred Couples"
        case .tempo27:          return "Ben Crenshaw, David Toms, Bobby Jones"
        }
    }

    /// Takeaway to the top, in ms.
    var backswingMs: Int {
        switch self {
        case .tourAverage:      return 670
        case .woods:            return 660
        case .roberts:          return 977
        case .normanShort:      return 620
        case .normanLong:       return 630
        case .tourDriver:       return 847
        case .eliteDriver:      return 769
        case .elite5Iron:       return 741
        case .eliteWedge:       return 724
        case .eliteWomenDriver: return 890
        case .conners:          return 937
        case .tempo21:          return 700
        case .tempo24:          return 800
        case .tempo27:          return 900
        }
    }

    /// Top to impact, in ms.
    var downswingMs: Int {
        switch self {
        case .tourAverage:      return 317
        case .woods:            return 300
        case .roberts:          return 444
        case .normanShort:      return 300
        case .normanLong:       return 290
        case .tourDriver:       return 265
        case .eliteDriver:      return 253
        case .elite5Iron:       return 256
        case .eliteWedge:       return 266
        case .eliteWomenDriver: return 280
        case .conners:          return 262
        case .tempo21:          return 233
        case .tempo24:          return 267
        case .tempo27:          return 300
        }
    }

    /// The top pause a full-swing entry sets: none, since no study measured a pause at the top. A putt
    /// has no top pause, so putt entries neither write nor compare it.
    var topHoldMs: Int { 0 }

    /// "Tiger Woods · 660 / 300 ms". Shared with the web page, so keep it exact.
    var label: String { "\(name) · \(backswingMs) / \(downswingMs) ms" }

    /// A mode's picker: its sections in order, each with its entries in order.
    static func sections(for mode: Mode) -> [Section] {
        Section.allCases.filter { $0.mode == mode }
    }

    /// A mode's entries, in picker order.
    static func entries(for mode: Mode) -> [ProTempo] {
        allCases.filter { $0.mode == mode }
    }

    /// Whether `profile` holds exactly this entry's numbers. In full swing the top pause counts too, so
    /// a pro's back / down with a pause added is Custom.
    func matches(_ profile: Profile) -> Bool {
        profile.backswingMs == backswingMs && profile.downswingMs == downswingMs
            && (mode == .putt || profile.topHoldMs == topHoldMs)
    }

    /// The `mode` entry whose numbers `profile` holds exactly, if any.
    static func matching(_ mode: Mode, _ profile: Profile) -> ProTempo? {
        entries(for: mode).first { $0.matches(profile) }
    }

    /// The entry the active profile holds exactly, if any.
    static func matching(_ settings: TempoSettings) -> ProTempo? {
        matching(settings.mode, settings.active)
    }

    /// What the picker shows when the profile matches no entry: "Custom · 670 / 305 ms", and in full
    /// swing with a pause "Custom · 900 / 300 ms · 150 ms pause".
    static func customLabel(_ mode: Mode, _ profile: Profile) -> String {
        let base = "Custom · \(profile.backswingMs) / \(profile.downswingMs) ms"
        return mode == .full && profile.topHoldMs > 0 ? base + " · \(profile.topHoldMs) ms pause" : base
    }

    /// The picker's label: the matching entry, else Custom with the live numbers.
    static func pickerLabel(_ settings: TempoSettings) -> String {
        matching(settings)?.label ?? customLabel(settings.mode, settings.active)
    }

    /// Attribution shown under the picker.
    static func sourceCaption(for mode: Mode) -> String {
        switch mode {
        case .putt: return puttSourceCaption
        case .full: return fullSourceCaption
        }
    }

    /// Woods' and Roberts' downswings are derived from their published 2.2 ratio, and the caption says so.
    private static let puttSourceCaption = "Measured pro putting strokes: backswing / time to impact. Tour average (99 tour players), "
        + "Woods and Roberts: SAM PuttLab tour data (Marquardt 2007; Woods' and Roberts' downswings from "
        + "their 2.2 ratio). Norman: measured by Dr Ralph Mann at 4 ft and 32 ft."

    private static let fullSourceCaption = "Measured: Tour average from the TPI 3D database (PGA Tour, driver; downswing from its "
        + "3.2 ratio); Elite driver, 5-iron and wedge from 66 players with handicaps of 3 or better (Madrid et al. 2020); "
        + "Elite women from Parker et al.; Corey Conners on PING's ENSO sensor (downswing from his 3.58 ratio). "
        + "Tour Tempo: coaching frame counts at 30 fps (Novosel), names as published, not lab-measured. "
        + "Pros don't pause at the top, so these set the top pause to 0."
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
