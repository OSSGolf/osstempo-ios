//
//  GlobalSettings.swift
//  OSSTempo
//
//  The four device-global tunables (shared across modes, persisted to NVS).
//

import Foundation

nonisolated struct GlobalSettings: Equatable, Sendable, Codable {
    var brightness: Int = 40
    var getReadyMs: Int = 1000
    var holdMs: Int = 600
    var restMs: Int = 3000
    var railsLit: Int = 1          // 1 = keep impact/aim dots lit during the stroke

    static let `default` = GlobalSettings()

    // Lenient decode: every field defaults when absent, for forward-compatible loads.
    enum CodingKeys: String, CodingKey { case brightness, getReadyMs, holdMs, restMs, railsLit }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try c.decodeIfPresent(Int.self, forKey: .brightness) ?? 40
        getReadyMs = try c.decodeIfPresent(Int.self, forKey: .getReadyMs) ?? 1000
        holdMs     = try c.decodeIfPresent(Int.self, forKey: .holdMs) ?? 600
        restMs     = try c.decodeIfPresent(Int.self, forKey: .restMs) ?? 3000
        railsLit   = try c.decodeIfPresent(Int.self, forKey: .railsLit) ?? 1
    }

    // Explicit memberwise init (a custom init(from:) suppresses the synthesized one).
    init(brightness: Int = 40, getReadyMs: Int = 1000, holdMs: Int = 600, restMs: Int = 3000, railsLit: Int = 1) {
        self.brightness = brightness
        self.getReadyMs = getReadyMs
        self.holdMs = holdMs
        self.restMs = restMs
        self.railsLit = railsLit
    }

    func clamped() -> GlobalSettings {
        GlobalSettings(
            brightness: brightness.clamped(to: Param.brightness.clampRange),
            getReadyMs: getReadyMs.clamped(to: Param.getReadyMs.clampRange),
            holdMs: holdMs.clamped(to: Param.holdMs.clampRange),
            restMs: restMs.clamped(to: Param.restMs.clampRange),
            railsLit: railsLit.clamped(to: Param.railsLit.clampRange)
        )
    }

    func value(for param: Param) -> Int? {
        switch param {
        case .brightness: return brightness
        case .getReadyMs: return getReadyMs
        case .holdMs:     return holdMs
        case .restMs:     return restMs
        case .railsLit:   return railsLit
        default:          return nil
        }
    }

    mutating func setValue(_ value: Int, for param: Param) {
        switch param {
        case .brightness: brightness = value
        case .getReadyMs: getReadyMs = value
        case .holdMs:     holdMs = value
        case .restMs:     restMs = value
        case .railsLit:   railsLit = value
        default:          break
        }
    }
}
