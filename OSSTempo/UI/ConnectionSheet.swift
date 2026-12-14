//
//  ConnectionSheet.swift
//  OSSTempo
//
//  The non-blocking connection surface. The app is never gated on Bluetooth — this
//  is presented on demand from the status chip in ConfigurationsView. It houses the
//  whole lifecycle: first-run explainer, scan / connect / reconnect, the connected
//  panel (disconnect / forget), and the Bluetooth-unavailable guidance.
//
//  Deferred permission is preserved: the system Bluetooth prompt fires only when the
//  user taps "Find my trainer" (the first command builds the lazy central). On a
//  primed relaunch, onAppear sends ensureCentral so the bootstrap `.unknown` resolves.
//  On the transition into `.connected` the sheet dismisses itself so the flow feels
//  complete and the user lands back on their library.
//

import SwiftUI

struct ConnectionSheet: View {
    let controller: TempoController
    @Environment(\.dismiss) private var dismiss
    @State private var showStopSyncingConfirm = false

    private var state: AppState { controller.state }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backdrop.ignoresSafeArea()
                VStack(spacing: 20) {
                    explainer
                    if let notice = state.setNotice { noticeBanner(notice) }
                    Spacer(minLength: 0)
                    content
                    Spacer(minLength: 0)
                }
                .padding(24)
            }
            .navigationTitle("Trainer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.green)
                        .accessibilityIdentifier(A11yID.connectionDone)
                }
            }
        }
        .tint(Theme.green)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier(A11yID.connectionSheet)
        .confirmationDialog("Stop syncing your \(state.set.followerCount + 1) sticks?",
                            isPresented: $showStopSyncingConfirm, titleVisibility: .visible) {
            Button("Stop syncing", role: .destructive) { controller.stopSyncing() }
                .accessibilityIdentifier(A11yID.stopSyncingConfirm)
            Button("Keep synced", role: .cancel) {}
        } message: {
            Text("Each stick goes back to working on its own.")
        }
        .onAppear {
            // Build the lazy central (and resolve the bootstrap `.unknown`) only once the
            // user has already primed — never on first run, so the prompt stays deferred.
            if !isNeedsPriming { controller.ensureCentral() }
        }
        .onChange(of: connectionKey) { _, _ in
            if case .connected = state.connection { dismiss() }
        }
    }

    // A cheap Equatable projection of the connection so onChange fires on transitions.
    private var connectionKey: String { String(describing: state.connection) }
    private var isNeedsPriming: Bool {
        if case .needsPriming = state.connection { return true }; return false
    }

    // MARK: Header

    @ViewBuilder private var explainer: some View {
        VStack(spacing: 12) {
            CometMark().frame(width: 180, height: 44)
            Text(headerTitle)
                .font(Fonts.title(24))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            Text(headerSubtitle)
                .font(Fonts.label(.footnote, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(.top, 8)
    }

    private var headerTitle: String {
        if case .connected = state.connection { return "Trainer connected" }
        return "Connect your trainer"
    }

    private var headerSubtitle: String {
        switch state.connection {
        case .connected:
            return "Your edits now stream to the strip live."
        default:
            return "Bluetooth is used only to talk to the trainer. Tune and browse your library any time — connect when you want to see it on the strip."
        }
    }

    // MARK: State-driven body

    @ViewBuilder private var content: some View {
        switch state.connection {
        case .needsPriming:
            firstRun
        case .bluetoothUnavailable(let bt):
            unavailable(bt)
        case .scanning:
            scanning
        case .connecting, .reconnecting:
            connecting
        case .connected:
            connected
        default:                      // idle (or transient)
            idle
        }
    }

    private var firstRun: some View {
        VStack(spacing: 16) {
            Button { controller.beginScan() } label: { primaryLabel("Find my trainer") }
                .accessibilityIdentifier(A11yID.findTrainerButton)
        }
    }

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

    // The connected panel grows into a stick roster once a set exists (UX §4). It branches on the
    // sync phase; a one-stick user sees today's panel plus a single "Add a stick" row and nothing else.
    @ViewBuilder private var connected: some View {
        switch state.set.phase {
        case .scanForAdd: addScan
        case .forming:    forming
        case .failed:     addFailed
        case .disbanding: disbanding             // its own screen — never fall through to the (false-solo) roster
        default:          roster                 // .solo / .synced
        }
    }

    private var disbanding: some View {
        VStack(spacing: 14) {
            ProgressView().tint(Theme.amber)
            Text("Ending sync…")
                .font(Fonts.label(.subheadline)).foregroundStyle(Theme.textSecondary)
            Text("Each stick is going back to working on its own.")
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 20)
        }
    }

    private func noticeBanner(_ notice: SetNotice) -> some View {
        Text(notice.text)
            .font(Fonts.label(.footnote, weight: .medium))
            .foregroundStyle(Theme.textPrimary).multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity)
            .background(notice.kind == .failed ? Theme.amber.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
            .accessibilityIdentifier(A11yID.setNoticeToast)
    }

    private var roster: some View {
        VStack(spacing: 16) {
            Image(systemName: state.set.hasSet ? "link.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 40)).foregroundStyle(Theme.green)

            VStack(spacing: 8) {
                stickRow(title: "This stick", health: nil,
                         rowID: "member-row-this", blinkID: A11yID.blinkThisStick) {
                    if let id = state.lastConnectedID { controller.blink(id) }
                }
                ForEach(Array(state.set.members.enumerated()), id: \.element.id) { idx, m in
                    stickRow(title: "Stick \(idx + 2)", health: m.health,
                             rowID: A11yID.memberRow(m.id), blinkID: A11yID.blinkButton(m.id)) {
                        controller.blink(m.id)
                    }
                }
                if state.set.hasSet {
                    Text("\(state.set.followerCount + 1) sticks · synced")
                        .font(Fonts.label(.footnote, weight: .medium)).foregroundStyle(Theme.textSecondary)
                }
            }

            VStack(spacing: 10) {
                Button { controller.beginAddScan() } label: { secondaryLabel("Add a stick") }
                    .accessibilityIdentifier(A11yID.addStickRow)
                if case .synced = state.set.phase {
                    Button { showStopSyncingConfirm = true } label: {   // confirm before dissolving the set (UX §5.5)
                        Text("Stop syncing")
                            .font(Fonts.label(.footnote, weight: .medium)).foregroundStyle(Theme.amber)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .accessibilityIdentifier(A11yID.stopSyncingButton)
                }
            }

            Divider().overlay(Theme.hairline)

            VStack(spacing: 10) {
                Button { controller.disconnect() } label: { secondaryLabel("Disconnect") }
                    .accessibilityIdentifier(A11yID.disconnectButton)
                Button { controller.forgetDevice() } label: {
                    Text("Forget this trainer")
                        .font(Fonts.label(.footnote, weight: .medium))
                        .foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .accessibilityIdentifier(A11yID.forgetButton)
            }
            .padding(.top, 2)
        }
    }

    private func stickRow(title: String, health: MemberHealth?, rowID: String, blinkID: String,
                          blink: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Circle().fill(health == .reLinking ? Theme.amber : Theme.green)
                .frame(width: 8, height: 8)
                .opacity(health == .reLinking ? 0.7 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Fonts.label(.subheadline, weight: .medium)).foregroundStyle(Theme.textPrimary)
                if health == .reLinking {
                    Text("Re-linking…").font(.caption2).foregroundStyle(Theme.amber)
                } else if health == .synced {
                    Text("Synced").font(.caption2).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Button(action: blink) {
                Text("Blink").font(.caption.weight(.semibold)).foregroundStyle(Theme.green)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(blinkID)
            .accessibilityLabel("Blink to find")
        }
        .padding(12)
        .background(Theme.card, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
        .accessibilityIdentifier(rowID)
    }

    private var addScan: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                ProgressView().tint(Theme.amber)
                Text("Bring the other stick nearby and turn it on.")
                    .font(Fonts.label(.subheadline)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.leading)
            }
            ForEach(state.set.candidateScan) { device in
                Button { controller.addStick(device.id) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name ?? "PuttTempo").font(Fonts.label(.body, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            Text("Tap to add").font(.caption2).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        SignalBars(rssi: device.rssi)
                    }
                    .padding(14).background(Theme.card, in: .rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
                }
                .accessibilityIdentifier(A11yID.candidateRow(device.id))
            }
            Button { controller.cancelAddScan() } label: { secondaryLabel("Cancel") }
                .accessibilityIdentifier(A11yID.addStickCancel)
        }
    }

    private var forming: some View {
        VStack(spacing: 14) {
            CometMark().frame(width: 160, height: 36)
            Text("Linking your sticks…")
                .font(Fonts.label(.subheadline)).foregroundStyle(Theme.textSecondary)
            ProgressView().tint(Theme.amber)
        }
    }

    private var addFailed: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(Theme.amber)
            Text("Couldn't link that stick. Make sure it's close and powered, then try again.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 20)
            Button { controller.beginAddScan() } label: { primaryLabel("Try again") }
                .accessibilityIdentifier(A11yID.addStickRow)
            Button { controller.cancelAddScan() } label: { secondaryLabel("Not now") }
                .accessibilityIdentifier(A11yID.addStickCancel)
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

// MARK: Shared bits (moved here from the retired ConnectView / PrimingView)

/// Scan-list signal strength — the only place live RSSI is shown.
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

/// A small static comet motif: dim dots, green impact, amber reach, white comet.
struct CometMark: View {
    var body: some View {
        Canvas { ctx, size in
            let midY = size.height / 2
            let n = 24
            for i in 0..<n {
                let x = size.width * (Double(i) + 0.5) / Double(n)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: midY - 1.5, width: 3, height: 3)),
                         with: .color(Theme.comet.opacity(0.12)))
            }
            func dot(_ frac: Double, _ color: Color, _ r: Double) {
                let x = size.width * frac
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: midY - r, width: r * 2, height: r * 2)),
                         with: .color(color))
            }
            dot(0.5, Theme.green, 4)
            dot(0.72, Theme.amber, 4)
            dot(0.96, Theme.red.opacity(0.7), 3)
            for k in 0..<5 {
                let f = 0.62 - Double(k) * 0.015
                dot(f, Theme.comet.opacity(1 - Double(k) * 0.18), 3.5 - Double(k) * 0.4)
            }
        }
        .accessibilityHidden(true)
    }
}
