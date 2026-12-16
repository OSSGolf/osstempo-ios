//
//  AimDotReadBackTests.swift
//  OSSTempoTests
//
//  The aiming dot after a swing-length or dot write in a swing mode: the stick moves it off the
//  amber by its own rule, on every write a drag sends, and the app reads where it put it
//  (docs/swing-model.md section 10, the new-client contract). FakeTransport places the dot as the
//  firmware does.
//

import Testing
import Foundation
@testable import OSSTempo

@MainActor
@Suite(.throwawayDefaults, .timeLimit(.minutes(1))) struct AimDotReadBackTests {

    private func make(_ scenario: FakeTransport.Scenario) -> (TempoController, FakeTransport, ManualScheduler) {
        let fake = FakeTransport(scenario: scenario)
        let scheduler = ManualScheduler()
        let defaults = ThrowawayDefaults.make()
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: scheduler, defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true, now: { scheduler.date })
        return (c, fake, scheduler)
    }

    private func connected(_ scenario: FakeTransport.Scenario = .normal) async -> (TempoController, FakeTransport, ManualScheduler) {
        let (c, fake, scheduler) = make(scenario)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        await TestSync.drainReadBack(c)
        return (c, fake, scheduler)
    }

    /// Into `mode`, waiting for the stick's read of it to land (the stick's own aim moment marks it).
    private func into(_ mode: Mode, _ c: TempoController, _ fake: FakeTransport) async {
        fake.setStored(.aim2When, 2, for: mode)
        c.setMode(mode)
        await TestSync.drain(c) { c.state.settings.active.aim2When == 2 && c.state.pending.isEmpty }
    }

    /// Every write answered and every aiming-dot read landed.
    private func settle(_ c: TempoController) async {
        await TestSync.drain(c) { c.state.pending.isEmpty && c.state.aimReads.isEmpty }
    }

    /// A strip drag of the swing length through `swings`, each one a throttled write the stick takes,
    /// then the drag's end.
    private func dragSwing(_ c: TempoController, _ scheduler: ManualScheduler, through swings: [Int]) async {
        c.beginReachPreview(for: .swingDeg)
        for s in swings {
            c.updateReach(s)
            await TestSync.fire(scheduler, .writeThrottle)
            await settle(c)
        }
        c.endReachPreview()
        await settle(c)
    }

    private func aimReads(_ fake: FakeTransport, from: Int = 0) -> Int {
        fake.receivedCommands.dropFirst(from).filter { $0 == .read(.aim2Led) }.count
    }

    /// The Wedge dot on LED 115, the swing dragged from 156 one degree at a time: the amber pushes the
    /// stick's dot ahead of it on each write, and the app ends on the LED the stick ends on.
    @Test(arguments: [(100, 141), (130, 133)])
    func aSwingDragAcrossTheDotEndsWhereTheStickPutsIt(end: Int, stickLed: Int) async {
        let (c, fake, scheduler) = await connected()
        await into(.wedge, c, fake)
        c.commit(.aim2Led, 115)
        await settle(c)
        #expect(c.state.settings.active.aim2Led == 115 && fake.stored(.aim2Led, for: .wedge) == 115)
        await dragSwing(c, scheduler, through: Array(stride(from: 155, through: end, by: -1)))
        #expect(fake.stored(.aim2Led, for: .wedge) == stickLed, "the stick's own rule")
        #expect(c.state.settings.active.aim2Led == stickLed)
    }

    /// The same drag in a set: the app writes to and reads from the leader only, whose dot the
    /// followers take from its beacon.
    @Test func inASetTheDotIsReadFromTheLeader() async {
        let (c, fake, scheduler) = await connected()
        c.addStick(PeripheralID(raw: UUID()))
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        await into(.wedge, c, fake)
        c.commit(.aim2Led, 115)
        await settle(c)
        await dragSwing(c, scheduler, through: Array(stride(from: 155, through: 100, by: -1)))
        #expect(c.state.settings.active.aim2Led == 141 && fake.stored(.aim2Led, for: .wedge) == 141)
    }

    /// A kinematics 2 stick keeps the dot off its reach's amber in every mode (LED 132 at reach 60),
    /// not off the amber of the 268° swing the app draws for it: a dot put there moves one LED up.
    @Test func aKinematicsTwoStickMovesTheDotOffItsReachAmber() async throws {
        let (c, fake, _) = await connected(.kin2NoSwing)
        await into(.full, c, fake)
        let reach = try #require(fake.stored(.reachLeds, for: .full))
        let reachAmber = Int((StrokeKinematics.center + Double(reach)).rounded())
        let start = fake.receivedCommands.count
        c.commit(.aim2Led, reachAmber)
        await settle(c)
        #expect(aimReads(fake, from: start) == 1)
        #expect(fake.stored(.aim2Led, for: .full) == reachAmber + 1)
        #expect(c.state.settings.active.aim2Led == reachAmber + 1)
    }

    /// An answer that lands after the shot changed is the old shot's dot: it is dropped, and the new
    /// shot's own read sets its dot.
    @Test func aDotReadThatLandsAfterAShotChangeIsDropped() async {
        let (c, fake, _) = await connected()
        await into(.wedge, c, fake)
        let fullBefore = c.state.settings.profiles[Int(Mode.full.rawValue)].aim2Led
        fake.setStored(.aim2Led, 30, for: .full)
        c.commit(.aim2Led, 115)              // its read is answered after the shot change below
        c.setMode(.full)
        await TestSync.drain(c) { c.state.aimReads.isEmpty }
        #expect(c.state.settings.active.aim2Led == fullBefore, "the Wedge's 115 is not the full swing's")
        await TestSync.drain(c) { c.state.settings.active.aim2Led == 30 && c.state.pending.isEmpty }
        #expect(c.state.settings.profiles[Int(Mode.wedge.rawValue)].aim2Led == 115)
    }

    /// No stick, nothing to read: the app keeps the dot off the new amber by its own rule.
    @Test func disconnectedTheAppMovesTheDotItself() {
        let (c, fake, _) = make(.normal)
        c.setMode(.full)
        var shorter = c.state.settings.active
        shorter.swingDeg = 200
        let amber = StrokeKinematics.amberLed(shorter, mode: .full)
        c.commit(.aim2Led, amber)
        c.commit(.swingDeg, 200)
        #expect(c.state.settings.active.aim2Led == amber + 1)
        #expect(aimReads(fake) == 0)
    }

    /// The putt does not show the dot and its traffic stays writes only.
    @Test func thePuttReadsNoDot() async {
        let (c, fake, _) = await connected()
        let start = fake.receivedCommands.count
        c.commit(.reachLeds, 40)
        c.commit(.aim2Led, 20)
        await TestSync.drain(c) { c.state.pending.isEmpty }
        #expect(aimReads(fake, from: start) == 0)
    }
}
