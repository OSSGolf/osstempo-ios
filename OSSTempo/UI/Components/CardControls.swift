//
//  CardControls.swift
//  OSSTempo
//
//  The Green and Carry cards' own controls: a stepper read as one adjustable element, a
//  segmented button that can leave every choice unselected, and a row button.
//

import SwiftUI

/// − readout +, in steps, as one adjustable element for VoiceOver ("Green speed, Stimp 10, medium").
/// A tap commits one step.
struct ValueStepper: View {
    let text: String
    let title: String
    let spokenValue: String
    let decrementLabel: String
    let incrementLabel: String
    let canDecrement: Bool
    let canIncrement: Bool
    let id: String
    let onStep: (_ up: Bool) -> Void

    var body: some View {
        HStack(spacing: 18) {
            button("minus", decrementLabel, enabled: canDecrement) { onStep(false) }
            Text(text)
                .font(Fonts.readout(20)).monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
                .frame(minWidth: 130)
            button("plus", incrementLabel, enabled: canIncrement) { onStep(true) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if canIncrement { onStep(true) }
            case .decrement: if canDecrement { onStep(false) }
            @unknown default: break
            }
        }
        .accessibilityIdentifier(id)
    }

    private func button(_ systemName: String, _ label: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: .circle)
                .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// One of a card's own segmented buttons (not a system picker: a value off the named ones selects
/// none of them).
struct SegmentButton: View {
    let label: String
    let selected: Bool
    let id: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(Fonts.label(.footnote, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Theme.green.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? Theme.green : Theme.hairline, lineWidth: 1))
                .foregroundStyle(selected ? Theme.green : Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(id ?? "")
    }
}

/// A small bordered button in a card's row (Calibrate, Reset, Set).
struct RowButton: View {
    let title: String
    let id: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.label(.footnote, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.hairline, lineWidth: 1))
                .foregroundStyle(enabled ? Theme.green : Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }
}
