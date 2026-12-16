//
//  WedgeCarryTests.swift
//  OSSTempoTests
//
//  The Carry card: its state and storage (`WedgeCarry`), its words (`WedgeCarryCopy`), and the
//  controller writing a followed suggestion and stopping by the card's rules. Where the shared
//  wedge_distance_vectors.json carries an expectation (a preset's carry, a calibration), it is read
//  from there.
//

import Testing
import Foundation
@testable import OSSTempo

/// The parts of the shared vectors these tests read.
private enum CarryVectors {
    struct Preset: Decodable { let preset: String?; let swing, release, downswingMs, loftDeg: Int; let shownYd: Int? }
    struct Result: Decodable { let cal: Double; let clamped: Bool; let pct: Int }
    struct Calibration: Decodable {
        let swing, release, downswingMs, loftDeg: Int
        let trajectory: String
        let carriedYd: Double?            // absent where the page was given no number
        let result: Result?
    }
    struct File: Decodable { let carryFor: [Preset]; let calibration: [Calibration] }

    static func file() throws -> File {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "wedge_distance_vectors", withExtension: "json"))
        return try JSONDecoder().decode(File.self, from: try Data(contentsOf: url))
    }
    private final class BundleToken {}
}

// MARK: - The card's state

@Suite struct WedgeCarryStateTests {

    @Test func theFirstCardIsThe51YardPitchAndFollowsIt() {
        let card = WedgeCarry()
        #expect(card.inputs == WedgeCarry.Inputs(carryYd: 51, loftDeg: 56, trajectory: .standard, cal: 1))
        #expect(card.source == .following)
        #expect(card.playsSuggestion(.wedgeDefault))
    }

    /// The stick's or a configuration's values may stop following, never start it; an asked carry out
    /// of reach has no suggestion to compare, so it keeps following (and saying it is out of reach).
    @Test func adoptingStopsButNeverStarts() {
        var card = WedgeCarry()
        card.adopt(.wedgeDefault)
        #expect(card.source == .following)
        var other = Profile.wedgeDefault
        other.swingDeg = 181
        card.adopt(other)
        #expect(card.source == .set)
        card.adopt(.wedgeDefault)
        #expect(card.source == .set, "the suggestion's own values do not restart it")

        var out = WedgeCarry()
        out.change(to: WedgeCarry.Inputs(carryYd: 140, loftDeg: 60, trajectory: .standard, cal: 1), ask: true)
        #expect(out.suggestion(downswingMs: 270).outOfReach)
        out.adopt(other)
        #expect(out.source == .following)
    }

    @Test func onlyAskingForACarryFollowsAgain() {
        var card = WedgeCarry()
        card.handEdit()
        #expect(card.source == .byHand)
        var next = card.inputs
        next.loftDeg = 54
        let changed = card.change(to: next, ask: false)
        #expect(changed && card.source == .byHand, "a loft change keeps the source")
        let again = card.change(to: next, ask: true)
        #expect(!again, "nothing to store")
        #expect(card.source == .following)
        card.stop()
        #expect(card.source == .set)
    }

    @Test func aTypedCarryIsHeldToTheStepperAndSaysSo() {
        var card = WedgeCarry()
        let far = card.askTyped(yards: 200)
        #expect(far == true && card.inputs.carryYd == 140 && card.notice == "The card goes up to 140 yd.")
        let near = card.askTyped(yards: 0.3)
        #expect(near == true && card.inputs.carryYd == 1 && card.notice == "The card starts at 1 yd.")
        let half = card.askTyped(yards: 72.5)
        #expect(half == true && card.inputs.carryYd == 73 && card.notice == nil, "half way rounds up, as the page's Math.round")
        for bad in [0, -3, Double.nan, .infinity] {
            let refused = card.askTyped(yards: bad)
            #expect(refused == nil, "\(bad)")
        }
        var next = card.inputs
        next.loftDeg = 50
        card.change(to: next, ask: false)
        #expect(card.notice == nil, "the notice lasts until the next change")
    }

    /// A preset hands the card its loft at the standard trajectory and its estimated carry, held to
    /// the stepper: Elite · pitching wedge carries 142 yd, so the stepper shows 140.
    @Test func aPresetSetsTheLoftAndTheCarryStepper() throws {
        let vectors = try CarryVectors.file().carryFor.filter { $0.preset != nil }
        try #require(vectors.count >= 9)
        for v in vectors {
            let t = try #require(ProTempo(rawValue: v.preset!), "\(v.preset!)")
            var card = WedgeCarry()
            card.change(to: WedgeCarry.Inputs(carryYd: 10, loftDeg: 60, trajectory: .high, cal: 1), ask: false)
            card.stop()
            var p = Profile.wedgeDefault
            p.backswingMs = t.backswingMs; p.downswingMs = t.downswingMs; p.swingDeg = t.swingDeg; p.release = t.release
            #expect(t.loftDeg == v.loftDeg && p.downswingMs == v.downswingMs, "\(t)")
            card.pickedPreset(loftDeg: try #require(t.loftDeg), played: p)
            #expect(card.inputs.loftDeg == v.loftDeg && card.inputs.trajectory == .standard)
            #expect(card.inputs.carryYd == min(try #require(v.shownYd), 140), "\(t)")
            #expect(card.estimate(p).shownYd == v.shownYd, "\(t)")
        }
    }

    @Test func theCardIsStoredAsThePagesAndReadBackLeniently() throws {
        var card = WedgeCarry()
        card.change(to: WedgeCarry.Inputs(carryYd: 72, loftDeg: 50, trajectory: .low, cal: 1.05), ask: false)
        let data = try #require(card.encoded())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["carryYd", "loftDeg", "trajectory", "cal", "model"])
        #expect(object["trajectory"] as? String == "low" && object["model"] as? Int == WedgeDistance.modelVersion)
        #expect(WedgeCarry.decoded(data).inputs == card.inputs)

        func read(_ json: String) -> WedgeCarry.Inputs { WedgeCarry.decoded(json.data(using: .utf8)).inputs }
        #expect(read(#"{"carryYd": 200, "loftDeg": 40.4, "trajectory": "flat", "cal": 2, "model": 1}"#)
                == WedgeCarry.Inputs(carryYd: 140, loftDeg: 46, trajectory: .standard, cal: 1.35))
        #expect(read(#"{"carryYd": "far", "loftDeg": 54.5, "cal": 0.9, "model": 0}"#)
                == WedgeCarry.Inputs(carryYd: 51, loftDeg: 55, trajectory: .standard, cal: 1),
                "another model's calibration is dropped; the golfer's other inputs are kept")
        #expect(read("not json") == .default)
        #expect(WedgeCarry.decoded(nil).inputs == .default)
    }
}

// MARK: - The card's words

@Suite struct WedgeCarryCopyTests {

    @Test func theLinesAndHowTheyAreSpoken() {
        #expect(WedgeCarryCopy.carryText(51) == "Carry · 51 yd" && WedgeCarryCopy.spokenCarry(1) == "Carry, 1 yard")
        #expect(WedgeCarryCopy.loftText(56) == "Loft · 56°" && WedgeCarryCopy.spokenLoft(56) == "Loft, 56 degrees")
        #expect(WedgeDistance.Trajectory.allCases.map(WedgeCarryCopy.trajectoryName) == ["Low", "Standard", "High"])
        #expect(WedgeCarryCopy.spoken("More than a full swing with a 56° at this tempo: about 1 yd, 2 yd and 3°")
                == "More than a full swing with a 56 degree at this tempo: about 1 yard, 2 yards and 3 degrees")
    }

    @Test func outOfReachAndNearFullNameALowerLoftOnlyWhenThereIsOne() {
        #expect(WedgeCarryCopy.outText(loftDeg: 56, maxYd: 113)
                == "More than a full swing with a 56° at this tempo: about 113 yd is the most it reaches. "
                + "Take less loft, or use the Full swing shot.")
        #expect(WedgeCarryCopy.outText(loftDeg: 46, maxYd: 139)
                == "More than a full swing with a 46° at this tempo: about 139 yd is the most it reaches. Use the Full swing shot.")
        #expect(WedgeCarryCopy.nearText(loftDeg: 56) == "Near a full swing: a club with less loft would be easier.")
        #expect(WedgeCarryCopy.nearText(loftDeg: 46) == "Near a full swing.")
    }

    /// The calibration's three strings, read from the shared calibration cases.
    @Test func theCalibrationIsSaidInThreeWays() throws {
        let cases = try CarryVectors.file().calibration.compactMap { c in c.result.map { (c, $0) } }
        #expect(cases.contains { $0.1.clamped } && cases.contains { $0.1.pct == 0 || !$0.1.clamped })
        for (_, r) in cases {
            let words = WedgeCarryCopy.calibrationSentence(r.cal, clamped: r.clamped)
            if r.pct == 0 { #expect(words == "your shots match the model.") }
            else {
                #expect(words == "your shots need \(r.pct)% \(r.cal > 1 ? "more" : "less") speed than the model"
                        + (r.clamped ? " (the most the card adjusts)" : "") + ".")
            }
        }
        #expect(WedgeCarryCopy.calibrationText(1) == "Not calibrated")
        #expect(WedgeCarryCopy.calibrationText(1.35) == "Calibrated: your shots need 35% more speed than the model (the most the card adjusts).")
        #expect(WedgeCarryCopy.calibrationText(1.0498) == "Calibrated: your shots need 5% more speed than the model.")
        #expect(WedgeCarryCopy.calibrationText(1.004) == "Calibrated: your shots match the model.")
        #expect(WedgeCarryCopy.calibrationMessage(nil, text: "", insist: false) == "")
        #expect(WedgeCarryCopy.calibrationMessage(nil, text: " ", insist: true) == "Enter the carry in whole yards, 10 to 160")
        #expect(WedgeCarryCopy.calibrationMessage(nil, text: "200", insist: false) == "Enter the carry in whole yards, 10 to 160")
    }

    @Test func theResultFollowsTheCardsSource() {
        var card = WedgeCarry()
        let p = Profile.wedgeDefault
        let following = WedgeCarryCopy.result(card, profile: p, picked: nil)
        #expect(following.main == "Suggested swing 156° · release 0 · at your 270 ms downswing")
        #expect(following.said == "Suggested swing 156 degrees, release 0" && following.announcement == nil)

        card.change(to: WedgeCarry.Inputs(carryYd: 140, loftDeg: 56, trajectory: .standard, cal: 1), ask: true)
        let out = WedgeCarryCopy.result(card, profile: p, picked: nil)
        #expect(out.mainWarn && out.main == WedgeCarryCopy.outText(loftDeg: 56, maxYd: card.aboutYd(downswingMs: 270)))
        #expect(out.announcement == WedgeCarryCopy.spoken(out.main))

        card.change(to: WedgeCarry.Inputs(carryYd: 110, loftDeg: 56, trajectory: .standard, cal: 1), ask: true)
        let near = WedgeCarryCopy.result(card, profile: p, picked: nil)
        #expect(card.suggestion(downswingMs: 270).nearFull)
        #expect(near.subWarn && near.sub == WedgeCarryCopy.nearText(loftDeg: 56) && near.announcement == near.sub)

        card.handEdit()
        let hand = WedgeCarryCopy.result(card, profile: p, picked: nil)
        #expect(hand.main == "Swing set by hand" && hand.sub == "Estimated carry \(card.estimate(p).shownYd!) yd")

        card.stop()
        #expect(WedgeCarryCopy.result(card, profile: p, picked: nil).main.hasPrefix("Estimated carry "))
        var fast = p
        fast.downswingMs = 100; fast.swingDeg = 247; fast.release = 100
        #expect(WedgeCarryCopy.result(card, profile: fast, picked: nil).main == "Estimated carry: more than 160 yd")
    }
}

// MARK: - The controller

@MainActor
@Suite(.timeLimit(.minutes(1))) struct WedgeCarryControllerTests {

    private struct Rig {
        let c: TempoController
        let fake: FakeTransport
        let defaults: UserDefaults
        let suite: String
    }

    private func rig(_ scenario: FakeTransport.Scenario = .normal, defaults existing: (UserDefaults, String)? = nil) -> Rig {
        let fake = FakeTransport(scenario: scenario)
        let scheduler = ManualScheduler()
        let (defaults, suite): (UserDefaults, String) = existing ?? {
            let suite = "carry-\(UUID().uuidString)"
            let d = UserDefaults(suiteName: suite)!
            d.removePersistentDomain(forName: suite)
            d.set(true, forKey: TempoController.Keys.hasPrimed)
            return (d, suite)
        }()
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true, now: { scheduler.date })
        return Rig(c: c, fake: fake, defaults: defaults, suite: suite)
    }

    /// Connected, with the seeded Wedge configuration loaded and its read-back landed.
    private func inWedge(_ scenario: FakeTransport.Scenario = .normal) async throws -> Rig {
        let r = rig(scenario)
        r.c.beginScan()
        await TestSync.drain(r.c) { !r.c.state.discovered.isEmpty }
        r.c.connect(FakeTransport.deviceID)
        await TestSync.drain(r.c) { r.c.state.connection == .connected }
        await TestSync.drainReadBack(r.c)
        let wedge = try #require(r.c.configurations.first { $0.mode == .wedge })
        r.c.activate(wedge.id)
        await TestSync.drainReadBack(r.c)
        return r
    }

    private func writes(_ fake: FakeTransport, from: Int) -> [String] {
        fake.receivedCommands.dropFirst(from).compactMap { if case .write(let p, let v, _) = $0 { return "\(p):\(v)" }; return nil }
    }

    private func suggested(_ carry: Int, loft: Int = 56, down: Int = 270, cal: Double = 1) -> WedgeDistance.Suggestion {
        WedgeDistance.suggest(carryYd: Double(carry), loftDeg: Double(loft), trajectory: .standard, cal: cal, downswingMs: down)
    }

    @Test func askingForACarryWritesItsSwing() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        #expect(r.c.wedgeCarry.source == .following)
        let mark = r.fake.receivedCommands.count
        r.c.setCarryTyped(yards: 72)
        let s = suggested(72)
        #expect(s.swing == 181 && s.release == 0)
        #expect(writes(r.fake, from: mark) == ["swingDeg:181"], "the release is already 0")
        #expect(r.c.state.settings.active.swingDeg == 181)
        #expect(r.c.activeConfiguration?.profile.swingDeg == 181, "the configuration keeps it")
    }

    @Test func aFollowedSwingMovesWithTheDownswing() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        let mark = r.fake.receivedCommands.count
        r.c.commit(.downswingMs, 300)
        let s = suggested(51, down: 300)
        #expect(writes(r.fake, from: mark) == ["downswingMs:300", "swingDeg:\(s.swing!)"])
    }

    /// Each way following stops, and after it the downswing moves nothing but itself.
    @Test func aHandEditAStripDragAndAPresetPickStopFollowing() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        r.c.commit(.swingDeg, 170)
        #expect(r.c.wedgeCarry.source == .byHand)
        var mark = r.fake.receivedCommands.count
        r.c.commit(.downswingMs, 280)
        #expect(writes(r.fake, from: mark) == ["downswingMs:280"])

        r.c.suggestCarryAgain()
        #expect(r.c.wedgeCarry.source == .following && r.c.state.settings.active.swingDeg == suggested(51, down: 280).swing)
        r.c.beginStripDrag()
        r.c.moveStripDrag(toXFrac: 0.4)
        r.c.endReachPreview()
        #expect(r.c.wedgeCarry.source == .byHand)

        r.c.suggestCarryAgain()
        r.c.commit(.release, 30)
        #expect(r.c.wedgeCarry.source == .byHand, "the release by hand stops it too")

        r.c.suggestCarryAgain()
        r.c.applyProTempo(.pitch72)
        #expect(r.c.wedgeCarry.source == .set)
        #expect(r.c.state.settings.active.swingDeg == 181 && r.c.wedgeCarry.inputs.carryYd == 72)
        mark = r.fake.receivedCommands.count
        r.c.commit(.downswingMs, 300)
        #expect(writes(r.fake, from: mark) == ["downswingMs:300"])
    }

    /// Elite · pitching wedge: the stepper stops at 140 while the line names the 142 yd and the tour
    /// note, which goes once the card is calibrated.
    @Test func theElitePitchingWedgeShowsItsOwnCarryAndTheTourNote() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        r.c.applyProTempo(.eliteWedgeShot)
        #expect(r.c.wedgeCarry.inputs == WedgeCarry.Inputs(carryYd: 140, loftDeg: 46, trajectory: .standard, cal: 1))
        let line = WedgeCarryCopy.result(r.c.wedgeCarry, profile: r.c.state.settings.active, picked: r.c.pickedWedgePreset).main
        #expect(line == "Estimated carry 142 yd (the model; tour pitching wedges carry 136-142 yd).")
        _ = try #require(r.c.applyCarryCalibration(carriedYd: 130))
        let calibrated = WedgeCarryCopy.result(r.c.wedgeCarry, profile: r.c.state.settings.active, picked: r.c.pickedWedgePreset).main
        #expect(!calibrated.contains("tour"))
    }

    /// Loading a configuration: one on the card's suggestion keeps following, any other stops it.
    @Test func activationKeepsFollowingOnlyOnTheSuggestion() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        let wedge = try #require(r.c.activeConfiguration)
        let putt = try #require(r.c.configurations.first { $0.mode == .putt })
        r.c.activate(putt.id)
        r.c.activate(wedge.id)
        #expect(r.c.wedgeCarry.source == .following, "the Wedge default is the 51 yd suggestion")

        let other = try #require(r.c.duplicateConfiguration(wedge.id))
        r.c.activate(other)
        r.c.commit(.swingDeg, 120)                                          // `other` now holds 120
        r.c.activate(wedge.id)
        r.c.suggestCarryAgain()
        #expect(r.c.wedgeCarry.source == .following)
        let mark = r.fake.receivedCommands.count
        r.c.activate(other)
        #expect(r.c.wedgeCarry.source == .set)
        #expect(writes(r.fake, from: mark).contains("swingDeg:120"), "its own swing, not the suggestion")
        #expect(!writes(r.fake, from: mark).contains("swingDeg:156"))
    }

    /// A stick holding another Wedge swing stops following at connect; reading it again never
    /// restarts it; "Suggest again" does.
    @Test func theSticksValuesStopFollowingAndOnlyTheGolferRestartsIt() async throws {
        let r = rig(.bootWedge)
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        r.c.beginScan()
        await TestSync.drain(r.c) { !r.c.state.discovered.isEmpty }
        r.c.connect(FakeTransport.deviceID)
        await TestSync.drain(r.c) { r.c.state.connection == .connected }
        await TestSync.drainReadBack(r.c)
        #expect(r.c.state.settings.mode == .wedge && r.c.state.settings.active.swingDeg == 181)
        #expect(r.c.wedgeCarry.source == .set)
        let mark = r.fake.receivedCommands.count
        r.c.suggestCarryAgain()
        #expect(writes(r.fake, from: mark) == ["swingDeg:156"])
    }

    @Test func aCarryOutOfReachWritesNothingAndBlocksCalibration() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        for _ in 0..<4 { r.c.stepLoft(up: true) }                          // 60°
        let mark = r.fake.receivedCommands.count
        r.c.setCarryTyped(yards: 140)
        #expect(r.c.carrySuggestion.outOfReach)
        #expect(writes(r.fake, from: mark).isEmpty)
        #expect(r.c.carryCalibrationBlocked && r.c.carryCalibration(carriedYd: 51) == nil)
        #expect(r.c.carryAboutYd == WedgeDistance.aboutYd(downswingMs: 270, loftDeg: 60, trajectory: .standard, cal: 1))
    }

    /// Calibrating from the swing on show, against the shared calibration cases; a followed carry then
    /// moves with the new factor, and Reset goes back to 1.
    @Test func calibratingReplacesTheFactorAndMovesAFollowedSwing() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        let v = try #require(try CarryVectors.file().calibration.first {
            $0.swing == 156 && $0.release == 0 && $0.downswingMs == 270 && $0.loftDeg == 56 && $0.trajectory == "standard"
                && $0.carriedYd == 45
        })
        let mark = r.fake.receivedCommands.count
        let applied = try #require(r.c.applyCarryCalibration(carriedYd: 45))
        #expect(abs(applied.cal - v.result!.cal) <= 1e-9 * v.result!.cal && applied.pct == v.result!.pct)
        #expect(r.c.wedgeCarry.inputs.cal == applied.cal)
        let s = suggested(51, cal: applied.cal)
        #expect(s.swing == 163)
        #expect(writes(r.fake, from: mark) == ["swingDeg:163"])
        #expect(r.c.applyCarryCalibration(carriedYd: 9) == nil && r.c.applyCarryCalibration(carriedYd: 161) == nil)
        r.c.resetCarryCalibration()
        #expect(r.c.wedgeCarry.inputs.cal == 1 && r.c.state.settings.active.swingDeg == 156)
    }

    @Test func theCardIsStoredAndReadAtTheNextLaunch() async throws {
        let r = try await inWedge()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        r.c.setTrajectory(.high)
        r.c.stepCarry(up: true)
        let next = rig(defaults: (r.defaults, r.suite))
        #expect(next.c.wedgeCarry.inputs == WedgeCarry.Inputs(carryYd: 52, loftDeg: 56, trajectory: .high, cal: 1))
    }

    /// Outside the Wedge shot the card does nothing.
    @Test func theCardActsOnlyInTheWedgeShot() async {
        let r = rig()
        defer { r.defaults.removePersistentDomain(forName: r.suite) }
        #expect(r.c.state.settings.mode == .putt)
        r.c.stepCarry(up: true)
        #expect(!r.c.setCarryTyped(yards: 80))
        #expect(r.c.wedgeCarry.inputs == .default && r.defaults.data(forKey: TempoController.Keys.wedgeCarry) == nil)
    }
}
