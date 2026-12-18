//
//  TrainingView.swift
//  OSSTempo
//
//  The Training tab: pick or build a drill of putts at set distances (each with its tempo), start
//  it, and follow it while it runs. The drill itself lives in DrillRunner; this is only what the golfer sees. Same
//  feature as the web page's Training tab: the drill never stops to be tapped, calls out each new
//  distance, and shows the next putt's Set point on the strip between putts.
//

import SwiftUI

struct TrainingView: View {
    let controller: TempoController
    let drills: DrillRunner

    @State private var showConnection = false

    private var state: AppState { controller.state }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    strip
                    if let run = drills.run {
                        RunCard(drills: drills, run: run, greenWords: GreenCopy.words(controller.green))
                    } else {
                        setup
                        GreenCard(controller: controller)    // drills use the green; locked while one runs
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .navigationTitle("Training")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionChip(connection: state.connection, setDisplay: state.setDisplay) { showConnection = true }
                }
            }
            .background(Theme.backdrop.ignoresSafeArea())
            .navigationDestination(for: String.self) { _ in DrillEditorView(drills: drills) }
        }
        .sheet(isPresented: $showConnection) { ConnectionSheet(controller: controller) }
    }

    // MARK: Strip

    /// The stick as drawn on screen. Watch-only here: each putt sets the backswing, so a drag would
    /// be overwritten by the next one.
    private var strip: some View {
        var s = state.playedSettings
        s.mode = .putt
        return SectionCard {
            StripView(settings: s, control: state.control, reachDragActive: false,
                      onReachBegin: {}, onReachChange: { _ in }, onReachEnd: {}, onReachAdjust: { _ in },
                      railsLit: s.global.railsLit != 0,
                      tailLeds: state.unsupportedParams.contains(.tail) ? StripGeometry.legacyTailLeds : s.global.tailLen,
                      flipped: state.flip != 0,
                      stickCount: state.displayedStickCount)
                .allowsHitTesting(false)
        }
    }

    // MARK: Setup

    private var setup: some View {
        let drill = drills.library.current
        let minutes = max(1, Int((drills.estimatedDuration(of: drill) / 60).rounded()))
        return SectionCard("Drill") {
            DrillPicker(drills: drills)
            Text("**\(drill.puttCount) putts**: \(drill.summary) · about \(minutes) min")
                .font(Fonts.label(.footnote, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier(A11yID.drillSummary)
            Text(drills.backswingLine(of: drill))
                .font(Fonts.label(.footnote, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(A11yID.drillBackswing)
            if let notice = state.notice(in: .putt) { KinematicsNotice(text: notice) }   // drills are putts
            Button { drills.start() } label: {
                Label("Start drill", systemImage: "play.fill")
                    .font(Fonts.label(.headline, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.green)
            .foregroundStyle(Theme.base)
            .accessibilityIdentifier(A11yID.drillStart)
            NavigationLink(value: "edit") {
                Label("Edit drill", systemImage: "slider.horizontal.3")
                    .font(Fonts.label(.subheadline))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier(A11yID.drillEdit)
            Text(state.isConnectedPhase
                 ? "Each putt is one stroke with the backswing for its distance. The time between putts is the Rest gap in Practice settings."
                 : "No trainer connected: the drill runs on the strip above. Connect one to run it on the stick.")
                .font(Fonts.label(.caption, weight: .regular))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

// MARK: - Drill picker

/// A menu of the built-in and saved drills, labelled with the drill on screen.
private struct DrillPicker: View {
    let drills: DrillRunner

    private var label: String {
        let lib = drills.library
        switch lib.pick {
        case .builtIn(let i): return Drill.builtIn[i].name
        case .saved(let i):   return lib.saved[i].name
        case .edited:         return "\(lib.current.name.isEmpty ? "Your drill" : lib.current.name) (edited, not saved)"
        }
    }

    var body: some View {
        Menu {
            Section("Built in") {
                ForEach(Drill.builtIn.indices, id: \.self) { i in
                    Button(Drill.builtIn[i].name) { drills.pick(.builtIn(i)) }
                }
            }
            if !drills.library.saved.isEmpty {
                Section("Saved") {
                    ForEach(drills.library.saved.indices, id: \.self) { i in
                        Button(drills.library.saved[i].name) { drills.pick(.saved(i)) }
                    }
                }
            }
        } label: {
            HStack {
                Text(label).font(Fonts.label(.body, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").foregroundStyle(Theme.textSecondary)
            }
            .padding(12)
            .background(Theme.card, in: .rect(cornerRadius: 12))
        }
        .accessibilityIdentifier(A11yID.drillPicker)
    }
}

// MARK: - Running drill

private struct RunCard: View {
    let drills: DrillRunner
    let run: DrillRunner.Run
    /// The green's conditions that differ from the default ("Stimp 12, downhill 2%"), or empty.
    let greenWords: String

    private var putt: DrillPutt { run.putt }
    private var done: Bool { run.phase == .done }

    var body: some View {
        SectionCard("Drill") {
            HStack(alignment: .lastTextBaseline) {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(feetNumber).font(Fonts.title(76))
                    Text("ft").font(Fonts.readoutRegular(16)).foregroundStyle(Theme.textSecondary)
                }
                .foregroundStyle(run.phase == .move ? Theme.amber : Theme.textPrimary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(A11yID.drillRunFeet)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(puttLine).font(Fonts.readout(15)).foregroundStyle(Theme.textPrimary)
                        .accessibilityIdentifier(A11yID.drillRunPutt)
                    Text(whereLine).font(Fonts.readoutRegular(12)).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier(A11yID.drillRunWhere)
                }
            }
            if !done {
                Text(keepingNumbersTogether(run.tempoLabel))
                    .font(Fonts.readoutRegular(13))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .accessibilityLabel("Tempo: \(run.tempoLabel)")
                    .accessibilityIdentifier(A11yID.drillRunTempo)
                if !greenWords.isEmpty {
                    Text(greenWords)
                        .font(Fonts.readoutRegular(13))
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityLabel("Green: \(greenWords)")
                }
            }
            ProgressView(value: run.progress).tint(Theme.green)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                Text(status(at: context.date))
                    .font(Fonts.readoutRegular(13))
                    .foregroundStyle(Theme.amber)
                    .accessibilityIdentifier(A11yID.drillRunStatus)
            }
            HStack(spacing: 10) {
                if !done {
                    Button(run.phase == .paused ? "Resume" : "Pause") {
                        run.phase == .paused ? drills.resume() : drills.pause()
                    }
                    .accessibilityIdentifier(A11yID.drillPause)
                    Button("Skip putt") { drills.skip() }
                        .accessibilityIdentifier(A11yID.drillSkip)
                }
                Spacer()
                Button(done ? "Close" : "End drill", role: done ? nil : .destructive) { drills.end() }
                    .accessibilityIdentifier(A11yID.drillEnd)
            }
            .buttonStyle(.bordered)
            .font(Fonts.label(.subheadline, weight: .semibold))
        }
    }

    private var feetNumber: String {
        putt.feet == putt.feet.rounded() ? "\(Int(putt.feet))" : String(format: "%.1f", putt.feet)
    }

    private var puttLine: String {
        if done { return "\(run.hit) putts" }
        return run.drill.shuffle ? "Putt \(putt.inRound + 1) of \(putt.roundLength)" : "Putt \(putt.rep + 1) of \(putt.reps)"
    }

    private var whereLine: String {
        if done { return run.skipped > 0 ? "\(run.skipped) skipped" : "all played" }
        if run.drill.shuffle { return "Round \(putt.round + 1) of \(run.drill.rounds) · shuffled" }
        let set = "Set \(putt.set + 1) of \(run.drill.sets.count)"
        return run.drill.rounds > 1 ? "\(set) · Round \(putt.round + 1) of \(run.drill.rounds)" : set
    }

    private func status(at date: Date) -> String {
        let left = max(0, Int((run.phaseEndsAt?.timeIntervalSince(date) ?? 0).rounded(.up)))
        switch run.phase {
        case .gap:    return "Next putt in \(left) s"
        case .move:   return "Move to \(PuttDistance.label(feet: putt.feet)) · first putt in \(left) s"
        case .stroke: return "Putt: follow the light"
        case .paused:
            switch run.pauseReason {
            case .userTransport: return "Paused: the stick was taken over"
            case .stickOff:      return "Paused: the stick turned off"
            case .linkLost:      return "Paused: the stick disconnected"
            case nil:            return "Paused"
            }
        case .done:
            let secs = Int(((run.endedAt ?? date).timeIntervalSince(run.startedAt)).rounded())
            return "Drill complete in \(secs / 60):\(String(format: "%02d", secs % 60))"
        }
    }
}

// MARK: - Editor

struct DrillEditorView: View {
    let drills: DrillRunner

    @State private var name = ""
    @State private var message: String?

    private var drill: Drill { drills.library.current }

    var body: some View {
        Form {
            Section {
                ForEach(drill.sets.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 14) {    // a stepper is taller than its label
                        Stepper(value: feetBinding(i), in: PuttDistance.feetRange, step: 0.5) {
                            Text(PuttDistance.label(feet: drill.sets[i].feet)).font(Fonts.readout(16))
                        }
                        Stepper(value: repsBinding(i), in: Drill.repsRange) {
                            Text("\(drill.sets[i].reps) putts").font(Fonts.label(.subheadline, weight: .regular))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        rowTempo(i)
                    }
                    .padding(.vertical, 6)
                    .deleteDisabled(drill.sets.count == 1)
                }
                .onDelete { offsets in drills.edit { $0.sets.remove(atOffsets: offsets) } }
                .onMove { from, to in drills.edit { $0.sets.move(fromOffsets: from, toOffset: to) } }
                Button("Add distance", systemImage: "plus") {
                    drills.edit { d in
                        let last = d.sets.last ?? DrillSet(feet: 3, reps: 10)
                        d.sets.append(DrillSet(feet: min(PuttDistance.feetRange.upperBound, last.feet + 5),
                                               reps: last.reps, tempo: last.tempo))
                    }
                }
                .disabled(drill.sets.count >= Drill.maxSets)
                .accessibilityIdentifier(A11yID.drillAddSet)
                Menu {
                    DrillTempoMenuItems(selected: everyRowTempo, mine: drills.ownTempo) { t in
                        drills.edit { d in for j in d.sets.indices { d.sets[j].tempo = t } }
                    }
                } label: {
                    Label("Set every distance to\u{2026}", systemImage: "timer")
                }
                .accessibilityLabel("Set every distance's tempo")
                .accessibilityIdentifier(A11yID.drillSetAllTempo)
            } header: { Text("Distances, in order") } footer: {
                Text("Each putt plays its distance's tempo, with the suggested backswing for that tempo on the green set in Training. Drills always use the suggestion, never a length you saved. My tempo is your own putt setup when the drill starts.")
            }

            Section {
                Stepper(value: Binding(get: { drill.rounds }, set: { v in drills.edit { $0.rounds = v } }),
                        in: Drill.roundsRange) {
                    Text("Rounds: \(drill.rounds)")
                }
                .accessibilityIdentifier(A11yID.drillRounds)
                Toggle(isOn: Binding(get: { drill.shuffle }, set: { v in drills.edit { $0.shuffle = v } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Shuffle")
                        Text("Mix each round's putts into a random order, more like the course.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                Picker("At a new distance", selection: Binding(get: { drill.breakSeconds },
                                                               set: { v in drills.edit { $0.breakSeconds = v } })) {
                    ForEach(Drill.breakChoices, id: \.self) { s in
                        Text(s == 0 ? "Go straight on" : "Allow \(s) s more").tag(s)
                    }
                }
            } footer: {
                Text("The drill never stops to be tapped. Between putts it waits the Rest gap; at a new distance, that plus the time chosen here.")
            }

            Section {
                Toggle(isOn: Binding(get: { drills.library.speak }, set: { drills.setSpeak($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Call out distances")
                        Text("Says each new distance aloud, so you need not look.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
            }

            Section {
                TextField("Drill name", text: $name)
                    .accessibilityIdentifier(A11yID.drillName)
                Button("Save") { save() }
                    .accessibilityIdentifier(A11yID.drillSave)
                if drills.library.canDeleteCurrent {
                    Button("Delete saved drill", role: .destructive) {
                        drills.deleteCurrent()
                        message = "Deleted. Save brings it back."
                    }
                    .accessibilityIdentifier(A11yID.drillDelete)
                }
            } header: { Text("Save") } footer: {
                if let message { Text(message) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop.ignoresSafeArea())
        .navigationTitle("Edit drill")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { name = drill.name }
    }

    /// A distance's tempo: a compact line that is itself the menu.
    private func rowTempo(_ i: Int) -> some View {
        let set = drill.sets[i]
        let label = set.tempo.editorLabel(feet: set.feet, mine: drills.ownTempo)
        return Menu {
            DrillTempoMenuItems(selected: set.tempo, mine: drills.ownTempo) { t in
                drills.edit { if $0.sets.indices.contains(i) { $0.sets[i].tempo = t } }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Tempo:")
                    .font(Fonts.label(.subheadline, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                Text(keepingNumbersTogether(label))
                    .font(Fonts.readoutRegular(13))
                    .monospacedDigit()
                    .foregroundStyle(Theme.green)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)                   // its own tap target, not the whole row's
        .accessibilityLabel("Tempo for \(PuttDistance.label(feet: set.feet))")
        .accessibilityValue(label)
        .accessibilityIdentifier(A11yID.drillRowTempo(i))
    }

    /// The tempo every distance shares, if they all share one: ticked in "Set every distance to…".
    private var everyRowTempo: DrillTempo? {
        let tempos = Set(drill.sets.map(\.tempo))
        return tempos.count == 1 ? tempos.first : nil
    }

    private func feetBinding(_ i: Int) -> Binding<Double> {
        Binding(get: { drills.library.current.sets.indices.contains(i) ? drills.library.current.sets[i].feet : 3 },
                set: { v in drills.edit { if $0.sets.indices.contains(i) { $0.sets[i].feet = v } } })
    }

    private func repsBinding(_ i: Int) -> Binding<Int> {
        Binding(get: { drills.library.current.sets.indices.contains(i) ? drills.library.current.sets[i].reps : 1 },
                set: { v in drills.edit { if $0.sets.indices.contains(i) { $0.sets[i].reps = v } } })
    }

    private func save() {
        do throws(DrillLibrary.SaveError) {
            try drills.saveCurrent(as: name)
            name = drills.library.current.name
            message = "Saved as \u{201C}\(name)\u{201D}."
        } catch {
            switch error {
            case .emptyName:   message = "Name the drill to save it."
            case .builtInName: message = "That name belongs to a built-in drill. Pick another."
            }
        }
    }
}

// MARK: - Drill tempo menu

/// A drill tempo menu's entries, in order: Auto, My tempo with its live numbers, then the putt pro
/// tempos in their Practice sections. `selected` is ticked.
private struct DrillTempoMenuItems: View {
    let selected: DrillTempo?
    let mine: DrillStrokeTempo
    let pick: (DrillTempo) -> Void

    var body: some View {
        Section {
            item(.auto, DrillTempo.autoMenuTitle, detail: DrillTempo.autoMenuDetail)
            item(.mine, DrillTempo.mineLabel(mine))
        }
        ForEach(ProTempo.sections(for: .putt), id: \.self) { section in
            Section(section.title) {
                ForEach(section.entries) { p in item(.preset(p), p.label) }
            }
        }
    }

    /// A menu row; `detail` shows as its subtitle.
    private func item(_ tempo: DrillTempo, _ title: String, detail: String? = nil) -> some View {
        Button { pick(tempo) } label: {
            if tempo == selected {
                Label {
                    Text(title)
                    if let detail { Text(detail) }
                } icon: { Image(systemName: "checkmark") }
            } else {
                Text(title)
                if let detail { Text(detail) }
            }
        }
    }
}

/// "475 / 300 ms" with no-break spaces, so a wrapping tempo line breaks between the name and its
/// numbers rather than inside them. Display only: identifiers and accessibility use the plain text.
private func keepingNumbersTogether(_ label: String) -> String {
    label.replacingOccurrences(of: " / ", with: "\u{00A0}/\u{00A0}")
        .replacingOccurrences(of: " ms", with: "\u{00A0}ms")
}
