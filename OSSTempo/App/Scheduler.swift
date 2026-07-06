//
//  Scheduler.swift
//  OSSTempo
//
//  Injected time source so connect-timeout and reconnect-backoff are deterministic
//  in tests. Production uses ContinuousScheduler (real Task.sleep); tests use
//  ManualScheduler and call `advance(by:)` to fire suspended sleeps synchronously.
//

import Foundation

nonisolated protocol Scheduler: Sendable {
    /// Suspend for `seconds`. Throws `CancellationError` if the task is cancelled.
    func sleep(_ seconds: Double) async throws
}

nonisolated struct ContinuousScheduler: Scheduler {
    func sleep(_ seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}

/// A virtual clock. `sleep` suspends until `advance(by:)` moves time past its deadline.
nonisolated final class ManualScheduler: Scheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Double = 0
    private struct Waiter { let id: UUID; let deadline: Double; let cont: CheckedContinuation<Void, Error> }
    private var waiters: [Waiter] = []
    private var cancelled: Set<UUID> = []

    func sleep(_ seconds: Double) async throws {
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
                waiters.append(Waiter(id: id, deadline: now + seconds, cont: cont))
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
