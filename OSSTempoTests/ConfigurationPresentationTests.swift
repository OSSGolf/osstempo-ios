//
//  ConfigurationPresentationTests.swift
//  OSSTempoTests
//
//  What the configuration list says about each configuration: badges, spoken modes, the add menu,
//  and a Wedge shot on a stick that cannot play it.
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
@Suite struct ConfigurationPresentationTests {

    private let wedge = Configuration.makeDefault(mode: .wedge, name: "Wedge", sortIndex: 1)
    private let putt = Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0)

    @Test func eachModeHasItsBadgeWordsAndMenuEntry() {
        #expect(Mode.allCases.map(ConfigurationPresentation.badge) == ["PUTT", "FULL", "WEDGE"])
        #expect(Mode.allCases.map(ConfigurationPresentation.spokenMode) == ["putt", "full swing", "wedge shot"])
        #expect(ConfigurationPresentation.newEntries.map(\.title) == ["New putt", "New wedge shot", "New full swing"])
        #expect(Set(Mode.allCases.map(A11yID.newConfig)).count == 3)
    }

    @Test func onlyAWedgeShotOnAStickWithoutTheShotNeedsNewerFirmware() {
        #expect(ConfigurationPresentation.needsNewerFirmware(wedge, wedgeAvailable: false))
        #expect(!ConfigurationPresentation.needsNewerFirmware(wedge, wedgeAvailable: true))
        #expect(!ConfigurationPresentation.needsNewerFirmware(putt, wedgeAvailable: false))
        #expect(ConfigurationPresentation.practicingDetail(wedge, wedgeAvailable: false, stickOff: true)
                == "Wedge · \(wedge.ratioText) · needs newer firmware · Stick off")
        #expect(ConfigurationPresentation.practicingDetail(putt, wedgeAvailable: false, stickOff: false)
                == "Putt · \(putt.ratioText)")
        #expect(ConfigurationPresentation.accessibilityLabel(wedge, isActive: true, wedgeAvailable: false)
                == "Wedge, wedge shot, tempo \(wedge.ratioText), needs newer firmware, active")
    }
}
