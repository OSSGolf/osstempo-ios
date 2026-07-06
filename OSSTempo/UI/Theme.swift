//
//  Theme.swift
//  OSSTempo
//
//  Brand palette, matched to the web client's exact hex values so the two clients
//  read as one product. Two-color language: green = primary/active/impact,
//  amber = aim (reach/backswing/Set point), red = full-mode extent.
//

import SwiftUI

enum Theme {
    static let base = Color(hex: 0x0A0D0B)        // near-black background
    static let baseTop = Color(hex: 0x15191F)     // gradient top
    static let card = Color.white.opacity(0.05)

    static let green = Color(hex: 0x45DD8B)        // primary / active / connected / impact
    static let amber = Color(hex: 0xFFB24D)        // aim only — reach handle, backswing dot, Set point
    static let red = Color(hex: 0xFF5D4A)          // full-mode extent
    static let purple = Color(hex: 0x9B6BFF)       // secondary aim / weight-shift dot (full)
    static let comet = Color.white

    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.55)
    static let hairline = Color.white.opacity(0.08)

    static let backdrop = LinearGradient(
        colors: [baseTop, base],
        startPoint: .top, endPoint: .bottom)
}

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha)
    }
}
