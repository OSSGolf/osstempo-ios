//
//  WriteScheduler.swift
//  OSSTempo
//
//  Per-Param trailing-edge, latest-wins throttle (~30 Hz) that bounds the UI write
//  rate during a slider/reach drag. The transport's 1-deep slot is the single owner
//  of BLE in-flight gating; this only bounds how often the controller emits writes.
//
//  The WriteToken is minted by the intent (controller) on the MainActor and carried
//  through unchanged, so the token that set `pending[param]` is exactly the one sent.
//

import Foundation

@MainActor
final class WriteScheduler {

    private let interval: Double
    private let scheduler: Scheduler
    private let flush: (Param, Int, WriteToken) -> Void
    private var tasks: [Param: Task<Void, Never>] = [:]

    init(scheduler: Scheduler, interval: Double = 0.033, flush: @escaping (Param, Int, WriteToken) -> Void) {
        self.scheduler = scheduler
        self.interval = interval
        self.flush = flush
    }

    /// Immediate, latest-wins: cancels any pending throttle and flushes now.
    func commit(_ param: Param, _ value: Int, _ token: WriteToken) {
        tasks[param]?.cancel()
        tasks[param] = nil
        flush(param, value, token)
    }

    /// Trailing-edge: each new value cancels and reschedules; the last one fires once.
    func throttle(_ param: Param, _ value: Int, _ token: WriteToken) {
        tasks[param]?.cancel()
        tasks[param] = Task { [weak self] in
            guard let self else { return }
            try? await self.scheduler.sleep(self.interval, as: .writeThrottle)
            if Task.isCancelled { return }
            self.tasks[param] = nil
            self.flush(param, value, token)
        }
    }

    /// Cancel any pending trailing-edge flush for a param without sending.
    func cancelPending(_ param: Param) {
        tasks[param]?.cancel()
        tasks[param] = nil
    }
}
