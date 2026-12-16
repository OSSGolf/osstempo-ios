//
//  TempoCard.swift
//  OSSTempo
//
//  Backswing + downswing + follow-through, with the derived tempo ratio and beat. A "Pro tempo"
//  picker sits on top, listing the current mode's pro tempos (applied exactly; full swing's in two
//  sections). A ratio readout sits under the downswing. In putt mode the downswing follows backswing
//  edits at that ratio; in full swing the two are independent.
//  Follow-through is an on/off, not a time. In a putt the comet leaves the ball at the speed it had
//  at impact and then coasts and slows to the tour finish, mirrors the downswing's time (pendulum) or
//  holds that speed (constant). In a full swing it slows as the club meets the ball and carries on as
//  far as the backswing went, out to shaft parallel at most, and holds there (the measured finish),
//  or keeps its speed (constant). Either way its duration follows from the downswing
//  (StrokeKinematics.followDurationMs). The row shows that derived time so the number is still visible,
//  except on a stick whose stroke model differs from the preview: there a notice says so instead.
//

import SwiftUI

/// The through-swing picker (…0016): which styles each mode offers, in order, which one shows as
/// selected for a stored value, and what a pick writes. Pure, so the rules are unit-tested; the same
/// rules as the web page's `shownThrough` and its picker handler.
nonisolated enum ThroughStyle: Int, CaseIterable, Identifiable, Sendable {
    case tour = 2, pendulum = 0, constant = 1        // raw values are the characteristic's
    var id: Int { rawValue }

    /// The putt offers all three, the tour finish first. The full swing offers two, its measured finish
    /// (value 0, shown as `.pendulum`) and constant speed: it plays a 2 as its measured finish and has
    /// no tour finish of its own.
    static func choices(for mode: Mode) -> [ThroughStyle] {
        mode == .putt ? [.tour, .pendulum, .constant] : [.pendulum, .constant]
    }

    /// The style shown selected for the stored value: what the stick plays in `mode`.
    static func shown(throughMode: Int, mode: Mode) -> ThroughStyle {
        let style = ThroughStyle(rawValue: throughMode) ?? .pendulum
        return mode.isSwing && style == .tour ? .pendulum : style
    }

    /// The value a pick writes. A full-swing Measured finish writes 2, which the full swing plays as
    /// its measured finish, so the putt, which shares this one setting, keeps its tour finish. `stick` is the
    /// stick's putt stroke against the preview's: a stick older there may be firmware that predates
    /// value 2 and clamps it to constant speed, so there it writes 0, which every firmware with …0016
    /// plays as the pendulum. A stick whose version is not read yet (`.unknown`, a short window at
    /// connect) is given 2: on kinematics 1 firmware that plays constant speed until the next pick,
    /// while 0 on a current stick would cost the putt its tour finish for good.
    static func value(picking style: ThroughStyle, mode: Mode, stick: StickKinematics) -> Int {
        guard mode.isSwing, style == .pendulum else { return style.rawValue }
        return stick == .older ? ThroughStyle.pendulum.rawValue : ThroughStyle.tour.rawValue
    }

    /// The value a stick on kinematics `stickKin` (nil: not answered yet) is sent for the stored
    /// `throughMode`, on every write. Firmware before kinematics 2 has no tour finish and stores a 2 as
    /// constant speed, so it is sent 0, the pendulum, which is also what a 2 plays in the swing modes;
    /// the configuration keeps 2, which the stick plays once reflashed. A stick not answered yet is sent
    /// the value as it is, for the reason `value(picking:mode:stick:)` gives.
    static func written(_ throughMode: Int, stickKin: Int?) -> Int {
        guard throughMode == ThroughStyle.tour.rawValue, let stickKin,
              stickKin < StrokeKinematics.puttKinematicsSince else { return throughMode }
        return ThroughStyle.pendulum.rawValue
    }

    /// The value a pick writes for the app as it stands: in the mode shown, judged by the stick's PUTT
    /// stroke whatever the mode, since the putt shares this one setting. What the picker calls, so the
    /// view has nothing to choose.
    static func value(picking style: ThroughStyle, for state: AppState) -> Int {
        value(picking: style, mode: state.settings.mode, stick: state.kinematics(in: .putt))
    }

    /// True when the tour finish shows and is shortened, length and time together, to stay on the
    /// strip (a backswing over 40 LEDs).
    static func finishShortened(_ s: TempoSettings) -> Bool {
        shown(throughMode: s.global.throughMode, mode: s.mode) == .tour
            && StrokeKinematics.tourScale(reachLeds: s.active.reachLeds) < 1
    }

    /// The caption under the picker, the web page's words.
    static func pickerCaption(_ s: TempoSettings) -> String {
        let style = shown(throughMode: s.global.throughMode, mode: s.mode)
        if s.mode.isSwing { return swingPickerHint(s.mode) + " " + style.caption(in: s.mode) }   // the web page's order
        let shortened = finishShortened(s) ? " At this backswing the finish is shortened to stay on the strip." : ""
        return style.caption + shortened + " Same stroke up to impact in every style."
    }

    /// The picker's VoiceOver hint: what the styles on offer in `mode` do.
    @MainActor static func pickerHint(mode: Mode) -> String {
        mode.isSwing ? swingPickerHint(mode) : Param.through.caption
    }

    /// What a swing mode's two styles do; the picker's hint there and the start of its caption.
    static func swingPickerHint(_ mode: Mode) -> String {
        mode == .wedge ? "After the ball: the wedge finish, or constant speed. The stroke is the same up to impact."
                       : "After the ball: the measured finish, or constant speed. The stroke is the same up to impact."
    }


    var label: String {
        switch self {
        case .tour:     return "Tour finish"
        case .pendulum: return "Pendulum"
        case .constant: return "Constant speed"
        }
    }

    /// The choice's name in `mode`: a swing mode's value-0 finish is its measured finish, which the
    /// Wedge shot calls the wedge finish.
    func title(in mode: Mode) -> String {
        guard self == .pendulum else { return label }
        switch mode {
        case .putt:  return label
        case .full:  return "Measured finish"
        case .wedge: return "Wedge finish"
        }
    }

    /// What the style does in a putt, shown under the choice.
    var caption: String {
        switch self {
        case .tour:     return "Coasts through the ball, then slows to a stop about 1.8× the backswing past it, taking about 1.6× the downswing. The tour average."
        case .pendulum: return "The downswing mirrored through the ball, slowing to a stop at the finish in the same time as the downswing."
        case .constant: return "Holds impact speed all the way to the finish, so it finishes sooner."
        }
    }

    /// What the style does in `mode`. A swing mode's two (docs/swing-model.md 3.4): the measured
    /// finish (value 0, and the 2 it plays as that) and constant speed. The tour finish is putt only.
    func caption(in mode: Mode) -> String {
        guard mode.isSwing else { return caption }
        if mode == .wedge, self != .constant {
            return "Slows as the club meets the ball, then carries on as far as the backswing went and holds there. "
                + "The time after impact is set from a 5-iron study of skilled amateurs and adjusted for how much speed "
                + "a wedge keeps through the ball (a model); at the Wedge default it is 112 ms."
        }
        switch self {
        case .tour, .pendulum:
            return "Slows as the club meets the ball, then carries on as far as the backswing went, out to shaft parallel "
                + "for a full swing, and holds there. The time after impact is set from a 5-iron study of skilled amateurs "
                + "(about 70 ms); at the default tempo it is 84 ms."
        case .constant:
            return "Keeps the speed the light had just before impact, so it gets out sooner. A full swing still slows at "
                + "the end as the club rises; a short swing stops sharply."
        }
    }
}

struct TempoCard: View {
    let settings: TempoSettings        // as the stick plays them (AppState.playedSettings)
    let selectedProTempo: ProTempo?    // the entry the profile holds, ties broken by the last pick; nil = Custom
    let flipped: Bool                  // mirror the mini strip glyphs with the hero strip
    let throughSupported: Bool         // false on firmware older than the through-swing setting (…0016)
    let notice: String?                // AppState.notice(in:) for the mode shown: the stick plays another stroke
    let followTimeKnown: Bool          // AppState.followTimeKnown(in:): the derived follow time is the stick's
    let swingSettable: Bool            // AppState.swingSettable: presets and Custom name the swing length
    let onDrag: (Param, Int) -> Void
    let onCommit: (Param, Int) -> Void
    let onPickThrough: (ThroughStyle) -> Void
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
            if let notice { KinematicsNotice(text: notice) }   // follow-through or not
        }
    }

    // MARK: Pro tempo

    /// The picker's selection is derived from the active profile: an exact match (in full swing, with the
    /// entry's own top pause) shows that pro, anything else shows Custom with the live numbers.
    private var proTempoLabel: String {
        ProTempo.pickerLabel(settings, preferring: selectedProTempo, withSwing: swingSettable)
    }

    /// A quick-set of pro tempos for the current mode. Choosing one applies it straight away.
    private var proTempoRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pro tempo")
                .font(Fonts.label(.subheadline, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Menu {
                ForEach(ProTempo.sections(for: settings.mode), id: \.self) { section in
                    Section(section.title) { proTempoButtons(section.entries, selected: selectedProTempo) }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(proTempoLabel)
                        .font(Fonts.readoutRegular(14))
                        .monospacedDigit()
                        .foregroundStyle(selectedProTempo == nil ? Theme.textSecondary : Theme.green)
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

    /// Tour finish / pendulum / constant speed after the ball (measured finish / constant in full swing).
    /// Hidden while the follow-through is off (there is nothing to style) and disabled on a stick whose
    /// firmware has no such setting.
    private var throughStyleRow: some View {
        let mode = settings.mode
        let style = ThroughStyle.shown(throughMode: settings.global.throughMode, mode: mode)
        return VStack(alignment: .leading, spacing: 6) {
            Picker("Through-swing", selection: Binding(
                get: { style },
                set: { onPickThrough($0) }
            )) {
                ForEach(ThroughStyle.choices(for: mode)) { Text($0.title(in: mode)).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(A11yID.throughPicker)
            .accessibilityHint(ThroughStyle.pickerHint(mode: mode))
            Text(throughSupported ? ThroughStyle.pickerCaption(settings)
                                  : "This stick's firmware is older than this setting. Reflash it to choose.")
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!throughSupported)
        .opacity(throughSupported ? 1 : 0.55)
    }

    private var followThroughRow: some View {
        let on = settings.active.followMs > 0
        return Toggle(isOn: Binding(get: { on }, set: { onSetFollowThrough($0) })) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Follow-through").font(Fonts.label(.subheadline, weight: .medium))
                    if on, followTimeKnown {   // another stroke model's time, or another swing's, is not this one
                        Text("\(StrokeKinematics.followDurationMs(settings)) ms")
                            .font(Fonts.readoutRegular(13))
                            .foregroundStyle(Theme.textSecondary)
                            .monospacedDigit()
                    }
                }
                Text(Param.followMs.caption(in: settings.mode))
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
                 caption: p.caption(in: settings.mode), glyph: glyph(p),
                 onDrag: { onDrag(p, $0) }, onCommit: { onCommit(p, $0) })
    }

    private var rowDivider: some View {
        Divider().overlay(Theme.hairline)
    }

    private func glyph(_ p: Param) -> StripGlyph {
        StripGlyph(aspect: p.glyphAspect,
                   amberFrac: StripGlyph.amberFrac(amberLed: VisualizerModel.amberLed(settings)),
                   finishFrac: StripGlyph.finishFrac(settings),
                   flipped: flipped,
                   showExtent: settings.mode.isSwing)
    }
}

/// The inline notice for a stick whose stroke model differs from the preview (`StickKinematics.notice(in:)`):
/// under the through-swing picker and on the Training setup card. Plain text, never a toast, so it
/// stays for as long as it is true and VoiceOver reads it in place.
struct KinematicsNotice: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(Theme.amber)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}
