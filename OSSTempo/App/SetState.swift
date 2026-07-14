//
//  SetState.swift
//  OSSTempo
//
//  The multi-stick "sync" axis — a parallel state dimension layered alongside the
//  existing single-peripheral ConnectionState, NOT new ConnectionState cases (see
//  SYNC_IMPLEMENTATION_PLAN.md). The app observes set health through exactly one
//  channel: the leader's follower-status characteristic (…0012), read over the live
//  BLE link. When that link is down the app is BLIND and asserts nothing about the
//  set — the whole trust model (TEMPO_SYNC_UX.md §7) lives in `SetDisplay` below.
//
//  Vocabulary note: the wire value is the leader's FOLLOWER-COUNT `F`; the displayed
//  set size is `N = F + 1` (the connected clock stick + F followers).
//

import Foundation

/// A follower's health, as REPORTED by the leader (never inferred from a client timer).
/// `.reLinking` == the leader's last-heard-age for this follower is stale (UX §7 / §13-ask-1).
nonisolated enum MemberHealth: Sendable, Equatable { case synced, reLinking }

/// One follower as the leader surfaces it on …0012. `settled` == the clock-locked flag (§13-ask-5).
nonisolated struct SetMember: Sendable, Equatable, Identifiable {
    let id: PeripheralID
    var health: MemberHealth
    var settled: Bool
}

/// The set lifecycle. Ephemeral (RAM), default `.solo` — a one-stick user never leaves it.
nonisolated enum SetPhase: Sendable, Equatable {
    case solo                                       // no set — the one-stick app, unchanged
    case scanForAdd                                 // add flow: scanning for a candidate
    case forming(candidate: PeripheralID)           // joinSession sent; awaiting F increment
    case synced                                     // F >= 1 (a set exists)
    case failed                                     // join deadline elapsed with no F increment
    case disbanding                                 // disband sent; awaiting F -> 0
}

nonisolated struct SetState: Sendable, Equatable {
    var phase: SetPhase = .solo
    var followerCount: Int = 0                      // F — the authoritative wire value (…0012)
    var members: [SetMember] = []                   // per-follower detail; empty => binary/fallback mode
    var candidateScan: [DiscoveredDevice] = []      // candidates found while adding
    var pendingKey: SessionKey?                     // session key held while forming (joinSession after candidateConnected)
    var disbandRetried = false                      // one disband re-send before reconciling to "still linked" (UX §5.5)

    static let initial = SetState()

    /// Followers the leader reports as stale (re-linking). Empty in fallback (count-only) mode.
    var reLinkingCount: Int { members.lazy.filter { $0.health == .reLinking }.count }

    var hasSet: Bool { if case .solo = phase { return false }; return true }
}

/// The single glanceable status the chip/roster render — and the one place the honesty
/// invariants (UX §7: no false green, no crying wolf, no claim while blind) are decided.
/// Derived purely from (connection, set) so it is exhaustively unit-testable.
nonisolated enum SetDisplay: Sendable, Equatable {
    case none                                       // solo — no set UI at all
    case scanningForAdd
    case forming
    case failed
    case disbanding
    case synced(n: Int)                             // all followers healthy — chip "N synced" green
    case syncedRosterAmber(n: Int)                  // N==2, the one follower re-linking: chip stays GREEN, roster amber
    case reLinking(healthy: Int, total: Int)        // N>=3, some re-linking: chip "k of N" amber
    case reconnectingControls                       // app↔leader BLE down — BLIND; assert NO set-health
}
