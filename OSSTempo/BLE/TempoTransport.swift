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

/// Minted on the MainActor at intent time and carried unchanged through the write
/// pipeline so the ack/fail reconciles exactly the value that was sent.
nonisolated struct WriteToken: Hashable, Sendable {
    let raw: UInt64
}

nonisolated enum BLECommand: Sendable, Equatable {
    case ensureCentral                                  // build the lazy CBCentralManager if absent (no scan)
    case startScan, stopScan
    case connect(PeripheralID), reconnect(PeripheralID), disconnect
    case write(Param, value: Int, token: WriteToken)
    case readActiveState                                // globals + control + mode + ACTIVE per-mode
    case readPerModeChars
    case subscribeControl
}

nonisolated enum BLEEvent: Sendable, Equatable {
    case central(BTState)
    case discovered(DiscoveredDevice)
    case connecting(PeripheralID), connectFailed(PeripheralID)
    case servicesReady, servicesUnsupported, syncComplete
    case value(Param, Int)
    case writeAck(WriteToken), writeFailed(Param, token: WriteToken)
    case disconnected(reason: String?)
}

nonisolated protocol TempoTransport: Sendable {
    /// Single-consumer, unbounded, FIFO. Created once at transport init.
    nonisolated var events: AsyncStream<BLEEvent> { get }
    /// Synchronous enqueue onto the transport's serial queue (FIFO ordering preserved).
    nonisolated func send(_ command: BLECommand)
}
