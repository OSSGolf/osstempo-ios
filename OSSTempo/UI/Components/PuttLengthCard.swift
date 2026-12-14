//
//  PuttLengthCard.swift
//  OSSTempo
//
//  "How long is the putt?" One tap sets the backswing length for a 5 / 10 / 15 / 20 / 30 ft putt
//  (or any length the golfer adds), starting from a suggested length that works straight away.
//  Adjust the amber dot on the strip, then save the change as your own for that putt length or go
//  back to the suggestion. Putt mode only: the tempo stays the same for every length, so
//  this card and the backswing time are the whole setup.
//

import SwiftUI

/// The card's words, as the plan (3.2, 3.5) and the web page have them. Pure, so the copy is unit-tested.
nonisolated enum PuttLengthCopy {

    /// Whole centimetres for `leds`.
    static func cm(_ leds: Int) -> Int { Int((Double(leds) * StrokeKinematics.cmPerLed).rounded()) }

    /// "Backswing 16.0 cm": one decimal, as the stick's LED pitch is finer than a centimetre.
    static func readout(reachLeds: Int) -> String {
        "Backswing \(String(format: "%.1f", Double(reachLeds) * StrokeKinematics.cmPerLed)) cm"
    }

    /// Whether the stick's length is the active preset's suggestion, the golfer's own, or neither:
    /// "Suggested for 10 ft · Stimp 12, downhill 2%" (the conditions that differ from the default
    /// green, never the calibration), "Your length for 10 ft. It does not change with the green.
    /// Suggested here: 20 cm.", "Not the suggested length".
    static func status(preset: PuttPreset?, reachLeds: Int, suggestion: PuttDistance.Suggestion?,
                       green: GreenConditions) -> String {
        guard let preset, let suggestion else { return "" }
        if let saved = preset.savedReachLeds, reachLeds == saved {
            return "Your length for \(preset.label). It does not change with the green. Suggested here: \(cm(suggestion.reach)) cm."
        }
        guard preset.savedReachLeds == nil, reachLeds == suggestion.reach else { return "Not the suggested length" }
        let words = GreenCopy.words(green)
        return "Suggested for \(preset.label)" + (words.isEmpty ? "" : " · \(words)")
    }

    /// The inline note when the followed suggestion is longer than the strip, or nil. No article
    /// before the length, so 8, 11 and 18 ft read as well as the rest; both figures whole cm.
    static func stripLimit(preset: PuttPreset?, reachLeds: Int, suggestion: PuttDistance.Suggestion?) -> String? {
        guard let preset, let suggestion, suggestion.exceedsStrip, preset.savedReachLeds == nil,
              reachLeds == suggestion.reach else { return nil }
        let needs = Int((suggestion.ideal * StrokeKinematics.cmPerLed).rounded())
        return "\(preset.label) on this green needs \(needs) cm. The strip shows its longest, "
            + "\(cm(Param.reachLeds.clampRange.upperBound)) cm: take the putter back past the amber dot."
    }

    static func useSuggested(_ suggestion: PuttDistance.Suggestion) -> String { "Use suggested (\(cm(suggestion.reach)) cm)" }
    static func save(reachLeds: Int, preset: PuttPreset) -> String { "Save \(cm(reachLeds)) cm for \(preset.label)" }
}

struct PuttLengthCard: View {
    let presets: [PuttPreset]
    let activeID: UUID?
    let reachLeds: Int                 // the backswing length the stick is on now
    let suggestion: PuttDistance.Suggestion?   // the active preset's, at the current tempo on the green
    let green: GreenConditions
    let isUnsaved: Bool                // the strip was adjusted away from what the active preset stands for
    let onSelect: (UUID) -> Void
    let onAdd: (Double) -> Void
    let onRemove: (UUID) -> Void
    let onSave: () -> Void
    let onReset: () -> Void

    @State private var addingLength = false
    @State private var lengthText = ""

    private var active: PuttPreset? { presets.first { $0.id == activeID } }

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
                 + "Suggested lengths are for the green below at this tempo. Drag the amber dot to fit yours.")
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

    /// What the stick is on, whether that is the suggestion, the golfer's own, or neither, and a
    /// putt the strip cannot hold: one element for VoiceOver, the strip limit included. Its value is
    /// the backswing alone ("Backswing 16.0 cm"), so a check that the length moved reads only that.
    private var readout: some View {
        let status = PuttLengthCopy.status(preset: active, reachLeds: reachLeds, suggestion: suggestion, green: green)
        let limit = PuttLengthCopy.stripLimit(preset: active, reachLeds: reachLeds, suggestion: suggestion)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(PuttLengthCopy.readout(reachLeds: reachLeds))
                    .font(Fonts.readout(20)).foregroundStyle(Theme.amber).monospacedDigit()
                Spacer(minLength: 8)
                Text(status)
                    .font(.caption).foregroundStyle(isUnsaved ? Theme.amber : Theme.textSecondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let limit {
                Text(limit)
                    .font(.caption).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([status, limit ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
        .accessibilityValue(PuttLengthCopy.readout(reachLeds: reachLeds))
        .accessibilityIdentifier(A11yID.puttLengthReadout)
    }

    private func actions(_ active: PuttPreset) -> some View {
        HStack(spacing: 8) {
            if isUnsaved {
                actionButton(PuttLengthCopy.save(reachLeds: reachLeds, preset: active), id: A11yID.puttLengthSave,
                             prominent: true, action: onSave)
            }
            if let suggestion {
                actionButton(PuttLengthCopy.useSuggested(suggestion), id: A11yID.puttLengthReset, prominent: false,
                             action: onReset)
            }
        }
    }

    private func actionButton(_ title: String, id: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.label(.footnote, weight: .semibold))
                .lineLimit(2).minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(prominent ? Theme.green.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(prominent ? Theme.green : Theme.hairline, lineWidth: 1))
                .foregroundStyle(prominent ? Theme.green : Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
