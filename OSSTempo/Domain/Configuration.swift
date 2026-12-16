//
//  Configuration.swift
//  OSSTempo
//
//  A named, saveable practice setup: a full snapshot of one mode's stroke plus the
//  device globals. The app keeps a library of these; the device only ever holds the
//  currently-loaded slots. Activating a configuration writes its mode, that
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

    // Stored with `mode` as the legacy value (a Wedge shot as 1, the full swing it is drawn like) plus
    // `shot` for the exact mode, written only for a Wedge shot. An older build ignores the unknown key
    // and loads the whole library, showing a Wedge configuration as a full swing with its numbers; a
    // `mode` of 2 would make its decoder throw and lose the library. Putt and full-swing configurations
    // encode exactly as before.
    private enum CodingKeys: String, CodingKey { case id, name, mode, shot, profile, global, sortIndex }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let legacy = try c.decode(Mode.self, forKey: .mode)
        mode = try c.decodeIfPresent(Mode.self, forKey: .shot) ?? legacy
        profile = try c.decode(Profile.self, forKey: .profile)
        global = try c.decode(GlobalSettings.self, forKey: .global)
        sortIndex = try c.decode(Int.self, forKey: .sortIndex)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(mode.legacyValue, forKey: .mode)
        if mode == .wedge { try c.encode(mode, forKey: .shot) }
        try c.encode(profile, forKey: .profile)
        try c.encode(global, forKey: .global)
        try c.encode(sortIndex, forKey: .sortIndex)
    }

    /// A firmware-default config for a mode (used for "New putt / New full / New wedge" and seeding).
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
