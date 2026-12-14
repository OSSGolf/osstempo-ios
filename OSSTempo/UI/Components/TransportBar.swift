//
//  TransportBar.swift
//  OSSTempo
//
//  Custom four-segment transport: Stop · Set point · Run · Once → control.
//  Selected Set point renders amber (aim); Run/Stop render green. A NOTIFY-driven
//  change updates the selection with no write (handled by the controller).
//  With the stick off no segment is selected; choosing one turns it on in that state.
//

import SwiftUI

struct TransportBar: View {
    let control: Control
    let isEnabled: Bool
    let onSelect: (Control) -> Void

    private struct Segment { let title: String; let control: Control; let id: String; let amber: Bool }
    private let segments: [Segment] = [
        .init(title: "Stop", control: .idle, id: A11yID.transportStop, amber: false),
        .init(title: "Set point", control: .preview, id: A11yID.transportSetPoint, amber: true),
        .init(title: "Run", control: .loop, id: A11yID.transportRun, amber: false),
        .init(title: "Once", control: .single, id: A11yID.transportOnce, amber: false),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(segments, id: \.id) { seg in
                let selected = control == seg.control
                let accent = seg.amber ? Theme.amber : Theme.green
                Button { onSelect(seg.control) } label: {
                    Text(seg.title)
                        .font(Fonts.label(.footnote, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(selected ? accent.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11)
                            .stroke(selected ? accent : Theme.hairline, lineWidth: 1))
                        .foregroundStyle(selected ? accent : Theme.textSecondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(seg.id)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
        .allowsHitTesting(isEnabled)
    }
}
