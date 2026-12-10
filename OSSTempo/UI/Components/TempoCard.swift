//
//  TempoCard.swift
//  OSSTempo
//
//  Backswing + downswing + follow-through, with the derived tempo ratio and beat.
//  Follow-through is an on/off, not a time: the comet leaves the ball at the speed it had at
//  impact and then either mirrors the downswing (pendulum, the default) or holds that speed
//  (constant), so its duration follows from the downswing (StrokeKinematics.followDurationMs).
//  The row shows that derived time so the number is still visible.
//

import SwiftUI

struct TempoCard: View {
    let settings: TempoSettings
    let flipped: Bool                  // mirror the mini strip glyphs with the hero strip
    let throughSupported: Bool         // false on firmware older than the through-swing setting (…0016)
    let onDrag: (Param, Int) -> Void
    let onCommit: (Param, Int) -> Void
    let onSetFollowThrough: (Bool) -> Void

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

            row(.backswingMs, "Backswing", settings.active.backswingMs, settings.mode == .putt ? 200...2000 : 100...2000)
            rowDivider
            if settings.mode == .putt {
                computedRow                      // a putt's downswing is always half its backswing
            } else {
                row(.downswingMs, "Downswing", settings.active.downswingMs, 100...1500)
            }
            rowDivider
            followThroughRow
            if settings.active.followMs > 0 { throughStyleRow }
        }
    }

    /// Pendulum (the downswing mirrored) vs constant speed after the ball. Hidden while the follow-through is off (there is
    /// nothing to style) and disabled on a stick whose firmware has no such setting.
    private var throughStyleRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Through-swing", selection: Binding(
                get: { settings.global.throughMode },
                set: { onCommit(.through, $0) }
            )) {
                Text("Pendulum").tag(StrokeKinematics.throughPendulum)
                Text("Constant speed").tag(StrokeKinematics.throughConstant)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(A11yID.throughPicker)
            Text(throughSupported ? Param.through.caption
                                  : "This stick's firmware is older than this setting. Reflash it to choose.")
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!throughSupported)
        .opacity(throughSupported ? 1 : 0.55)
    }

    /// Putt only: what the backswing time works out to. Read-only, because the stroke is 2:1 by
    /// construction and the through-swing follows from the downswing.
    private var computedRow: some View {
        VStack(spacing: 4) {
            Text("Downswing \(settings.active.downswingMs) ms")
                .font(Fonts.readoutRegular(15)).foregroundStyle(Theme.textPrimary).monospacedDigit()
            Text("Always half the backswing. Set the backswing time and how far back; the rest is worked out.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(A11yID.computedDownswing)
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
