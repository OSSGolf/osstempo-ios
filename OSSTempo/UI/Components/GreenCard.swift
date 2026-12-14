//
//  GreenCard.swift
//  OSSTempo
//
//  The green every suggested backswing is for (osstempo plan "Putt model v2", 3.2 and 3.3): its
//  speed, the slope along the line and how far past the hole the putt is aimed, plus the golfer's
//  own calibration. Shown under the putt-length card in putt mode and on the Training setup screen.
//  App settings, not stick settings: every change goes through `TempoController.setGreen`, which
//  moves a length that follows the suggestion. Disabled while a drill runs, with the reason shown.
//  Same card and words as the web page's Green card.
//

import SwiftUI

/// The green's words, as the web page has them. Pure, so the copy is unit-tested.
nonisolated enum GreenCopy {

    /// The named green speeds: the Slow / Medium / Fast buttons.
    static let namedSpeeds: [(name: String, stimp: Double)] = [("Slow", 8), ("Medium", 10), ("Fast", 12)]

    static let speedCaption = "Not sure? Start on Medium. If putts with the suggested backswing run long, choose a faster green."
    static let slopeCaption = "Along the line of the putt. Break is not included."
    static let pastCaption = "Measured on a level green. Uphill the ball finishes a little closer, downhill a little further."
    static let drillReason = "Finish the drill first"

    /// "Slow", "Medium", "Fast", or nil off the named speeds.
    static func speedName(_ stimp: Double) -> String? { namedSpeeds.first { $0.stimp == stimp }?.name }

    /// "Stimp 10", "Stimp 10.5".
    static func stimpText(_ stimp: Double) -> String {
        stimp == stimp.rounded() ? "Stimp \(Int(stimp))" : "Stimp \(String(format: "%.1f", stimp))"
    }

    /// What VoiceOver says for the speed control's value: "Stimp 10, medium".
    static func spokenSpeed(_ stimp: Double) -> String {
        speedName(stimp).map { "\(stimpText(stimp)), \($0.lowercased())" } ?? stimpText(stimp)
    }

    /// "Level", "Uphill 2%", "Downhill 1%".
    static func slopeText(_ pct: Double) -> String {
        let n = Int(abs(pct))
        return pct == 0 ? "Level" : pct > 0 ? "Uphill \(n)%" : "Downhill \(n)%"
    }

    /// "At the hole", "6 in".
    static func pastText(_ inches: Double) -> String { inches == 0 ? "At the hole" : "\(Int(inches)) in" }

    /// The conditions that differ from the default green, for the status lines: "Stimp 12, downhill 2%",
    /// "6 in past", "At the hole". Empty on the default green. The calibration is not a condition.
    static func words(_ g: GreenConditions) -> String {
        let d = GreenConditions.default
        var parts: [String] = []
        if g.stimp != d.stimp { parts.append(stimpText(g.stimp)) }
        if g.slopePct != 0 { parts.append(slopeText(g.slopePct).lowercased()) }
        if g.pastIn != d.pastIn { parts.append(g.pastIn == 0 ? "at the hole" : "\(Int(g.pastIn)) in past") }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The inline note under the slope when the green is steep downhill for the suggestion, or nil.
    /// The flag and its limit depend on the green alone, so any putt will do for them.
    static func steepText(_ green: GreenConditions) -> String? {
        let s = PuttDistance.suggest(feet: 5, downswingMs: Profile.puttDefault.downswingMs, release: 0, green: green)
        guard s.steep else { return nil }
        return "Steep for this green: past \(String(format: "%.1f", s.steepLimitPct))% downhill the suggested "
            + "length is less reliable. Treat it as a guide."
    }

    /// Why Calibrate is unavailable, in the web page's words.
    static func reason(_ block: TempoController.CalibrationBlock) -> String {
        switch block {
        case .drillRunning: return drillReason
        case .notSuggested: return "Calibration uses the suggested length"
        case .tooShort:     return "Pick 10 ft to calibrate"
        case .notLevel:     return "Set the slope to Level to calibrate"
        }
    }

    /// "Your stroke: matches the model", "Your stroke: +8% backswing", "Your stroke: −8% backswing".
    /// Rounded half up, as the web page's `Math.round`.
    static func calibrationText(_ cal: Double) -> String {
        let pct = Int(((cal - 1) * 100 + 0.5).rounded(.down))
        if pct == 0 { return "Your stroke: matches the model" }
        return "Your stroke: \(pct > 0 ? "+" : "\u{2212}")\(abs(pct))% backswing"
    }
}

struct GreenCard: View {
    let controller: TempoController

    @State private var calibrating = false

    private var green: GreenConditions { controller.green }
    private var isDrillActive: Bool { controller.isDrillActive }

    var body: some View {
        SectionCard("Green") {
            if isDrillActive {
                Label(GreenCopy.drillReason, systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(Theme.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(GreenCopy.drillReason)
                    .accessibilityIdentifier(A11yID.greenDrillNote)
            }
            VStack(alignment: .leading, spacing: 14) {
                speed
                Divider().overlay(Theme.hairline)
                slope
                Divider().overlay(Theme.hairline)
                past
                Divider().overlay(Theme.hairline)
                calibration
            }
            .disabled(isDrillActive)
            .opacity(isDrillActive ? 0.55 : 1)
        }
        .accessibilityIdentifier(A11yID.greenCard)
        .sheet(isPresented: $calibrating) { CalibrationSheet(controller: controller) }
    }

    // MARK: Your stroke (calibration)

    /// The calibration in words, Calibrate and Reset, and why Calibrate is unavailable when it is
    /// (except during a drill: the card already says so).
    private var calibration: some View {
        let block = controller.calibrationBlock
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(GreenCopy.calibrationText(green.cal))
                    .font(Fonts.label(.subheadline, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(A11yID.greenCalibration)
                Spacer(minLength: 4)
                rowButton("Calibrate", id: A11yID.greenCalibrate, enabled: block == nil) { calibrating = true }
                rowButton("Reset", id: A11yID.greenCalibrationReset, enabled: green.cal != GreenConditions.default.cal) {
                    guard !isDrillActive else { return }
                    controller.resetCalibration()
                }
                .accessibilityLabel("Reset the calibration")
            }
            if let block, block != .drillRunning {
                caption(GreenCopy.reason(block))
                    .accessibilityIdentifier(A11yID.greenCalibrationNote)
            }
        }
    }

    private func rowButton(_ title: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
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

    private func change(_ edit: (inout GreenConditions) -> Void) {
        guard !isDrillActive else { return }
        var g = green
        edit(&g)
        controller.setGreen(g)
    }

    // MARK: Green speed

    private var speed: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Green speed")
            HStack(spacing: 8) {
                ForEach(GreenCopy.namedSpeeds, id: \.name) { named in
                    segment(named.name, selected: green.stimp == named.stimp, id: A11yID.greenSpeed(named.name)) {
                        change { $0.stimp = named.stimp }
                    }
                }
            }
            GreenStepper(text: GreenCopy.stimpText(green.stimp), title: "Green speed",
                         spokenValue: GreenCopy.spokenSpeed(green.stimp),
                         decrementLabel: "Slower green", incrementLabel: "Faster green",
                         canDecrement: green.stimp > GreenConditions.stimpRange.lowerBound,
                         canIncrement: green.stimp < GreenConditions.stimpRange.upperBound,
                         id: A11yID.greenSpeedStepper,
                         onStep: { up in change { $0.stimp += up ? 0.5 : -0.5 } })
            caption(GreenCopy.speedCaption)
        }
    }

    // MARK: Uphill or downhill

    private var slope: some View {
        let steep = GreenCopy.steepText(green)
        return VStack(alignment: .leading, spacing: 8) {
            title("Uphill or downhill")
            GreenStepper(text: GreenCopy.slopeText(green.slopePct), title: "Uphill or downhill",
                         spokenValue: [GreenCopy.slopeText(green.slopePct), steep].compactMap { $0 }.joined(separator: ". "),
                         decrementLabel: "More downhill", incrementLabel: "More uphill",
                         canDecrement: green.slopePct > GreenConditions.slopeRange.lowerBound,
                         canIncrement: green.slopePct < GreenConditions.slopeRange.upperBound,
                         id: A11yID.greenSlope,
                         onStep: { up in change { $0.slopePct += up ? 1 : -1 } })
            caption(GreenCopy.slopeCaption)
            if let steep {
                Text(steep)
                    .font(.caption).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)                  // spoken with the slope's value
            }
        }
    }

    // MARK: Roll past the hole

    private var past: some View {
        let choices = GreenConditions.pastChoices
        let index = choices.firstIndex(of: green.pastIn) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            title("Roll past the hole")
            HStack(spacing: 8) {
                ForEach(choices, id: \.self) { inches in
                    segment(GreenCopy.pastText(inches), selected: green.pastIn == inches, id: nil) {
                        change { $0.pastIn = inches }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Roll past the hole")
            .accessibilityValue(GreenCopy.pastText(green.pastIn))
            .accessibilityAdjustableAction { direction in
                let next = direction == .increment ? index + 1 : index - 1
                guard choices.indices.contains(next) else { return }
                change { $0.pastIn = choices[next] }
            }
            .accessibilityIdentifier(A11yID.greenPast)
            caption(GreenCopy.pastCaption)
        }
    }

    // MARK: Pieces

    private func title(_ text: String) -> some View {
        Text(text).font(Fonts.label(.subheadline, weight: .medium)).foregroundStyle(Theme.textPrimary)
            .accessibilityHidden(true)                          // each control carries its own name
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One of the card's own segmented buttons (not a system picker: a green speed off the named
    /// ones selects none of them).
    private func segment(_ label: String, selected: Bool, id: String?, action: @escaping () -> Void) -> some View {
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

/// − readout +, in steps, as one adjustable element for VoiceOver ("Green speed, Stimp 10, medium").
/// A tap commits one step: the controller writes only when the backswing's LED count changes.
private struct GreenStepper: View {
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
