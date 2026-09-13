//
//  TempoCard.swift
//  OSSTempo
//
//  Backswing + downswing + follow-through, with the derived tempo ratio and beat.
//  Follow-through sits right under downswing and is chain-linked to it by default,
//  so the chain visibly connects the two adjacent rows.
//

import SwiftUI

struct TempoCard: View {
    let settings: TempoSettings
    let followLinked: Bool
    var flipped: Bool = false          // mirror the mini strip glyphs with the hero strip
    let onDrag: (Param, Int) -> Void
    let onCommit: (Param, Int) -> Void
    let onToggleFollowLink: (Bool) -> Void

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

            row(.backswingMs, "Backswing", settings.active.backswingMs, 100...2000)
            rowDivider
            row(.downswingMs, "Downswing", settings.active.downswingMs, 100...1500)
            rowDivider
            ParamRow(param: .followMs, title: "Follow-through", value: settings.active.followMs,
                     range: 0...3000, unit: "ms", step: Param.followMs.step,
                     caption: Param.followMs.caption, glyph: glyph(.followMs),
                     link: .init(isLinked: followLinked, onToggle: onToggleFollowLink),
                     onDrag: { onDrag(.followMs, $0) }, onCommit: { onCommit(.followMs, $0) })
        }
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
                   amberFrac: min(max(0.5 + Double(settings.active.reachLeds) / 143.0, 0.5), 0.97),
                   flipped: flipped,
                   showExtent: settings.mode == .full)
    }
}
