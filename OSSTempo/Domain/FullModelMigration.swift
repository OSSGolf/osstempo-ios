//
//  FullModelMigration.swift
//  OSSTempo
//
//  The one-time move of stored full-swing setups to the kinematics 3 swing model, the app's copy of
//  the firmware's settings migration to version 3 (`tempo_trainer/settings_migration.h`; the rule is
//  in the firmware repo's docs/swing-model.md, section 4). The stick moves its own saved profile on
//  its first boot after a reflash; the app moves the configurations it would otherwise write back
//  onto that stick. Pure: configurations in, configurations out.
//

import Foundation

nonisolated enum FullModelMigration {

    /// The full-swing model the stored configurations are on once this has run. UserDefaults
    /// `fullModelVersion` holds it; a missing key is version 2, so an install from before it migrates.
    static let currentVersion = 3

    /// The old full-swing default, Tour Tempo 24/8 with no pause, which Elite · driver replaces.
    static let oldDefaultTempo = (backswingMs: 800, downswingMs: 267)
    /// The old full-swing default release; no preset ever wrote it.
    static let oldDefaultRelease = 55

    /// The firmware's two rules, each on its own, on a full-swing profile:
    /// (1) exactly 800 / 267 ms with no pause takes the new default tempo, 842 / 253 ms (a deliberate
    ///     800 / 267 cannot be told from an untouched default, so it moves too, once);
    /// (2) release 55 takes the new default release, 100, whatever the tempo.
    /// Nothing else moves: the swing length, the reach, the follow-through, the aim dot, a pause, any
    /// other release, and every putt profile are left as they are.
    static func migrate(_ p: Profile) -> Profile {
        var p = p
        if p.backswingMs == oldDefaultTempo.backswingMs, p.downswingMs == oldDefaultTempo.downswingMs, p.topHoldMs == 0 {
            p.backswingMs = Profile.fullDefault.backswingMs
            p.downswingMs = Profile.fullDefault.downswingMs
        }
        if p.release == oldDefaultRelease { p.release = Profile.fullDefault.release }
        return p
    }

    /// The rules applied to every full-swing configuration; putt configurations are returned unchanged.
    static func migrate(configs: [Configuration]) -> [Configuration] {
        configs.map { c in
            guard c.mode == .full else { return c }
            var c = c
            c.profile = migrate(c.profile)
            return c
        }
    }
}
