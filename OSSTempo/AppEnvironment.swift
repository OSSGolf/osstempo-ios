//
//  AppEnvironment.swift
//  OSSTempo
//
//  Composition root: builds the controller (and the drill runner that drives it) with the real or
//  fake transport based on launch arguments. `-uitestMockBLE 1` selects the in-memory FakeTransport and
//  a clean, volatile UserDefaults suite so UI-test runs start deterministically.
//

import Foundation

@MainActor
enum AppEnvironment {

    /// The controller and the training-drill runner, sharing one UserDefaults and clock.
    static func makeApp() -> (TempoController, DrillRunner) {
        let args = ProcessInfo.processInfo.arguments
        let useMock = args.contains("-uitestMockBLE")

        let transport: TempoTransport = useMock
            ? FakeTransport(launchArguments: args)
            : CoreBluetoothTransport()

        let defaults: UserDefaults
        if useMock {
            let suiteName = "com.ossgolf.OSSTempo.uitest"
            let suite = UserDefaults(suiteName: suiteName)!
            suite.removePersistentDomain(forName: suiteName)
            if args.contains("-uitestPrimed") { suite.set(true, forKey: TempoController.Keys.hasPrimed) }
            defaults = suite
        } else {
            defaults = .standard
        }

        // UI-test launches get a volatile in-memory library so runs are deterministic.
        let store: ConfigurationStore = useMock ? FakeConfigurationStore() : JSONConfigurationStore()

        let scheduler = ContinuousScheduler()
        let controller = TempoController(transport: transport, scheduler: scheduler,
                                         defaults: defaults, store: store)
        let drills = DrillRunner(controller: controller, scheduler: scheduler, defaults: defaults,
                                 cues: SystemDrillCues())
        return (controller, drills)
    }
}
