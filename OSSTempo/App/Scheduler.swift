//
//  Scheduler.swift
//  OSSTempo
//
//  Injected time source so connect-timeout and reconnect-backoff are deterministic
//  in tests. Production uses ContinuousScheduler (real Task.sleep); tests use
//  ManualScheduler and call `advance(by:)` to fire suspended sleeps synchronously.
//

import Foundation

/// Every timer the app arms. Production ignores the name; tests fire exactly the timer they mean
/// (`TestSync.fire`), so two timers due in the same window can never be mistaken for each other.
nonisolated enum TimerID: String, Sendable, CaseIterable {
    case autoOff, joinDeadline, disbandTimeout, connectTimeout, reconnectBackoff, configSave
    case writeThrottle
    case drillWait, drillStroke
}

nonisolated protocol Scheduler: Sendable {
    /// Suspend for `seconds` as `timer`. Throws `CancellationError` if the task is cancelled.
    func sleep(_ seconds: Double, as timer: TimerID) async throws
}

nonisolated struct ContinuousScheduler: Scheduler {
    func sleep(_ seconds: Double, as timer: TimerID) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}

/// A virtual clock. `sleep` suspends until `advance(by:)` moves time past its deadline.
nonisolated final class ManualScheduler: Scheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Double = 0
    private struct Waiter { let id: UUID; let timer: TimerID; let deadline: Double; let cont: CheckedContinuation<Void, Error> }
    private var waiters: [Waiter] = []
    private var cancelled: Set<UUID> = []

    func sleep(_ seconds: Double, as timer: TimerID) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled.remove(id) != nil {
                    lock.unlock(); cont.resume(throwing: CancellationError()); return
                }
                if seconds <= 0 {
                    lock.unlock(); cont.resume(); return
                }
                waiters.append(Waiter(id: id, timer: timer, deadline: now + seconds, cont: cont))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            if let i = waiters.firstIndex(where: { $0.id == id }) {
                let w = waiters.remove(at: i)
                lock.unlock()
                w.cont.resume(throwing: CancellationError())
            } else {
                cancelled.insert(id)
                lock.unlock()
            }
        }
    }

    /// Virtual wall-clock time, for code that takes an injected `now`: it moves only with `advance`.
    var date: Date {
        lock.lock(); defer { lock.unlock() }
        return Date(timeIntervalSinceReferenceDate: 800_000_000 + now)
    }

    /// Whether some sleep is waiting that `advance(by: seconds)` would fire. Tests wait for this
    /// before advancing, so the timer they mean to fire is already on the clock (TESTING.md).
    func hasSleeper(dueWithin seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return waiters.contains { $0.deadline <= now + seconds }
    }

    /// Time left until the earliest pending sleep of any of `timers` fires, or nil if none is waiting.
    func remaining(_ timers: [TimerID]) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return waiters.filter { timers.contains($0.timer) }.map { $0.deadline - now }.min()
    }

    /// Advance virtual time, resuming every sleep whose deadline has now passed.
    func advance(by seconds: Double) {
        lock.lock()
        now += seconds
        let due = waiters.filter { $0.deadline <= now }
        waiters.removeAll { $0.deadline <= now }
        lock.unlock()
        for w in due { w.cont.resume() }
    }
}
