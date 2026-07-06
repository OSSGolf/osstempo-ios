//
//  PrimingView.swift
//  OSSTempo
//
//  First-run explainer. The system Bluetooth prompt fires only when the user taps
//  "Find my trainer" (the first command builds the central).
//

import SwiftUI

struct PrimingView: View {
    let controller: TempoController

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            VStack(spacing: 14) {
                CometMark()
                    .frame(width: 220, height: 64)
                Text("OSSTempo")
                    .font(Fonts.title(44))
                    .foregroundStyle(Theme.textPrimary)
            }

            Text("A remote and tuning instrument for your LED tempo trainer. Connect over Bluetooth to pick a mode, trigger strokes, and tune the swing with live on-strip preview.")
                .font(Fonts.label(.callout, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Spacer()

            Button {
                controller.beginScan()
            } label: {
                Text("Find my trainer")
                    .font(Fonts.label(.headline, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Theme.green, in: .capsule)
                    .foregroundStyle(Theme.base)
            }
            .accessibilityIdentifier(A11yID.findTrainerButton)
            .padding(.horizontal, 28)

            Text("Bluetooth is used only to talk to the trainer.")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 24)
        }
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
            // comet head + short tail
            for k in 0..<5 {
                let f = 0.62 - Double(k) * 0.015
                dot(f, Theme.comet.opacity(1 - Double(k) * 0.18), 3.5 - Double(k) * 0.4)
            }
        }
    }
}
