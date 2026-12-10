//
//  ProTempoTests.swift
//  OSSTempoTests
//
//  The pro tempos for both modes (labels and sections shared with the web page, matching), the putt ratio coupling's
//  arithmetic, and the long-finish value (…0016 = 2) surviving every path a setting travels.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct ProTempoTests {

    /// A profile holding `back` / `down` with a top pause of `topHold`, the rest at the mode's default.
    private func profile(_ mode: Mode, _ back: Int, _ down: Int, topHold: Int = 0) -> Profile {
        var p = Profile.default(for: mode)
        p.backswingMs = back; p.downswingMs = down; p.topHoldMs = topHold
        return p
    }

    // MARK: Putt entries

    @Test func entriesAndLabelsAreExactlyTheSpecsInOrder() {
        #expect(ProTempo.entries(for: .putt).map(\.label) == [
            "Tour average · 670 / 317 ms",
            "Tiger Woods · 660 / 300 ms",
            "Loren Roberts · 977 / 444 ms",
            "Greg Norman, short putts · 620 / 300 ms",
            "Greg Norman, long putts · 630 / 290 ms",
        ])
        #expect(ProTempo.sections(for: .putt).map(\.title) == [nil])         // a flat list, as before
    }

    @Test func eachEntryMatchesItsOwnNumbersOnly() {
        for tempo in ProTempo.allCases {
            let m = tempo.mode
            #expect(ProTempo.matching(m, profile(m, tempo.backswingMs, tempo.downswingMs)) == tempo)
            #expect(ProTempo.matching(m, profile(m, tempo.backswingMs, tempo.downswingMs + 1)) == nil)
            #expect(ProTempo.matching(m, profile(m, tempo.backswingMs + 10, tempo.downswingMs)) == nil)
        }
        // Woods and Norman (short) share a downswing; the backswing tells them apart.
        #expect(ProTempo.matching(.putt, profile(.putt, 660, 300)) == .woods)
        #expect(ProTempo.matching(.putt, profile(.putt, 620, 300)) == .normanShort)
    }

    @Test func anythingElseReadsAsCustomWithTheLiveNumbers() {
        #expect(ProTempo.matching(.putt, .puttDefault) == nil)                  // the stick's default is not a pro's
        var s = TempoSettings()
        s.apply(670, for: .backswingMs); s.apply(305, for: .downswingMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 670 / 305 ms")
        s.apply(660, for: .backswingMs); s.apply(300, for: .downswingMs)
        #expect(ProTempo.pickerLabel(s) == "Tiger Woods · 660 / 300 ms")
    }

    @Test func everyEntryIsAValidTempo() {
        for tempo in ProTempo.allCases {
            #expect(Param.backswingMs.clampRange.contains(tempo.backswingMs))
            #expect(Param.downswingMs.clampRange.contains(tempo.downswingMs))
            #expect(tempo.topHoldMs == 0)
        }
    }

    // MARK: Full-swing entries

    @Test func fullEntriesAndLabelsAreExactlyTheSpecsInSections() {
        #expect(ProTempo.sections(for: .full).map(\.title) == ["Measured", "Tour Tempo (coaching frame counts)"])
        #expect(ProTempo.Section.fullMeasured.entries.map(\.label) == [
            "Elite · wedge · 724 / 266 ms",
            "Elite · 5-iron · 741 / 256 ms",
            "Elite · driver · 769 / 253 ms",
            "Tour average · driver · 847 / 265 ms",
            "Elite women · driver · 890 / 280 ms",
            "Corey Conners · 937 / 262 ms",
        ])
        #expect(ProTempo.Section.tourTempo.entries.map(\.label) == [
            "Jack Nicklaus, Ben Hogan, Gary Player · 700 / 233 ms",
            "Tiger Woods, Ernie Els, Fred Couples · 800 / 267 ms",
            "Ben Crenshaw, David Toms, Bobby Jones · 900 / 300 ms",
        ])
        #expect(ProTempo.entries(for: .full) == ProTempo.Section.fullMeasured.entries + ProTempo.Section.tourTempo.entries)
        #expect(ProTempo.entries(for: .full).allSatisfy { $0.mode == .full })
        #expect(ProTempo.entries(for: .putt).allSatisfy { $0.mode == .putt })
    }

    @Test func eachModeMatchesOnlyItsOwnList() {
        // Woods' putt numbers in a full swing are Custom, and a full-swing entry's numbers in a putt are too.
        #expect(ProTempo.matching(.full, profile(.full, 660, 300)) == nil)
        #expect(ProTempo.matching(.putt, profile(.putt, 937, 262)) == nil)
        #expect(ProTempo.matching(.full, profile(.full, 937, 262)) == .conners)
    }

    @Test func aFullEntryMatchesOnlyWithNoTopPause() {
        #expect(ProTempo.matching(.full, profile(.full, 937, 262, topHold: 0)) == .conners)
        #expect(ProTempo.matching(.full, profile(.full, 937, 262, topHold: 10)) == nil)
        // A putt has no top pause, so a stray one never hides the match.
        #expect(ProTempo.matching(.putt, profile(.putt, 660, 300, topHold: 150)) == .woods)
    }

    @Test func fullCustomLabelAddsThePauseOnlyWhenThereIsOne() {
        var s = TempoSettings(); s.mode = .full
        s.apply(900, for: .backswingMs); s.apply(300, for: .downswingMs); s.apply(150, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 900 / 300 ms · 150 ms pause")
        s.apply(0, for: .topHoldMs)
        #expect(ProTempo.pickerLabel(s) == "Ben Crenshaw, David Toms, Bobby Jones · 900 / 300 ms")
        s.apply(910, for: .backswingMs)
        #expect(ProTempo.pickerLabel(s) == "Custom · 910 / 300 ms")
    }

    @Test func theNewFullDefaultIsTourTempo24() {
        var s = TempoSettings(); s.mode = .full
        #expect(ProTempo.matching(s) == .tempo24)
        #expect(ProTempo.pickerLabel(s) == "Tiger Woods, Ernie Els, Fred Couples · 800 / 267 ms")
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

    // MARK: Long finish (…0016 = 2) is a storable value

    @Test func throughAcceptsTheLongFinish() {
        #expect(Param.through.clampRange == 0...2)
        #expect(GlobalSettings(throughMode: StrokeKinematics.throughLong).clamped().throughMode == 2)
        #expect(GlobalSettings(throughMode: 7).clamped().throughMode == 2)
        #expect(GATTCodec.decode(.through, GATTCodec.encode(.through, 2)) == 2)
    }

    @Test func aConfigurationKeepsTheLongFinish() throws {
        var c = Configuration.makeDefault(mode: .putt, name: "Long", sortIndex: 0)
        c.global.throughMode = StrokeKinematics.throughLong
        let back = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(c))
        #expect(back.global.throughMode == 2)
        #expect(back.applied(to: TempoSettings()).global.throughMode == 2)
    }
}
