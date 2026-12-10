//
//  PowerCard.swift
//  OSSTempo
//
//  Turn the stick off and on, and optionally have it turn itself off after a while. Off is a dark
//  strip with Bluetooth still up, so the same button brings it back. The timer runs on the stick:
//  the countdown shown here mirrors it, and it still fires with the app closed.
//
//  Neither is part of a saved setup. Like the strip direction, this is about the stick in front
//  of the golfer rather than the stroke, which is why it has its own card.
//

import SwiftUI

struct PowerCard: View {

    /// Why the card can or cannot act on a stick.
    enum Availability {
        case available
        case disconnected      // no stick to turn off
        case unsupported       // firmware from before the off state and its timer
    }

    let isOff: Bool
    let availability: Availability
    let deadline: Date?                // when the running timer is due; nil = none running
    let pick: Int?                     // minutes chosen here for the running timer
    let onPower: (Bool) -> Void        // true = turn on
    let onPick: (Int) -> Void          // start this many minutes, or cancel if it is the one running
    let onCancel: () -> Void

    @State private var enteringCustom = false
    @State private var customText = ""

    private var usable: Bool { availability == .available }
    private var timerUsable: Bool { usable && !isOff }
    /// The running timer's duration when it is not one of the quick picks.
    private var customPick: Int? { pick.flatMap { AutoOff.quickPicks.contains($0) ? nil : $0 } }

    var body: some View {
        SectionCard("Power") {
            HStack(spacing: 12) {
                status
                Spacer(minLength: 8)
                powerButton
            }
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 10) {
                Text("Turn off after")
                    .font(Fonts.label(.subheadline, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AutoOff.quickPicks, id: \.self) { minutes in chip(minutes) }
                        customChip
                    }
                    .padding(.vertical, 1)                  // room for the selected chip's stroke
                }
                if timerUsable, deadline != nil { cancelButton }
            }
            .disabled(!timerUsable)
            .opacity(timerUsable ? 1 : 0.55)
            Text(note)
                .font(.caption2).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(A11yID.autoOffNote)
        }
        .alert("Turn off after", isPresented: $enteringCustom) {
            TextField("Minutes", text: $customText).keyboardType(.numberPad)
            Button("Start") {
                // `onPick` cancels when handed the running duration (a second tap on a chip).
                // Typing that duration again is not asking to cancel, so it is left running.
                if let minutes = AutoOff.customMinutes(from: customText), minutes != pick { onPick(minutes) }
                customText = ""
            }
            Button("Cancel", role: .cancel) { customText = "" }
        } message: {
            Text("How many minutes until the stick turns itself off? "
                 + "\(AutoOff.customRange.lowerBound) to \(AutoOff.customRange.upperBound).")
        }
    }

    // MARK: Status and toggle

    /// "On", "Off", or the countdown while a timer runs. The countdown redraws once a second from
    /// the deadline, so it needs no state of its own and cannot drift from it.
    @ViewBuilder private var status: some View {
        if usable, !isOff, let deadline {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let left = AutoOff.secondsLeft(until: deadline, now: timeline.date)
                statusText("Off in \(AutoOff.countdownText(secondsLeft: left))", color: Theme.amber)
                    .accessibilityLabel("Turns off in \(AutoOff.spokenText(secondsLeft: left))")
            }
        } else if usable {
            statusText(isOff ? "Off" : "On", color: isOff ? Theme.textSecondary : Theme.green)
                .accessibilityLabel(isOff ? "Stick is off" : "Stick is on")
        } else {
            statusText("Not available", color: Theme.textSecondary)
        }
    }

    private func statusText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Fonts.readout(20)).foregroundStyle(color).monospacedDigit()
            .accessibilityIdentifier(A11yID.powerStatus)
    }

    private var powerButton: some View {
        let accent = isOff ? Theme.green : Theme.textPrimary
        return Button { onPower(isOff) } label: {
            Label(isOff ? "Turn on" : "Turn off", systemImage: "power")
                .font(Fonts.label(.footnote, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(isOff ? Theme.green.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(isOff ? Theme.green : Theme.hairline, lineWidth: 1))
                .foregroundStyle(accent)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .opacity(usable ? 1 : 0.55)
        .accessibilityIdentifier(A11yID.powerToggle)
        .accessibilityLabel(isOff ? "Turn stick on" : "Turn stick off")
        .accessibilityHint(isOff ? "Returns to what the stick was doing before it was turned off"
                                 : "The strip goes dark. The stick stays connected.")
    }

    // MARK: Timer

    private func chip(_ minutes: Int) -> some View {
        let selected = timerUsable && deadline != nil && pick == minutes
        return Button { onPick(minutes) } label: { chipLabel("\(minutes) min", selected: selected) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(A11yID.autoOffPick(minutes))
            .accessibilityLabel("Turn off after \(minutes) minutes")
            .accessibilityHint(selected ? "Running. Double tap to cancel the timer." : "")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Any whole number of minutes. While a custom timer runs the chip shows it, and a tap cancels
    /// it like a quick pick; otherwise a tap asks for the duration.
    private var customChip: some View {
        let running = timerUsable && deadline != nil ? customPick : nil
        return Button {
            if let running { onPick(running) } else { enteringCustom = true }
        } label: {
            chipLabel(running.map { "\($0) min" } ?? "Custom", selected: running != nil)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(A11yID.autoOffCustom)
        .accessibilityLabel(running.map { "Turn off after \($0) minutes" } ?? "Turn off after a custom time")
        .accessibilityHint(running != nil ? "Running. Double tap to cancel the timer." : "")
        .accessibilityAddTraits(running != nil ? [.isSelected] : [])
    }

    private func chipLabel(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(Fonts.label(.footnote, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(selected ? Theme.amber.opacity(0.22) : Theme.card, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? Theme.amber : Theme.hairline, lineWidth: 1))
            .foregroundStyle(selected ? Theme.amber : Theme.textSecondary)
            .contentShape(.rect)
    }

    /// Shown whenever a timer runs, including one found already running on connect, which has no
    /// chip to tap.
    private var cancelButton: some View {
        Button(action: onCancel) {
            Text("Cancel timer")
                .font(Fonts.label(.footnote, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Theme.card, in: .rect(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.hairline, lineWidth: 1))
                .foregroundStyle(Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(A11yID.autoOffCancel)
    }

    private var note: String {
        switch availability {
        case .disconnected:
            return "Connect a stick to turn it off or set a timer."
        case .unsupported:
            return "This stick's firmware is older than this setting. Reflash it to turn the stick off from the app."
        case .available:
            return isOff ? "The stick is off: the strip is dark and it is still connected. Turn it on to set a timer."
                         : Param.autoOff.caption
        }
    }
}
