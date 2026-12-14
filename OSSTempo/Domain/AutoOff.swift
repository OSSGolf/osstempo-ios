//
//  AutoOff.swift
//  OSSTempo
//
//  The auto-off timer (GATT char `0017`): the quick picks the app offers, the
//  range a custom entry may take, and the countdown text. The countdown itself
//  runs on the stick; the app only mirrors it from the minutes it wrote or read.
//

import Foundation

nonisolated enum AutoOff {

    /// One-tap durations, in minutes.
    static let quickPicks: [Int] = [5, 10, 15, 25, 30]

    /// What a custom entry may be. The characteristic also accepts 0, which cancels the timer
    /// rather than setting one.
    static let customRange: ClosedRange<Int> = 1...Param.autoOff.clampRange.upperBound

    /// Parse a typed custom duration: whole minutes inside `customRange`, else nil.
    static func customMinutes(from text: String) -> Int? {
        guard let minutes = Int(text.trimmingCharacters(in: .whitespaces)),
              customRange.contains(minutes) else { return nil }
        return minutes
    }

    /// Whole seconds left until `deadline`, rounded up so the display reaches 0:00 exactly when
    /// the timer does, and never negative.
    static func secondsLeft(until deadline: Date, now: Date) -> Int {
        max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }

    /// "12:34", or "1:02:03" from an hour up.
    static func countdownText(secondsLeft: Int) -> String {
        let s = max(0, secondsLeft)
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// The same time for VoiceOver, e.g. "12 minutes 34 seconds".
    static func spokenText(secondsLeft: Int) -> String {
        let s = max(0, secondsLeft)
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        var parts: [String] = []
        if h > 0 { parts.append("\(h) hour\(h == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) minute\(m == 1 ? "" : "s")") }
        if sec > 0 || parts.isEmpty { parts.append("\(sec) second\(sec == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }
}
