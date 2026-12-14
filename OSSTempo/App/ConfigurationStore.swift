//
//  ConfigurationStore.swift
//  OSSTempo
//
//  Persistence seam for the saved-configuration library, injected like the other
//  seams (TempoTransport / Scheduler / UserDefaults) so the controller's CRUD is
//  fully unit-testable against an in-memory fake. The production store is a plain
//  Codable-to-JSON file in Application Support.
//

import Foundation

nonisolated protocol ConfigurationStore: Sendable {
    func load() -> [Configuration]
    func save(_ configurations: [Configuration])
}

/// Versioned on-disk envelope, so the array is never decoded bare.
nonisolated struct StoredLibrary: Codable {
    var version: Int
    var configs: [Configuration]
    /// Written for the record only: `load()` ignores it, and every field decodes leniently instead.
    /// 2 = putt model 2. The migration to it is gated by UserDefaults `puttModelVersion`
    /// (`PuttModelMigration`), not by this number.
    static let currentVersion = 2
}

/// Codable-to-JSON file store (Application Support/OSSTempo/configurations.json).
nonisolated final class JSONConfigurationStore: ConfigurationStore {
    private let url: URL

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let dir = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("OSSTempo", isDirectory: true)
            self.url = dir.appendingPathComponent("configurations.json")
        }
    }

    func load() -> [Configuration] {
        // Absent file is a clean first run. A present-but-undecodable file is NOT: never
        // silently drop it (that would let a reseed overwrite real data). Preserve it as
        // `.corrupt` and start empty so the loss is recoverable.
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return [] }
        if let lib = try? JSONDecoder().decode(StoredLibrary.self, from: data) {
            return lib.configs.sorted { $0.sortIndex < $1.sortIndex }
        }
        // Preserve without clobbering an earlier backup: find the first free `.corrupt` name.
        var backup = url.appendingPathExtension("corrupt")
        var n = 1
        while FileManager.default.fileExists(atPath: backup.path) {
            n += 1
            backup = url.appendingPathExtension("corrupt-\(n)")
        }
        try? FileManager.default.moveItem(at: url, to: backup)
        return []
    }

    func save(_ configurations: [Configuration]) {
        let lib = StoredLibrary(version: StoredLibrary.currentVersion, configs: configurations)
        guard let data = try? JSONEncoder().encode(lib) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
