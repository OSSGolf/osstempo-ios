//
//  JSRounding.swift
//  OSSTempo
//
//  The web page's rounding, for the values the app must show and write exactly as the page does
//  (the green's and the carry card's).
//

import Foundation

extension Double {
    /// JavaScript's `Math.round` for a finite value: the nearest integer, half-way toward +∞, and +0
    /// rather than −0 (`floor(x + 0.5)` is wrong just below a half).
    nonisolated var jsRounded: Double {
        let f = rounded(.down)
        return self - f >= 0.5 ? f + 1 : f + 0                 // + 0 turns −0 into +0
    }
}
