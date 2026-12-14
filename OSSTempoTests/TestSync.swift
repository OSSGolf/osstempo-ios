//
//  TestSync.swift
//  OSSTempoTests
//
//  The one place async tests synchronise with the code under test. Every wait is on a CONDITION and
//  records a failure, at the caller's line, when the condition never comes, so a broken expectation
//  fails right where it was stated instead of falling through to a confusing later assertion or
//  hanging. Nothing here reads the real clock. See TESTING.md, "Determinism rules".
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
enum TestSync {

    /// How many scheduler hops a wait may take before it gives up. Waits end the moment their
    /// condition holds, so the bound costs nothing on a pass; it only stops a failure from spinning.
    static let hopBudget = 10_000

    /// Let other tasks run until `condition` holds.
    static func until(_ what: Comment = "the condition",
                      sourceLocation: SourceLocation = #_sourceLocation,
                      _ condition: () -> Bool) async {
        var hops = 0
        while !condition() {
            guard hops < hopBudget else {
                Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
                return
            }
            await Task.yield()
            hops += 1
        }
    }

    /// Process the controller's events one at a time until `condition` holds.
    static func drain(_ c: TempoController, max: Int = 400,
                      sourceLocation: SourceLocation = #_sourceLocation,
                      until condition: () -> Bool) async {
        var events = 0
        while !condition() {
            guard events < max else {
                Issue.record("condition not reached after \(max) events", sourceLocation: sourceLocation)
                return
            }
            await c.processNextEvent()
            events += 1
        }
    }

    /// Process events until a read-back issued by `activate` / `resetToDefaults` has fully landed:
    /// both clear `lastConfirmed` first, and the read-back's last value is the final per-mode param.
    static func drainReadBack(_ c: TempoController, sourceLocation: SourceLocation = #_sourceLocation) async {
        await drain(c, max: 400, sourceLocation: sourceLocation) {
            c.state.lastConfirmed[Param.perModeParams.last!] != nil
        }
    }

    /// Fire a named timer: wait until it is on the clock, then advance virtual time exactly to its
    /// deadline. Naming the timer is what makes this definite: the advance can neither land before
    /// the sleep registers nor be satisfied by some other timer due in the same window. With several
    /// names, the earliest of them that is waiting fires (e.g. a drill's wait or its stroke clock).
    /// Returns how far time moved.
    @discardableResult
    static func fire(_ scheduler: ManualScheduler, _ timers: TimerID...,
                     sourceLocation: SourceLocation = #_sourceLocation) async -> Double {
        let names = timers.map(\.rawValue).joined(separator: " or ")
        await until("the \(names) timer to be armed", sourceLocation: sourceLocation) {
            scheduler.remaining(timers) != nil
        }
        let step = max(0, scheduler.remaining(timers) ?? 0)
        scheduler.advance(by: step)
        await Task.yield()
        return step
    }

    /// Give every ready task a turn, for asserting that something does NOT happen. It cannot cause a
    /// false failure, only (at worst) a false pass, so it is the one place a fixed count is fine.
    /// Never use it to wait for something to happen: use `until`, `drain` or `fire`.
    static func quiesce() async {
        for _ in 0..<50 { await Task.yield() }
    }
}
