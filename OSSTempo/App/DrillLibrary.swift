//
//  DrillLibrary.swift
//  OSSTempo
//
//  The golfer's drills: the one being edited, the ones saved by name, and whether distances are
//  called out aloud. App-side only, persisted as JSON in UserDefaults like the putt presets. Every
//  drill that comes in is cleaned, so a hand-edited or older store can never hand the runner a
//  drill it cannot play.
//

import Foundation

nonisolated struct DrillLibrary: Codable, Equatable, Sendable {
    /// The drill on the Training screen: picked from the list, then perhaps edited.
    var current: Drill
    /// Drills saved under the golfer's own names. Built-in drills are never stored here.
    var saved: [Drill]
    /// Say each new distance aloud, so the golfer need not look at the phone.
    var speak: Bool

    static let `default` = DrillLibrary(current: Drill.builtIn[0], saved: [], speak: true)

    func cleaned() -> DrillLibrary {
        var seen = Set<String>()
        let saved = saved.map { $0.cleaned() }.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
        return DrillLibrary(current: current.cleaned(), saved: saved, speak: speak)
    }

    /// Where the current drill stands: a saved or built-in drill it matches exactly, else edited.
    enum Pick: Equatable { case builtIn(Int), saved(Int), edited }
    var pick: Pick {
        if let i = saved.firstIndex(where: { $0.matches(current) }) { return .saved(i) }
        if let i = Drill.builtIn.firstIndex(where: { $0.matches(current) }) { return .builtIn(i) }
        return .edited
    }

    enum SaveError: Error, Equatable { case emptyName, builtInName }

    /// Save the current drill under `name`, replacing a saved drill of that name.
    mutating func saveCurrent(as name: String) throws(SaveError) {
        var d = current
        d.name = name
        d = d.cleaned()
        guard !d.name.isEmpty else { throw .emptyName }
        guard !Drill.builtIn.contains(where: { $0.name == d.name }) else { throw .builtInName }
        current = d
        if let i = saved.firstIndex(where: { $0.name == d.name }) { saved[i] = d } else { saved.append(d) }
    }

    /// Delete the saved drill the current one is named after. The drill stays on screen, so saving
    /// again puts it straight back. Returns whether anything was deleted.
    @discardableResult
    mutating func deleteCurrent() -> Bool {
        guard let i = saved.firstIndex(where: { $0.name == current.name }) else { return false }
        saved.remove(at: i)
        return true
    }

    var canDeleteCurrent: Bool { saved.contains { $0.name == current.name } }

    // MARK: Persistence

    static let defaultsKey = "drillLibrary"

    static func load(_ defaults: UserDefaults) -> DrillLibrary {
        guard let data = defaults.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode(DrillLibrary.self, from: data) else { return .default }
        return stored.cleaned()
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
