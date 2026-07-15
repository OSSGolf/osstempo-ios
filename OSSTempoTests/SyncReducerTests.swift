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
        s.set.statusFresh = true       // a synced set implies a …0012 was observed on the current link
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

    // MARK: Reconnect must not flash a STALE green before the fresh …0012 lands (MEDIUM 5)

    @Test func reconnectStaysBlindUntilFreshStatus() {
        let live = synced(followers: [report(followerA)])
        let (dropped, _) = AppReducer.reduce(live, .ble(.disconnected(reason: nil)))
        #expect(dropped.set.statusFresh == false)         // the read is now stale
        var back = dropped
        back.connection = .connected                      // syncComplete lands BEFORE the fresh …0012 read
        #expect(back.setDisplay == .reconnectingControls) // NOT a stale .synced(n: 2)
        let (fresh, _) = AppReducer.reduce(back, .ble(.followerStatus(count: 1, members: [report(followerA)])))
        #expect(fresh.setDisplay == .synced(n: 2))        // once truth re-lands, health may be asserted
    }

    // MARK: Adding to an ALREADY-LIVE set (N>=3) — join by a RISE above base; abandon preserves the set

    @Test func addingThirdStickWaitsForCountAboveBase() {
        var s = synced(followers: [report(followerA)])    // live 2-stick set, F=1
        s.set.formingBase = 1
        s.set.phase = .forming(candidate: candidate)
        let (still, _) = AppReducer.reduce(s, .ble(.followerStatus(count: 1, members: [report(followerA)])))
        #expect(still.set.phase == .forming(candidate: candidate))   // F still 1 == base → NOT a false confirm
        let (done, _) = AppReducer.reduce(still, .ble(.followerStatus(count: 2, members: [report(followerA), report(candidate)])))
        #expect(done.set.phase == .synced)                            // F rose to 2 → confirmed
    }

    @Test func abandonAddToLiveSetPreservesIt() {
        var s = synced(followers: [report(followerA)])
        s.set.formingBase = 1
        s.set.phase = .forming(candidate: candidate)
        let (out, effects) = AppReducer.reduce(s, .timer(.joinDeadline(candidate: candidate)))
        #expect(out.set.phase == .synced)                 // the existing 2-stick set survives the failed add
        #expect(!effects.contains(.send(.disband)))       // must NOT dissolve the live set
    }

    @Test func abandonFirstFollowerAddDisbandsLoneLeader() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.formingBase = 0                             // first follower: A is a lone leader
        s.set.phase = .forming(candidate: candidate)
        let (out, effects) = AppReducer.reduce(s, .timer(.joinDeadline(candidate: candidate)))
        #expect(out.set.phase == .failed)
        #expect(effects.contains(.send(.disband)))        // no zombie leader
    }

    // MARK: A drop mid-add must cancel the join deadline so it can't fire a false .failed while blind (HIGH 4)

    @Test func disconnectMidFormingCancelsJoinDeadline() {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: leader)
        s.connection = .connected
        s.set.phase = .forming(candidate: candidate)
        let (_, effects) = AppReducer.reduce(s, .ble(.disconnected(reason: nil)))
        #expect(effects.contains(.cancelJoinDeadline))
    }

    // MARK: The visualizer's stick count is honesty-gated (same source as the chip) — never over-claims

    @Test func displayedStickCountFollowsHonestyGate() {
        // Observably synced → N stacked strips.
        #expect(synced(followers: [report(followerA)]).displayedStickCount == 2)
        #expect(synced(followers: [report(followerA), report(followerB)]).displayedStickCount == 3)
        // N>=3 with one re-linking → still `total` (all are paired, one is just stale).
        #expect(synced(followers: [report(followerA, reLinking: true), report(followerB)]).displayedStickCount == 3)
        // Blind (link down) → collapses to 1, exactly as the chip goes silent — no stale membership claim.
        #expect(synced(.reconnecting(attempt: 1), followers: [report(followerA)]).displayedStickCount == 1)
        // Reconnected but the fresh …0012 hasn't landed yet → still 1.
        var stale = synced(followers: [report(followerA)]); stale.set.statusFresh = false
        #expect(stale.displayedStickCount == 1)
        // Solo → 1 (the one-stick app).
        var solo = AppState.initial(hasPrimed: true, lastPeripheralID: leader); solo.connection = .connected
        #expect(solo.displayedStickCount == 1)
    }
}
