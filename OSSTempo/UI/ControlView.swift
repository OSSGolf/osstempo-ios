//
//  ControlView.swift
//  OSSTempo
//
//  The main instrument screen: status header, mode, the hero strip (the putt's reach, a swing's
//  length), the transport, and the tunable sections. Disabled while syncing; mode/transport are
//  additionally disabled during a strip drag.
//

import SwiftUI

/// The four stroke moments at which the purple aiming dot can appear (maps to aim2When 0...3).
private enum AimWhen: Int, CaseIterable, Identifiable {
    case address = 0, top = 1, downswing = 2, impact = 3
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .address:   return "Address"
        case .top:       return "Top of backswing"
        case .downswing: return "Start of downswing"
        case .impact:    return "Impact"
        }
    }
}

struct ControlView: View {
    let controller: TempoController
    /// Present when shown as a config editor (from the configurations list). When set,
    /// the header shows the editable config name and a Done button.
    var onDone: (() -> Void)? = nil
    @State private var showDiagnostics = false
    @State private var appeared = false
    @State private var nameField = ""
    /// "How a swing is drawn": seen ("Got it" pressed) and asked for again from its link.
    @AppStorage(FullSwingIntro.defaultsKey) private var swingIntroSeen = false
    @State private var swingIntroReopened = false
    @State private var swingIntroAsks = 0          // each tap on the link scrolls the card into view
    private static let swingIntroID = "swing-intro"

    private var state: AppState { controller.state }
    private var s: TempoSettings { state.settings }
    /// What the stick plays (`AppState.playedSettings`): what every picture and readout of the stroke shows.
    private var played: TempoSettings { state.playedSettings }
    private var activeConfig: Configuration? { controller.activeConfiguration }
    private var syncing: Bool { if case .syncing = state.connection { return true } else { return false } }
    private var controlsEnabled: Bool { !state.reachDragActive && !syncing }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    header

                    if controller.state.set.hasSet {
                        Text("Edits apply to your whole set")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .accessibilityIdentifier("editing-whole-set")
                    }

                    if FullSwingIntro.shouldShow(flag: swingIntroSeen, reopened: swingIntroReopened, mode: s.mode) {
                        FullSwingIntroCard(flipped: state.flip != 0) {
                            swingIntroSeen = true
                            swingIntroReopened = false
                        }
                        .id(Self.swingIntroID)
                    }

                    SectionCard {
                        StripView(
                            settings: played,
                            control: state.control,
                            reachDragActive: state.reachDragActive,
                            onReachBegin: { controller.beginStripDrag() },
                            onReachChange: { controller.moveStripDrag(toXFrac: $0) },
                            onReachEnd: { controller.endReachPreview() },
                            onReachAdjust: { controller.stepStripHandle(up: $0) },
                            swingReason: state.swingReason,
                            railsLit: s.global.railsLit != 0,
                            tailLeds: shownTailLeds,
                            flipped: state.flip != 0,
                            stickCount: controller.state.displayedStickCount)   // honesty-gated N (same source as the chip)
                        if let scale = StripFrame.scaleLine(s.mode) {
                            Text(scale)
                                .font(.caption2).foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                        rowDivider
                        flipRow
                    }

                    TransportBar(control: state.control, isEnabled: controlsEnabled,
                                 onSelect: { controller.setControl($0) })

                    PowerCard(isOff: state.control == .off,
                              availability: powerAvailability,
                              deadline: controller.autoOffDeadline,
                              pick: state.autoOffPick,
                              onPower: { controller.setPower($0) },
                              onPick: { controller.toggleAutoOff(minutes: $0) },
                              onCancel: { controller.setAutoOff(minutes: 0) })
                        .disabled(state.reachDragActive)

                    if s.mode == .putt {
                        PuttLengthCard(presets: controller.puttPresets,
                                       activeID: controller.activePuttPresetID,
                                       reachLeds: s.active.reachLeds,
                                       suggestion: controller.activePuttPreset.map { controller.puttSuggestion(for: $0) },
                                       green: controller.green,
                                       isUnsaved: controller.puttReachIsUnsaved,
                                       onSelect: { controller.selectPuttPreset($0) },
                                       onAdd: { controller.addPuttPreset(feet: $0) },
                                       onRemove: { controller.removePuttPreset($0) },
                                       onSave: { controller.savePuttReachToActivePreset() },
                                       onReset: { controller.resetActivePuttPresetToSuggested() })
                        GreenCard(controller: controller)
                    }
                    if s.mode == .wedge { WedgeCarryCard(controller: controller) }

                    TempoCard(settings: played,
                              selectedProTempo: controller.selectedProTempo,
                              flipped: state.flip != 0,
                              throughSupported: !state.unsupportedParams.contains(.through),
                              notice: state.notice(in: s.mode),
                              followTimeKnown: state.followTimeKnown(in: s.mode),
                              swingSettable: state.swingSettable,
                              onDrag: { controller.drag($0, $1) },
                              onCommit: { controller.commit($0, $1) },
                              onPickThrough: { controller.commit(.through, ThroughStyle.value(picking: $0, for: state)) },
                              onSetFollowThrough: { controller.setFollowThrough($0) },
                              onSelectProTempo: { controller.applyProTempo($0) })

                    if s.mode.isSwing { shapeSection }   // a putt keeps release 0 (uniform acceleration): nothing to shape
                    if s.mode.isSwing { aimDotSection }
                    timingSection
                    lookSection
                }
                .padding(16)
                .disabled(syncing)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 12)
            }
            .scrollDismissesKeyboard(.immediately)
            // Reopened from its link in the Shape section: bring the card into view.
            .onChange(of: swingIntroAsks) { _, _ in
                withAnimation { proxy.scrollTo(Self.swingIntroID, anchor: .top) }
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { appeared = true }; syncName() }
        .onChange(of: controller.activeConfigID) { _, _ in syncName() }
        .overlay(alignment: .top) { errorToast }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsView(controller: controller)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            if onDone != nil {
                HStack(spacing: 8) {
                    TextField("Name", text: $nameField)
                        .font(Fonts.title(24))
                        .foregroundStyle(Theme.textPrimary)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit(commitName)
                        .accessibilityIdentifier(A11yID.configNameField)
                    Image(systemName: "pencil")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Theme.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PuttTempo").font(Fonts.title(26)).foregroundStyle(Theme.textPrimary)
                    StatusPill(connection: state.connection)
                }
            }
            Spacer(minLength: 6)
            overflowMenu
            if let onDone {
                Button("Done") { commitName(); onDone() }
                    .font(Fonts.label(.body, weight: .semibold))
                    .foregroundStyle(Theme.green)
                    .accessibilityIdentifier(A11yID.editorDone)
            }
        }
        .padding(.top, 8)
    }

    private var overflowMenu: some View {
        Menu {
            if onDone == nil {
                Button("Disconnect", systemImage: "xmark.circle") { controller.disconnect() }
                Button("Forget device", systemImage: "trash") { controller.forgetDevice() }
            }
            Button("Reset to defaults", systemImage: "arrow.counterclockwise") { controller.resetToDefaults() }
                .accessibilityIdentifier(A11yID.resetToDefaults)
            Divider()
            Button("Diagnostics", systemImage: "waveform.path.ecg") { showDiagnostics = true }
                .accessibilityIdentifier(A11yID.diagnostics)
        } label: {
            Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityIdentifier(A11yID.overflowMenu)
        .accessibilityLabel("More options")
    }

    private func syncName() { nameField = activeConfig?.name ?? "" }
    private func commitName() {
        if let id = controller.activeConfigID { controller.renameConfiguration(id, to: nameField) }
        syncName()
    }

    /// Power is device state, so the card needs a connected stick whose firmware has an off state.
    private var powerAvailability: PowerCard.Availability {
        guard case .connected = state.connection else { return .disconnected }
        return state.unsupportedParams.contains(.autoOff) ? .unsupported : .available
    }

    // MARK: Sections

    private var shapeSection: some View {
        SectionCard("Shape") {
            swingRow
            Button(FullSwingIntro.link) { swingIntroReopened = true; swingIntroAsks += 1 }
                .font(Fonts.label(.footnote, weight: .medium))
                .foregroundStyle(Theme.green)
                .frame(maxWidth: .infinity, alignment: .leading)
            rowDivider
            paramRow(.release, "Release", s.active.release, 0...100)
            rowDivider
            paramRow(.topHoldMs, "Top hold", s.active.topHoldMs, 0...2000, unit: "ms")
        }
    }

    /// The swing length, held at what the stick plays, with the reason, on a stick that cannot set it.
    @ViewBuilder private var swingRow: some View {
        let reason = state.swingReason
        VStack(spacing: 6) {
            paramRow(.swingDeg, "Swing length", played.active.swingDeg, Param.swingDeg.clampRange, unit: "°")
                .disabled(reason != nil)
                .opacity(reason != nil ? 0.55 : 1)
            if let reason {
                Text(reason)
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var timingSection: some View {
        SectionCard("Timing") {
            // Get-ready is a discrete countdown: N smooth impact pulses (1 s each).
            paramRow(.getReadyMs, "Get-ready", s.global.getReadyMs, 0...10000, unit: "s", divisor: 1000)
            rowDivider
            rollingStartRow
            rowDivider
            paramRow(.holdMs, "Finish hold", s.global.holdMs, 0...3000, unit: "ms")
            rowDivider
            paramRow(.restMs, "Rest", s.global.restMs, 0...8000, unit: "ms")
        }
    }

    /// Orientation lives on the hero strip card, not in "Look" (brightness / dot visibility) and not
    /// in the shared parameter sections. Two reasons. It is direct manipulation: the toggle sits on
    /// the exact picture it transforms, so the strip mirrors under the user's thumb as they tap. And
    /// it is the one control here that is NOT part of the saved setup — it describes the physical
    /// stick, so putting it beside brightness and rails, which a configuration does snapshot, would
    /// invite exactly the "did I just change my 7-iron?" confusion the storage design avoids.
    private var flipRow: some View {
        let unsupported = state.unsupportedParams.contains(.flip)
        let connected: Bool = { if case .connected = state.connection { return true } else { return false } }()
        let disabled = unsupported || !connected
        return Toggle(isOn: Binding(
            get: { state.flip != 0 },
            set: { controller.setFlip($0) }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reverse stick direction").font(Fonts.label(.subheadline, weight: .medium))
                Text(unsupported ? "This stick's firmware is older than this setting. Reflash it to reverse the strip."
                                 : (connected ? Param.flip.caption : "Connect a stick to reverse it."))
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.green)
        .foregroundStyle(Theme.textPrimary)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .accessibilityIdentifier(A11yID.flipToggle)
    }

    private var lookSection: some View {
        SectionCard("Look") {
            paramRow(.brightness, "Brightness", s.global.brightness, 2...255)
            rowDivider
            Toggle(isOn: Binding(
                get: { s.global.railsLit != 0 },
                set: { controller.commit(.railsLit, $0 ? 1 : 0) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Keep impact and aim dots lit").font(Fonts.label(.subheadline, weight: .medium))
                    Text(Param.railsLit.caption)
                        .font(.caption2).foregroundStyle(Theme.textSecondary)
                    glyph(.railsLit).frame(maxWidth: 170)
                }
            }
            .tint(Theme.green)
            .foregroundStyle(Theme.textPrimary)
            .accessibilityIdentifier(A11yID.railsToggle)
            rowDivider
            tailRow
        }
    }

    /// How the comet arrives at the end of the countdown. Beside get-ready because it plays out
    /// inside that time: the approach overlays the last part of the countdown.
    private var rollingStartRow: some View {
        let unsupported = state.unsupportedParams.contains(.rollingStart)
        return Toggle(isOn: Binding(
            get: { s.global.startMode == StrokeKinematics.startRolling },
            set: { controller.commit(.rollingStart, $0 ? StrokeKinematics.startRolling : 0) }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rolling start").font(Fonts.label(.subheadline, weight: .medium))
                Text(unsupported ? "This stick's firmware is older than this setting. Reflash it to use a rolling start."
                                 : Param.rollingStart.caption(in: s.mode))
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.green)
        .foregroundStyle(Theme.textPrimary)
        .disabled(unsupported)
        .opacity(unsupported ? 0.55 : 1)
        .accessibilityIdentifier(A11yID.rollingStartToggle)
        .accessibilityLabel("Rolling start")
        .accessibilityHint(unsupported ? "Not available on this stick's firmware" : Param.rollingStart.caption(in: s.mode))
    }

    /// The tail the connected stick is actually drawing. A stick whose firmware predates the tail
    /// setting ignores the app's value and draws its fixed legacy tail, so the preview shows that.
    private var shownTailLeds: Int {
        state.unsupportedParams.contains(.tail) ? StripGeometry.legacyTailLeds : s.global.tailLen
    }

    @ViewBuilder private var tailRow: some View {
        let unsupported = state.unsupportedParams.contains(.tail)
        VStack(spacing: 6) {
            paramRow(.tail, "Comet tail", s.global.tailLen, Param.tail.clampRange, unit: "LEDs")
                .disabled(unsupported)
                .opacity(unsupported ? 0.55 : 1)
            if unsupported {
                Text("This stick's firmware is older than this setting. Reflash it to change the tail.")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .accessibilityIdentifier(A11yID.tailRow)
    }

    // Full-swing only: an optional purple dot that appears at a chosen swing moment
    // and stays lit until the next rep, as a weight-shift / hit-down reminder.
    private var aimDotSection: some View {
        SectionCard("Weight-shift dot") {
            Toggle(isOn: Binding(
                get: { s.active.aim2Enabled != 0 },
                set: { controller.commit(.aim2Enabled, $0 ? 1 : 0) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Purple weight-shift dot").font(Fonts.label(.subheadline, weight: .medium))
                    Text(Param.aim2Enabled.caption)
                        .font(.caption2).foregroundStyle(Theme.textSecondary)
                }
            }
            .tint(Theme.purple)
            .foregroundStyle(Theme.textPrimary)
            .accessibilityIdentifier(A11yID.aimDotToggle)

            if s.active.aim2Enabled != 0 {
                rowDivider
                paramRow(.aim2Led, "Position", s.active.aim2Led, 1...142)
                rowDivider
                aimWhenPicker
            }
        }
    }

    private var aimWhenPicker: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Appears at")
                    .font(Fonts.label(.subheadline, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Menu {
                    ForEach(AimWhen.allCases) { opt in
                        Button(opt.label) { controller.commit(.aim2When, opt.rawValue) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text((AimWhen(rawValue: s.active.aim2When) ?? .top).label)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .foregroundStyle(Theme.purple)
                }
                .accessibilityIdentifier(A11yID.aimWhenPicker)
            }
            Text(Param.aim2When.caption)
                .font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Row builders

    private var rowDivider: some View { Divider().overlay(Theme.hairline) }

    private func paramRow(_ p: Param, _ title: String, _ value: Int,
                          _ range: ClosedRange<Int>, unit: String = "", divisor: Int = 1) -> some View {
        ParamRow(param: p, title: title, value: value, range: range, unit: unit, step: p.step,
                 displayDivisor: divisor, caption: p.caption(in: s.mode), glyph: glyph(p), endLabels: p.endLabels(in: s.mode),
                 onDrag: { controller.drag(p, $0) }, onCommit: { controller.commit(p, $0) })
    }

    private func glyph(_ p: Param) -> StripGlyph {
        StripGlyph(aspect: p.glyphAspect,
                   amberFrac: StripGlyph.amberFrac(amberLed: VisualizerModel.amberLed(played)),
                   // The finish hold rests where the stroke ends: on the ball with no follow-through.
                   finishFrac: s.active.followMs > 0 ? StripGlyph.finishFrac(played) : 0.5,
                   flipped: state.flip != 0,
                   showExtent: s.mode.isSwing,
                   brightnessFrac: Double(s.global.brightness) / 255.0)
    }

    // MARK: Error toast

    @ViewBuilder private var errorToast: some View {
        if let error = state.lastError {
            Text(error.message)
                .font(Fonts.label(.footnote, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Theme.red.opacity(0.9), in: .capsule)
                .padding(.top, 6)
                .accessibilityIdentifier(A11yID.errorBanner)
                .task(id: error) {
                    try? await Task.sleep(for: .seconds(3))
                    controller.clearError()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
