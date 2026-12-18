//
//  CalibrationSheet.swift
//  OSSTempo
//
//  "Your stroke" (osstempo plan "Putt model v2", 3.3): the golfer putts the active length a few
//  times matching the light, enters how far the ball rolled, and the app sets the one personal
//  factor on every suggested backswing (`PuttDistance.calibrate`). The result shows before it is
//  applied; Apply goes through `TempoController.applyCalibration`, so a length that follows the
//  suggestion moves and a saved one does not. Opened from the Green card's Calibrate, which is
//  offered only when `TempoController.calibrationBlock` is nil.
//

import SwiftUI

/// The sheet's field and message. Pure, so the parsing and the words are unit-tested.
nonisolated enum CalibrationEntry {

    static let invalidRoll = "Enter the roll in feet"
    static let clampNote = "That is more than calibration can correct. Check the green speed first."

    /// "On a level part of the green, with no hole in the way, putt the 10 ft length a few times, …"
    static func instructions(feet: Double) -> String {
        "On a level part of the green, with no hole in the way, putt the \(PuttDistance.label(feet: feet)) length "
            + "a few times, matching the light. How far did the ball roll, on average?"
    }

    /// The number typed (the roll in feet here, the Carry card's yards too), read with `locale`'s
    /// decimal separator ("9.5", or "9,5" in German), or nil when the field holds anything but one
    /// number. The range is the caller's (`PuttDistance.calibrate`'s for the roll).
    static func number(_ text: String, locale: Locale) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.isLenient = false
        return f.number(from: trimmed)?.doubleValue
    }

    /// What the sheet says under the field: nothing for an empty field (unless Apply was tapped),
    /// "Enter the roll in feet" for anything that is not a roll, else the result it would apply,
    /// with the clamp note when the range holds it back. As the web page's calibration preview.
    static func message(for result: PuttDistance.Calibration?, text: String, insist: Bool) -> String {
        guard let result else {
            let typed = !text.trimmingCharacters(in: .whitespaces).isEmpty
            return typed || insist ? invalidRoll : ""
        }
        return GreenCopy.calibrationText(result.cal) + (result.clamped ? ". " + clampNote : "")
    }
}

struct CalibrationSheet: View {
    let controller: TempoController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var text = ""
    @State private var insist = false
    @FocusState private var focused: Bool

    private var result: PuttDistance.Calibration? {
        CalibrationEntry.number(text, locale: locale).flatMap { controller.calibration(rollFt: $0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let feet = controller.activePuttPreset?.feet {
                        Text(CalibrationEntry.instructions(feet: feet))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        TextField("Average roll", text: $text)
                            .keyboardType(.decimalPad)
                            .focused($focused)
                            .font(Fonts.readout(20))
                            .accessibilityLabel("Average roll in feet")
                            .accessibilityIdentifier(A11yID.calibrationRoll)
                        Text("ft").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                } footer: {
                    let message = CalibrationEntry.message(for: result, text: text, insist: insist)
                    if !message.isEmpty {
                        Text(message)
                            .foregroundStyle(result == nil || result?.clamped == true ? Theme.amber : Theme.textSecondary)
                            .accessibilityIdentifier(A11yID.calibrationMessage)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.backdrop.ignoresSafeArea())
            .navigationTitle("Your stroke")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier(A11yID.calibrationCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", action: apply)
                        .accessibilityIdentifier(A11yID.calibrationApply)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    /// Apply the roll in the field; anything that is not a roll applies nothing and says so.
    private func apply() {
        guard let roll = CalibrationEntry.number(text, locale: locale),
              controller.applyCalibration(rollFt: roll) != nil else {
            insist = true
            return
        }
        dismiss()
    }
}
