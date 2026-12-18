//
//  WedgeCarryCard.swift
//  OSSTempo
//
//  The Carry card (docs/swing-model.md, section 8), in the Wedge shot where the Green card is in the
//  putt: a carry in yards, the club's loft and a trajectory suggest the swing length and release at
//  the golfer's own downswing; the tempo is never changed. App settings, not stick settings: every
//  change goes through the controller's card intents (`TempoController.setCarry` and its
//  neighbours), which write a followed suggestion. Same card and words as the web page's.
//

import SwiftUI

/// The card's words, as the web page has them. Pure, so the copy and its choices are unit-tested.
nonisolated enum WedgeCarryCopy {

    static let title = "Carry"
    static let caption = "Estimated from ball flight, at your tempo. The yardages come from a model anchored on "
        + "tour pitches; calibrate with one of your own 30-70 yd pitches to make it yours."
    static let byHand = "Swing set by hand"
    static let suggestAgain = "Suggest again"
    static let typedInvalid = "Enter a carry in yards"
    static let notCalibrated = "Not calibrated"
    static let calibrationBlock = "Pick a carry the swing reaches to calibrate."
    static let calibrationHow = "Play the swing on show a few times, matching the light. A 30-70 yd pitch calibrates best."
    static let calibrationAsk = "What did it carry?"
    static let calibrationInvalid = "Enter the carry in whole yards, 10 to 160"

    /// "1 yard", "51 yards".
    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    /// A visible line as VoiceOver says it: "a 56 degree" before a noun, then degrees and yards.
    static func spoken(_ text: String) -> String {
        text.replacing(/\ba (\d+)°/) { "a \($0.1) degree" }
            .replacing(/(\d+)°/) { count(Int($0.1) ?? 0, "degree", "degrees") }
            .replacing(/(\d+) yd\b/) { count(Int($0.1) ?? 0, "yard", "yards") }
    }

    static func carryText(_ yd: Int) -> String { "Carry · \(yd) yd" }
    static func spokenCarry(_ yd: Int) -> String { "Carry, " + count(yd, "yard", "yards") }
    static func loftText(_ deg: Int) -> String { "Loft · \(deg)°" }
    static func spokenLoft(_ deg: Int) -> String { "Loft, " + count(deg, "degree", "degrees") }

    static func trajectoryName(_ t: WedgeDistance.Trajectory) -> String {
        switch t {
        case .low:      return "Low"
        case .standard: return "Standard"
        case .high:     return "High"
        }
    }

    /// The out-of-reach line. At the lowest loft there is no club with less to suggest.
    static func outText(loftDeg: Int, maxYd: Int) -> String {
        "More than a full swing with a \(loftDeg)° at this tempo: about \(maxYd) yd is the most it reaches. "
            + (loftDeg == WedgeCarry.loftRange.lowerBound ? "Use the Full swing shot." : "Take less loft, or use the Full swing shot.")
    }

    static func nearText(loftDeg: Int) -> String {
        loftDeg == WedgeCarry.loftRange.lowerBound ? "Near a full swing." : "Near a full swing: a club with less loft would be easier."
    }

    /// "Estimated carry 51 yd", with a preset's note while the card and the profile are what its pick
    /// made them; "Estimated carry: more than 160 yd" past the vectored range.
    static func estimateText(_ carry: WedgeDistance.Carry, note: String?) -> String {
        guard let yd = carry.shownYd else { return "Estimated carry: more than 160 yd" }
        return "Estimated carry \(yd) yd" + (note.map { " (\($0))." } ?? "")
    }

    /// The picked preset's note, while the card is still what the pick made it: the preset's numbers on
    /// the profile, its loft at the standard trajectory, and uncalibrated (the note speaks of the
    /// model's own figure).
    static func presetNote(_ card: WedgeCarry, picked: ProTempo?, profile p: Profile) -> String? {
        guard card.source == .set, let t = picked, let note = t.estimateNote, t.matches(p),
              card.inputs.loftDeg == t.loftDeg, card.inputs.trajectory == .standard, card.inputs.cal == 1 else { return nil }
        return note
    }

    /// The calibration in words, with the clamp inside the sentence.
    static func calibrationSentence(_ cal: Double, clamped: Bool) -> String {
        let pct = Int((100 * abs(cal - 1)).jsRounded)
        return pct == 0 ? "your shots match the model."
            : "your shots need \(pct)% \(cal > 1 ? "more" : "less") speed than the model"
                + (clamped ? " (the most the card adjusts)" : "") + "."
    }

    /// "Not calibrated", or the applied calibration: "Calibrated: your shots need 5% more speed than the model."
    static func calibrationText(_ cal: Double) -> String {
        guard cal != 1 else { return notCalibrated }
        let clamped = cal <= WedgeDistance.calRange.lowerBound || cal >= WedgeDistance.calRange.upperBound
        return "Calibrated: " + calibrationSentence(cal, clamped: clamped)
    }

    /// Under the calibration field: nothing for an empty field (unless Apply was tapped), the input
    /// error for anything that is not a carry, else what applying would give.
    static func calibrationMessage(_ result: WedgeDistance.Calibration?, text: String, insist: Bool) -> String {
        guard let result else {
            return !text.trimmingCharacters(in: .whitespaces).isEmpty || insist ? calibrationInvalid : ""
        }
        return "From this carry, " + calibrationSentence(result.cal, clamped: result.clamped)
    }

    /// The card's result: while following, the asked carry's suggestion (or why there is none); after
    /// it stops, what the swing on show carries.
    struct Result: Equatable {
        var main: String
        var sub = ""
        var mainWarn = false
        var subWarn = false
        /// What VoiceOver says for the result.
        var said: String
        /// The out-of-reach or near-full line, announced when it appears.
        var announcement: String?
    }

    static func result(_ card: WedgeCarry, profile p: Profile, picked: ProTempo?) -> Result {
        switch card.source {
        case .following:
            let s = card.suggestion(downswingMs: p.downswingMs)
            var r: Result
            if let swing = s.swing, let release = s.release {
                r = Result(main: "Suggested swing \(swing)° · release \(release) · at your \(p.downswingMs) ms downswing",
                           said: "Suggested swing \(count(swing, "degree", "degrees")), release \(release)")
                if s.nearFull {
                    r.sub = nearText(loftDeg: card.inputs.loftDeg)
                    r.subWarn = true
                    r.said += ". " + r.sub
                    r.announcement = r.sub
                }
            } else {
                let main = outText(loftDeg: card.inputs.loftDeg, maxYd: card.aboutYd(downswingMs: p.downswingMs))
                r = Result(main: main, mainWarn: true, said: spoken(main), announcement: spoken(main))
            }
            if let notice = card.notice {
                r.sub = r.sub.isEmpty ? notice : r.sub + " " + notice
                r.said += " " + spoken(notice)
            }
            return r
        case .byHand:
            let sub = estimateText(card.estimate(p), note: nil)
            return Result(main: byHand, sub: sub, said: byHand + ". " + spoken(sub))
        case .set:
            let main = estimateText(card.estimate(p), note: presetNote(card, picked: picked, profile: p))
            return Result(main: main, said: spoken(main))
        }
    }
}

struct WedgeCarryCard: View {
    let controller: TempoController

    @Environment(\.locale) private var locale
    @State private var typed = ""
    @State private var typedInvalid = false
    @State private var calibrating = false

    private var card: WedgeCarry { controller.wedgeCarry }
    private var profile: Profile { controller.state.settings.active }

    var body: some View {
        let result = WedgeCarryCopy.result(card, profile: profile, picked: controller.pickedWedgePreset)
        SectionCard(WedgeCarryCopy.title) {
            VStack(alignment: .leading, spacing: 14) {
                carry
                Divider().overlay(Theme.hairline)
                loft
                Divider().overlay(Theme.hairline)
                trajectory
                Divider().overlay(Theme.hairline)
                resultView(result)
                Divider().overlay(Theme.hairline)
                calibration
            }
        }
        .sheet(isPresented: $calibrating) { CarryCalibrationSheet(controller: controller) }
        .onChange(of: result.announcement) { _, line in
            if let line { AccessibilityNotification.Announcement(line).post() }
        }
    }

    // MARK: Carry, loft, trajectory

    private var carry: some View {
        VStack(alignment: .leading, spacing: 8) {
            ValueStepper(text: WedgeCarryCopy.carryText(card.inputs.carryYd), title: "Carry",
                         spokenValue: WedgeCarryCopy.count(card.inputs.carryYd, "yard", "yards"),
                         decrementLabel: "Less carry", incrementLabel: "More carry",
                         canDecrement: card.inputs.carryYd > WedgeCarry.carryRange.lowerBound,
                         canIncrement: card.inputs.carryYd < WedgeCarry.carryRange.upperBound,
                         id: A11yID.carryStepper,
                         onStep: { controller.stepCarry(up: $0) })
            HStack(spacing: 8) {
                TextField("yd", text: $typed)
                    .keyboardType(.decimalPad)
                    .font(Fonts.readout(17))
                    .frame(minHeight: 44)
                    .onSubmit(setTyped)
                    .onChange(of: typed) { typedInvalid = false }
                    .accessibilityLabel("Carry in yards")
                    .accessibilityIdentifier(A11yID.carryField)
                RowButton(title: "Set", id: A11yID.carrySet, enabled: true, action: setTyped)
                    .accessibilityLabel("Set the carry")
            }
            if typedInvalid {
                Text(WedgeCarryCopy.typedInvalid).font(.caption).foregroundStyle(Theme.amber)
            }
        }
    }

    private func setTyped() {
        let yards = CalibrationEntry.number(typed, locale: locale)
        typedInvalid = !(yards.map { controller.setCarryTyped(yards: $0) } ?? false)
        if typedInvalid { AccessibilityNotification.Announcement(WedgeCarryCopy.typedInvalid).post() } else { typed = "" }
    }

    private var loft: some View {
        ValueStepper(text: WedgeCarryCopy.loftText(card.inputs.loftDeg), title: "Loft",
                     spokenValue: WedgeCarryCopy.count(card.inputs.loftDeg, "degree", "degrees"),
                     decrementLabel: "Less loft", incrementLabel: "More loft",
                     canDecrement: card.inputs.loftDeg > WedgeCarry.loftRange.lowerBound,
                     canIncrement: card.inputs.loftDeg < WedgeCarry.loftRange.upperBound,
                     id: A11yID.carryLoft,
                     onStep: { controller.stepLoft(up: $0) })
    }

    private var trajectory: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trajectory").font(Fonts.label(.subheadline, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                ForEach(WedgeDistance.Trajectory.allCases, id: \.self) { t in
                    SegmentButton(label: WedgeCarryCopy.trajectoryName(t), selected: card.inputs.trajectory == t,
                                  id: A11yID.carryTrajectory(t.rawValue)) { controller.setTrajectory(t) }
                        .accessibilityLabel("Trajectory, " + WedgeCarryCopy.trajectoryName(t).lowercased())
                }
            }
        }
    }

    // MARK: The result

    private func resultView(_ r: WedgeCarryCopy.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(r.main)
                    .font(Fonts.label(.subheadline, weight: .medium))
                    .foregroundStyle(r.mainWarn ? Theme.amber : Theme.textPrimary)
                if !r.sub.isEmpty {
                    Text(r.sub).font(.caption).foregroundStyle(r.subWarn ? Theme.amber : Theme.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(r.said)
            .accessibilityIdentifier(A11yID.carryResult)
            RowButton(title: WedgeCarryCopy.suggestAgain, id: A11yID.carryAgain, enabled: true) {
                controller.suggestCarryAgain()
            }
            Text(WedgeCarryCopy.caption).font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Calibration

    private var calibration: some View {
        let blocked = controller.carryCalibrationBlocked
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(WedgeCarryCopy.calibrationText(card.inputs.cal))
                    .font(Fonts.label(.subheadline, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(A11yID.carryCalibration)
                Spacer(minLength: 4)
                RowButton(title: "Calibrate", id: A11yID.carryCalibrate, enabled: !blocked) { calibrating = true }
                RowButton(title: "Reset", id: A11yID.carryCalibrationReset, enabled: card.inputs.cal != 1) {
                    controller.resetCarryCalibration()
                }
                .accessibilityLabel("Reset the carry calibration")
            }
            if blocked {
                Text(WedgeCarryCopy.calibrationBlock).font(.caption2).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier(A11yID.carryCalibrationNote)
            }
        }
    }
}

/// "What did it carry?": the golfer plays the swing on show, enters the carry, and the card sets its
/// one factor (`WedgeDistance.calibrate`). The result shows before it is applied.
private struct CarryCalibrationSheet: View {
    let controller: TempoController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var text = ""
    @State private var insist = false
    @FocusState private var focused: Bool

    private var result: WedgeDistance.Calibration? {
        CalibrationEntry.number(text, locale: locale).flatMap { controller.carryCalibration(carriedYd: $0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(WedgeCarryCopy.calibrationHow).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField(WedgeCarryCopy.calibrationAsk, text: $text)
                            .keyboardType(.decimalPad)
                            .focused($focused)
                            .font(Fonts.readout(20))
                            .accessibilityLabel("What did it carry, in yards")
                            .accessibilityIdentifier(A11yID.carryCalibrationField)
                        Text("yd").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                } footer: {
                    let message = WedgeCarryCopy.calibrationMessage(result, text: text, insist: insist)
                    if !message.isEmpty {
                        Text(message)
                            .foregroundStyle(result == nil || result?.clamped == true ? Theme.amber : Theme.textSecondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.backdrop.ignoresSafeArea())
            .navigationTitle(WedgeCarryCopy.calibrationAsk)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", action: apply).accessibilityIdentifier(A11yID.carryCalibrationApply)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func apply() {
        guard let yards = CalibrationEntry.number(text, locale: locale),
              controller.applyCarryCalibration(carriedYd: yards) != nil else {
            insist = true
            return
        }
        dismiss()
    }
}
