//
//  ConfigurationsView.swift
//  OSSTempo
//
//  The post-connect home: the saved-configuration library. Tap a row to activate it
//  live (the strip changes, you stay on the list) so you can cycle drills while you
//  practice. A pinned "now practicing" bar shows the active config with transport and
//  expands into the editor. Full CRUD via toolbar, swipe actions, and context menu.
//

import SwiftUI

struct ConfigurationsView: View {
    let controller: TempoController

    @State private var showEditor = false
    @State private var renaming: Configuration?
    @State private var renameText = ""
    @State private var showDiagnostics = false
    @State private var showConnection = false
    @State private var wedgeRefused = false     // a Wedge shot the connected stick cannot play: say why

    private var configs: [Configuration] { controller.configurations }
    private var activeConfig: Configuration? { controller.activeConfiguration }

    var body: some View {
        NavigationStack {
            Group {
                if configs.isEmpty { emptyState } else { list }
            }
            .navigationTitle("Configurations")
            .navigationBarTitleDisplayMode(.large)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { nowPracticingBar }
            .background(Theme.backdrop.ignoresSafeArea())
            .scrollContentBackground(.hidden)
            .overlay(alignment: .top) { setNoticeToast }
            .animation(.spring(duration: 0.35), value: controller.state.setNotice?.id)
        }
        .tint(Theme.green)
        .sheet(isPresented: $showEditor) {
            ControlView(controller: controller, onDone: { showEditor = false })
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showDiagnostics) { DiagnosticsView(controller: controller) }
        .sheet(isPresented: $showConnection) { ConnectionSheet(controller: controller) }
        .alert(ConfigurationPresentation.needsNewerFirmwareLine, isPresented: $wedgeRefused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(controller.state.wedgeReason ?? AppState.wedgeUnsupportedReason)
        }
        .alert("Rename configuration", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let r = renaming { controller.renameConfiguration(r.id, to: renameText) }
                renaming = nil
            }
        }
    }

    // MARK: Transient set notice ("Sync ended" / disband failed) — surfaces async outcomes (UX §5.5/§8)

    @ViewBuilder private var setNoticeToast: some View {
        if let notice = controller.state.setNotice {
            Text(notice.text)
                .font(Fonts.label(.footnote, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(notice.kind == .failed ? Theme.amber.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                .padding(.horizontal, 16).padding(.top, 6)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier(A11yID.setNoticeToast)
                .accessibilityAddTraits(.isStaticText)
                .task(id: notice.id) {
                    try? await Task.sleep(for: .seconds(notice.kind == .failed ? 4.0 : 2.5))
                    controller.clearSetNotice()
                }
        }
    }

    // MARK: List

    private var list: some View {
        List {
            ForEach(configs) { config in
                let isActive = config.id == controller.activeConfigID
                ConfigRow(config: config, isActive: isActive,
                          wedgeAvailable: controller.state.wedgeAvailable,
                          onActivate: { activateOrExplain(config) },
                          onTune: { openEditor(config.id) })
                    .listRowBackground(rowBackground(isActive: isActive))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { controller.deleteConfiguration(config.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button { openEditor(config.id) } label: { Label("Tune", systemImage: "slider.horizontal.3") }
                            .tint(Theme.green)
                    }
                    .contextMenu {
                        Button("Tune", systemImage: "slider.horizontal.3") { openEditor(config.id) }
                        Button("Rename", systemImage: "pencil") { startRename(config) }
                        Button("Duplicate", systemImage: "plus.square.on.square") { controller.duplicateConfiguration(config.id) }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { controller.deleteConfiguration(config.id) }
                    }
            }
            .onMove { controller.moveConfigurations(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.insetGrouped)
        .animation(.snappy(duration: 0.28), value: controller.activeConfigID)
    }

    /// Active row reads as loaded: a full-height green wash plus a leading accent bar.
    private func rowBackground(isActive: Bool) -> some View {
        ZStack(alignment: .leading) {
            (isActive ? Theme.green.opacity(0.12) : Theme.card)
            if isActive { Rectangle().fill(Theme.green).frame(width: 3) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "flag.checkered").font(.system(size: 44)).foregroundStyle(Theme.textSecondary)
            Text("No configurations yet").font(Fonts.title(24)).foregroundStyle(Theme.textPrimary)
            Text("Add a putt or full-swing setup to start practicing — no trainer needed. Connect one any time to try it on the strip.")
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
            addMenu(id: A11yID.addConfigEmpty) { Label("Add configuration", systemImage: "plus.circle.fill").font(.headline) }
            if !controller.state.isConnectedPhase {
                Button { showConnection = true } label: {
                    Label("Connect a trainer", systemImage: "dot.radiowaves.left.and.right")
                        .font(Fonts.label(.subheadline, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(32)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ConnectionChip(connection: controller.state.connection,
                           setDisplay: controller.state.setDisplay) { showConnection = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if controller.state.isConnectedPhase {
                    Button("Disconnect", systemImage: "xmark.circle") { controller.disconnect() }
                }
                if controller.state.lastConnectedID != nil {
                    Button("Forget device", systemImage: "trash") { controller.forgetDevice() }
                }
                Button("Diagnostics", systemImage: "waveform.path.ecg") { showDiagnostics = true }
                    .accessibilityIdentifier(A11yID.diagnostics)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityIdentifier(A11yID.overflowMenu)
            .accessibilityLabel("More options")
        }
        ToolbarItem(placement: .topBarTrailing) { EditButton() }
        ToolbarItem(placement: .topBarTrailing) {
            addMenu { Image(systemName: "plus") }
        }
    }

    private func addMenu<Label: View>(id: String = A11yID.addConfig,
                                      @ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(ConfigurationPresentation.newEntries, id: \.mode) { entry in
                Button(entry.title, systemImage: entry.systemImage) { addAndEdit(entry.mode) }
                    .accessibilityIdentifier(A11yID.newConfig(entry.mode))
            }
        } label: { label() }
        .accessibilityIdentifier(id)
        .accessibilityLabel("Add configuration")
    }

    // MARK: Now-practicing bar

    @ViewBuilder private var nowPracticingBar: some View {
        if let active = activeConfig {
            // A stroke is animating during a continuous loop or a single rep; the static
            // set-point preview is not "practicing", so it reads as ready-to-run.
            let running = controller.state.control == .loop || controller.state.control == .single
            let stickOff = controller.state.control == .off
            HStack(spacing: 14) {
                Button { controller.setControl(running ? .idle : .loop) } label: {
                    Image(systemName: running ? "stop.fill" : "play.fill")
                        .font(.title3).frame(width: 40, height: 40)
                        .background(Theme.green.opacity(running ? 0.28 : 0.18), in: .circle)
                        .foregroundStyle(Theme.green)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(running ? "Stop" : (stickOff ? "Turn on and run" : "Run"))
                .accessibilityIdentifier(A11yID.nowPracticingPlay)

                Button { showEditor = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(active.name).font(Fonts.label(.subheadline, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary).lineLimit(1)
                            HStack(spacing: 6) {
                                if running { RunningBars() }
                                Text(ConfigurationPresentation.practicingDetail(
                                    active, wedgeAvailable: controller.state.wedgeAvailable, stickOff: stickOff))
                                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                                if controller.state.set.hasSet {
                                    let n = controller.state.set.followerCount + 1
                                    // The badge opens the ROSTER (set status/controls), not the tempo editor (UX §3.2).
                                    Button { showConnection = true } label: {
                                        Label("\(n)", systemImage: "link")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Theme.green)
                                            .labelStyle(.titleAndIcon)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier(A11yID.setBadge)
                                    .accessibilityLabel("Synced set of \(n) sticks")
                                    .accessibilityHint("Opens the set roster")
                                }
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.up").font(.subheadline).foregroundStyle(Theme.textSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(A11yID.nowPracticingBar)
                .accessibilityLabel("Tune \(active.name)")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .background(Theme.green.opacity(running ? 0.06 : 0))
            .overlay(Rectangle().fill(running ? Theme.green.opacity(0.5) : Theme.hairline).frame(height: 1), alignment: .top)
            .animation(.easeInOut(duration: 0.2), value: running)
        }
    }

    // MARK: Intents

    private func openEditor(_ id: UUID) {
        if let config = configs.first(where: { $0.id == id }), refuses(config) { wedgeRefused = true; return }
        if controller.activeConfigID != id { controller.activate(id) }
        showEditor = true
    }

    private func addAndEdit(_ mode: Mode) {
        let id = controller.addConfiguration(mode: mode)   // creates, and activates what the stick can play
        if let config = configs.first(where: { $0.id == id }), refuses(config) { wedgeRefused = true; return }
        showEditor = true
    }

    /// A tap on a row: load it, or say why the stick cannot play it.
    private func activateOrExplain(_ config: Configuration) {
        if refuses(config) { wedgeRefused = true } else { controller.activate(config.id) }
    }

    private func refuses(_ config: Configuration) -> Bool {
        ConfigurationPresentation.needsNewerFirmware(config, wedgeAvailable: controller.state.wedgeAvailable)
    }

    private func startRename(_ config: Configuration) {
        renameText = config.name
        renaming = config
    }
}

// MARK: Row

private struct ConfigRow: View {
    let config: Configuration
    let isActive: Bool
    let wedgeAvailable: Bool
    let onActivate: () -> Void
    let onTune: () -> Void

    private var badgeColor: Color {
        switch config.mode {
        case .putt:  return Theme.green
        case .full:  return Theme.amber
        case .wedge: return Theme.purple
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isActive ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isActive ? Theme.green : Theme.textSecondary)
                .font(.title3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(config.name)
                    .font(Fonts.label(.body, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 8) {
                    Text(ConfigurationPresentation.badge(config.mode))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(badgeColor.opacity(0.15), in: .capsule)
                    Text(config.ratioText).font(Fonts.readoutRegular(12)).foregroundStyle(Theme.textSecondary)
                }
                if ConfigurationPresentation.needsNewerFirmware(config, wedgeAvailable: wedgeAvailable) {
                    Text(ConfigurationPresentation.needsNewerFirmwareLine)
                        .font(.caption).foregroundStyle(Theme.amber)
                }
            }
            Spacer()
            Button(action: onTune) {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Tune \(config.name)")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onActivate)
        .accessibilityIdentifier(A11yID.configRow(config.id))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ConfigurationPresentation.accessibilityLabel(config, isActive: isActive, wedgeAvailable: wedgeAvailable))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Activate", onActivate)
        .accessibilityAction(named: "Tune", onTune)
    }
}

// MARK: Running indicator

/// A three-bar equalizer that pulses while a stroke is animating, so the now-practicing
/// bar reads as live at a glance. Purely decorative (hidden from VoiceOver).
private struct RunningBars: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(Theme.green)
                    .frame(width: 2.5, height: 11)
                    .scaleEffect(y: animating ? 1 : 0.35, anchor: .center)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15),
                               value: animating)
            }
        }
        .frame(height: 12)
        .onAppear { animating = true }
        .accessibilityHidden(true)
    }
}
