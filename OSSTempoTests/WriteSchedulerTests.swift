//
//  WriteSchedulerTests.swift
//  OSSTempoTests
//

import Testing
@testable import OSSTempo

@MainActor
@Suite(.timeLimit(.minutes(1))) struct WriteSchedulerTests {

    @Test func trailingEdgeFlushesOnceWithLatestValueAndToken() async {
        let scheduler = ManualScheduler()
        final class Rec { var flushes: [(Param, Int, WriteToken)] = [] }
        let rec = Rec()
        let ws = WriteScheduler(scheduler: scheduler, interval: 0.033) { p, v, t in rec.flushes.append((p, v, t)) }

        ws.throttle(.reachLeds, 10, WriteToken(raw: 1))
        ws.throttle(.reachLeds, 11, WriteToken(raw: 2))
        ws.throttle(.reachLeds, 12, WriteToken(raw: 3))
        #expect(rec.flushes.isEmpty)               // nothing until the window elapses

        await TestSync.fire(scheduler, .writeThrottle)
        await TestSync.until("the trailing-edge flush") { !rec.flushes.isEmpty }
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
        await TestSync.quiesce()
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
        await TestSync.quiesce()
        #expect(rec.flushes.isEmpty)
    }
}
