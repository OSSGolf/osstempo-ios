//
//  ConfigurationPresentation.swift
//  OSSTempo
//
//  What the configuration list says about each configuration: its badge and spoken mode, the add
//  menu's entries, and a Wedge shot on a stick that cannot play it (no …001a), which the list
//  shows, refuses and explains instead of activating. Pure, so the rules are unit-tested; the view
//  only draws them.
//

import Foundation

nonisolated enum ConfigurationPresentation {
    /// The add menu, in the library's own order: putt, Wedge shot, full swing.
    static let newEntries: [(mode: Mode, title: String, systemImage: String)] = [
        (.putt, "New putt", "circle"),
        (.wedge, "New wedge shot", "flag"),
        (.full, "New full swing", "figure.golf"),
    ]

    /// The row's capsule.
    static func badge(_ mode: Mode) -> String {
        switch mode {
        case .putt:  return "PUTT"
        case .full:  return "FULL"
        case .wedge: return "WEDGE"
        }
    }

    /// The mode as VoiceOver reads it in a row.
    static func spokenMode(_ mode: Mode) -> String {
        switch mode {
        case .putt:  return "putt"
        case .full:  return "full swing"
        case .wedge: return "wedge shot"
        }
    }

    /// Whether the connected stick cannot play `config`: a Wedge shot on a stick without …001a. With no
    /// stick it can always be loaded into the preview.
    static func needsNewerFirmware(_ config: Configuration, wedgeAvailable: Bool) -> Bool {
        config.mode == .wedge && !wedgeAvailable
    }

    /// The line under such a row, and the title of the alert a tap on it shows (its message is
    /// `AppState.wedgeReason`).
    static let needsNewerFirmwareLine = "Needs newer firmware"

    /// The now-practicing bar's detail: "Wedge · 2.3 : 1", with " · needs newer firmware" when the
    /// stick cannot play it and " · Stick off" when it is off.
    static func practicingDetail(_ config: Configuration, wedgeAvailable: Bool, stickOff: Bool) -> String {
        VisualizerModel.modeName(config.mode) + " · " + config.ratioText
            + (needsNewerFirmware(config, wedgeAvailable: wedgeAvailable) ? " · needs newer firmware" : "")
            + (stickOff ? " · Stick off" : "")
    }

    /// The row's VoiceOver label.
    static func accessibilityLabel(_ config: Configuration, isActive: Bool, wedgeAvailable: Bool) -> String {
        "\(config.name), \(spokenMode(config.mode)), tempo \(config.ratioText)"
            + (needsNewerFirmware(config, wedgeAvailable: wedgeAvailable) ? ", needs newer firmware" : "")
            + (isActive ? ", active" : "")
    }
}
