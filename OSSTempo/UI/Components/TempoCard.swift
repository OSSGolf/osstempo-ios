//
//  TempoCard.swift
//  OSSTempo
//
//  Backswing + downswing + follow-through, with the derived tempo ratio and beat. A "Pro tempo"
//  picker sits on top, listing the current mode's pro tempos (applied exactly; full swing's in two
//  sections). A ratio readout sits under the downswing. In putt mode the downswing follows backswing
//  edits at that ratio; in full swing the two are independent.
//  Follow-through is an on/off, not a time: the comet leaves the ball at the speed it had at
//  impact and then mirrors the downswing (pendulum, the default), mirrors it stretched 1.5× (long
//  finish) or holds that speed (constant), so its duration follows from the downswing
//  (StrokeKinematics.followDurationMs). The row shows that derived time so the number is still visible.
//

import SwiftUI

/// The three through-swing styles (…0016), in the order they are offered.
private enum ThroughStyle: Int, CaseIterable, Identifiable {
    case pendulum = 0, long = 2, constant = 1        // raw values are the characteristic's
    var id: Int { rawValue }

    var label: String {
        switch self {
        case .pendulum: return "Pendulum"
        case .long:     return "Long finish (1.5×)"
        case .constant: return "Constant speed"
        }
    }

    /// What fits in a third of the segmented control; VoiceOver and the caption use `label`.
    var shortLabel: String { self == .long ? "Long 1.5×" : label }

    /// What the selected style does, shown under the choice.
    var caption: String {
        switch self {
        case .pendulum: return "Mirrors the downswing through the ball and takes the same time, coming to rest at the finish."
        case .long:     return "The pendulum finish stretched 1.5× in time and length, like tour putters, who take about 500 ms after impact and swing about 1.8× the backswing past the ball."
        case .constant: return "Holds impact speed all the way, so it finishes sooner."
        }
    }
}

struct TempoCard: View {
    let settings: TempoSettings
    let flipped: Bool                  // mirror the mini strip glyphs with the hero strip
    let throughSupported: Bool         // false on firmware older than the through-swing setting (…0016)
    let onDrag: (Param, Int) -> Void
    let onCommit: (Param, Int) -> Void
    let onSetFollowThrough: (Bool) -> Void
    let onSelectProTempo: (ProTempo) -> Void

    private var beatText: String {
        String(format: "≈%.2f s", Double(settings.strokeMs) / 1000.0)
    }

    var body: some View {
        SectionCard("Tempo") {
            HStack(alignment: .firstTextBaseline) {
                Text(VisualizerModel.ratioText(settings))
                    .font(Fonts.readout(26))
                    .foregroundStyle(Theme.green)
                    .monospacedDigit()
                Spacer()
                Text(beatText)
                    .font(Fonts.readoutRegular(14))
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Tempo ratio \(VisualizerModel.ratioText(settings)), beat \(beatText)")

            proTempoRow                          // the current mode's list only
            rowDivider
            row(.backswingMs, "Backswing", settings.active.backswingMs, settings.mode == .putt ? 200...2000 : 100...2000)
            rowDivider
            row(.downswingMs, "Downswing", settings.active.downswingMs, settings.mode == .putt ? 100...2000 : 100...1500)
            ratioReadout
            rowDivider
            followThroughRow
            if settings.active.followMs > 0 { throughStyleRow }
        }
    }

    // MARK: Pro tempo

    /// The picker's selection is derived from the active profile, never stored: an exact match
    /// (in full swing, with no top pause) shows that pro, anything else shows Custom with the live numbers.
    private var proTempoLabel: String { ProTempo.pickerLabel(settings) }

    /// A quick-set of pro tempos for the current mode. Choosing one applies it straight away.
    private var proTempoRow: some View {
        let selected = ProTempo.matching(settings)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Pro tempo")
                .font(Fonts.label(.subheadline, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Menu {
                ForEach(ProTempo.sections(for: settings.mode), id: \.self) { section in
                    if let title = section.title {
                        Section(title) { proTempoButtons(section.entries, selected: selected) }
                    } else {
                        proTempoButtons(section.entries, selected: selected)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(proTempoLabel)
                        .font(Fonts.readoutRegular(14))
                        .monospacedDigit()
                        .foregroundStyle(selected == nil ? Theme.textSecondary : Theme.green)
                        .lineLimit(2)                    // the Tour Tempo names wrap rather than hide their numbers
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                .contentShape(.rect)
            }
            .accessibilityIdentifier(A11yID.proTempoPicker)
            .accessibilityLabel("Pro tempo")
            .accessibilityValue(proTempoLabel)
            Text(ProTempo.sourceCaption(for: settings.mode))
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func proTempoButtons(_ entries: [ProTempo], selected: ProTempo?) -> some View {
        ForEach(entries) { tempo in
            Button { onSelectProTempo(tempo) } label: {
                if tempo == selected { Label(tempo.label, systemImage: "checkmark") } else { Text(tempo.label) }
            }
        }
    }

    /// Backswing ÷ downswing to one decimal, read-only (the top pause is not counted). In putt mode it
    /// is also the ratio a backswing edit keeps the downswing at (`PuttTempo`); editing the downswing
    /// itself is what changes it. In full swing the two are independent.
    private var ratioReadout: some View {
        let ratio = PuttTempo.ratio(backswing: settings.active.backswingMs, downswing: settings.active.downswingMs)
        let text = String(format: "%.1f : 1", ratio)
        let caption = settings.mode == .putt ? "Backswing edits keep this ratio." : "The top pause is not counted."
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
                .font(Fonts.readoutRegular(13))
                .monospacedDigit()
                .foregroundStyle(Theme.green)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ratio \(text). \(caption)")
        .accessibilityIdentifier(A11yID.ratioReadout(settings.mode))
    }

    // MARK: Through-swing style

    /// Pendulum / long finish / constant speed after the ball. Hidden while the follow-through is off
    /// (there is nothing to style) and disabled on a stick whose firmware has no such setting.
    private var throughStyleRow: some View {
        let style = ThroughStyle(rawValue: settings.global.throughMode) ?? .pendulum
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Through-swing", selection: Binding(
                get: { style },
                set: { onCommit(.through, $0.rawValue) }
            )) {
                ForEach(ThroughStyle.allCases) { Text($0.shortLabel).accessibilityLabel($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(A11yID.throughPicker)
            .accessibilityHint(Param.through.caption)
            Text(throughCaption(style))
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!throughSupported)
        .opacity(throughSupported ? 1 : 0.55)
    }

    private func throughCaption(_ style: ThroughStyle) -> String {
        guard throughSupported else { return "This stick's firmware is older than this setting. Reflash it to choose." }
        if style == .long, settings.mode == .full {
            return "A full swing already finishes at the end of the strip, so this plays as Pendulum. It lengthens the putt's finish."
        }
        return style.caption + " The stroke is the same up to impact."
    }

    private var followThroughRow: some View {
        let on = settings.active.followMs > 0
        return Toggle(isOn: Binding(get: { on }, set: { onSetFollowThrough($0) })) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Follow-through").font(Fonts.label(.subheadline, weight: .medium))
                    if on {
                        Text("\(StrokeKinematics.followDurationMs(settings)) ms")
                            .font(Fonts.readoutRegular(13))
                            .foregroundStyle(Theme.textSecondary)
                            .monospacedDigit()
                    }
                }
                Text(Param.followMs.caption)
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                glyph(.followMs).frame(maxWidth: 170)
            }
        }
        .tint(Theme.green)
        .foregroundStyle(Theme.textPrimary)
        .accessibilityIdentifier(A11yID.followThroughToggle)
    }

    private func row(_ p: Param, _ title: String, _ value: Int, _ range: ClosedRange<Int>) -> some View {
        ParamRow(param: p, title: title, value: value, range: range, unit: "ms", step: p.step,
                 caption: p.caption, glyph: glyph(p),
                 onDrag: { onDrag(p, $0) }, onCommit: { onCommit(p, $0) })
    }

    private var rowDivider: some View {
        Divider().overlay(Theme.hairline)
    }

    private func glyph(_ p: Param) -> StripGlyph {
        StripGlyph(aspect: p.glyphAspect,
                   amberFrac: StripGlyph.amberFrac(reachLeds: settings.active.reachLeds),
                   flipped: flipped,
                   showExtent: settings.mode == .full)
    }
}
