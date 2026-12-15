//
//  FlipTests.swift
//  OSSTempoTests
//
//  The 180° flip end to end on the app side: where the value is stored, how it reaches the
//  device, what happens when a write fails, and — most importantly — the guards that keep a
//  saved configuration from ever rotating a physical stick.
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct FlipParamTests {

    @Test func registryMatchesTheFirmware() {
        #expect(Param.flip.tail == "0014")          // 0012/0013 are the sync chars, not Params
        #expect(Param.flip.uuid == "6e400014-b5a3-f393-e0a9-e50e24dcca9e")
        #expect(Param.flip.scope == .global)
        #expect(Param.flip.width == .u8)
        #expect(Param.flip.clampRange == 0...1)
        #expect(!Param.flip.notifies)
    }

    @Test func onlyThePostLaunchCharacteristicsAreOptional() {
        // Optional so a stick flashed before 0014 - 001a existed still connects and works, with only
        // those controls disabled. Everything else missing means it is not a tempo trainer.
        #expect(Param.optionalParams == [.flip, .tail, .through, .autoOff, .rollingStart, .swingDeg, .shot])
        #expect(!Param.requiredParams.contains(.flip))
        #expect(!Param.requiredParams.contains(.tail))
        #expect(Param.requiredParams.count == Param.allCases.count - Param.optionalParams.count)
    }

    /// The landmine guard. `flip` is `.global` scope but deliberately does NOT live in
    /// `GlobalSettings` — it lives on `AppState`, so a `Configuration` cannot carry it. If anyone
    /// later derives the config-write list as `allCases.filter { $0.scope == .global }`, activating
    /// a configuration would start writing flip and silently un-reverse the user's stick. This
    /// pins the exception so that refactor fails here instead of in the field. `mode`, `flip` and
    /// `shot` are the device-global values that do not live in `GlobalSettings`: `mode` and `shot`
    /// are two views of the stick's one mode (`TempoSettings.mode`), `flip` is device-local.
    @Test func globalParamsLiveInGlobalSettingsExceptModeFlipAndShot() {
        for p in Param.allCases where p.scope == .global {
            if p == .mode || p == .flip || p == .shot {
                #expect(GlobalSettings.default.value(for: p) == nil,
                        "\(p) must NOT be answerable from GlobalSettings")
            } else {
                #expect(GlobalSettings.default.value(for: p) != nil,
                        "\(p) is global scope but GlobalSettings cannot answer it")
            }
        }
    }

    @Test func settingsRouteFlipToTheCallerNotGlobalSettings() {
        var s = TempoSettings()
        #expect(s.value(for: .flip, control: .loop, flip: 1, autoOff: 0) == 1)
        #expect(s.value(for: .flip, control: .loop, flip: 0, autoOff: 0) == 0)
        // apply() must ignore it: TempoSettings is what a Configuration snapshots.
        s.apply(1, for: .flip)
        #expect(s.global == GlobalSettings.default)
        #expect(s == TempoSettings())
    }

    @Test func configurationPayloadContainsNoOrientation() throws {
        var settings = TempoSettings(mode: .putt)
        settings.global.brightness = 200
        let config = Configuration.snapshot(of: settings, name: "Putt", sortIndex: 0)
        let json = try #require(String(data: try JSONEncoder().encode(config), encoding: .utf8))
        // The stored shape itself must have no orientation field. If someone moves flip into
        // GlobalSettings, this is where it shows up — encoded into every saved practice setup.
        #expect(!json.lowercased().contains("flip"), "orientation leaked into the saved shape: \(json)")
        let back = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
        #expect(back == config)
    }

    @Test func accessibilitySummarySpeaksOrientation() {
        let s = TempoSettings(mode: .putt)
        #expect(!VisualizerModel.accessibilitySummary(s, .loop).contains("reversed"))
        #expect(VisualizerModel.accessibilitySummary(s, .loop, flipped: true).contains("Strip reversed"))
    }
}

@Suite struct FlipReducerTests {

    private let id = PeripheralID(raw: UUID())
    private func base(_ connection: ConnectionState) -> AppState {
        var s = AppState.initial(hasPrimed: true, lastPeripheralID: id)
        s.connection = connection
        s.lastConnectedID = id
        return s
    }

    @Test func readBackDuringSyncLandsImmediately() {
        let (s, _) = AppReducer.reduce(base(.syncing), .ble(.value(.flip, 1)))
        #expect(s.flip == 1)
        #expect(s.lastConfirmed[.flip] == 1)
        // Global scope, so it is never held in the per-mode sync buffer.
        #expect(s.syncBuffer[.flip] == nil)
    }

    @Test func readBackWhileConnectedIsClampedAndDoesNotClobberAPendingEdit() {
        var s = base(.connected)
        let (a, _) = AppReducer.reduce(s, .ble(.value(.flip, 9)))   // a raw client could write junk
        #expect(a.flip == 1)

        s.pending[.flip] = WriteToken(raw: 7)
        let (b, _) = AppReducer.reduce(s, .ble(.value(.flip, 1)))
        #expect(b.flip == 0, "a stale read must not clobber an unacked local edit")
    }

    @Test func failedWriteRevertsTheToggle() {
        var s = base(.connected)
        let token = WriteToken(raw: 3)
        s.lastConfirmed[.flip] = 0        // device is normal
        s.flip = 1                        // optimistic local flip
        s.pending[.flip] = token
        let (out, _) = AppReducer.reduce(s, .ble(.writeFailed(.flip, token: token)))
        #expect(out.flip == 0, "the toggle must fall back to the device's last confirmed orientation")
        #expect(out.pending[.flip] == nil)
        #expect(out.lastError == .writeFailed(.flip))
    }

    @Test func unsupportedCharacteristicIsRecorded() {
        let (s, _) = AppReducer.reduce(base(.connecting(id)), .ble(.paramsUnsupported([.flip])))
        #expect(s.unsupportedParams == [.flip])
    }

    /// Capability is a fact about a device, not about the app. Connecting to a second, newer stick
    /// must not inherit the first one's missing characteristic and leave the control dead.
    @Test func unsupportedSetIsClearedWhenConnectingToAnotherStick() {
        var s = base(.idle)
        s.unsupportedParams = [.flip]
        let (out, _) = AppReducer.reduce(s, .ble(.connecting(PeripheralID(raw: UUID()))))
        #expect(out.unsupportedParams.isEmpty)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct FlipControllerTests {

    private func connect(_ scenario: FakeTransport.Scenario = .normal, deviceFlip: Int = 0)
        async -> (TempoController, FakeTransport, UserDefaults, String) {
        let fake = FakeTransport(scenario: scenario, deviceFlip: deviceFlip)
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: TempoController.Keys.hasPrimed)
        let c = TempoController(transport: fake, scheduler: ManualScheduler(), defaults: defaults,
                                store: FakeConfigurationStore(), testMode: true)
        c.beginScan()
        await TestSync.drain(c) { !c.state.discovered.isEmpty }
        c.connect(FakeTransport.deviceID)
        await TestSync.drain(c) { c.state.connection == .connected }
        return (c, fake, defaults, suite)
    }

    private func writeTrace(_ cmds: ArraySlice<BLECommand>) -> [String] {
        cmds.compactMap { cmd in
            if case .write(let p, let v, _) = cmd { return "\(p):\(v)" }
            return nil
        }
    }

    @Test func reversingASyncedSetTurnsTheFollowersRoundToo() async {
        let (c, fake, _, _) = await connect()
        c.setFlip(true)
        #expect(!fake.receivedCommands.contains(.reverseFollowers))   // one stick: nothing to relay
        c.addStick(PeripheralID(raw: UUID()))
        await TestSync.drain(c) { if case .synced = c.state.set.phase { return true }; return false }
        #expect(c.state.set.followerCount == 1)
        c.setFlip(false)
        // The leader's own strip is written, and the followers are told to turn round by radio.
        #expect(fake.receivedCommands.contains(.reverseFollowers))
        #expect(c.state.flip == 0)
    }

    @Test func setFlipWritesTheCharacteristicAndIsAcked() async {
        let (c, fake, _, _) = await connect()
        let start = fake.receivedCommands.count
        c.setFlip(true)
        #expect(c.state.flip == 1)                                  // optimistic, so the UI is instant
        #expect(writeTrace(fake.receivedCommands[start...]) == ["flip:1"])
        await TestSync.drain(c) { c.state.pending[.flip] == nil }
        #expect(c.state.lastConfirmed[.flip] == 1)
    }

    /// The whole reason orientation lives on AppState: loading a saved setup must not rotate a
    /// physical stick, and it must not even mention flip on the wire.
    @Test func activatingAConfigurationNeitherWritesNorClobbersOrientation() async {
        let (c, fake, _, _) = await connect()
        c.setFlip(true)
        await TestSync.drain(c) { c.state.pending[.flip] == nil }
        let id = c.addConfiguration(mode: .full)
        let start = fake.receivedCommands.count
        c.activate(id)
        #expect(c.state.flip == 1, "activating a configuration rotated the strip")
        #expect(!writeTrace(fake.receivedCommands[start...]).contains { $0.hasPrefix("flip:") })
    }

    @Test func resetToDefaultsPreservesOrientation() async {
        let (c, fake, _, _) = await connect()
        c.setFlip(true)
        await TestSync.drain(c) { c.state.pending[.flip] == nil }
        let start = fake.receivedCommands.count
        c.resetToDefaults()
        // Resetting stroke tunables to firmware defaults must not rotate a stick that is
        // physically lying the other way round.
        #expect(c.state.flip == 1)
        #expect(!writeTrace(fake.receivedCommands[start...]).contains { $0.hasPrefix("flip:") })
    }

    /// The cache has to be written from the device READ-BACK, not only from a local toggle:
    /// a stick the user never toggles in this session must still be remembered.
    ///
    /// Two mechanisms keep the per-stick key honest and they overlap, so neither is individually
    /// load-bearing here: `.connecting(id)` re-seeds `state.flip` from THAT stick's key before the
    /// read-back, and the read-back then caches on confirmation rather than on change. Removing
    /// either alone leaves this passing; removing both reopens the case where connecting a second
    /// stick that shares the displayed orientation never writes its key, and an absent key reads
    /// back as "not reversed".
    @Test func orientationReportedByTheDeviceIsCachedWithoutAnyLocalToggle() async {
        let (c, _, defaults, _) = await connect(deviceFlip: 1)
        #expect(c.state.flip == 1, "the device's orientation did not reach the app")
        let key = TempoController.Keys.flipPrefix + FakeTransport.deviceID.raw.uuidString
        #expect(defaults.integer(forKey: key) == 1, "read-back orientation was never cached")
    }

    @Test func forgettingAStickForgetsItsOrientation() async {
        let (c, _, defaults, _) = await connect(deviceFlip: 1)
        let key = TempoController.Keys.flipPrefix + FakeTransport.deviceID.raw.uuidString
        #expect(defaults.integer(forKey: key) == 1)
        c.forgetDevice()
        #expect(c.state.flip == 0)
        #expect(defaults.object(forKey: key) == nil, "a forgotten stick left its orientation behind")
    }

    @Test func setFlipDoesNothingWhileDisconnected() async {
        let (c, fake, defaults, _) = await connect()
        c.disconnect()
        await TestSync.drain(c) { c.state.connection != .connected }
        let start = fake.receivedCommands.count
        c.setFlip(true)
        #expect(c.state.flip == 0, "no optimistic change without a link to honour it")
        #expect(writeTrace(fake.receivedCommands[start...]).isEmpty)
        let key = TempoController.Keys.flipPrefix + FakeTransport.deviceID.raw.uuidString
        #expect(defaults.integer(forKey: key) == 0, "cached a claim about hardware never written to")
    }

    @Test func orientationIsCachedPerStickAndSeedsTheNextLaunch() async {
        let (c, _, defaults, _) = await connect()
        c.setFlip(true)
        let key = TempoController.Keys.flipPrefix + FakeTransport.deviceID.raw.uuidString
        #expect(defaults.integer(forKey: key) == 1)

        // A fresh controller over the same defaults opens in the right orientation immediately,
        // rather than drawing the strip the wrong way until the read-back lands.
        defaults.set(FakeTransport.deviceID.raw.uuidString, forKey: TempoController.Keys.lastPeripheralID)
        let relaunched = TempoController(transport: FakeTransport(scenario: .normal),
                                         scheduler: ManualScheduler(), defaults: defaults,
                                         store: FakeConfigurationStore(), testMode: true)
        #expect(relaunched.state.flip == 1)
    }

    /// Firmware older than …0014 must still connect and work — it just cannot be reoriented.
    @Test func setFlipIsInertWhenTheDeviceLacksTheCharacteristic() async {
        let (c, fake, _, _) = await connect(.missingFlip)
        #expect(c.state.connection == .connected, "an older stick must not be rejected as incompatible")
        #expect(c.state.unsupportedParams == [.flip, .swingDeg, .shot])
        let start = fake.receivedCommands.count
        c.setFlip(true)
        #expect(c.state.flip == 0, "no optimistic change for a control the device cannot honour")
        #expect(writeTrace(fake.receivedCommands[start...]).isEmpty)
    }

    /// The two sticks without the swing length (…0019) and the Wedge shot (…001a) connect, and say
    /// which stroke model they play: kinematics 2 firmware, and a current stick whose characteristic
    /// list the phone still holds from before a reflash (its version is current, its list is not).
    @Test func sticksWithoutTheSwingLengthStillConnect() async {
        let cases: [(FakeTransport.Scenario, String)] = [(.kin2NoSwing, FakeTransport.kin2FirmwareVersion),
                                                         (.staleGattCache, FakeTransport.firmwareVersion)]
        for (scenario, revision) in cases {
            let (c, _, _, _) = await connect(scenario)
            #expect(c.state.connection == .connected, "\(scenario)")
            #expect(c.state.unsupportedParams == [.swingDeg, .shot], "\(scenario)")
            #expect(c.state.firmwareVersion == revision, "\(scenario)")
            #expect(c.state.lastConfirmed[.swingDeg] == nil, "\(scenario): a characteristic it lacks is never read")
        }
    }

    @Test func connectReadsOrientationBackFromTheDevice() async {
        let (c, _, _, _) = await connect()
        // FakeTransport's initial sync emits every characteristic, flip included, so a connected
        // controller always has a device-sourced value rather than its own default.
        #expect(c.state.lastConfirmed[.flip] != nil, "flip was not part of the connect read-back")
    }
}
