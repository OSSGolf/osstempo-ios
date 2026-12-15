//
//  ProTempoTests.swift
//  OSSTempoTests
//
//  The pro tempos for both modes (labels and sections shared with the web page, matching), the putt ratio coupling's
//  arithmetic, and the tour-finish value (…0016 = 2) surviving every path a setting travels.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct ProTempoTests {

    /// A profile holding `back` / `down` with a top pause of `topHold`, swing 268 and release 100 in a
    /// full swing (what every entry but two holds), the rest at the mode's default.
    private func profile(_ mode: Mode, _ back: Int, _ down: Int, topHold: Int = 0) -> Profile {
        var p = Profile.default(for: mode)
        p.backswingMs = back; p.downswingMs = down; p.topHoldMs = topHold
        if mode == .full { p.swingDeg = Profile.defaultSwingDeg; p.release = 100 }
        return p
    }

    /// The profile an entry writes: its own five values over the mode's default.
    private func profile(of tempo: ProTempo) -> Profile {
        var p = Profile.default(for: tempo.mode)
        p.backswingMs = tempo.backswingMs; p.downswingMs = tempo.downswingMs; p.topHoldMs = tempo.topHoldMs
        if tempo.mode == .full { p.swingDeg = tempo.swingDeg; p.release = tempo.release }
        return p
    }

    /// Full-swing settings at swing 268 and release 100, whatever the default holds, so a label
    /// pinned here names only what the test sets.
    private func fullSettings() -> TempoSettings {
        var s = TempoSettings(); s.mode = .full
        s.apply(Profile.defaultSwingDeg, for: .swingDeg); s.apply(100, for: .release)
        return s
    }

    /// The full-swing presets in the firmware's reference vectors, in their order.
    private func sharedFullPresets() throws -> [FullVectors.Preset] {
        try FullVectors.vectors().presets.filter { $0.mode == 1 }     // the Wedge shot's are mode 2
    }

    // MARK: Putt entries

    @Test func entriesAndLabelsAreExactlyTheSpecsInSections() {
        #expect(ProTempo.sections(for: .putt).map(\.title) == ["Measured", "Reported (sources not verified)"])
        #expect(ProTempo.Section.puttMeasured.entries.map(\.label) == [
            "Tour average · 670 / 317 ms",
            "Tiger Woods 1 · 660 / 300 ms",
            "Loren Roberts · 977 / 444 ms",
            "Greg Norman, short putts · 620 / 300 ms",
            "Greg Norman, long putts · 630 / 290 ms",
        ])
        #expect(ProTempo.Section.puttReported.entries.map(\.label) == [
            "Rory McIlroy · 460 / 240 ms",
            "Scottie Scheffler, short putts · 475 / 300 ms",
            "Tiger Woods 2 · 550 / 240 ms",
            "Brad Faxon, 12 ft · 565 / 280 ms",
            "Bryson DeChambeau, arm-lock · 585 / 295 ms",
            "Cameron Smith · 625 / 313 ms",
            "Jordan Spieth · 640 / 320 ms",
            "Scottie Scheffler, long putts · 640 / 320 ms",
            "Phil Kenyon tour benchmark · 660 / 330 ms",
        ])
        #expect(ProTempo.entries(for: .putt) == ProTempo.Section.puttMeasured.entries + ProTempo.Section.puttReported.entries)
    }

    @Test func eachEntryMatchesItsOwnNumbersOnly() {
        for tempo in ProTempo.allCases {
            let m = tempo.mode
            let own = profile(of: tempo)
            // Picked, it selects itself; unpicked, the first entry with those numbers does.
            #expect(ProTempo.matching(m, own, preferring: tempo) == tempo)
            #expect(ProTempo.matching(m, own) == ProTempo.entries(for: m).first { $0.matches(own) })
            var slower = own; slower.downswingMs += 1
            #expect(ProTempo.matching(m, slower, preferring: tempo) == nil)
            var longer = own; longer.backswingMs += 10
            #expect(ProTempo.matching(m, longer, preferring: tempo) == nil)
        }
        // Woods and Norman (short) share a downswing; the backswing tells them apart.
        #expect(ProTempo.matching(.putt, profile(.putt, 660, 300)) == .woods)
        #expect(ProTempo.matching(.putt, profile(.putt, 620, 300)) == .normanShort)
    }

    @Test func anythingElseReadsAsCustomWithTheLiveNumbers() {
        #expect(ProTempo.matching(.putt, .puttDefault) == .tourAverage)        // the stick's default is the tour average
        var s = TempoSettings()
        s.apply(670, for: .backswingMs); s.apply(305, for: .downswingMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 670 / 305 ms")
        s.apply(660, for: .backswingMs); s.apply(300, for: .downswingMs)
        #expect(ProTempo.pickerLabel(s) == "Tiger Woods 1 · 660 / 300 ms")
    }

    @Test func everyEntryIsAValidTempo() {
        for tempo in ProTempo.allCases {
            #expect(Param.backswingMs.clampRange.contains(tempo.backswingMs))
            #expect(Param.downswingMs.clampRange.contains(tempo.downswingMs))
            #expect(Param.topHoldMs.clampRange.contains(tempo.topHoldMs))
        }
        // Only reported full-swing entries carry a pause; a putt never has one.
        #expect(ProTempo.allCases.filter { $0.topHoldMs > 0 } == [.smithFull, .matsuyama, .young, .im])
    }

    /// Entries may share numbers (every player has their own entry), but never an id.
    @Test func idsAreUniquePerMode() {
        for mode in Mode.allCases {
            let ids = ProTempo.entries(for: mode).map(\.id)
            #expect(Set(ids).count == ids.count, "\(mode)")
        }
    }

    // MARK: Identical numbers: the last pick breaks the tie

    @Test func identicalNumbersSelectTheLastPickElseTheFirst() {
        let longPutt = profile(.putt, 640, 320)
        #expect(ProTempo.matching(.putt, longPutt) == .spieth)                              // no pick: first in list order
        #expect(ProTempo.matching(.putt, longPutt, preferring: .schefflerLong) == .schefflerLong)
        #expect(ProTempo.matching(.putt, longPutt, preferring: .spieth) == .spieth)
        #expect(ProTempo.matching(.putt, longPutt, preferring: .kenyon) == .spieth)         // a pick that doesn't match is ignored
        #expect(ProTempo.matching(.putt, profile(.putt, 650, 320), preferring: .schefflerLong) == nil)   // never overrides a non-match
        var s = fullSettings()
        s.apply(700, for: .backswingMs); s.apply(233, for: .downswingMs); s.apply(0, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Jack Nicklaus, Ben Hogan, Gary Player · 700 / 233 ms")
        #expect(ProTempo.pickerLabel(s, preferring: .woods21) == "Tiger Woods 2 · 700 / 233 ms")
        #expect(ProTempo.pickerLabel(s, preferring: .tempo21) == "Jack Nicklaus, Ben Hogan, Gary Player · 700 / 233 ms")
        s.apply(710, for: .backswingMs)
        #expect(ProTempo.pickerLabel(s, preferring: .woods21) == "Custom · 710 / 233 ms · 268° swing")
    }

    // MARK: Full-swing entries

    /// The names and their order are the web page's; the numbers in each label are the firmware's
    /// reference vectors', so a preset can only change in both places at once.
    @Test func fullEntriesAndLabelsAreExactlyTheSpecsInSections() throws {
        #expect(ProTempo.sections(for: .full).map(\.title)
                == ["Elite full swings (times measured, swing lengths modelled)", "Tour Tempo (coaching frame counts)",
                    "Reported (sources not verified)"])
        let shared = try sharedFullPresets()
        let names = [
            "Elite · pitching wedge", "Elite · 5-iron", "Elite · driver", "Tour average · driver",
            "Elite women · driver", "Corey Conners",
            "Bryson DeChambeau", "Jack Nicklaus, Ben Hogan, Gary Player", "Tiger Woods 2",
            "Tiger Woods 1, Ernie Els, Fred Couples", "Ben Crenshaw, David Toms, Bobby Jones",
            "Jon Rahm", "Rory McIlroy", "Scottie Scheffler", "Cameron Smith", "Hideki Matsuyama", "Cameron Young",
            "Sungjae Im",
        ]
        try #require(shared.count == names.count)
        let labels = zip(names, shared).map { name, v in
            name + " · \(v.backswingMs) / \(v.downswingMs) ms" + (v.topHoldMs > 0 ? " · \(v.topHoldMs) ms pause" : "")
        }
        #expect(ProTempo.Section.fullMeasured.entries.map(\.label) == Array(labels[0..<6]))
        #expect(ProTempo.Section.tourTempo.entries.map(\.label) == Array(labels[6..<11]))
        #expect(ProTempo.Section.fullReported.entries.map(\.label) == Array(labels[11...]))
        #expect(ProTempo.Section.fullMeasured.entries.first?.label == "Elite · pitching wedge · 777 / 266 ms")
        #expect(ProTempo.entries(for: .full) == ProTempo.Section.fullMeasured.entries + ProTempo.Section.tourTempo.entries
                + ProTempo.Section.fullReported.entries)
        #expect(ProTempo.entries(for: .full).allSatisfy { $0.mode == .full })
        #expect(ProTempo.entries(for: .putt).allSatisfy { $0.mode == .putt })
    }

    /// Every full-swing entry holds the firmware's preset exactly: the same id in the same place, and the
    /// backswing, downswing, top pause, swing length and release it plays.
    @Test func fullEntriesAreTheFirmwaresPresets() throws {
        let shared = try sharedFullPresets()
        let entries = ProTempo.entries(for: .full)
        #expect(entries.map(\.id) == shared.map(\.id))
        for (t, v) in zip(entries, shared) {
            #expect(t.backswingMs == v.backswingMs, "\(v.id)")
            #expect(t.downswingMs == v.downswingMs, "\(v.id)")
            #expect(t.topHoldMs == v.topHoldMs, "\(v.id)")
            #expect(t.swingDeg == v.swingDeg, "\(v.id)")
            #expect(t.release == v.release, "\(v.id)")
        }
        // A putt entry carries the putt's own values for the two it neither writes nor compares.
        #expect(ProTempo.entries(for: .putt).allSatisfy { $0.swingDeg == Profile.defaultSwingDeg && $0.release == 0 })
    }

    @Test func eachModeMatchesOnlyItsOwnList() {
        // Woods' putt numbers in a full swing are Custom, and a full-swing entry's numbers in a putt are too.
        #expect(ProTempo.matching(.full, profile(.full, 660, 300)) == nil)
        #expect(ProTempo.matching(.putt, profile(.putt, 937, 262)) == nil)
        #expect(ProTempo.matching(.full, profile(.full, 937, 262)) == .conners)
    }

    @Test func aFullEntryMatchesOnlyWithItsOwnTopPause() {
        #expect(ProTempo.matching(.full, profile(.full, 937, 262, topHold: 0)) == .conners)
        #expect(ProTempo.matching(.full, profile(.full, 937, 262, topHold: 10)) == nil)
        #expect(ProTempo.matching(.full, profile(.full, 1015, 240, topHold: 200)) == .matsuyama)
        #expect(ProTempo.matching(.full, profile(.full, 1015, 240, topHold: 0)) == nil)
        #expect(ProTempo.matching(.full, profile(.full, 1015, 240, topHold: 150)) == nil)
        // A putt has no top pause, so a stray one never hides the match.
        #expect(ProTempo.matching(.putt, profile(.putt, 660, 300, topHold: 150)) == .woods)
    }

    /// A full-swing entry is matched on all five values it writes: another swing length or release
    /// is Custom. A putt entry compares only back and down, whatever the profile's other fields hold.
    @Test func aFullEntryMatchesOnlyWithItsOwnSwingAndRelease() {
        for tempo in ProTempo.entries(for: .full) {
            let own = profile(of: tempo)
            #expect(tempo.matches(own), "\(tempo)")
            var swing = own; swing.swingDeg += 1
            #expect(!tempo.matches(swing), "\(tempo) at swing \(swing.swingDeg)")
            var release = own; release.release = 55
            #expect(!tempo.matches(release), "\(tempo) at release 55")
        }
        // The pitching wedge and the 5-iron are told from a driver swing by their swing length alone.
        var wedge = profile(.full, 777, 266); wedge.swingDeg = 247
        #expect(ProTempo.matching(.full, wedge) == .eliteWedge)
        wedge.swingDeg = 268
        #expect(ProTempo.matching(.full, wedge) == nil)
        // The old full-swing default, 800 / 267 at release 55, is Custom now.
        var old = profile(.full, 800, 267); old.release = 55
        #expect(ProTempo.matching(.full, old) == nil)
        #expect(ProTempo.pickerLabel(TempoSettings(mode: .full, profiles: [.puttDefault, old]))
                == "Custom · 800 / 267 ms · 268° swing · release 55")
        var putt = profile(.putt, 660, 300); putt.swingDeg = 90; putt.release = 70
        #expect(ProTempo.matching(.putt, putt) == .woods)
    }

    @Test func fullCustomLabelAddsThePauseOnlyWhenThereIsOne() {
        var s = fullSettings()
        s.apply(900, for: .backswingMs); s.apply(300, for: .downswingMs); s.apply(150, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 900 / 300 ms · 150 ms pause · 268° swing")
        s.apply(0, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Ben Crenshaw, David Toms, Bobby Jones · 900 / 300 ms")
        s.apply(910, for: .backswingMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 910 / 300 ms · 268° swing")
    }

    /// A full swing's Custom label always names the swing length, and the release only when it is not
    /// the presets' 100. A putt's names neither, whatever its profile holds.
    @Test func fullCustomLabelNamesTheSwingAndAnyOtherRelease() {
        var s = fullSettings()
        s.apply(842, for: .backswingMs); s.apply(253, for: .downswingMs); s.apply(0, for: .topHoldMs)
        s.apply(240, for: .swingDeg)
        #expect(ProTempo.customLabel(.full, s.active) == "Custom · 842 / 253 ms · 240° swing")
        s.apply(55, for: .release)
        #expect(ProTempo.customLabel(.full, s.active) == "Custom · 842 / 253 ms · 240° swing · release 55")
        s.apply(0, for: .release); s.apply(150, for: .topHoldMs)
        #expect(ProTempo.customLabel(.full, s.active) == "Custom · 842 / 253 ms · 150 ms pause · 240° swing · release 0")
        #expect(ProTempo.customLabel(.putt, s.active) == "Custom · 842 / 253 ms")
    }

    @Test func aReportedEntryReadsAsCustomWithAnyOtherPause() {
        var s = fullSettings()
        s.apply(1015, for: .backswingMs); s.apply(240, for: .downswingMs); s.apply(200, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Hideki Matsuyama · 1015 / 240 ms · 200 ms pause")
        s.apply(0, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 1015 / 240 ms · 268° swing")
        s.apply(150, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 1015 / 240 ms · 150 ms pause · 268° swing")
    }

    @Test func bothCaptionsExplainTheReportedSection() {
        let reported = "Reported: figures supplied from unpublished or unverified sources; ranges shown at their midpoints."
        #expect(ProTempo.sourceCaption(for: .putt).hasSuffix(reported))
        #expect(ProTempo.sourceCaption(for: .full).hasSuffix(reported))
        #expect(ProTempo.sourceCaption(for: .full).contains("Measured and Tour Tempo entries set the top pause to 0 "
            + "(no study measured one); the reported entries carry the pause their source gives."))
        #expect(!ProTempo.sourceCaption(for: .full).contains("Pros don't pause"))
        #expect(ProTempo.sourceCaption(for: .full).contains("coaching frame counts from 18/6 to 27/9 at 30 fps"))
        #expect(ProTempo.sourceCaption(for: .full).contains("Elite driver, 5-iron and pitching wedge from 66 players"))
        #expect(ProTempo.sourceCaption(for: .full).contains("Every entry also sets the swing length and release. Swing "
            + "lengths are modelled, not measured. Madrid's backswings start once the clubhead has moved about an inch; "
            + "they are shown converted to start from rest, about 50-75 ms longer (a model value, ± about 20 ms), which "
            + "is why the driver reads 3.3 : 1 rather than Madrid's 3.0, in line with TPI's 3.2. Tour Tempo counts from "
            + "the first visible motion; the reported entries do not say."))
        #expect(!ProTempo.sourceCaption(for: .full).contains("chip"))      // the chips and pitches are the Wedge shot's
        #expect(!ProTempo.sourceCaption(for: .putt).contains("swing length"))
        #expect(ProTempo.allCases.allSatisfy { !$0.label.contains("est.") })
    }

    @Test func theSectionsAfterMeasuredRunFastestToSlowest() {
        let total = { (t: ProTempo) in t.backswingMs + t.topHoldMs + t.downswingMs }
        for section in [ProTempo.Section.puttReported, .tourTempo, .fullReported] {
            let totals = section.entries.map(total)
            #expect(totals == totals.sorted(), "\(section)")
        }
    }

    /// The full-swing default is the Elite · driver preset, all five values of it, as the firmware's
    /// reference vectors give them.
    @Test func theNewFullDefaultIsEliteDriver() throws {
        var s = TempoSettings(); s.mode = .full
        #expect(ProTempo.matching(s) == .eliteDriver)
        #expect(ProTempo.pickerLabel(s) == "Elite · driver · 842 / 253 ms")
        let v = try #require(try sharedFullPresets().first { $0.id == ProTempo.eliteDriver.id })
        let p = Profile.fullDefault
        let played: [Int] = [p.backswingMs, p.downswingMs, p.topHoldMs, p.swingDeg, p.release]
        let preset: [Int] = [v.backswingMs, v.downswingMs, v.topHoldMs, v.swingDeg, v.release]
        #expect(played == preset)
    }

    // MARK: Ratio coupling arithmetic

    @Test func ratioIsSnappedToOneDecimal() {
        #expect(PuttTempo.ratio(backswing: 650, downswing: 325) == 2.0)
        #expect(PuttTempo.ratio(backswing: 670, downswing: 317) == 2.1)      // 2.11
        #expect(PuttTempo.ratio(backswing: 660, downswing: 300) == 2.2)
        #expect(PuttTempo.ratio(backswing: 977, downswing: 444) == 2.2)      // 2.2005
        #expect(PuttTempo.ratio(backswing: 100, downswing: 5000) == 0.1)     // floored, never a zero divisor
    }

    @Test func downswingFollowsAtTheRatioRoundedAndClamped() {
        #expect(PuttTempo.downswingMs(forBackswing: 700, ratio: 2.0) == 350)
        #expect(PuttTempo.downswingMs(forBackswing: 700, ratio: 2.2) == 318)  // 318.18
        #expect(PuttTempo.downswingMs(forBackswing: 200, ratio: 2.2) == 100)  // 91 is under the firmware's floor
        #expect(PuttTempo.downswingMs(forBackswing: 2000, ratio: 0.1) == 5000)
    }

    // MARK: Tour finish (…0016 = 2) is a storable value

    @Test func throughAcceptsTheTourFinish() {
        #expect(Param.through.clampRange == 0...2)
        #expect(GlobalSettings(throughMode: StrokeKinematics.throughTour).clamped().throughMode == 2)
        #expect(GlobalSettings(throughMode: 7).clamped().throughMode == 2)
        #expect(GATTCodec.decode(.through, GATTCodec.encode(.through, 2)) == 2)
    }

    @Test func aConfigurationKeepsTheTourFinish() throws {
        var c = Configuration.makeDefault(mode: .putt, name: "Tour", sortIndex: 0)
        c.global.throughMode = StrokeKinematics.throughTour
        let back = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(c))
        #expect(back.global.throughMode == 2)
        #expect(back.applied(to: TempoSettings()).global.throughMode == 2)
    }
}
