//
//  TempoSettings.swift
//  OSSTempo
//
//  The full device state mirror: selected mode + globals + both per-mode profiles.
//  The app keeps an optimistic copy; the device NVS remains the source of truth.
//

import Foundation

nonisolated struct TempoSettings: Equatable, Sendable {
    var mode: Mode
    var global: GlobalSettings
    var profiles: [Profile]   // index by Mode.rawValue: [putt, full]

    init(mode: Mode = .putt,
         global: GlobalSettings = .default,
         profiles: [Profile] = [.puttDefault, .fullDefault]) {
        self.mode = mode
        self.global = global
        self.profiles = profiles
    }

    /// Firmware-default starting point (matches a freshly-flashed device).
    static let `default` = TempoSettings()

    var active: Profile {
        get { profiles[Int(mode.rawValue)] }
        set { profiles[Int(mode.rawValue)] = newValue }
    }

    var tempoRatio: Double {
        Double(active.backswingMs) / Double(max(active.downswingMs, 1))
    }

    /// Tempo stroke length (backswing + downswing), the "absolute beat".
    var strokeMs: Int { active.backswingMs + active.downswingMs }

    var reachCm: Double { Double(active.reachLeds) * StrokeKinematics.cmPerLed }

    /// Read any param's current value from the appropriate scope. `mode` and `flip` are
    /// device-global but live OUTSIDE `GlobalSettings` (on `AppState`), so the caller supplies them.
    /// `flip` has no default on purpose: it silently reported 0 for a reversed stick in the one
    /// place a bring-up instrument reads this. A new caller should have to say what it means.
    /// `autoOff` is the other runtime value beside `control`, in minutes, and is supplied the same way.
    func value(for param: Param, control: Control, flip: Int, autoOff: Int) -> Int? {
        switch param.scope {
        case .perMode: return active.value(for: param)
        case .runtime: return param == .autoOff ? autoOff : Int(control.rawValue)
        case .global:
            if param == .mode { return Int(mode.rawValue) }
            if param == .flip { return flip }
            return global.value(for: param)
        }
    }

    /// Apply a decoded device value into the right slot. `.control`, `.autoOff`, `.mode` and `.flip`
    /// are handled by the reducer (they live on `AppState`, not here), so they are ignored.
    mutating func apply(_ value: Int, for param: Param) {
        switch param.scope {
        case .perMode: active.setValue(value, for: param)
        case .global where param != .mode && param != .flip: global.setValue(value, for: param)
        default: break
        }
    }
}
