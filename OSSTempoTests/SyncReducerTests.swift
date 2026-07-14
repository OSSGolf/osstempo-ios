//
//  SyncReducerTests.swift
//  OSSTempoTests
//
//  The multi-stick "sync" axis — pure reducer + the honesty invariants of
//  TEMPO_SYNC_UX.md §7. Each test pins one guarantee: the UI can never show a
//  false green (synced over a stick the app can't see), a false "ended" (F>0),
//  or any set-health claim while the app↔leader link is down (blind). No tasks,
//  clocks, or I/O — AppReducer.reduce + AppState.setDisplay directly.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct SyncReducerTests {

    private let leader = PeripheralID(raw: UUID())
    private let candidate = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-0000000000C1")!)
    private let followerA = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-0000000000A1")!)
    private let followerB = PeripheralID(raw: UUID(uuidString: "F1DE0000-0000-4000-8000-0000000000B1")!)

    /// A connected app with a synced set of the given follower reports.
    private func synced(_ connection: ConnectionState = .connected, followers: [FollowerReport]) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = connection
        s.lastConnectedID = leader
        s.set.phase = .synced
        s.set.followerCount = followers.count
        s.set.members = followers.map { SetMember(id: $0.id, health: $0.reLinking ? .reLinking : .synced, settled: $0.settled) }
        return s
    }

    private func report(_ id: PeripheralID, reLinking: Bool = false, settled: Bool = true) -> FollowerReport {
        FollowerReport(id: id, reLinking: reLinking, settled: settled)
    }

    // MARK: Invariant 1 — no false green; blind guard (UX §7 Rule B)

    @Test func syncedHealthyShowsSyncedN() {
        let s = synced(followers: [report(followerA)])
        #expect(s.setDisplay == .synced(n: 2))     // N = F+1
    }

    @Test func blindWhileReconnectingNeverAssertsSetHealth() {
        // Same set, but the app↔leader BLE link is down → the app cannot read …0012.
        let s = synced(.reconnecting(attempt: 1), followers: [report(followerA)])
        #expect(s.setDisplay == .reconnectingControls)   // NOT .synced — the v1 blocker
    }

    @Test func blindWhileConnectingOrSyncingNeverAssertsSetHealth() {
        #expect(synced(.connecting(leader), followers: [report(followerA)]).setDisplay == .reconnectingControls)
        #expect(synced(.syncing, followers: [report(followerA)]).setDisplay == .reconnectingControls)
    }

    @Test func soloShowsNoSetUI() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        #expect(s.setDisplay == .none)
    }

    // MARK: Invariant 3 — join confirmed by follower-count, not the BLE drop (UX §5.2)

    @Test func formingBecomesSyncedOnFollowerCountRise() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.phase = .forming(candidate: candidate)
        let (out, effects) = AppReducer.reduce(s, .ble(.followerStatus(count: 1, members: [report(candidate)])))
        #expect(out.set.phase == .synced)
        #expect(effects.contains(.cancelJoinDeadline))
        #expect(effects.contains(.haptic(.success)))
    }

    @Test func formingIgnoresCandidateBLEDrop() {
        // The candidate drops BLE identically on success AND failure — it must NOT complete the join.
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.phase = .forming(candidate: candidate)
        let (out, _) = AppReducer.reduce(s, .ble(.disconnected(reason: "candidate dropped")))
        #expect(out.set.phase == .forming(candidate: candidate))   // still forming — no false "synced"
    }

    @Test func joinDeadlineFailsWhenCountNeverRose() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.phase = .forming(candidate: candidate)
        let (out, _) = AppReducer.reduce(s, .timer(.joinDeadline(candidate: candidate)))
        #expect(out.set.phase == .failed)
    }

    @Test func staleJoinDeadlineForOtherCandidateIsIgnored() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.phase = .forming(candidate: candidate)
        let (out, _) = AppReducer.reduce(s, .timer(.joinDeadline(candidate: followerA)))
        #expect(out.set.phase == .forming(candidate: candidate))   // guard: not our candidate
    }

    // MARK: Invariant — dissolve only on observed F -> 0 (UX §8)

    @Test func syncedDissolvesOnFollowerCountZero() {
        let s = synced(followers: [report(followerA)])
        let (out, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 0, members: [])))
        #expect(out.set.phase == .solo)
        #expect(out.setDisplay == .none)
    }

    @Test func syncedThreeStickShrinksToTwoNotEnded() {
        // N=3, one follower orphans → still a healthy 2-stick set, NOT "ended". (UX §8 shrink)
        let s = synced(followers: [report(followerA), report(followerB)])
        let (out, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 1, members: [report(followerA)])))
        #expect(out.set.phase == .synced)
        #expect(out.setDisplay == .synced(n: 2))
    }

    // MARK: Invariant 4 — disband: "ended" only on observed F -> 0, never at F>0 (UX §5.5)

    @Test func disbandingCompletesOnlyOnFollowerCountZero() {
        var s = synced(followers: [report(followerA)]); s.set.phase = .disbanding
        let (out, effects) = AppReducer.reduce(s, .ble(.followerStatus(count: 0, members: [])))
        #expect(out.set.phase == .solo)
        #expect(effects.contains(.cancelDisbandTimeout))
    }

    @Test func disbandingWithFollowersRemainingDoesNotFalseEnd() {
        var s = synced(followers: [report(followerA)]); s.set.phase = .disbanding
        let (out, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 1, members: [report(followerA)])))
        #expect(out.set.phase == .disbanding)   // leader hasn't torn down → NOT "ended"
    }

    // MARK: Invariant 5 & 6 — re-linking only from reported age; N=2 stays chip-green (UX §7)

    @Test func nEquals2ReLinkKeepsChipGreenRosterAmber() {
        let s = synced(followers: [report(followerA, reLinking: true)])
        #expect(s.setDisplay == .syncedRosterAmber(n: 2))   // chip GREEN; roster carries the amber
    }

    @Test func nEquals3ReLinkShowsKofN() {
        let s = synced(followers: [report(followerA, reLinking: true), report(followerB)])
        #expect(s.setDisplay == .reLinking(healthy: 2, total: 3))   // one stale → "2 of 3"
    }

    @Test func reLinkingIsDrivenOnlyByReportedAge() {
        // Health flips purely from the leader's report, never a client timer.
        let healthy = synced(followers: [report(followerA, reLinking: false)])
        #expect(healthy.setDisplay == .synced(n: 2))
        let (stale, _) = AppReducer.reduce(healthy, .ble(.followerStatus(count: 1, members: [report(followerA, reLinking: true)])))
        #expect(stale.setDisplay == .syncedRosterAmber(n: 2))
    }

    // MARK: Invariant 2 — reconnect reconcile (UX §9) — set truth learned only by re-reading …0012

    @Test func relaunchRediscoversLiveSetFromStatus() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected                       // reconnected, set.phase still .solo
        let (out, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 1, members: [report(followerA)])))
        #expect(out.set.phase == .synced)
        #expect(out.setDisplay == .synced(n: 2))
    }

    @Test func reconnectWithZeroFollowersReconcilesToSolo() {
        // Came back after a leader reboot: …0012 reports 0 → the set had dissolved.
        var s = synced(.reconnecting(attempt: 1), followers: [report(followerA)])
        #expect(s.setDisplay == .reconnectingControls)   // blind first
        s.connection = .connected                        // link restored
        let (out, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 0, members: [])))
        #expect(out.set.phase == .solo)
        #expect(out.setDisplay == .none)
    }
}
