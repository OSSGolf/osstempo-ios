//
//  Fonts.swift
//  OSSTempo
//
//  Typography access point. Readouts use DM Mono (the instrument feel), the title
//  uses Instrument Serif; labels/body use the system font (San Francisco) — a
//  deliberate, robust substitute for a variable-only body face. All custom fonts
//  pass `relativeTo:` so Dynamic Type scales them.
//

import SwiftUI

enum Fonts {
    /// Monospaced numeric readouts (values, ratios, cm).
    static func readout(_ size: CGFloat = 17, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("DMMono-Medium", size: size, relativeTo: style)
    }

    static func readoutRegular(_ size: CGFloat = 15, relativeTo style: Font.TextStyle = .callout) -> Font {
        .custom("DMMono-Regular", size: size, relativeTo: style)
    }

    /// Serif display title (the OSSTempo wordmark / section heroes).
    static func title(_ size: CGFloat = 34, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .custom("InstrumentSerif-Regular", size: size, relativeTo: style)
    }

    /// Labels and body — system font with explicit weight.
    static func label(_ style: Font.TextStyle = .subheadline, weight: Font.Weight = .medium) -> Font {
        .system(style, design: .default).weight(weight)
    }
}
