//
//  ThrowawayDefaults.swift
//  OSSTempoTests
//
//  One test's UserDefaults: a new, empty, uniquely named suite whose persistent domain is removed
//  when the test ends, so a run leaves no preferences file behind and no test needs a `defer`.
//  A suite that makes them carries the `.throwawayDefaults` trait, which removes every domain its
//  tests made as each test ends; that holds even when a controller outlives its test (a timer task
//  still suspended on the ManualScheduler keeps it, and with it the defaults, alive). Made outside
//  such a suite, the test records an issue.
//

import Foundation
import Testing

nonisolated enum ThrowawayDefaults {
    /// A fresh suite for the current test, removed from disk when the test ends.
    static func make(sourceLocation: SourceLocation = #_sourceLocation) -> UserDefaults {
        let name = "test-\(UUID().uuidString)"
        if let made { made.add(name) } else {
            Issue.record("ThrowawayDefaults needs the suite's .throwawayDefaults trait", sourceLocation: sourceLocation)
        }
        return UserDefaults(suiteName: name)!
    }

    /// The names made inside the current test, when its suite has the trait.
    @TaskLocal fileprivate static var made: Made?

    fileprivate final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
        func removeAll() { for name in all { UserDefaults.standard.removePersistentDomain(forName: name) } }
    }
}

/// Removes every `ThrowawayDefaults` domain a test made, when the test ends.
nonisolated struct ThrowawayDefaultsTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @concurrent @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await function(); return }    // the suite itself: its tests scope
        let made = ThrowawayDefaults.Made()
        defer { made.removeAll() }
        try await ThrowawayDefaults.$made.withValue(made) { try await function() }
    }
}

nonisolated extension Trait where Self == ThrowawayDefaultsTrait {
    /// Each test's `ThrowawayDefaults` domains are removed when it ends.
    static var throwawayDefaults: Self { Self() }
}

@Suite struct ThrowawayDefaultsTests {

    private final class Box: @unchecked Sendable { var kept: (UserDefaults, String)? }

    /// What a suite holds on disk (a removed domain reads back empty, not nil).
    private static func stored(_ name: String) -> [String: Any] { UserDefaults.standard.persistentDomain(forName: name) ?? [:] }

    /// The trait's scope removes what a test made when it ends, though the defaults live on (as a
    /// controller kept by a suspended timer task keeps them).
    @Test func aTestsDomainsGoWhenItEndsThoughTheDefaultsLiveOn() async throws {
        let box = Box()
        try await ThrowawayDefaultsTrait().provideScope(for: try #require(Test.current), testCase: Test.Case.current) {
            let d = ThrowawayDefaults.make()
            d.set(true, forKey: "x")
            let name = try #require(ThrowawayDefaults.made?.all.last)
            #expect(!Self.stored(name).isEmpty)
            box.kept = (d, name)
        }
        let (d, name) = try #require(box.kept)
        #expect(Self.stored(name).isEmpty)
        #expect(d.object(forKey: "x") == nil)
    }
}
