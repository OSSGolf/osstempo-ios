//
//  FullSwingIntroCard.swift
//  OSSTempo
//
//  "How a swing is drawn": an inline card above the strip, shown the first time a swing mode is
//  shown and again from its link in the Shape section, that reads the swing strip's four passes
//  (docs/swing-model.md 3.6 to 3.8). The words are the web page's. When it shows is the pure
//  `FullSwingIntro.shouldShow`; the card itself only draws.
//

import SwiftUI

/// When the swing intro shows, and its words.
nonisolated enum FullSwingIntro {
    /// The UserDefaults flag "Got it" sets. One flag for every swing mode: they draw the same way.
    static let defaultsKey = "fullSwingIntroShown"

    /// Shown in a swing mode, never in a putt: the first time (until "Got it"), and whenever it was
    /// reopened from its link.
    static func shouldShow(flag: Bool, reopened: Bool = false, mode: Mode) -> Bool {
        mode == .full && (reopened || !flag)
    }

    static let title = "How a swing is drawn"
    static let lead = "The strip shows the clubhead as seen from in front of you, along the target line, drawn to scale."
    static let steps = [
        "The light leaves the ball, bright, and runs back to the red end: the shaft is parallel to the ground.",
        "It dims, turns and comes back over the ball: the club is rising to the top, which for a full swing ends past the ball (amber).",
        "Coming down, it runs back out to the red end, still dimmed.",
        "From the red end it is bright again: that is the hitting zone, through impact and out to the other red end. Only the bright pass toward the target is impact.",
    ]
    static let footnote = "Swings shorter than shaft parallel never dim."
    static let dismiss = "Got it"
    /// The link that reopens the card, in the Shape section.
    static let link = title
}

struct FullSwingIntroCard: View {
    let flipped: Bool              // mirror the diagram with the hero strip
    let onDismiss: () -> Void

    var body: some View {
        SectionCard {
            Text(FullSwingIntro.title)
                .font(Fonts.label(.headline, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(FullSwingIntro.lead)
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            diagram
                .frame(height: 96)
                .accessibilityHidden(true)            // the numbered steps below say what it shows
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(FullSwingIntro.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1).").font(Fonts.readout(13)).foregroundStyle(Theme.textSecondary)
                        Text(step).font(.subheadline).foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text(FullSwingIntro.footnote)
                .font(.caption).foregroundStyle(Theme.textSecondary)
            Button(FullSwingIntro.dismiss, action: onDismiss)
                .font(Fonts.label(.body, weight: .semibold))
                .foregroundStyle(Theme.green)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("swing-intro-dismiss")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("swing-intro")
    }

    /// The four passes of a full swing over the strip, as the web page draws them: bright out to the
    /// red end, dim back over the ball to the amber top past it, dim back out, bright through the ball
    /// to the other red end. Laid out on the strip's own scale (LED 0 to 143, the top at LED 46).
    private var diagram: some View {
        Canvas { ctx, size in
            let pad = 10.0, w = size.width - 2 * pad
            let x = { (led: Double) -> Double in
                let f = led / Double(StrokeKinematics.ledCount - 1)
                return pad + w * (flipped ? 1 - f : f)
            }
            let stripY = size.height - 8
            ctx.stroke(Path { $0.move(to: CGPoint(x: x(0), y: stripY)); $0.addLine(to: CGPoint(x: x(143), y: stripY)) },
                       with: .color(Theme.hairline), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            for (led, color) in [(0.0, Theme.red), (143, Theme.red), (72, Theme.green), (46, Theme.amber)] {
                ctx.fill(Path(ellipseIn: CGRect(x: x(led) - 5, y: stripY - 5, width: 10, height: 10)), with: .color(color))
            }
            // (from LED, to LED, bright): ball out to the back end, back over the ball to the top,
            // back out, then through the ball to the target end.
            let passes: [(Double, Double, Bool)] = [(72, 141, true), (142, 48, false), (46, 141, false), (142, 2, true)]
            for (k, pass) in passes.enumerated() {
                let y = stripY - 18 - Double(k) * 18
                let color = pass.2 ? Theme.textPrimary : Theme.textSecondary.opacity(0.6)
                arrow(ctx, from: CGPoint(x: x(pass.0), y: y), to: CGPoint(x: x(pass.1), y: y), color: color)
                let label = ctx.resolve(Text("\(k + 1)").font(Fonts.readout(11)).foregroundStyle(Theme.textSecondary))
                let labelX = x(pass.0) + (x(pass.1) > x(pass.0) ? -9 : 9)
                ctx.draw(label, at: CGPoint(x: labelX, y: y))
            }
        }
    }

    private func arrow(_ ctx: GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color) {
        let dir = b.x > a.x ? -1.0 : 1.0
        var path = Path()
        path.move(to: a); path.addLine(to: b)
        path.move(to: CGPoint(x: b.x + dir * 7, y: b.y - 4)); path.addLine(to: b)
        path.addLine(to: CGPoint(x: b.x + dir * 7, y: b.y + 4))
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}
