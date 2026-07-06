//
//  Configuration.swift
//  OSSTempo
//
//  A named, saveable practice setup: a full snapshot of one mode's stroke plus the
//  device globals. The app keeps a library of these; the device only ever holds the
//  currently-loaded pair of slots. Activating a configuration writes its mode, that
//  mode's per-mode params, and the globals to the device. Pure value type, Codable
//  so the store can persist it, no device/BLE knowledge.
//

import Foundation

nonisolated struct Configuration: Identifiable, Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var mode: Mode
    var profile: Profile          // the per-mode stroke params for `mode`
    var global: GlobalSettings    // full snapshot: brightness, get-ready, hold, rest, rails
    var sortIndex: Int

    init(id: UUID = UUID(), name: String, mode: Mode,
         profile: Profile, global: GlobalSettings, sortIndex: Int) {
        self.id = id
        self.name = name
        self.mode = mode
        self.profile = profile
        self.global = global
        self.sortIndex = sortIndex
    }

    /// A firmware-default config for a mode (used for "New putt / New full" and seeding).
    static func makeDefault(mode: Mode, name: String, sortIndex: Int, id: UUID = UUID()) -> Configuration {
        Configuration(id: id, name: name, mode: mode,
                      profile: .default(for: mode), global: .default, sortIndex: sortIndex)
    }

    /// Capture the active mode's current device state as a configuration.
    static func snapshot(of settings: TempoSettings, name: String, sortIndex: Int,
                         id: UUID = UUID()) -> Configuration {
        Configuration(id: id, name: name, mode: settings.mode,
                      profile: settings.active, global: settings.global, sortIndex: sortIndex)
    }

    /// Produce the device state this configuration represents (mode + its profile + globals).
    /// Leaves the inactive mode's profile untouched, since only `mode` will be active.
    func applied(to settings: TempoSettings) -> TempoSettings {
        var s = settings
        s.mode = mode
        s.profiles[Int(mode.rawValue)] = profile
        s.global = global
        return s
    }

    /// Tempo ratio text for the list row (e.g. "3.0 : 1").
    var ratioText: String {
        String(format: "%.1f : 1", Double(profile.backswingMs) / Double(max(profile.downswingMs, 1)))
    }
}
