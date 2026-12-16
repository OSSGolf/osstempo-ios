//
//  WedgeShotTests.swift
//  OSSTempoTests
//
//  The Wedge shot (mode 2, docs/swing-model.md): how the stick's two mode characteristics are read,
//  how a Wedge configuration is stored, the Wedge presets and words, and the controller on a stick
//  with …001a, on one without it and on one seen through a stale cache.
//

import Testing
import Foundation
@testable import OSSTempo

// MARK: - Reading the mode

@Suite struct WedgeShotReducerTests {

    private func connected(lacking: Set<Param> = []) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: nil)
        s.connection = .connected
        if !lacking.isEmpty { s = AppReducer.reduce(s, .ble(.paramsUnsupported(lacking))).0 }
        return s
    }

    private func read(_ s: AppState, _ values: [(Param, Int)]) -> AppState {
        values.reduce(s) { AppReducer.reduce($0, .ble(.value($1.0, $1.1))).0 }
    }

    /// A current stick is read `000a` then `001a`: the exact value wins, and a late `000a` of 1 (the
    /// legacy view of a Wedge shot) never turns the Wedge shot into a full swing.
    @Test func theShotIsTheExactModeAndTheLegacyViewAgreesWithIt() {
        let s = connected()
        #expect(read(s, [(.mode, 1), (.shot, 2)]).settings.mode == .wedge)
        #expect(read(s, [(.mode, 1), (.shot, 2), (.mode, 1)]).settings.mode == .wedge)
        #expect(read(s, [(.mode, 1), (.shot, 1)]).settings.mode == .full)
        #expect(read(s, [(.shot, 2), (.mode, 0)]).settings.mode == .putt, "a 000a that disagrees is news")
        #expect(read(s, [(.shot, 0)]).settings.mode == .putt)
    }

    /// A stick without `001a` has two modes: its `000a` is the whole story, and 1 is the full swing.
    @Test func aStickWithoutTheShotReadsTheLegacyModeAsTheMode() {
        let old = connected(lacking: [.shot])
        var inWedge = old
        inWedge.settings.mode = .wedge                          // say the preview was left in the Wedge shot
        #expect(read(inWedge, [(.mode, 1)]).settings.mode == .full)
        #expect(read(old, [(.mode, 0)]).settings.mode == .putt)
        #expect(!old.wedgeAvailable && old.wedgeReason == AppState.wedgeUnsupportedReason)
    }

    @Test func eachModeWritesItsLegacyValueAndItsShot() {
        #expect(Mode.allCases.map(\.legacyValue) == [0, 1, 1])
        #expect(Mode.allCases.map(\.isSwing) == [false, true, true])
        var s = TempoSettings(mode: .wedge)
        let read = { (p: Param) in s.value(for: p, control: .idle, flip: 0, autoOff: 0) }
        #expect(read(.mode) == 1 && read(.shot) == 2)
        s.apply(0, for: .shot)                                  // the mode is set by the reducer, never applied
        #expect(s.mode == .wedge)
        #expect(Profile.default(for: .wedge) == .wedgeDefault)
        #expect(TempoSettings.default.profiles[Int(Mode.wedge.rawValue)] == .wedgeDefault)
    }

    /// The Wedge default is the 51 yd pitch: 630 / 270 ms, 156 degrees, release 0.
    @Test func theWedgeDefaultIsThe51YardPitch() throws {
        let p = Profile.wedgeDefault
        #expect([p.backswingMs, p.downswingMs, p.topHoldMs, p.swingDeg, p.release] as [Int] == [630, 270, 0, 156, 0])
        let v = try #require(try FullVectors.vectors().presets.first { $0.mode == 2 && $0.id == ProTempo.pitch51.id })
        #expect([v.backswingMs, v.downswingMs, v.topHoldMs, v.swingDeg, v.release] as [Int]
                == [p.backswingMs, p.downswingMs, p.topHoldMs, p.swingDeg, p.release])
        #expect(StrokeKinematics.followDurationMs(p, mode: .wedge, throughMode: StrokeKinematics.throughPendulum)
                == v.followDurMeasured)
    }
}

// MARK: - Storing a Wedge configuration

@Suite struct WedgeConfigurationCodingTests {

    private func json(_ c: Configuration) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: try JSONEncoder().encode(c)) as? [String: Any])
    }

    /// The shape an older build decodes: two modes, no `shot`.
    private struct OlderBuild: Decodable {
        enum TwoModes: UInt8, Decodable { case putt = 0, full = 1 }
        let name: String
        let mode: TwoModes
    }

    @Test func aWedgeShotStoresTheLegacyModeAndItsShot() throws {
        let wedge = Configuration.makeDefault(mode: .wedge, name: "Wedge", sortIndex: 1)
        let object = try json(wedge)
        #expect(object["mode"] as? Int == 1 && object["shot"] as? Int == 2)
        #expect(try JSONDecoder().decode(Configuration.self, from: try JSONEncoder().encode(wedge)) == wedge)
    }

    @Test func puttAndFullSwingStoreExactlyAsBefore() throws {
        for mode in [Mode.putt, .full] {
            let object = try json(Configuration.makeDefault(mode: mode, name: "x", sortIndex: 0))
            #expect(object["mode"] as? Int == Int(mode.rawValue) && object["shot"] == nil, "\(mode)")
            #expect(Set(object.keys) == ["id", "name", "mode", "profile", "global", "sortIndex"])
        }
    }

    /// An older build reads a library holding a Wedge shot, seeing it as a full swing.
    @Test func anOlderBuildStillReadsTheLibrary() throws {
        let library = [Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 0),
                       Configuration.makeDefault(mode: .wedge, name: "Wedge", sortIndex: 1)]
        let old = try JSONDecoder().decode([OlderBuild].self, from: try JSONEncoder().encode(library))
        #expect(old.map(\.mode) == [.putt, .full])
    }

    /// A library from before the Wedge shot (no `shot` key) decodes as it was written.
    @Test func aStoredFullSwingWithoutAShotIsAFullSwing() throws {
        var object = try json(Configuration.makeDefault(mode: .wedge, name: "Wedge", sortIndex: 0))
        object["shot"] = nil
        let back = try JSONDecoder().decode(Configuration.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(back.mode == .full)
    }
}

// MARK: - The Wedge presets

@Suite struct WedgePresetTests {

    @Test func theListIsTheWebPagesByCarry() {
        #expect(ProTempo.sections(for: .wedge).map(\.title)
                == ["Wedge shots by carry (times measured unless marked, lengths estimated)"])
        #expect(ProTempo.entries(for: .wedge).map(\.label) == [
            "Chip · 1 yd · 650 / 290 ms", "Chip · 2 yd · 660 / 290 ms", "Chip · 4 yd · 700 / 300 ms",
            "Chip · 9 yd · 730 / 310 ms", "Pitch · 30 yd · 650 / 280 ms", "Pitch · 51 yd · 630 / 270 ms",
            "Pitch · 72 yd · 660 / 270 ms", "Sand wedge · 100 yd (extrapolated) · 733 / 268 ms",
            "Elite · pitching wedge · 777 / 266 ms",
        ])
        #expect(ProTempo.entries(for: .wedge).map(\.loftDeg) == [56, 56, 56, 56, 56, 56, 56, 56, 46])
        #expect(ProTempo.entries(for: .wedge).filter { $0.estimateNote != nil } == [.eliteWedgeShot])
    }

    /// Every Wedge entry plays the firmware's numbers for it, in the firmware's order.
    @Test func theWedgeEntriesAreTheFirmwaresPresets() throws {
        let shared = try FullVectors.vectors().presets.filter { $0.mode == 2 }
        #expect(ProTempo.entries(for: .wedge).map(\.id) == shared.map(\.id))
        for (t, v) in zip(ProTempo.entries(for: .wedge), shared) {
            #expect([t.backswingMs, t.downswingMs, t.topHoldMs, t.swingDeg, t.release] as [Int]
                    == [v.backswingMs, v.downswingMs, v.topHoldMs, v.swingDeg, v.release], "\(v.id)")
        }
    }

    /// The Wedge shot's elite entry is the full swing's pitching wedge, played as a Wedge shot.
    @Test func theEliteWedgeShotPlaysTheFullSwingsPitchingWedge() {
        let a = ProTempo.eliteWedgeShot, b = ProTempo.eliteWedge
        #expect([a.backswingMs, a.downswingMs, a.topHoldMs, a.swingDeg, a.release] as [Int]
                == [b.backswingMs, b.downswingMs, b.topHoldMs, b.swingDeg, b.release])
        #expect(a.mode == .wedge && b.mode == .full)
    }

    @Test func idsAreUniqueAndEachModeMatchesOnlyItsOwnList() {
        #expect(Set(ProTempo.allCases.map(\.id)).count == ProTempo.allCases.count)
        var s = TempoSettings(mode: .wedge)
        s.active = Profile.wedgeDefault
        #expect(ProTempo.matching(s) == .pitch51)
        s.mode = .full
        s.active = Profile.wedgeDefault
        #expect(ProTempo.matching(s) == nil, "a full swing on the Wedge default numbers is Custom")
    }

    @Test func theCaptionNamesTheStudiesInYards() {
        let caption = ProTempo.sourceCaption(for: .wedge)
        #expect(caption.hasPrefix("Every entry sets the swing length, the release and the carry card's loft."))
        #expect(caption.contains("Kim 2007") && caption.contains("You & Lee 2016") && caption.contains("Madrid 2020"))
        #expect(!caption.contains(" m ") && !caption.contains("metre"))
    }
}

// MARK: - The Wedge shot's words

@MainActor
@Suite struct WedgeCopyTests {

    @Test func theFinishIsTheWedgeFinish() {
        #expect(ThroughStyle.pendulum.title(in: .wedge) == "Wedge finish")
        #expect(ThroughStyle.pendulum.title(in: .full) == "Measured finish")
        #expect(ThroughStyle.pendulum.title(in: .putt) == "Pendulum")
        #expect(ThroughStyle.constant.title(in: .wedge) == "Constant speed")
        #expect(ThroughStyle.swingPickerHint(.wedge)
                == "After the ball: the wedge finish, or constant speed. The stroke is the same up to impact.")
        #expect(ThroughStyle.pickerHint(mode: .wedge) == ThroughStyle.swingPickerHint(.wedge))
        let finish = "Slows as the club meets the ball, then carries on as far as the backswing went and holds there. "
            + "The time after impact is set from a 5-iron study of skilled amateurs and adjusted for how much speed "
            + "a wedge keeps through the ball (a model); at the Wedge default it is 112 ms."
        #expect(ThroughStyle.pendulum.caption(in: .wedge) == finish)
        #expect(ThroughStyle.tour.caption(in: .wedge) == finish)
        #expect(ThroughStyle.constant.caption(in: .wedge) == ThroughStyle.constant.caption(in: .full))
        var s = TempoSettings(mode: .wedge)
        s.global.throughMode = StrokeKinematics.throughTour
        #expect(ThroughStyle.pickerCaption(s) == ThroughStyle.swingPickerHint(.wedge) + " " + finish)
    }

    @Test func theWedgeShotHasItsOwnSwingLengthReleaseAndScaleWords() {
        #expect(Param.swingDeg.caption(in: .wedge)
                == "How far the club turns back: 90 is the shaft parallel to the ground, 180 the shaft pointing up. "
                + "The default, 156, is the 51 yd pitch, estimated from ball flight (a model, not a measurement).")
        #expect(Param.release.caption(in: .wedge) == Param.release.caption
                + " No study has measured it for a chip or a pitch: the wedge presets and the carry card use 0 up to "
                + "the 72 yd pitch and rise to 100 at a full swing (a model choice).")
        #expect(Param.release.caption(in: .full) == Param.release.caption)
        #expect(Param.release.endLabels(in: .wedge)?.1 == "Elite swing")
        #expect(Param.release.endLabels(in: .full)?.1 == "Elite full swing")
        #expect(StripFrame.scaleLine(.wedge) == "Wedge shots are drawn to scale, about half of life size.")
        #expect(VisualizerModel.modeName(.wedge) == "Wedge")
    }
}

// MARK: - The controller

@MainActor
@Suite(.timeLimit(.minutes(1))) struct WedgeShotControllerTests {

    private func make(_ scenario: FakeTransport.Scenario, store: FakeConfigurationStore = FakeConfigurationStore(),
                      activeID: UUID? = nil) -> (TempoController, FakeTransport, FakeConfigurationStore) {
        let fake = FakeTransport(scenario: scenario)
        let scheduler = ManualScheduler()
        let suite = "wedge-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        if let activeID { defaults.set(activeID.uuidString, forKey: TempoController.Keys.activeConfigID) }
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: store, testMode: true, now: { scheduler.date })
        return (c, fake, store)
    }

    private func connected(_ scenario: FakeTransport.Scenario = .normal,
                           store: FakeConfigurationStore = FakeConfigurationStore(),
                           activeID: UUID? = nil) async -> (TempoController, FakeTransport) {
        let (c, fake, _) = make(scenario, store: store, activeID: activeID)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        await TestSync.drainReadBack(c)
        return (c, fake)
    }

    /// Into the Wedge shot, waiting for the stick's read-back of it to land (the stick's own aim
    /// moment marks it).
    private func inWedge(_ c: TempoController, _ fake: FakeTransport) async {
        fake.setStored(.aim2When, 2, for: .wedge)
        c.setMode(.wedge)
        await TestSync.drain(c) { c.state.settings.active.aim2When == 2 && c.state.pending.isEmpty }
    }

    private func trace(_ fake: FakeTransport, from: Int) -> [String] {
        fake.receivedCommands.dropFirst(from).compactMap { if case .write(let p, let v, _) = $0 { return "\(p):\(v)" }; return nil }
    }

    @Test func aStickLeftInTheWedgeShotConnectsInIt() async throws {
        let (c, _) = await connected(.bootWedge)
        #expect(c.state.settings.mode == .wedge)
        #expect(c.state.settings.active.swingDeg == 181)
        let active = try #require(c.activeConfiguration)
        #expect(active.mode == .wedge && active.profile.swingDeg == 181, "the seeded Wedge shot is the stick's")
    }

    /// A stick with …001a hears the shot and never `000a`; its per-mode values follow.
    @Test func choosingTheWedgeShotWritesTheShotOnly() async {
        let (c, fake) = await connected()
        let mark = fake.receivedCommands.count
        await inWedge(c, fake)
        #expect(trace(fake, from: mark) == ["shot:2"])
        #expect(c.state.settings.mode == .wedge)
        #expect(!trace(fake, from: 0).contains { $0.hasPrefix("mode:") })
        #expect(c.state.notice(in: .wedge) == nil)
    }

    /// A stick without …001a: choosing, loading or making a Wedge shot sends nothing; the full swing
    /// still goes over `000a`.
    @Test func aStickWithoutTheShotRefusesTheWedgeShot() async throws {
        let (c, fake) = await connected(.kin2NoSwing)
        #expect(c.state.wedgeReason == AppState.wedgeUnsupportedReason)
        #expect(c.state.notice(in: .wedge) == AppState.wedgeUnsupportedReason)
        let wedge = try #require(c.configurations.first { $0.mode == .wedge }, "the library still has one")
        let before = c.activeConfigID
        let mark = fake.receivedCommands.count
        c.setMode(.wedge)
        c.activate(wedge.id)
        let made = c.addConfiguration(mode: .wedge)
        #expect(trace(fake, from: mark).isEmpty)
        #expect(c.state.settings.mode == .putt && c.activeConfigID == before)
        #expect(c.configurations.contains { $0.id == made })
        c.setMode(.full)
        #expect(trace(fake, from: mark) == ["mode:1"])
    }

    @Test func aStaleCacheIsNamedAsTheReason() async {
        let (c, _) = await connected(.staleGattCache)
        #expect(!c.state.wedgeAvailable)
        #expect(c.state.wedgeReason == AppState.staleCacheNotice)
    }

    /// A library whose active configuration is a Wedge shot, connected to a stick without …001a: it
    /// stays the active configuration, is not loaded, and the stick keeps its mode.
    @Test func anActiveWedgeShotOnAStickWithoutTheShotIsNotLoaded() async {
        let wedge = Configuration.makeDefault(mode: .wedge, name: "Wedge", sortIndex: 0)
        let putt = Configuration.makeDefault(mode: .putt, name: "Putt", sortIndex: 1)
        let (c, fake) = await connected(.kin2NoSwing, store: FakeConfigurationStore([wedge, putt]), activeID: wedge.id)
        #expect(c.activeConfigID == wedge.id)
        #expect(c.state.settings.mode == .putt)
        #expect(!trace(fake, from: 0).contains { $0.hasPrefix("mode:") || $0.hasPrefix("shot:") })
        // Deleting it loads the first configuration the stick can play.
        c.deleteConfiguration(wedge.id)
        #expect(c.activeConfigID == putt.id)
    }

    /// Loading a Wedge configuration on a current stick: the shot first, then its own values.
    @Test func loadingAWedgeShotSendsTheShotThenItsValues() async throws {
        let (c, fake) = await connected()
        let wedge = try #require(c.configurations.first { $0.mode == .wedge })
        let mark = fake.receivedCommands.count
        c.activate(wedge.id)
        let t = trace(fake, from: mark)
        #expect(t.first == "shot:2")
        #expect(["backswingMs:630", "downswingMs:270", "swingDeg:156", "release:0"].allSatisfy(t.contains), "\(t)")
        #expect(!t.contains { $0.hasPrefix("reachLeds:") || $0.hasPrefix("mode:") }, "\(t)")
    }

    /// A preset in the Wedge shot sets its swing and release with the tempo.
    @Test func aWedgePresetSetsItsSwingAndRelease() async {
        let (c, fake) = await connected()
        await inWedge(c, fake)
        let mark = fake.receivedCommands.count
        c.applyProTempo(.sand100)
        let t = trace(fake, from: mark)
        #expect(["backswingMs:733", "downswingMs:268", "swingDeg:222", "release:62"].allSatisfy(t.contains), "\(t)")
        #expect(c.selectedProTempo == .sand100)
    }
}
