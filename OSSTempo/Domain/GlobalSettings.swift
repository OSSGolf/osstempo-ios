//
//  GlobalSettings.swift
//  OSSTempo
//
//  The device-global tunables (shared across modes, persisted to NVS).
//

import Foundation

nonisolated struct GlobalSettings: Equatable, Sendable, Codable {
    var brightness: Int = 40
    var getReadyMs: Int = 1000
    var holdMs: Int = 600
    var restMs: Int = 3000
    var railsLit: Int = 1          // 1 = keep impact/aim dots lit during the stroke
    var tailLen: Int = 0           // comet tail in LEDs (0…20); 0 = a crisp dot with no trail
    var throughMode: Int = StrokeKinematics.throughTour   // through-swing: 0 pendulum (mirrors the downswing) / 1 constant speed / 2 tour finish (firmware THROUGH_DEFAULT)
    var startMode: Int = 0         // countdown: 0 standing (comet appears on the ball) / 1 rolling start

    static let `default` = GlobalSettings()

    // Lenient decode: every field defaults when absent, for forward-compatible loads.
    enum CodingKeys: String, CodingKey { case brightness, getReadyMs, holdMs, restMs, railsLit, tailLen, throughMode, startMode }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try c.decodeIfPresent(Int.self, forKey: .brightness) ?? 40
        getReadyMs = try c.decodeIfPresent(Int.self, forKey: .getReadyMs) ?? 1000
        holdMs     = try c.decodeIfPresent(Int.self, forKey: .holdMs) ?? 600
        restMs     = try c.decodeIfPresent(Int.self, forKey: .restMs) ?? 3000
        railsLit   = try c.decodeIfPresent(Int.self, forKey: .railsLit) ?? 1
        tailLen    = try c.decodeIfPresent(Int.self, forKey: .tailLen) ?? 0
        // 1, not today's default: a configuration saved before this field existed was made on
        // firmware whose through-swing held impact speed. PuttModelMigration leaves it at 1.
        throughMode = try c.decodeIfPresent(Int.self, forKey: .throughMode) ?? 1
        startMode  = try c.decodeIfPresent(Int.self, forKey: .startMode) ?? 0
    }

    // Explicit memberwise init (a custom init(from:) suppresses the synthesized one).
    init(brightness: Int = 40, getReadyMs: Int = 1000, holdMs: Int = 600, restMs: Int = 3000, railsLit: Int = 1,
         tailLen: Int = 0, throughMode: Int = StrokeKinematics.throughTour, startMode: Int = 0) {
        self.brightness = brightness
        self.getReadyMs = getReadyMs
        self.holdMs = holdMs
        self.restMs = restMs
        self.railsLit = railsLit
        self.tailLen = tailLen
        self.throughMode = throughMode
        self.startMode = startMode
    }

    func clamped() -> GlobalSettings {
        GlobalSettings(
            brightness: brightness.clamped(to: Param.brightness.clampRange),
            getReadyMs: getReadyMs.clamped(to: Param.getReadyMs.clampRange),
            holdMs: holdMs.clamped(to: Param.holdMs.clampRange),
            restMs: restMs.clamped(to: Param.restMs.clampRange),
            railsLit: railsLit.clamped(to: Param.railsLit.clampRange),
            tailLen: tailLen.clamped(to: Param.tail.clampRange),
            throughMode: throughMode.clamped(to: Param.through.clampRange),
            startMode: startMode.clamped(to: Param.rollingStart.clampRange)
        )
    }

    func value(for param: Param) -> Int? {
        switch param {
        case .brightness: return brightness
        case .getReadyMs: return getReadyMs
        case .holdMs:     return holdMs
        case .restMs:     return restMs
        case .railsLit:   return railsLit
        case .tail:       return tailLen
        case .through:    return throughMode
        case .rollingStart: return startMode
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
        case .tail:       tailLen = value
        case .through:    throughMode = value
        case .rollingStart: startMode = value
        default:          break
        }
    }
}
