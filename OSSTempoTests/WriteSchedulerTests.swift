//
//  WriteSchedulerTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@MainActor
@Suite struct WriteSchedulerTests {

    private func settle(_ n: Int = 12) async { for _ in 0..<n { await Task.yield() } }

    @Test func trailingEdgeFlushesOnceWithLatestValueAndToken() async {
        let scheduler = ManualScheduler()
        final class Rec { var flushes: [(Param, Int, WriteToken)] = [] }
        let rec = Rec()
        let ws = WriteScheduler(scheduler: scheduler, interval: 0.033) { p, v, t in rec.flushes.append((p, v, t)) }

        ws.throttle(.reachLeds, 10, WriteToken(raw: 1))
        ws.throttle(.reachLeds, 11, WriteToken(raw: 2))
        ws.throttle(.reachLeds, 12, WriteToken(raw: 3))
        #expect(rec.flushes.isEmpty)               // nothing until the window elapses

        await settle()                             // let the throttle task register its sleep
        scheduler.advance(by: 0.033)
        await settle()
        #expect(rec.flushes.count == 1)
        #expect(rec.flushes.first?.1 == 12)
        #expect(rec.flushes.first?.2 == WriteToken(raw: 3))   // latest token carried unchanged
    }

    @Test func commitFlushesImmediatelyAndCancelsThrottle() async {
        let scheduler = ManualScheduler()
        final class Rec { var flushes: [(Param, Int, WriteToken)] = [] }
        let rec = Rec()
        let ws = WriteScheduler(scheduler: scheduler, interval: 0.033) { p, v, t in rec.flushes.append((p, v, t)) }

        ws.throttle(.reachLeds, 10, WriteToken(raw: 1))
        ws.commit(.reachLeds, 20, WriteToken(raw: 2))     // immediate; cancels pending throttle
        #expect(rec.flushes.count == 1)
        #expect(rec.flushes.first?.1 == 20)

        scheduler.advance(by: 0.033)
        await settle()
        #expect(rec.flushes.count == 1)                   // throttle did not also fire
    }

    @Test func cancelPendingSuppressesFlush() async {
        let scheduler = ManualScheduler()
        final class Rec { var flushes: [(Param, Int, WriteToken)] = [] }
        let rec = Rec()
        let ws = WriteScheduler(scheduler: scheduler, interval: 0.033) { p, v, t in rec.flushes.append((p, v, t)) }

        ws.throttle(.reachLeds, 10, WriteToken(raw: 1))
        ws.cancelPending(.reachLeds)
        scheduler.advance(by: 0.033)
        await settle()
        #expect(rec.flushes.isEmpty)
    }
}
