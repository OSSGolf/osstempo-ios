//
//  ProTempoTests.swift
//  OSSTempoTests
//
//  The pro putting tempos (labels shared with the web page, matching), the putt ratio coupling's
//  arithmetic, and the long-finish value (…0016 = 2) surviving every path a setting travels.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct ProTempoTests {

    // MARK: Entries

    @Test func entriesAndLabelsAreExactlyTheSpecsInOrder() {
        #expect(ProTempo.allCases.map(\.label) == [
            "Tour average · 670 / 317 ms",
            "Tiger Woods · 660 / 300 ms",
            "Loren Roberts · 977 / 444 ms",
            "Greg Norman, short putts · 620 / 300 ms",
            "Greg Norman, long putts · 630 / 290 ms",
        ])
    }

    @Test func eachEntryMatchesItsOwnNumbersOnly() {
        for tempo in ProTempo.allCases {
            #expect(ProTempo.matching(backswing: tempo.backswingMs, downswing: tempo.downswingMs) == tempo)
            #expect(ProTempo.matching(backswing: tempo.backswingMs, downswing: tempo.downswingMs + 1) == nil)
            #expect(ProTempo.matching(backswing: tempo.backswingMs + 10, downswing: tempo.downswingMs) == nil)
        }
        // Woods and Norman (short) share a downswing; the backswing tells them apart.
        #expect(ProTempo.matching(backswing: 660, downswing: 300) == .woods)
        #expect(ProTempo.matching(backswing: 620, downswing: 300) == .normanShort)
    }

    @Test func anythingElseReadsAsCustomWithTheLiveNumbers() {
        #expect(ProTempo.matching(backswing: 650, downswing: 325) == nil)      // the stick's default is not a pro's
        #expect(ProTempo.pickerLabel(backswing: 670, downswing: 305) == "Custom · 670 / 305 ms")
        #expect(ProTempo.pickerLabel(backswing: 660, downswing: 300) == "Tiger Woods · 660 / 300 ms")
    }

    @Test func everyEntryIsAValidPuttTempo() {
        for tempo in ProTempo.allCases {
            #expect(Param.backswingMs.clampRange.contains(tempo.backswingMs))
            #expect(Param.downswingMs.clampRange.contains(tempo.downswingMs))
        }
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
