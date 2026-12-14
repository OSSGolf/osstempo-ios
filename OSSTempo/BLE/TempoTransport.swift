//
//  TempoTransport.swift
//  OSSTempo
//
//  The BLE seam — defined entirely in Sendable domain values, never CoreBluetooth
//  types. The controller talks to the device through `send(_:)` (synchronous, FIFO)
//  and observes `events` (a single-consumer, unbounded, FIFO AsyncStream).
//

import Foundation

/// A peripheral identity that survives across scans/relaunches (CBPeripheral.identifier).
nonisolated struct PeripheralID: Hashable, Sendable {
    let raw: UUID
}

/// Mirrors CBManagerState / CBManagerAuthorization into a Sendable enum.
nonisolated enum BTState: Sendable, Equatable {
    case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn
}

nonisolated struct DiscoveredDevice: Sendable, Identifiable, Equatable {
    let id: PeripheralID
    let name: String?
    let rssi: Int
}

/// One follower as the leader reports it on the follower-status characteristic (…0012).
/// The app's ONLY window onto follower health — it never infers this from a client timer.
nonisolated struct FollowerReport: Sendable, Equatable, Identifiable {
    let id: PeripheralID
    let reLinking: Bool     // leader's last-heard-age for this follower is stale (§13-ask-1)
    let settled: Bool       // this follower's clock has locked (§13-ask-5)
}

/// Minted on the MainActor at intent time and carried unchanged through the write
/// pipeline so the ack/fail reconciles exactly the value that was sent.
nonisolated struct WriteToken: Hashable, Sendable {
    let raw: UInt64
}

/// App-minted, per-session identity handed to the leader + candidate over BLE (…0013). Opaque to
/// the app; the firmware derives the beacon auth key from it (plan §4.2.1). RAM-only, per session.
nonisolated struct SessionKey: Hashable, Sendable {
    let raw: UUID
}

nonisolated enum BLECommand: Sendable, Equatable {
    case ensureCentral                                  // build the lazy CBCentralManager if absent (no scan)
    case startScan, stopScan
    case connect(PeripheralID), reconnect(PeripheralID), disconnect
    case write(Param, value: Int, token: WriteToken)
    case readActiveState                                // globals + control + mode + ACTIVE per-mode
    case readPerModeChars
    case read(Param)                                    // one characteristic, answered as a live `.value`
    case subscribeControl
    // Sync (multi-stick). …0013 = session-command write, …0012 = follower-status.
    case becomeLeader(SessionKey)                       // …0013: this stick starts a session (WiFi up)
    case connectCandidate(PeripheralID)                 // transient 2nd BLE connection for the add flow
    case cancelCandidate                                // abort/tear down the in-flight candidate connection
    case joinSession(PeripheralID, SessionKey)          // …0013 to the candidate → it joins and drops BLE
    case disband                                        // …0013: tear the session down (leader)
    case identify(PeripheralID)                         // Blink-to-find (relayed to a follower — §13-ask-2)
    case reverseFollowers                               // …0013 opcode 5: every follower turns its strip round
                                                        // (relayed by radio: followers are BLE-quiet)
    case readFollowerStatus, subscribeFollowerStatus    // …0012 read / NOTIFY
}

nonisolated enum BLEEvent: Sendable, Equatable {
    case central(BTState)
    case discovered(DiscoveredDevice)
    case connecting(PeripheralID), connectFailed(PeripheralID)
    case servicesReady, servicesUnsupported, syncComplete
    /// Optional characteristics this device does not implement (see `Param.optionalParams`).
    /// Advisory, emitted just before `.servicesReady` and only when non-empty, so older firmware
    /// still connects and the UI can disable exactly the affected controls instead of guessing.
    case paramsUnsupported(Set<Param>)
    /// What the stick says it is running, from the standard Device Information Service (0x180A):
    /// Firmware Revision (0x2A26) and Model Number (0x2A24). Each arrives on its own read, so a nil
    /// field means "not in this event", not "absent". A stick that never sends one predates the
    /// service. Nothing gates on it; the version's `kin<N>` word sets `AppState.kinematics`.
    case firmware(version: String?, model: String?)
    /// The stick has no Firmware Revision to give: no Device Information Service, no 0x2A26 in it,
    /// or a read of it that failed or came back empty. Such firmware predates the `kin<N>` word, so
    /// it plays kinematics 1. Without this event such a stick would read as unknown for good.
    case firmwareUnreported
    case value(Param, Int)
    case writeAck(WriteToken), writeFailed(Param, token: WriteToken)
    case disconnected(reason: String?)
    case followerStatus(count: Int, members: [FollowerReport])   // leader's …0012 read/notify (the set-health channel)
    case candidateConnected(PeripheralID), candidateFailed(PeripheralID)   // transient add-flow 2nd link
}

nonisolated protocol TempoTransport: Sendable {
    /// Single-consumer, unbounded, FIFO. Created once at transport init.
    nonisolated var events: AsyncStream<BLEEvent> { get }
    /// Synchronous enqueue onto the transport's serial queue (FIFO ordering preserved).
    nonisolated func send(_ command: BLECommand)
}
