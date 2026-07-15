//
//  ConnectionChip.swift
//  OSSTempo
//
//  The always-visible, tappable status in the ConfigurationsView nav bar. With no
//  set it reports the BLE link exactly as before (Connect / Connecting / Connected).
//  With a set it reports SET health from the honest, observable-only `SetDisplay`
//  (TEMPO_SYNC_UX.md §7): "N synced" green, "k of N" amber for a re-link at N>=3, and
//  — the blind state — a distinct slashed-antenna GLYPH so it differs from "synced"
//  by SHAPE, not colour alone (criterion #5). Color is always paired with text/shape.
//

import SwiftUI

struct ConnectionChip: View {
    let connection: ConnectionState
    let setDisplay: SetDisplay
    let onTap: () -> Void

    @State private var pulse = false

    private var label: String {
        switch setDisplay {
        case .synced(let n), .syncedRosterAmber(let n): return "\(n) synced"
        case .reLinking(let healthy, let total):        return "\(healthy) of \(total)"
        case .forming:                                  return "Linking"
        case .disbanding:                               return "Ending sync…"   // NOT green "Connected" while F>0
        case .reconnectingControls:                     return "Reconnecting"
        case .none, .scanningForAdd, .failed:
            switch connection {
            case .connected: return "Connected"
            case .syncing, .connecting: return "Connecting"
            case .reconnecting: return "Reconnecting"
            case .scanning: return "Scanning"
            default: return "Connect"
            }
        }
    }

    private var color: Color {
        switch setDisplay {
        case .synced, .syncedRosterAmber: return Theme.green   // N==2 re-link deliberately stays GREEN
        case .reLinking, .forming, .disbanding, .reconnectingControls: return Theme.amber
        case .none, .scanningForAdd, .failed:
            switch connection {
            case .connected: return Theme.green
            case .syncing, .connecting, .reconnecting, .scanning: return Theme.amber
            default: return Theme.textSecondary
            }
        }
    }

    /// Transient states breathe; steady states hold still.
    private var isActive: Bool {
        switch setDisplay {
        case .forming, .reLinking, .disbanding, .reconnectingControls: return true
        case .synced, .syncedRosterAmber: return false
        case .none, .scanningForAdd, .failed:
            switch connection {
            case .syncing, .connecting, .reconnecting, .scanning: return true
            default: return false
            }
        }
    }

    /// The blind state carries a distinct SHAPE (not just amber) so it is separable from
    /// "synced" with zero colour perception (UX §11 / criterion #5).
    private var isBlind: Bool { if case .reconnectingControls = setDisplay { return true }; return false }

    private var isSetGreen: Bool {
        switch setDisplay { case .synced, .syncedRosterAmber: return true; default: return connection == .connected }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if isBlind {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(color)
                        .opacity(pulse ? 0.4 : 1)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                        .opacity(isActive && pulse ? 0.3 : 1)
                }
                Text(label)
                    .font(Fonts.label(.caption, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .fixedSize()            // toolbar items compress custom views; keep the label intact
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .fixedSize()
            .background(Theme.card, in: .capsule)
            .overlay(Capsule().stroke(isSetGreen ? Theme.green.opacity(0.5) : Theme.hairline, lineWidth: 1))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(A11yID.connectChip)
        .accessibilityLabel(voiceLabel)
        .accessibilityHint("Opens set and connection")
        .onChange(of: isActive) { _, active in
            pulse = false
            if active { withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true } }
        }
        .onAppear {
            if isActive { withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true } }
        }
    }

    /// Spoken truth — never asserts more than the app observes.
    private var voiceLabel: String {
        switch setDisplay {
        case .synced(let n), .syncedRosterAmber(let n): return "Set: \(n) sticks synced"
        case .reLinking(let healthy, let total):        return "Set: \(healthy) of \(total) sticks, one re-linking"
        case .forming:                                  return "Linking your sticks"
        case .disbanding:                               return "Ending your set"
        case .reconnectingControls:                     return "Reconnecting to your trainer"
        case .none, .scanningForAdd, .failed:           return "Trainer: \(label)"
        }
    }
}
