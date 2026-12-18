//
//  ProTempo.swift
//  OSSTempo
//
//  Pro tempos for each mode, and the backswing → downswing coupling a putt uses.
//
//  `ProTempo` is a quick-set: picking one writes its backswing and downswing exactly (not snapped to
//  the 10 ms step), and a full-swing one also writes its own top pause (0 unless its source gives one),
//  swing length and release.
//  Each entry belongs to one mode and one section of that mode's picker. Every player has their own
//  entry, so two entries may hold identical numbers. Which one is "selected" is derived from the
//  active profile's current values, so a nudge afterwards reads as Custom and loading a configuration
//  that happens to hold a pro's numbers shows that pro. The only remembered input is the entry last
//  picked in the mode (`TempoController.lastPickedProTempo`), and it only breaks a tie between entries
//  with identical numbers; it never overrides a non-match. Not to be confused with
//  `PuttPreset` (putt LENGTHS).
//
//  `PuttTempo` is the ratio coupling: when the backswing time changes, the downswing follows at the
//  ratio the stroke already had, snapped to one decimal so a stepper hold cannot drift it. The snap
//  means a tempo off the one-decimal grid does not round-trip: the default 670 / 317 (2.11) couples at
//  2.1, so one step up and back down gives 670 / 319, which no longer reads as "Tour average". Full
//  swing has no coupling: its backswing and downswing are independent.
//

import Foundation

nonisolated enum ProTempo: String, CaseIterable, Identifiable, Sendable {
    // Putt, measured pro putting strokes.
    case tourAverage, woods, roberts, normanShort, normanLong
    // Putt, reported: user-supplied figures without published sources (range midpoints), fastest to
    // slowest total. Spieth and Scheffler's long putts hold identical numbers; each keeps its own entry.
    case mcilroy, schefflerShort, woods300, faxon, dechambeauPutt, smithPutt, spieth, schefflerLong, kenyon
    // Full swing, elite swings with measured times. Listed through the bag, pitching wedge to driver,
    // the way a golfer reads it (the case order is the menu order); Conners last, since his club is not
    // stated. Madrid's backswings are converted to start from rest (docs/swing-model.md, section 5).
    case eliteWedge, elite5Iron, eliteDriver, tourDriver, eliteWomenDriver, conners
    // Full swing, Tour Tempo coaching frame counts (18/6, 21/7, 24/8, 27/9 frames at 30 fps), fastest
    // to slowest. Tiger Woods 2 (21/7 by one source) has its own entry beside the 21/7 group.
    case tempo18, tempo21, woods21, tempo24, tempo27
    // Full swing, reported: user-supplied figures without published sources (range midpoints), fastest
    // to slowest total. The only entries that may carry a top pause.
    case rahm, mcilroyFull, scheffler, smithFull, matsuyama, young, im
    // Wedge shot, short to long by carry, the way a golfer reads them (not fastest first): Kim 2007's
    // chips, You & Lee 2016's pitches, the extrapolated 100 yd sand wedge, and Madrid's pitching wedge,
    // which the Full swing list also holds under its own id (`eliteWedge`).
    case chip1, chip2, chip4, chip9, pitch30, pitch51, pitch72, sand100, eliteWedgeShot

    /// A titled group of entries in one mode's picker. The case order is the menu order.
    enum Section: CaseIterable, Sendable {
        case puttMeasured, puttReported, fullMeasured, tourTempo, fullReported, wedgeByCarry

        var mode: Mode {
            switch self {
            case .puttMeasured, .puttReported:             return .putt
            case .fullMeasured, .tourTempo, .fullReported: return .full
            case .wedgeByCarry:                            return .wedge
            }
        }

        /// The `Menu` section header. Reported figures are titled as such so they are never mistaken
        /// for the measured data.
        var title: String {
            switch self {
            case .puttMeasured:                return "Measured"
            case .fullMeasured:                return "Elite full swings (times measured, swing lengths modelled)"
            case .tourTempo:                   return "Tour Tempo (coaching frame counts)"
            case .puttReported, .fullReported: return "Reported (sources not verified)"
            case .wedgeByCarry:                return "Wedge shots by carry (times measured unless marked, lengths estimated)"
            }
        }

        var entries: [ProTempo] { ProTempo.allCases.filter { $0.section == self } }
    }

    var id: String { rawValue }

    var section: Section {
        switch self {
        case .tourAverage, .woods, .roberts, .normanShort, .normanLong:                      return .puttMeasured
        case .mcilroy, .schefflerShort, .woods300, .faxon, .dechambeauPutt, .smithPutt, .spieth, .schefflerLong,
             .kenyon:                                                                        return .puttReported
        case .tourDriver, .eliteDriver, .elite5Iron, .eliteWedge, .eliteWomenDriver, .conners: return .fullMeasured
        case .tempo18, .tempo21, .woods21, .tempo24, .tempo27:                               return .tourTempo
        case .rahm, .mcilroyFull, .scheffler, .smithFull, .matsuyama, .young, .im:           return .fullReported
        case .chip1, .chip2, .chip4, .chip9, .pitch30, .pitch51, .pitch72, .sand100, .eliteWedgeShot: return .wedgeByCarry
        }
    }

    var mode: Mode { section.mode }

    /// Who, without the numbers. A player with two separate data points is numbered, not sourced
    /// (Tiger Woods 1 / 2 in both modes: Tour Tempo lists him at 24/8 by one source and 21/7 by another).
    var name: String {
        switch self {
        case .tourAverage:      return "Tour average"
        case .woods:            return "Tiger Woods 1"
        case .roberts:          return "Loren Roberts"
        case .normanShort:      return "Greg Norman, short putts"
        case .normanLong:       return "Greg Norman, long putts"
        case .tourDriver:       return "Tour average · driver"
        case .eliteDriver:      return "Elite · driver"
        case .elite5Iron:       return "Elite · 5-iron"
        case .eliteWedge:       return "Elite · pitching wedge"
        case .eliteWomenDriver: return "Elite women · driver"
        case .conners:          return "Corey Conners"
        case .tempo18:          return "Bryson DeChambeau"
        case .tempo21:          return "Jack Nicklaus, Ben Hogan, Gary Player"
        case .woods21:          return "Tiger Woods 2"
        case .tempo24:          return "Tiger Woods 1, Ernie Els, Fred Couples"
        case .tempo27:          return "Ben Crenshaw, David Toms, Bobby Jones"
        case .kenyon:           return "Phil Kenyon tour benchmark"
        case .woods300:         return "Tiger Woods 2"
        case .mcilroy:          return "Rory McIlroy"
        case .faxon:            return "Brad Faxon, 12 ft"
        case .schefflerShort:   return "Scottie Scheffler, short putts"
        case .dechambeauPutt:   return "Bryson DeChambeau, arm-lock"
        case .spieth:           return "Jordan Spieth"
        case .schefflerLong:    return "Scottie Scheffler, long putts"
        case .smithPutt:        return "Cameron Smith"
        case .rahm:             return "Jon Rahm"
        case .mcilroyFull:      return "Rory McIlroy"
        case .scheffler:        return "Scottie Scheffler"
        case .matsuyama:        return "Hideki Matsuyama"
        case .smithFull:        return "Cameron Smith"
        case .young:            return "Cameron Young"
        case .im:               return "Sungjae Im"
        case .chip1:            return "Chip · 1 yd"
        case .chip2:            return "Chip · 2 yd"
        case .chip4:            return "Chip · 4 yd"
        case .chip9:            return "Chip · 9 yd"
        case .pitch30:          return "Pitch · 30 yd"
        case .pitch51:          return "Pitch · 51 yd"
        case .pitch72:          return "Pitch · 72 yd"
        case .sand100:          return "Sand wedge · 100 yd (extrapolated)"
        case .eliteWedgeShot:   return "Elite · pitching wedge"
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
        case .eliteDriver:      return 842
        case .elite5Iron:       return 802
        case .eliteWedge, .eliteWedgeShot: return 777
        case .eliteWomenDriver: return 890
        case .conners:          return 937
        case .tempo18:          return 600
        case .tempo21, .woods21: return 700
        case .tempo24:          return 800
        case .tempo27:          return 900
        case .kenyon:           return 660
        case .woods300:         return 550
        case .mcilroy:          return 460
        case .faxon:            return 565
        case .schefflerShort:   return 475
        case .dechambeauPutt:   return 585
        case .spieth, .schefflerLong: return 640
        case .smithPutt:        return 625
        case .rahm:             return 630
        case .mcilroyFull:      return 615
        case .scheffler:        return 775
        case .matsuyama:        return 1015
        case .smithFull:        return 925
        case .young:            return 1050
        case .im:               return 1150
        case .chip1, .pitch30:  return 650
        case .chip2, .pitch72:  return 660
        case .chip4:            return 700
        case .chip9:            return 730
        case .pitch51:          return 630
        case .sand100:          return 733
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
        case .eliteWedge, .eliteWedgeShot: return 266
        case .eliteWomenDriver: return 280
        case .conners:          return 262
        case .tempo18:          return 200
        case .tempo21, .woods21: return 233
        case .tempo24:          return 267
        case .tempo27:          return 300
        case .kenyon:           return 330
        case .woods300:         return 240
        case .mcilroy:          return 240
        case .faxon:            return 280
        case .schefflerShort:   return 300
        case .dechambeauPutt:   return 295
        case .spieth, .schefflerLong: return 320
        case .smithPutt:        return 313
        case .rahm:             return 200
        case .mcilroyFull:      return 230
        case .scheffler:        return 240
        case .matsuyama:        return 240
        case .smithFull:        return 250
        case .young:            return 240
        case .im:               return 260
        case .chip1, .chip2:    return 290
        case .chip4:            return 300
        case .chip9:            return 310
        case .pitch30:          return 280
        case .pitch51, .pitch72: return 270
        case .sand100:          return 268
        }
    }

    /// The top pause a full-swing entry writes and matches on: the pause its source gives, else 0 (no
    /// study measured one). A putt has no top pause, so putt entries are 0 and neither write nor compare it.
    var topHoldMs: Int {
        switch self {
        case .matsuyama: return 200
        case .smithFull: return 125
        case .young:     return 250
        case .im:        return 200
        default:         return 0
        }
    }

    /// The swing length a full-swing entry writes and matches on, in degrees (docs/swing-model.md, section 5). Modelled,
    /// not measured: 268 is the elite driver's fit, and every Tour Tempo and reported entry is a driver
    /// swing; the 5-iron's and pitching wedge's own fits reach the bound of the measured lever angles,
    /// so they are set at 257 and 247. A putt entry carries the putt's unused 268. The Wedge shots'
    /// lengths are estimated from ball flight (docs/swing-model.md, section 5): the pitches from their
    /// measured tops, the chips and the 100 yd sand wedge from the carry chain.
    var swingDeg: Int {
        switch self {
        case .eliteWedge, .eliteWedgeShot: return 247
        case .elite5Iron: return 257
        case .chip1:      return 28
        case .chip2:      return 39
        case .chip4:      return 57
        case .chip9:      return 84
        case .pitch30:    return 134
        case .pitch51:    return 156
        case .pitch72:    return 181
        case .sand100:    return 222
        default:          return Profile.defaultSwingDeg
        }
    }

    /// The release a swing entry writes and matches on: 100, the shape fitted to elite full swings. A
    /// chip or a pitch is one lever with no measured wrist release, 0; the 100 yd sand wedge takes the
    /// Wedge rule's 62 at its 222°. A putt entry carries 0, the putt's uniform acceleration.
    var release: Int {
        switch self {
        case .chip1, .chip2, .chip4, .chip9, .pitch30, .pitch51, .pitch72: return 0
        case .sand100: return 62
        default:       return mode == .putt ? 0 : 100
        }
    }

    /// The loft the Carry card takes when a Wedge entry is picked, in degrees; nil outside the Wedge shot.
    var loftDeg: Int? {
        switch self {
        case .chip1, .chip2, .chip4, .chip9, .pitch30, .pitch51, .pitch72, .sand100: return 56
        case .eliteWedgeShot: return 46
        default:              return nil
        }
    }

    /// What the Carry card adds after a Wedge entry's estimated carry, or nil (the web page's
    /// `estimateNote`): the pitching wedge's tour range.
    var estimateNote: String? {
        self == .eliteWedgeShot ? "the model; tour pitching wedges carry 136-142 yd" : nil
    }

    /// "Tiger Woods 1 · 660 / 300 ms", and with a top pause "Hideki Matsuyama · 1015 / 240 ms · 200 ms
    /// pause". Shared with the web page, so keep it exact.
    var label: String { name + " · " + Self.numbers(backswingMs, downswingMs, pause: topHoldMs) }

    /// "660 / 300 ms", with " · 200 ms pause" when there is one. No thousands separators. Also what a
    /// drill's tempo line shows (`DrillTempo`), so the numbers read the same everywhere.
    static func numbers(_ back: Int, _ down: Int, pause: Int = 0) -> String {
        "\(back) / \(down) ms" + (pause > 0 ? " · \(pause) ms pause" : "")
    }

    /// A mode's picker: its sections in order, each with its entries in order.
    static func sections(for mode: Mode) -> [Section] {
        Section.allCases.filter { $0.mode == mode }
    }

    /// A mode's entries, in picker order.
    static func entries(for mode: Mode) -> [ProTempo] {
        allCases.filter { $0.mode == mode }
    }

    /// Whether `profile` holds exactly this entry's numbers. In full swing the top pause, the swing
    /// length and the release count too, so a pro's back / down with any other of those is Custom.
    /// `withSwing` false (a stick that cannot set the swing length) leaves the swing length out, as
    /// the stick plays one length whichever entry was picked.
    func matches(_ profile: Profile, withSwing: Bool = true) -> Bool {
        profile.backswingMs == backswingMs && profile.downswingMs == downswingMs
            && (mode == .putt
                || (profile.topHoldMs == topHoldMs && (!withSwing || profile.swingDeg == swingDeg)
                    && profile.release == release))
    }

    /// The `mode` entry whose numbers `profile` holds exactly, if any. When several entries hold the same
    /// numbers, `preferring` (the entry last picked) wins if it is one of them, else the first in list
    /// order. `preferring` never selects an entry the profile does not match.
    static func matching(_ mode: Mode, _ profile: Profile, preferring: ProTempo? = nil,
                         withSwing: Bool = true) -> ProTempo? {
        let matches = entries(for: mode).filter { $0.matches(profile, withSwing: withSwing) }
        if let preferring, matches.contains(preferring) { return preferring }
        return matches.first
    }

    /// The entry the active profile holds exactly, if any, with the same tie-break.
    static func matching(_ settings: TempoSettings, preferring: ProTempo? = nil, withSwing: Bool = true) -> ProTempo? {
        matching(settings.mode, settings.active, preferring: preferring, withSwing: withSwing)
    }

    /// What the picker shows when the profile matches no entry: "Custom · 670 / 305 ms" in a putt. A full
    /// swing names its swing length too (unless `withSwing` is false), and its release when that is
    /// not 100: "Custom · 900 / 300 ms · 150 ms pause · 240° swing · release 55". Shared with the web page.
    static func customLabel(_ mode: Mode, _ profile: Profile, withSwing: Bool = true) -> String {
        guard mode.isSwing else { return "Custom · " + numbers(profile.backswingMs, profile.downswingMs) }
        return "Custom · " + numbers(profile.backswingMs, profile.downswingMs, pause: profile.topHoldMs)
            + (withSwing ? " · \(profile.swingDeg)° swing" : "")
            + (profile.release != 100 ? " · release \(profile.release)" : "")
    }

    /// The picker's label: the matching entry (ties broken by `preferring`), else Custom with the live numbers.
    static func pickerLabel(_ settings: TempoSettings, preferring: ProTempo? = nil, withSwing: Bool = true) -> String {
        matching(settings, preferring: preferring, withSwing: withSwing)?.label
            ?? customLabel(settings.mode, settings.active, withSwing: withSwing)
    }

    /// Attribution shown under the picker.
    static func sourceCaption(for mode: Mode) -> String {
        switch mode {
        case .putt: return puttSourceCaption
        case .full:  return fullSourceCaption
        case .wedge: return wedgeSourceCaption
        }
    }

    /// The Wedge list's attribution, the web page's words: yards only (the studies' metres stay in
    /// docs/swing-model.md).
    private static let wedgeSourceCaption = "Every entry sets the swing length, the release and the carry card's loft. "
        + "Times are measured; swing lengths are estimated from ball flight. Chips: Kim 2007, landing 1, 2, 4 and 9 yd "
        + "away. Pitches: You & Lee 2016, KPGA professionals pitching to flags 33, 55 and 77 yd away. Those distances "
        + "include a few yards of roll, so each pitch is named by its estimated carry: 30, 51 and 72 yd. Sand wedge · "
        + "100 yd: extrapolated in length from the pitches, with a tempo between the 72 yd pitch and Elite · pitching "
        + "wedge; no study has timed it. Elite · pitching wedge: Madrid 2020."

    /// Appended to the putt's and the full swing's captions: what the Reported sections are.
    private static let reportedCaption = "Reported: figures supplied from unpublished or unverified sources; "
        + "ranges shown at their midpoints."

    /// Woods' and Roberts' downswings are derived from their published 2.2 ratio, and the caption says so.
    private static let puttSourceCaption = "Measured pro putting strokes: backswing / time to impact. Tour average (99 tour players), "
        + "Tiger Woods 1 and Roberts: SAM PuttLab tour data (Marquardt 2007; their downswings from "
        + "their 2.2 ratio). Norman: measured by Dr Ralph Mann at 4 ft and 32 ft. " + reportedCaption

    private static let fullSourceCaption = "Measured: Tour average from the TPI 3D database (PGA Tour, driver; downswing from its "
        + "3.2 ratio); Elite driver, 5-iron and pitching wedge from 66 players with handicaps of 3 or better (Madrid et al. 2020); "
        + "Elite women from Parker et al.; Corey Conners on PING's ENSO sensor (downswing from his 3.58 ratio). "
        + "Tour Tempo: coaching frame counts from 18/6 to 27/9 at 30 fps (Novosel), names as published, not lab-measured. "
        + "Measured and Tour Tempo entries set the top pause to 0 (no study measured one); the reported entries "
        + "carry the pause their source gives. "
        + "Every entry also sets the swing length and release. Swing lengths are modelled, not measured. Madrid's "
        + "backswings start once the clubhead has moved about an inch; they are shown converted to start from rest, "
        + "about 50-75 ms longer (a model value, ± about 20 ms), which is why the driver reads 3.3 : 1 rather than "
        + "Madrid's 3.0, in line with TPI's 3.2. Tour Tempo counts from the first visible motion; the reported "
        + "entries do not say. " + reportedCaption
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
