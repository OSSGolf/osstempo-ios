//
//  Profile.swift
//  OSSTempo
//
//  A per-mode parameter set (the ten per-mode characteristics, `Param.perModeParams`). Defaults and
//  clamp ranges mirror the firmware's `Profile` and its `PROFILE_DEFAULT_*` tables.
//

import Foundation

nonisolated struct Profile: Equatable, Sendable, Codable {
    var backswingMs: Int
    var downswingMs: Int
    var reachLeds: Int
    var topHoldMs: Int
    var release: Int
    var followMs: Int
    var aim2Enabled: Int   // full-only purple weight-shift dot (0/1)
    var aim2Led: Int       // absolute LED index of the dot (1...142)
    var aim2When: Int      // 0 address / 1 top / 2 downswing / 3 impact
    var swingDeg: Int      // swing length, the club's on-plane angle at the top (1...300); the putt carries it and ignores it

    /// The swing length a profile holds when nothing says otherwise: the firmware's `SWING_DEFAULT`.
    static let defaultSwingDeg = 268

    init(backswingMs: Int, downswingMs: Int, reachLeds: Int, topHoldMs: Int, release: Int, followMs: Int,
         aim2Enabled: Int = 0, aim2Led: Int = 70, aim2When: Int = 1, swingDeg: Int = Profile.defaultSwingDeg) {
        self.backswingMs = backswingMs
        self.downswingMs = downswingMs
        self.reachLeds = reachLeds
        self.topHoldMs = topHoldMs
        self.release = release
        self.followMs = followMs
        self.aim2Enabled = aim2Enabled
        self.aim2Led = aim2Led
        self.aim2When = aim2When
        self.swingDeg = swingDeg
    }

    /// Positional convenience matching the firmware table order.
    init(_ backswingMs: Int, _ downswingMs: Int, _ reachLeds: Int, _ topHoldMs: Int, _ release: Int, _ followMs: Int,
         _ aim2Enabled: Int = 0, _ aim2Led: Int = 70, _ aim2When: Int = 1, _ swingDeg: Int = Profile.defaultSwingDeg) {
        self.init(backswingMs: backswingMs, downswingMs: downswingMs, reachLeds: reachLeds,
                  topHoldMs: topHoldMs, release: release, followMs: followMs,
                  aim2Enabled: aim2Enabled, aim2Led: aim2Led, aim2When: aim2When, swingDeg: swingDeg)
    }

    // Lenient decode: newer fields default when absent, so an older saved config still
    // loads after the model grows (encode stays synthesized from CodingKeys). A configuration saved
    // before the swing length existed loads with the firmware's default, 268.
    enum CodingKeys: String, CodingKey {
        case backswingMs, downswingMs, reachLeds, topHoldMs, release, followMs, aim2Enabled, aim2Led, aim2When, swingDeg
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backswingMs = try c.decode(Int.self, forKey: .backswingMs)
        downswingMs = try c.decode(Int.self, forKey: .downswingMs)
        reachLeds   = try c.decode(Int.self, forKey: .reachLeds)
        topHoldMs   = try c.decode(Int.self, forKey: .topHoldMs)
        release     = try c.decode(Int.self, forKey: .release)
        followMs    = try c.decode(Int.self, forKey: .followMs)
        aim2Enabled = try c.decodeIfPresent(Int.self, forKey: .aim2Enabled) ?? 0
        aim2Led     = try c.decodeIfPresent(Int.self, forKey: .aim2Led) ?? 70
        aim2When    = try c.decodeIfPresent(Int.self, forKey: .aim2When) ?? 1
        swingDeg    = try c.decodeIfPresent(Int.self, forKey: .swingDeg) ?? Profile.defaultSwingDeg
    }

    /// The tour average (Marquardt 2007, the "Tour average" pro tempo: 670 / 317 ms, 2.1 : 1), set up
    /// for a 5 ft putt (the suggestion at the default green is 23.25 LEDs). Release 0: uniform
    /// acceleration. followMs is only "on". Firmware `PROFILE_DEFAULT_PUTT`.
    static let puttDefault = Profile(670, 317, 23, 0, 0, 350, 0, 70, 1)
    /// Elite · driver, Madrid et al. 2020 (66 men, handicap 3 or better): 769 ms from a 3 cm breakaway,
    /// 842 ms from rest (a model value, ± about 20 ms) / 253 ms; no top pause; swing 268, release 100,
    /// fitted to elite full swings. Reach 60 is unused. Firmware `PROFILE_DEFAULT_FULL`.
    static let fullDefault = Profile(842, 253, 60, 0, 100, 300, 0, 70, 1, 268)

    /// Pitch · 51 yd, You & Lee 2016 (KPGA professionals, a 55 yd flag, about 51 yd carry): 630 / 270
    /// ms, no pause, 156° swing from the measured top, release 0 (no wrist release measured). Reach 60
    /// is unused. Firmware `PROFILE_DEFAULT_WEDGE`.
    static let wedgeDefault = Profile(630, 270, 60, 0, 0, 300, 0, 70, 1, 156)

    static func `default`(for mode: Mode) -> Profile {
        switch mode {
        case .putt:  return .puttDefault
        case .full:  return .fullDefault
        case .wedge: return .wedgeDefault
        }
    }

    func clamped() -> Profile {
        Profile(
            backswingMs: backswingMs.clamped(to: Param.backswingMs.clampRange),
            downswingMs: downswingMs.clamped(to: Param.downswingMs.clampRange),
            reachLeds: reachLeds.clamped(to: Param.reachLeds.clampRange),
            topHoldMs: topHoldMs.clamped(to: Param.topHoldMs.clampRange),
            release: release.clamped(to: Param.release.clampRange),
            followMs: followMs.clamped(to: Param.followMs.clampRange),
            aim2Enabled: aim2Enabled.clamped(to: Param.aim2Enabled.clampRange),
            aim2Led: aim2Led.clamped(to: Param.aim2Led.clampRange),
            aim2When: aim2When.clamped(to: Param.aim2When.clampRange),
            swingDeg: swingDeg.clamped(to: Param.swingDeg.clampRange)
        )
    }

    /// Read/write a per-mode field by its `Param` key. Non-per-mode params return nil / are ignored.
    func value(for param: Param) -> Int? {
        switch param {
        case .backswingMs: return backswingMs
        case .downswingMs: return downswingMs
        case .reachLeds:   return reachLeds
        case .topHoldMs:   return topHoldMs
        case .release:     return release
        case .followMs:    return followMs
        case .aim2Enabled: return aim2Enabled
        case .aim2Led:     return aim2Led
        case .aim2When:    return aim2When
        case .swingDeg:    return swingDeg
        default:           return nil
        }
    }

    mutating func setValue(_ value: Int, for param: Param) {
        switch param {
        case .backswingMs: backswingMs = value
        case .downswingMs: downswingMs = value
        case .reachLeds:   reachLeds = value
        case .topHoldMs:   topHoldMs = value
        case .release:     release = value
        case .followMs:    followMs = value
        case .aim2Enabled: aim2Enabled = value
        case .aim2Led:     aim2Led = value
        case .aim2When:    aim2When = value
        case .swingDeg:    swingDeg = value
        default:           break
        }
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
