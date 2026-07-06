//
//  ConnectView.swift
//  OSSTempo
//
//  Scan / connect / reconnect, plus the Bluetooth-unavailable guidance states.
//  On a primed relaunch, onAppear sends ensureCentral so the central is built and
//  the first .central event resolves the bootstrap `.unknown` state.
//

import SwiftUI

struct ConnectView: View {
    let controller: TempoController

    private var state: AppState { controller.state }

    var body: some View {
        VStack(spacing: 20) {
            header
            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)
        }
        .padding(24)
        .onAppear { controller.ensureCentral() }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("OSSTempo").font(Fonts.title(30)).foregroundStyle(Theme.textPrimary)
            StatusPill(connection: state.connection)
        }
        .padding(.top, 12)
    }

    @ViewBuilder private var content: some View {
        switch state.connection {
        case .bluetoothUnavailable(let bt):
            unavailable(bt)
        case .scanning:
            scanning
        case .connecting, .reconnecting:
            connecting
        default:                      // idle (or transient)
            idle
        }
    }

    // MARK: States

    @ViewBuilder private func unavailable(_ bt: BTState) -> some View {
        switch bt {
        case .unknown, .resetting:
            ProgressView("Starting Bluetooth…").tint(Theme.amber)
        case .poweredOff:
            guidance("Bluetooth is off", UserFacingError.bluetoothOff.message, showSettings: true)
        case .unauthorized:
            guidance("Bluetooth access needed", UserFacingError.bluetoothUnauthorized.message, showSettings: true)
        case .unsupported:
            guidance("Unsupported", UserFacingError.bluetoothUnsupported.message, showSettings: false)
        case .poweredOn:
            idle
        }
    }

    private var idle: some View {
        VStack(spacing: 16) {
            if let last = state.lastConnectedID {
                Button { controller.reconnectLast() } label: {
                    primaryLabel("Reconnect to last trainer")
                }
                .accessibilityIdentifier(A11yID.reconnectButton)
                .accessibilityHint("Reconnects to the last trainer you used")
                .id(last)
            }
            Button { controller.beginScan() } label: {
                if state.lastConnectedID == nil {
                    primaryLabel("Scan for trainer")
                } else {
                    secondaryLabel("Scan for a different one")
                }
            }
            .accessibilityIdentifier(A11yID.scanButton)

            if let error = state.lastError {
                Text(error.message)
                    .font(.footnote).foregroundStyle(Theme.red)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier(A11yID.errorBanner)
            }
        }
    }

    private var scanning: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                ProgressView().tint(Theme.amber)
                Text("Looking for your trainer…").font(Fonts.label(.subheadline)).foregroundStyle(Theme.textSecondary)
            }
            if state.discovered.isEmpty {
                Text("Make sure it's powered on and nearby.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(state.discovered) { device in
                    deviceRow(device)
                }
            }
            Button { controller.stopScan() } label: { secondaryLabel("Stop") }
                .padding(.top, 4)
        }
    }

    private var connecting: some View {
        let isReconnect: Bool = { if case .reconnecting = state.connection { return true } else { return false } }()
        return VStack(spacing: 12) {
            ProgressView().tint(Theme.amber)
            Text(isReconnect ? "Reconnecting…" : "Connecting…")
                .font(Fonts.label(.subheadline)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func deviceRow(_ device: DiscoveredDevice) -> some View {
        Button {
            controller.connect(device.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name ?? "PuttTempo").font(Fonts.label(.body, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("Tap to connect").font(.caption2).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                SignalBars(rssi: device.rssi)
            }
            .padding(14)
            .background(Theme.card, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
        }
        .accessibilityIdentifier(A11yID.deviceRow(device.id))
    }

    private func guidance(_ title: String, _ message: String, showSettings: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.largeTitle).foregroundStyle(Theme.amber)
            Text(title).font(Fonts.label(.title3, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text(message).font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 20)
            if showSettings {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: { secondaryLabel("Open Settings") }
                .accessibilityIdentifier(A11yID.openSettingsButton)
            }
        }
    }

    // MARK: Label styles

    private func primaryLabel(_ text: String) -> some View {
        Text(text).font(Fonts.label(.headline, weight: .semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(Theme.green, in: .capsule).foregroundStyle(Theme.base)
    }

    private func secondaryLabel(_ text: String) -> some View {
        Text(text).font(Fonts.label(.subheadline, weight: .medium))
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Theme.card, in: .capsule)
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
            .foregroundStyle(Theme.textPrimary)
    }
}

struct SignalBars: View {
    let rssi: Int
    private var bars: Int {
        switch rssi {
        case ..<(-90): return 1
        case ..<(-75): return 2
        case ..<(-60): return 3
        default: return 4
        }
    }
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < bars ? Theme.green : Theme.hairline)
                    .frame(width: 3, height: 5 + CGFloat(i) * 4)
            }
        }
        .accessibilityHidden(true)
    }
}
