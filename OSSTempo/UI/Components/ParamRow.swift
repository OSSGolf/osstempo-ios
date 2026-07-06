//
//  ParamRow.swift
//  OSSTempo
//
//  A spacious, slider-free tunable row: a big tappable numeric readout flanked by
//  press-and-hold accelerating steppers, a plain-language caption, and a mini strip
//  glyph showing what the value changes. Sliders were removed because their drag
//  tracks hijacked scrolls and were fiddly to land on a value. Type for big jumps,
//  hold a stepper for fine adjust. `displayDivisor` shows/types a ms value in
//  seconds (get-ready). An optional link makes the row track another value (follow
//  = downswing) until the chain is opened.
//

import SwiftUI

struct ParamRow: View {
    struct Link {
        var isLinked: Bool
        var onToggle: (Bool) -> Void
    }

    let param: Param
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    var unit: String = ""
    var step: Int = 1
    var displayDivisor: Int = 1
    let caption: String
    let glyph: StripGlyph
    var endLabels: (String, String)? = nil
    var link: Link? = nil
    let onDrag: (Int) -> Void
    let onCommit: (Int) -> Void

    @State private var text: String = ""
    @State private var working: Int? = nil    // in-progress stepper value (re-render safe)
    @FocusState private var focused: Bool

    private var editable: Bool { link?.isLinked != true }
    private var shown: Int { working ?? value }
    private var displayValue: Int { shown / displayDivisor }

    var body: some View {
        VStack(spacing: 8) {
            titleLine
            valueLine
            if let endLabels { endLabelRow(endLabels) }
            Text(caption)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            glyph.opacity(editable ? 1 : 0.5).padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .onAppear { syncText() }
        .onChange(of: value) { _, _ in if !focused && working == nil { syncText() } }
        .onChange(of: focused) { _, isFocused in if !isFocused { commitText() } }
    }

    // MARK: Title

    private var titleLine: some View {
        HStack(spacing: 8) {
            if let link { chainButton(link) }
            Text(title)
                .font(Fonts.label(.subheadline, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            if link?.isLinked == true {
                Text("linked")
                    .font(.caption2)
                    .foregroundStyle(Theme.green)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.green.opacity(0.14), in: .capsule)
            }
        }
    }

    private func chainButton(_ link: Link) -> some View {
        Button { link.onToggle(!link.isLinked) } label: {
            Image(systemName: link.isLinked ? "link" : "link.badge.plus")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(link.isLinked ? Theme.green : Theme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(A11yID.chainLink(param))
        .accessibilityLabel(link.isLinked ? "\(title) linked to downswing, tap to customize"
                                          : "\(title) custom, tap to relink to downswing")
    }

    // MARK: Value + steppers

    private var valueLine: some View {
        HStack(spacing: 18) {
            RepeatButton(systemName: "minus", a11yLabel: "Decrease \(title)",
                         onStep: { nudge(-step) }, onRelease: releaseStep)
                .disabled(!editable)
                .opacity(editable ? 1 : 0.4)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                TextField("", text: $text)
                    .focused($focused)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(Fonts.readout(30))
                    .monospacedDigit()
                    .foregroundStyle(editable ? Theme.textPrimary : Theme.textSecondary)
                    .fixedSize()
                    .disabled(!editable)
                    .accessibilityIdentifier(A11yID.sliderReadout(param))
                    .accessibilityLabel(title)
                    .accessibilityValue("\(displayValue)\(unit.isEmpty ? "" : " " + unit)")
                    .accessibilityAdjustableAction { a11yAdjust($0 == .increment) }
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { focused = false }
                        }
                    }
                if !unit.isEmpty {
                    Text(unit)
                        .font(Fonts.readoutRegular(14))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(minWidth: 96)

            RepeatButton(systemName: "plus", a11yLabel: "Increase \(title)",
                         onStep: { nudge(step) }, onRelease: releaseStep)
                .disabled(!editable)
                .opacity(editable ? 1 : 0.4)
        }
    }

    private func endLabelRow(_ ends: (String, String)) -> some View {
        HStack {
            Text(ends.0)
            Spacer()
            Text(ends.1)
        }
        .font(.caption2)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 4)
    }

    // MARK: Value logic

    private func snap(_ v: Int) -> Int {
        let lo = range.lowerBound
        let n = Int((Double(v - lo) / Double(step)).rounded())
        return (lo + n * step).clamped(to: range)
    }

    /// A stepper tap or hold-repeat. Works off a local `working` value so the running
    /// auto-repeat is immune to parent re-renders, then drags (throttled) live.
    private func nudge(_ delta: Int) {
        guard editable else { return }
        if focused { focused = false }
        let base = working ?? value
        let v = snap(base + delta)
        working = v
        text = "\(v / displayDivisor)"
        onDrag(v)
    }

    /// VoiceOver increment/decrement: one atomic step, committed immediately (no
    /// hold state), so adjust is a first-class gesture and not 190 single taps.
    private func a11yAdjust(_ increment: Bool) {
        guard editable else { return }
        let v = snap((working ?? value) + (increment ? step : -step))
        working = nil
        onCommit(v)
        text = "\(v / displayDivisor)"
    }

    /// Stepper released: flush the final value and hand control back to `value`.
    private func releaseStep() {
        if let v = working { onCommit(v); working = nil }
    }

    private func syncText() { text = "\(displayValue)" }

    private func commitText() {
        working = nil
        guard let typed = Int(text.trimmingCharacters(in: .whitespaces)) else {
            syncText(); return
        }
        let committed = snap(typed * displayDivisor)
        onCommit(committed)
        text = "\(committed / displayDivisor)"
    }
}

/// A round icon button that fires once on tap and auto-repeats with acceleration
/// while held. Removes the need for a slider to cover a large range quickly.
///
/// The repeat runs in a detached Task, so it must be cancelled on every teardown
/// path, not just `onEnded`: a drag can be cancelled by an ancestor going disabled
/// or by the view being removed (link drop, mode switch) without ever delivering
/// `onEnded`. We cancel on disappear and when `isEnabled` flips false, and cap the
/// loop, so a held stepper can never keep writing to a disconnected controller.
private struct RepeatButton: View {
    let systemName: String
    let a11yLabel: String
    let onStep: () -> Void
    let onRelease: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var task: Task<Void, Never>?

    private static let maxRepeats = 500   // safety backstop (~ tens of seconds)

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.textPrimary)
            .frame(width: 44, height: 44)
            .background(Theme.card, in: .circle)
            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
            .contentShape(.circle)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if task == nil { press() } }
                    .onEnded { _ in lift() }
            )
            .onDisappear { lift() }
            .onChange(of: isEnabled) { _, enabled in if !enabled { lift() } }
            .accessibilityLabel(a11yLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onStep(); onRelease() }
    }

    private func press() {
        guard isEnabled else { return }
        onStep()
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))   // hold delay before repeat
            var interval = 0.11
            var count = 0
            while !Task.isCancelled && count < Self.maxRepeats {
                onStep()
                try? await Task.sleep(for: .seconds(interval))
                interval = max(0.03, interval * 0.80)          // accelerate
                count += 1
            }
        }
    }

    private func lift() {
        guard task != nil else { return }   // idempotent: onEnded + onDisappear can both fire
        task?.cancel(); task = nil
        onRelease()
    }
}
