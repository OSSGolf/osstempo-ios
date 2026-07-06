//
//  Log.swift
//  OSSTempo
//
//  Per-layer os.Logger subsystems. The subsystem is the bundle id; categories
//  separate the BLE transport, the app/reducer, and the UI so Console.app and
//  `log stream` can filter cleanly during a hardware session.
//

import Foundation
import os

nonisolated enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.ossgolf.OSSTempo"

    /// CoreBluetooth transport: scan / connect / sync / write lifecycle.
    static let ble = Logger(subsystem: subsystem, category: "ble")
    /// App layer: reducer transitions, effects, reconnect ladder.
    static let app = Logger(subsystem: subsystem, category: "app")
    /// UI layer: view-level events worth tracing (rare).
    static let ui = Logger(subsystem: subsystem, category: "ui")
}
