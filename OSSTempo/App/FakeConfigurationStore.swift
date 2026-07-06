//
//  FakeConfigurationStore.swift
//  OSSTempo
//
//  In-memory ConfigurationStore. Lives in the app target (like FakeTransport) so the
//  composition root can hand it to UI-test launches for a clean, volatile library, and
//  the unit tests can drive it via @testable.
//

import Foundation

nonisolated final class FakeConfigurationStore: ConfigurationStore, @unchecked Sendable {
    private(set) var saved: [Configuration]
    private(set) var saveCount = 0

    init(_ initial: [Configuration] = []) { self.saved = initial }

    func load() -> [Configuration] { saved }
    func save(_ configurations: [Configuration]) { saved = configurations; saveCount += 1 }
}
