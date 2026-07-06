//
//  StatusPill.swift
//  OSSTempo
//
//  Connection state + device name (no live RSSI). Color carries meaning but is
//  always paired with text (no color-only state).
//

import SwiftUI

struct StatusPill: View {
    let connection: ConnectionState

    private var label: String {
        switch connection {
        case .connected: return "Connected"
        case .syncing: return "Syncing…"
        case .connecting: return "Connecting…"
        case .reconnecting(let n): return "Reconnecting \(n)/3…"
        case .scanning: return "Scanning…"
        case .idle: return "Disconnected"
        case .needsPriming: return "Ready"
        case .bluetoothUnavailable: return "Bluetooth off"
        }
    }

    private var color: Color {
        switch connection {
        case .connected: return Theme.green
        case .syncing, .connecting, .reconnecting, .scanning: return Theme.amber
        default: return Theme.textSecondary
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(Fonts.label(.caption, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Theme.card, in: .capsule)
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
        .accessibilityIdentifier(A11yID.statusPill)
        .accessibilityLabel("Status: \(label)")
    }
}
