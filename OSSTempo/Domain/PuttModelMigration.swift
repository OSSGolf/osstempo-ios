//
//  PuttModelMigration.swift
//  OSSTempo
//
//  Moving stored putt setups when the suggestion behind them changes (osstempo plan "Putt model
//  v2", 2.5 and 3.5). A stored putt configuration whose backswing length equals the suggestion for
//  the active putt length is taken to be FOLLOWING it (that is how the app tells, by equality), so
//  whatever changes the suggestion has to move every following length with it, or the golfer sees
//  their length as "changed" when they never touched it. `PuttReachRebase` does that, for the model
//  change here and, later, for a change of green. Pure: configurations in, configurations out.
//

import Foundation

/// The suggestion a stored length may be following: distance model 1, or model 2 on a green.
nonisolated enum PuttSuggestionModel: Equatable, Sendable {
    case v1
    case v2(GreenConditions)

    func reach(feet: Double, downswingMs: Int, release: Int) -> Int {
        switch self {
        case .v1:
            return PuttDistance.legacySuggestedReachLeds(feet: feet, downswingMs: downswingMs)
        case .v2(let green):
            return PuttDistance.suggest(feet: feet, downswingMs: downswingMs, release: release, green: green).reach
        }
    }
}

nonisolated enum PuttReachRebase {

    /// The putt configurations whose length follows `model`'s suggestion for `preset` at their own
    /// tempo. None when there is no active length or the golfer saved their own for it: then every
    /// stored length is the golfer's choice.
    static func followers(_ configs: [Configuration], preset: PuttPreset?, model: PuttSuggestionModel) -> Set<UUID> {
        guard let preset, preset.savedReachLeds == nil else { return [] }
        return Set(configs.filter { c in
            c.mode == .putt && c.profile.reachLeds
                == model.reach(feet: preset.feet, downswingMs: c.profile.downswingMs, release: c.profile.release)
        }.map(\.id))
    }

    /// Puts each configuration in `ids` on `model`'s suggestion for `preset` at its own (current) tempo.
    static func refollow(_ configs: [Configuration], ids: Set<UUID>, preset: PuttPreset?,
                         model: PuttSuggestionModel) -> [Configuration] {
        guard let preset, !ids.isEmpty else { return configs }
        return configs.map { c in
            guard ids.contains(c.id) else { return c }
            var c = c
            c.profile.reachLeds = model.reach(feet: preset.feet, downswingMs: c.profile.downswingMs,
                                              release: c.profile.release)
            return c
        }
    }

    /// Moves every configuration following `old` onto `new`; the rest are left as they are.
    static func rebase(_ configs: [Configuration], preset: PuttPreset?,
                       from old: PuttSuggestionModel, to new: PuttSuggestionModel) -> [Configuration] {
        refollow(configs, ids: followers(configs, preset: preset, model: old), preset: preset, model: new)
    }

    /// The length a library was on when the stored active length is lost (its id matches no preset,
    /// as after model 1, which rebuilt the standard lengths with new ids at every launch): the first
    /// of `presets` whose length, under `model`, is the backswing of the active configuration if it
    /// is a putt one, else of the first putt configuration, at that configuration's tempo. Nil when
    /// there is no putt configuration or no preset stands for its length.
    static func inferredPreset(_ configs: [Configuration], activeConfigID: UUID?, presets: [PuttPreset],
                               model: PuttSuggestionModel) -> PuttPreset? {
        let active = configs.first { $0.id == activeConfigID && $0.mode == .putt }
        guard let config = active ?? configs.first(where: { $0.mode == .putt }) else { return nil }
        let p = config.profile
        return presets.first { preset in
            (preset.savedReachLeds ?? model.reach(feet: preset.feet, downswingMs: p.downswingMs, release: p.release))
                == p.reachLeds
        }
    }
}

/// The one-time move of stored configurations to putt model 2 (kinematics 2 and distance model 2).
/// The controller runs it at launch while UserDefaults `puttModelVersion` is below
/// `PuttDistance.modelVersion`, and saves only when it changed something.
nonisolated enum PuttModelMigration {

    /// Model 1's default putt tempo, which model 2 replaces with the tour average.
    static let oldDefaultTempo = (backswingMs: 650, downswingMs: 325)

    /// (1) A putt configuration on exactly the old default tempo, release 0, takes the new default
    ///     tempo (a deliberate 650 / 325 cannot be told from an untouched default).
    /// (2) Every configuration, full swing included, on the pendulum through-swing takes the tour
    ///     finish: the style is stored per configuration and written on activation, so a full-swing
    ///     setup left on 0 would put the stick back on the pendulum. A full swing plays 2 as the
    ///     pendulum, so nothing about its stroke changes. 1 (constant speed, and every configuration
    ///     saved before the style existed) is left alone.
    /// (3) A putt configuration that was following the model 1 suggestion for the active length at
    ///     its own tempo (marked BEFORE rules 1 and 2) follows the model 2 suggestion at its new tempo
    ///     and the default green. A saved length on the active preset blocks this for all of them.
    static func migrate(configs: [Configuration], presets: [PuttPreset], activePresetID: UUID?) -> [Configuration] {
        let preset = presets.first { $0.id == activePresetID }
        let following = PuttReachRebase.followers(configs, preset: preset, model: .v1)
        let moved = configs.map { c in
            var c = c
            if c.mode == .putt { c.profile = migratePutt(c.profile) }
            c.global = migrate(c.global)
            return c
        }
        return PuttReachRebase.refollow(moved, ids: following, preset: preset, model: .v2(.default))
    }

    /// Rule 1 on a putt profile. With rule 2 it is also exactly the firmware's own version 2 migration,
    /// which is what a stick that has not run it yet will do to its saved putt at its next reflash.
    static func migratePutt(_ p: Profile) -> Profile {
        guard p.backswingMs == oldDefaultTempo.backswingMs, p.downswingMs == oldDefaultTempo.downswingMs,
              p.release == 0 else { return p }
        var p = p
        p.backswingMs = Profile.puttDefault.backswingMs
        p.downswingMs = Profile.puttDefault.downswingMs
        return p
    }

    /// Rule 2 on the global settings: the pendulum through-swing takes the tour finish.
    static func migrate(_ g: GlobalSettings) -> GlobalSettings {
        guard g.throughMode == StrokeKinematics.throughPendulum else { return g }
        var g = g
        g.throughMode = StrokeKinematics.throughTour
        return g
    }
}
