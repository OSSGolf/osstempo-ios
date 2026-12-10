//
//  PuttLengthCard.swift
//  OSSTempo
//
//  "How long is the putt?" One tap sets the backswing length for a 5 / 10 / 15 / 20 / 30 ft putt
//  (or any length the golfer adds), starting from a suggested length that works straight away.
//  Adjust the amber dot on the strip, then save the change as your own for that putt length or go
//  back to the suggestion. Putt mode only: the tempo stays the same for every length (Grober), so
//  this card and the backswing time are the whole setup.
//

import SwiftUI

struct PuttLengthCard: View {
    let presets: [PuttPreset]
    let activeID: UUID?
    let reachLeds: Int                 // the backswing length the stick is on now
    let suggestedReach: Int?           // the active preset's suggested length at the current tempo
    let isUnsaved: Bool                // the strip was adjusted away from what the active preset stands for
    let onSelect: (UUID) -> Void
    let onAdd: (Double) -> Void
    let onRemove: (UUID) -> Void
    let onSave: () -> Void
    let onReset: () -> Void

    @State private var addingLength = false
    @State private var lengthText = ""

    private var active: PuttPreset? { presets.first { $0.id == activeID } }
    private var reachCm: Int { Int((Double(reachLeds) * StrokeKinematics.cmPerLed).rounded()) }

    var body: some View {
        SectionCard("Putt length") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets) { preset in chip(preset) }
                    addChip
                }
                .padding(.vertical, 1)                      // room for the selected chip's stroke
            }
            readout
            if let active, isUnsaved || active.savedReachLeds != nil { actions(active) }
            Text("The stroke takes the same time for every putt; only the backswing length changes. "
                 + "Suggested lengths assume a medium-speed green. Drag the amber dot to fit yours.")
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .alert("Putt length", isPresented: $addingLength) {
            TextField("Feet", text: $lengthText).keyboardType(.decimalPad)
            Button("Add") {
                if let feet = Double(lengthText.replacingOccurrences(of: ",", with: ".")), feet > 0 { onAdd(feet) }
                lengthText = ""
            }
            Button("Cancel", role: .cancel) { lengthText = "" }
        } message: {
            Text("How long is the putt, in feet? It starts on a suggested backswing you can adjust.")
        }
    }

    private func chip(_ preset: PuttPreset) -> some View {
        let selected = preset.id == activeID
        return Button { onSelect(preset.id) } label: {
            HStack(spacing: 4) {
                Text(preset.label).font(Fonts.label(.footnote, weight: .semibold))
                if preset.savedReachLeds != nil {             // the golfer's own length, not the suggestion
                    Image(systemName: "person.fill").font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(selected ? Theme.green.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? Theme.green : Theme.hairline, lineWidth: 1))
            .foregroundStyle(selected ? Theme.green : Theme.textSecondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if presets.count > 1 {
                Button("Remove \(preset.label)", systemImage: "trash", role: .destructive) { onRemove(preset.id) }
            }
        }
        .accessibilityIdentifier(A11yID.puttLength(preset.feet))
        .accessibilityLabel(preset.savedReachLeds != nil ? "\(preset.label) putt, your own backswing length"
                                                         : "\(preset.label) putt")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var addChip: some View {
        Button { addingLength = true } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.hairline, lineWidth: 1))
                .foregroundStyle(Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(A11yID.puttLengthAdd)
        .accessibilityLabel("Add a putt length")
    }

    /// What the stick is on, and whether that is the suggestion, the golfer's own, or an unsaved change.
    private var readout: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Backswing \(reachCm) cm")
                .font(Fonts.readout(20)).foregroundStyle(Theme.amber).monospacedDigit()
            Spacer()
            Text(statusText)
                .font(.caption).foregroundStyle(isUnsaved ? Theme.amber : Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(A11yID.puttLengthReadout)
    }

    private var statusText: String {
        guard let active else { return "" }
        if isUnsaved { return "Changed, not saved" }
        return active.savedReachLeds != nil ? "Your length for \(active.label)" : "Suggested for \(active.label)"
    }

    private func actions(_ active: PuttPreset) -> some View {
        HStack(spacing: 8) {
            if isUnsaved {
                actionButton("Save for \(active.label)", id: A11yID.puttLengthSave, prominent: true, action: onSave)
            }
            let suggestion = suggestedReach.map { " (\(Int((Double($0) * StrokeKinematics.cmPerLed).rounded())) cm)" } ?? ""
            actionButton("Back to suggested\(suggestion)", id: A11yID.puttLengthReset, prominent: false, action: onReset)
        }
    }

    private func actionButton(_ title: String, id: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.label(.footnote, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(prominent ? Theme.green.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(prominent ? Theme.green : Theme.hairline, lineWidth: 1))
                .foregroundStyle(prominent ? Theme.green : Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
