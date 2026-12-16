//
//  TempoController.swift
//  OSSTempo
//
//  The thin @MainActor @Observable shell over the pure reducer. It pumps AppEvents
//  (BLE + timer) through AppReducer.reduce, applies the new state, and runs the
//  returned effects (transport sends, timers, persistence, haptics). Optimistic
//  edits and the scan/priming/preview intents live here; the connection FSM lives
//  in the reducer.
//

import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class TempoController {

    private(set) var state: AppState

    /// The saved-configuration library and the id of the one currently loaded on the
    /// device. Observed, so the list and now-practicing bar react.
    private(set) var configurations: [Configuration] = []
    private(set) var activeConfigID: UUID?
    /// The configuration loaded on the device, if it is still in the library.
    var activeConfiguration: Configuration? { configurations.first { $0.id == activeConfigID } }

    /// Putt-length presets (5 / 10 / 15 / 20 / 30 ft plus any the golfer adds) and the one in use.
    /// App-side only: the stick just holds a backswing length. Persisted in UserDefaults from the
    /// first launch on (`init`), so the ids, and the active one, are stable.
    private(set) var puttPresets: [PuttPreset] = []
    private(set) var activePuttPresetID: UUID?

    /// The green every suggested putt length is for, with the golfer's calibration. Stored under
    /// `Keys.greenConditions`; changed only through `setGreen`, which moves every length following
    /// the suggestion with it. Level at every launch (see `init`).
    private(set) var green: GreenConditions = .default

    /// The Carry card (Wedge): the asked carry, loft, trajectory and calibration, stored under
    /// `Keys.wedgeCarry`, and whether the Wedge swing follows its suggestion. Changed only through the
    /// card's intents and the stop rules in `commit`, `updateReach`, `applyProTempo`, `activate` and
    /// the read-back (see `WedgeCarry`).
    private(set) var wedgeCarry = WedgeCarry()

    /// A training drill run exists, from Start to End or Close (a pause and the finished screen
    /// included). The green cannot change meanwhile, so a drill ends on the green it began on.
    private(set) var isDrillActive = false

    /// When the stick's auto-off timer is due, as mirrored here; nil when none is running. The
    /// timer lives on the stick. This is only what the countdown on screen is drawn from, started
    /// from the minutes the app wrote and re-aligned with the minutes left the stick reports.
    private(set) var autoOffDeadline: Date?

    /// The pro tempo last picked in each mode, in memory only. It breaks a tie when the active profile
    /// matches several entries with identical numbers (Spieth and Scheffler's long putts); it never
    /// selects an entry the profile does not match. Observed, so the picker's label follows a pick.
    private(set) var lastPickedProTempo: [Mode: ProTempo] = [:]

    /// The pro tempo the stick plays, ties broken by the last pick in this mode; nil = Custom. On a
    /// stick without the swing length the swing is left out of the match: it plays one length.
    var selectedProTempo: ProTempo? {
        ProTempo.matching(state.playedSettings, preferring: lastPickedProTempo[state.settings.mode],
                          withSwing: state.swingSettable)
    }

    /// How a running training drill hears about the stick (see `DrillRunner`). Set by the runner.
    @ObservationIgnored var drillHooks: DrillHooks?

    @ObservationIgnored private let transport: TempoTransport
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: ConfigurationStore
    @ObservationIgnored private var configSaveTask: Task<Void, Never>?
    @ObservationIgnored private let testMode: Bool
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private var writeScheduler: WriteScheduler!
    @ObservationIgnored private var tokenCounter: UInt64 = 0
    @ObservationIgnored private let eventsCont: AsyncStream<AppEvent>.Continuation
    @ObservationIgnored private let puller: EventPuller
    @ObservationIgnored private var forwardTask: Task<Void, Never>?
    @ObservationIgnored private var pumpTask: Task<Void, Never>?
    @ObservationIgnored private var connectTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var joinDeadlineTask: Task<Void, Never>?
    @ObservationIgnored private var disbandTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var autoOffTask: Task<Void, Never>?
    @ObservationIgnored private var priorControl: Control = .loop
    @ObservationIgnored private var lastReachDrag: Int?
    /// What the strip drag in progress sets: the putt's reach, or a swing mode's swing length, and
    /// for the swing, the branch it moves on (fixed when it starts: `StripGeometry.dragsAboveShaftParallel`).
    @ObservationIgnored private var dragParam: Param = .reachLeds
    @ObservationIgnored private var dragAboveShaftParallel = true
    /// The putt ratio the last backswing edit coupled the downswing at, and the pair it produced.
    /// Reused while the putt still holds exactly that pair, so a stepper hold keeps one ratio from
    /// its first tick to its release, even where the downswing clamp bends the live ratio.
    @ObservationIgnored private var puttCoupling: (ratio: Double, backswingMs: Int, downswingMs: Int)?
    /// The putt settings and the mode a running drill found at its start, for `endDrill()`. Nil when
    /// none runs.
    @ObservationIgnored private var drillBefore: (putt: Profile, mode: Mode)?
    /// The followed putt length moved (`setGreen`) while a connected stick was in full swing, where a
    /// reach write would land in the full-swing profile, so the stick's putt length is stale. The next
    /// putt-mode read-back writes the suggestion instead of taking the stick's (`settlePuttReadBack`).
    /// Never set while disconnected or connecting, so the stick wins at connect; cleared at every
    /// putt-mode read-back, by any putt-mode reach write (a pick, a hand-set length, a configuration
    /// load, a drill), and on connect and disconnect. The web page's `puttReachOwed`.
    @ObservationIgnored private var puttReachOwed = false

    /// A first connect is waiting to seed the library until the stick's stroke model is resolved
    /// (`AppState.stickKin` set): the seed's migration rules depend on it, and the revision read is
    /// independent of the sync, so it may land after it. Set afresh by each connect, and only acted on
    /// while connected, so a connect that drops before the answer seeds nothing.
    @ObservationIgnored private var seedAwaitsStrokeModel = false
    /// The app's own per-mode profiles as the last sync found them, before it took the stick's values
    /// (`seedConfigurations` puts one back for a stick seen through an old characteristic list).
    @ObservationIgnored private var profilesBeforeSync: [Profile]?
    /// A through-swing write waiting for the stick's stroke model (`AppState.stickKin`): what it is
    /// sent depends on it (`ThroughStyle.written`). Sent once the model is resolved, the latest value
    /// only; dropped with the link.
    @ObservationIgnored private var throughAwaitingStrokeModel: (value: Int, token: WriteToken)?

    private static let connectTimeout: Double = 10
    private static let reconnectBackoff: [Double] = [1, 2, 4]
    private static let joinDeadline: Double = 5      // T_JOIN + margin (UX §5.2 / plan §12)
    private static let disbandTimeout: Double = 2    // short bound before re-send/reconcile (UX §5.5)

    init(transport: TempoTransport, scheduler: Scheduler, defaults: UserDefaults = .standard,
         store: ConfigurationStore = JSONConfigurationStore(), testMode: Bool = false,
         now: @escaping () -> Date = { Date() }) {
        self.transport = transport
        self.now = now
        self.scheduler = scheduler
        self.defaults = defaults
        self.store = store
        self.testMode = testMode

        let hasPrimed = defaults.bool(forKey: Keys.hasPrimed)
        let lastID = defaults.string(forKey: Keys.lastPeripheralID).flatMap(UUID.init).map(PeripheralID.init)
        // Built in a local: mutating self.state here would touch self before init completes.
        // Seed orientation from the cache for the stick we last talked to, so a cold launch draws
        // the strip the way that stick actually runs instead of snapping when the read-back lands.
        var initialState = AppState.initial(hasPrimed: hasPrimed, lastPeripheralID: lastID)
        if let lastID {
            initialState.flip = defaults.integer(forKey: Keys.flipPrefix + lastID.raw.uuidString)
                .clamped(to: Param.flip.clampRange)
        }

        // The standard lengths are stored the first time they stand in for a missing list, so their
        // ids, and with them the active length, mean the same at every later launch.
        let storedPresets = Self.loadPuttPresets(defaults)
        let presets = storedPresets ?? PuttDistance.standardPresets()
        if storedPresets == nil { Self.savePuttPresets(presets, defaults) }
        let storedConfigs = store.load()
        // The slope is stored only so that this launch can find what was following it: it starts Level.
        let storedGreen = Self.loadGreen(defaults)
        let levelGreen = storedGreen.level
        // The active length. An id that matches nothing (an install from before the list was stored)
        // is inferred from the stored configurations under the suggestion they were made on, so the
        // migration and the return to Level below judge them against the right length. Else the
        // 5 ft putt, which is what a fresh stick is set up for.
        let storedActiveID = defaults.string(forKey: Keys.activePuttPresetID)
        let model: PuttSuggestionModel = Self.storedPuttModelVersion(defaults) < PuttDistance.modelVersion
            ? .v1 : .v2(storedGreen)
        let activePresetID = storedActiveID.flatMap(UUID.init).flatMap { id in presets.contains { $0.id == id } ? id : nil }
            ?? PuttReachRebase.inferredPreset(storedConfigs,
                                              activeConfigID: defaults.string(forKey: Keys.activeConfigID).flatMap(UUID.init),
                                              presets: presets, model: model)?.id
            ?? presets.first?.id
        if let activePresetID, activePresetID.uuidString != storedActiveID {
            defaults.set(activePresetID.uuidString, forKey: Keys.activePuttPresetID)
        }
        let activePreset = presets.first { $0.id == activePresetID }
        // Until a stick says otherwise, the putt is on the length the active preset stands for on
        // this green (the defaults' 23 LEDs is the 5 ft suggestion on the default green only).
        if let activePreset {
            let putt = initialState.settings.profiles[Int(Mode.putt.rawValue)]
            initialState.settings.profiles[Int(Mode.putt.rawValue)].reachLeds = activePreset.savedReachLeds
                ?? PuttDistance.suggest(feet: activePreset.feet, downswingMs: putt.downswingMs,
                                        release: putt.release, green: levelGreen).reach
        }
        state = initialState
        puttPresets = presets
        activePuttPresetID = activePresetID
        green = levelGreen
        wedgeCarry = WedgeCarry.decoded(defaults.data(forKey: Keys.wedgeCarry))

        // Locals: reading the @Observable properties here would touch self.
        let migrated = Self.migratedToCurrentModels(storedConfigs, presets: presets, activePresetID: activePresetID,
                                                    store: store, defaults: defaults)
        let loaded = Self.leveled(migrated, preset: activePreset, from: storedGreen, store: store, defaults: defaults)
        configurations = loaded
        activeConfigID = defaults.string(forKey: Keys.activeConfigID).flatMap(UUID.init)
        if !loaded.isEmpty { defaults.set(true, forKey: Keys.hasSeeded) }

        let (stream, cont) = AsyncStream<AppEvent>.makeStream(bufferingPolicy: .unbounded)
        eventsCont = cont
        puller = EventPuller(stream)

        writeScheduler = WriteScheduler(scheduler: scheduler) { [weak self] param, value, token in
            self?.sendEdit(param, value, token)
        }

        // Forward BLE events into the unified AppEvent channel (both modes).
        // Keep `self` weak INSIDE the loop (re-checked per event) so the task never
        // strongly pins the controller across the infinite await — no retain cycle.
        forwardTask = Task { [weak self, events = transport.events] in
            for await event in events {
                guard let self else { return }
                self.eventsCont.yield(.ble(event))
            }
        }
        // Production pump. In test mode the test drives processNextEvent() instead.
        if !testMode {
            pumpTask = Task { [weak self] in
                while let event = await self?.puller.next() {
                    self?.handle(event)
                }
            }
        }
    }

    /// Once per install for each: move the stored configurations to putt model 2 (`PuttModelMigration`)
    /// and to the kinematics 3 full swing (`FullModelMigration`), in that order, as the firmware runs its
    /// version 2 and 3 rules, and add the Wedge shot to a library from before it. One save for both,
    /// and only if they changed a configuration, so an empty first launch writes no file. Each version
    /// is recorded once its rules have run.
    private static func migratedToCurrentModels(_ loaded: [Configuration], presets: [PuttPreset], activePresetID: UUID?,
                                                store: ConfigurationStore, defaults: UserDefaults) -> [Configuration] {
        let puttPending = storedPuttModelVersion(defaults) < PuttDistance.modelVersion
        let fullVersion = storedFullModelVersion(defaults)
        let fullPending = fullVersion < FullModelMigration.currentVersion
        var migrated = loaded
        if puttPending {
            migrated = PuttModelMigration.migrate(configs: migrated, presets: presets, activePresetID: activePresetID)
        }
        if fullPending { migrated = FullModelMigration.migrate(configs: migrated, from: fullVersion) }
        if migrated != loaded { store.save(migrated) }
        if puttPending { defaults.set(PuttDistance.modelVersion, forKey: Keys.puttModelVersion) }
        if fullPending { defaults.set(FullModelMigration.currentVersion, forKey: Keys.fullModelVersion) }
        return migrated
    }

    /// The putt model the stored configurations were last migrated to; a missing version is model 1.
    private static func storedPuttModelVersion(_ defaults: UserDefaults) -> Int {
        defaults.object(forKey: Keys.puttModelVersion) as? Int ?? 1
    }

    /// The full-swing model the stored configurations were last migrated to; a missing version is 2.
    private static func storedFullModelVersion(_ defaults: UserDefaults) -> Int {
        defaults.object(forKey: Keys.fullModelVersion) as? Int ?? 2
    }

    /// At launch: every putt configuration following the suggestion on the stored green follows the
    /// same green on the level, and the stored slope becomes Level (plan 3.5). Saves only a change.
    private static func leveled(_ configs: [Configuration], preset: PuttPreset?, from stored: GreenConditions,
                                store: ConfigurationStore, defaults: UserDefaults) -> [Configuration] {
        let level = stored.level
        guard stored != level else { return configs }
        let moved = PuttReachRebase.rebase(configs, preset: preset, from: .v2(stored), to: .v2(level))
        if moved != configs { store.save(moved) }
        saveGreen(level, defaults)
        return moved
    }

    /// The stored green, clamped and snapped; the default when there is none or it is unreadable.
    private static func loadGreen(_ defaults: UserDefaults) -> GreenConditions {
        guard let data = defaults.data(forKey: Keys.greenConditions),
              let stored = try? JSONDecoder().decode(GreenConditions.self, from: data) else { return .default }
        return stored.clamped()
    }

    private static func saveGreen(_ green: GreenConditions, _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(green) { defaults.set(data, forKey: Keys.greenConditions) }
    }

    /// Reference wrapper so the AsyncStream iterator can be advanced across `await`
    /// without mutating a MainActor-isolated stored property. Used single-threaded.
    nonisolated private final class EventPuller: @unchecked Sendable {
        private var iterator: AsyncStream<AppEvent>.AsyncIterator
        init(_ stream: AsyncStream<AppEvent>) { iterator = stream.makeAsyncIterator() }
        func next() async -> AppEvent? { await iterator.next() }
    }

    enum Keys {
        static let hasPrimed = "hasPrimed"
        static let lastPeripheralID = "lastPeripheralID"
        static let activeConfigID = "activeConfigID"
        static let hasSeeded = "hasSeededConfigs"
        /// Prefix for the per-stick orientation cache; the peripheral UUID is appended.
        /// Cached only so the visualizer opens in the right orientation before the connect
        /// read-back lands — the device NVS stays authoritative (DESIGN.md §2).
        static let flipPrefix = "flip."
        static let puttPresets = "puttPresets"
        static let activePuttPresetID = "activePuttPresetID"
        /// The putt model the stored configurations were last migrated to; absent = 1.
        static let puttModelVersion = "puttModelVersion"
        /// The full-swing model the stored configurations were last migrated to; absent = 2.
        static let fullModelVersion = "fullModelVersion"
        /// The green and the personal calibration, `GreenConditions` as JSON `{ stimp, slopePct, pastIn, cal }`.
        static let greenConditions = "greenConditions.v1"
        /// The Carry card's inputs, `WedgeCarry` as JSON `{ carryYd, loftDeg, trajectory, cal, model }`.
        static let wedgeCarry = "wedgeCarry.v1"
    }

    func stop() {
        forwardTask?.cancel()
        pumpTask?.cancel()
        connectTimeoutTask?.cancel()
        reconnectTask?.cancel()
        autoOffTask?.cancel()
        flushPendingConfigSave()   // don't lose an in-flight edit on teardown
        eventsCont.finish()
    }

    // MARK: Event pump

    /// Test-mode pump: drains and handles exactly one AppEvent.
    func processNextEvent() async {
        if let event = await puller.next() { handle(event) }
    }

    private func handle(_ event: AppEvent) {
        let wasConnectedPhase = state.isConnectedPhase
        let wasConnected = isConnected(state)
        let priorFlip = state.flip
        let wasOff = state.control == .off
        let wasSingle = state.control == .single
        if case .ble(.syncComplete) = event, state.connection == .syncing { profilesBeforeSync = state.settings.profiles }
        let (newState, effects) = AppReducer.reduce(state, event)
        state = newState
        for effect in effects { run(effect) }
        // A single stroke ends with the stick settling on Stop and saying so on `control` (NOTIFY).
        // That report, not a clock here, is what moves a training drill on, so its count follows
        // what the stick actually played.
        if wasSingle, state.control == .idle, case .ble(.value(.control, _)) = event { drillHooks?.strokeEnded() }
        // The stick turned itself off (auto-off timer), or the link went: a drill can no longer run.
        if !wasOff, state.control == .off { drillHooks?.interrupted(.stickOff) }
        if wasConnected, !isConnected(state) { drillHooks?.interrupted(.linkLost) }
        // The stick turned itself off in the middle of a reach drag. The drag was holding it in
        // preview, so what to return to is what the drag interrupted, which only this shell knows.
        if !wasOff, state.control == .off, state.previewActive { state.controlBeforeOff = priorControl }
        // Seed from this stick's cache the moment we know which stick it is, so switching between
        // two differently-oriented sticks does not draw the previous one's orientation until the
        // read-back lands.
        // The putt settings were just read back in putt mode: an owed length is written now.
        if case .ble(.value(.reachLeds, _)) = event, isConnected(state), state.settings.mode == .putt {
            settlePuttReadBack()
        }
        // The Wedge values were just read from the stick (at connect, or the read-back's last value):
        // a followed carry stops if the stick holds another swing. It never starts following here.
        if isConnected(state), state.settings.mode == .wedge {
            if !wasConnected { wedgeCarry.adopt(wedgeProfile) }
            else if case .ble(.value(let p, _)) = event, p == Param.perModeParams.last { wedgeCarry.adopt(wedgeProfile) }
        }
        if wasConnected, !isConnected(state) { puttReachOwed = false }
        if case .ble(.disconnected) = event { throughAwaitingStrokeModel = nil }
        if let held = throughAwaitingStrokeModel, state.stickKin != nil, isConnected(state) {
            throughAwaitingStrokeModel = nil
            transport.send(.write(.through, value: sent(.through, held.value), token: held.token))
        }
        if case .ble(.connecting(let id)) = event {
            puttReachOwed = false                 // the stick wins at connect
            state.flip = defaults.integer(forKey: Keys.flipPrefix + id.raw.uuidString)
                .clamped(to: Param.flip.clampRange)
        }
        // Cache on CONFIRMATION rather than on change. Connecting a second stick that happens to
        // share the displayed orientation changes nothing, so a change-triggered cache would never
        // write that stick's key — and a missing key reads back as 0, i.e. "not reversed".
        var flipConfirmed = false
        if case .ble(.value(.flip, _)) = event { flipConfirmed = true }
        if flipConfirmed || state.flip != priorFlip { cacheFlip(state.flip) }
        // Safety net: a disconnect/teardown mid-drag must strand nothing.
        if wasConnectedPhase, !state.isConnectedPhase, (state.previewActive || state.reachDragActive) {
            forceClearPreview()
        }
        // On reaching a fully-synced connection: seed once (first run), otherwise re-apply
        // the active config so the strip matches what the list/now-practicing bar claims.
        if !wasConnected, isConnected(state) {
            onConnected()
        } else if seedAwaitsStrokeModel, isConnected(state), let stick = state.stickKin {
            seedAwaitsStrokeModel = false
            // A configuration the golfer added while the seed waited is theirs: the library is no longer
            // a first run's.
            if configurations.isEmpty, !defaults.bool(forKey: Keys.hasSeeded) { seedConfigurations(stick: stick) }
        }
    }

    private func onConnected() {
        seedAwaitsStrokeModel = false
        if configurations.isEmpty, !defaults.bool(forKey: Keys.hasSeeded) {
            if let stick = state.stickKin { seedConfigurations(stick: stick) } else { seedAwaitsStrokeModel = true }
        } else if let id = activeConfigID, configurations.contains(where: { $0.id == id }) {
            activate(id, haptic: false)   // silent re-apply; the sync already gave success feedback
        }
    }

    /// Flush any debounced config save immediately (call before the app suspends so a
    /// just-tuned value is never lost). Cheap: the library is small.
    func flushPendingConfigSave() {
        guard configSaveTask != nil else { return }
        configSaveTask?.cancel()
        configSaveTask = nil
        store.save(configurations)
    }

    private func isConnected(_ s: AppState) -> Bool {
        if case .connected = s.connection { return true }
        return false
    }

    /// Whether a fully-synced trainer is attached. When false, every intent below still
    /// mutates local state (the library is the source of truth) but sends nothing over
    /// BLE — so editing while disconnected can't strand write-reconciliation bookkeeping,
    /// and the edits land on the device the next time the active config is applied.
    private var isDeviceConnected: Bool { isConnected(state) }

    private func feed(_ event: AppEvent) { eventsCont.yield(event) }

    // MARK: Effects

    private func run(_ effect: Effect) {
        switch effect {
        case .send(let command):
            transport.send(command)
        case .armConnectTimeout:
            armConnectTimeout()
        case .cancelConnectTimeout:
            connectTimeoutTask?.cancel(); connectTimeoutTask = nil
        case .armReconnect(let attempt):
            armReconnect(attempt)
        case .cancelReconnect:
            reconnectTask?.cancel(); reconnectTask = nil
        case .ensureCentral:
            transport.send(.ensureCentral)
        case .setLastPeripheral(let id):
            persistLast(id)
        case .haptic(let kind):
            emitHaptic(kind)
        case .armJoinDeadline(let candidate):
            armJoinDeadline(candidate)
        case .cancelJoinDeadline:
            joinDeadlineTask?.cancel(); joinDeadlineTask = nil
        case .armDisbandTimeout:
            armDisbandTimeout()
        case .cancelDisbandTimeout:
            disbandTimeoutTask?.cancel(); disbandTimeoutTask = nil
        case .armAutoOff(let minutes):
            armAutoOff(minutes)
        case .syncAutoOff(let minutes):
            syncAutoOff(minutes)
        case .cancelAutoOff:
            autoOffTask?.cancel(); autoOffTask = nil
            autoOffDeadline = nil
        }
    }

    /// Start mirroring an auto-off countdown of `minutes` from now. When it runs out the reducer
    /// shows the stick as off, the same moment the stick does it for itself.
    private func armAutoOff(_ minutes: Int) {
        autoOffTask?.cancel()
        let seconds = Double(minutes) * 60
        autoOffDeadline = now().addingTimeInterval(seconds)
        autoOffTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(seconds, as: .autoOff) } catch { return }
            if Task.isCancelled { return }
            self.feed(.timer(.autoOffExpired))
        }
    }

    /// The stick reported its minutes left. It reports whole minutes, rounded up, which is coarser
    /// than a countdown already running here: keep that one while the two agree, so re-reading the
    /// stick (loading a configuration does) does not make the display jump back up to a round
    /// minute. Restart from the stick's figure when they disagree or nothing is running here, which
    /// is the first read after connecting.
    private func syncAutoOff(_ minutes: Int) {
        if let deadline = autoOffDeadline {
            let left = deadline.timeIntervalSince(now())
            if left > 0, Int((left / 60).rounded(.up)) == minutes { return }
        }
        armAutoOff(minutes)
    }

    private func armJoinDeadline(_ candidate: PeripheralID) {
        joinDeadlineTask?.cancel()
        joinDeadlineTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(Self.joinDeadline, as: .joinDeadline) } catch { return }
            if Task.isCancelled { return }
            self.feed(.timer(.joinDeadline(candidate: candidate)))
        }
    }

    private func armDisbandTimeout() {
        disbandTimeoutTask?.cancel()
        disbandTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(Self.disbandTimeout, as: .disbandTimeout) } catch { return }
            if Task.isCancelled { return }
            self.feed(.timer(.disbandTimeout))
        }
    }

    private func armConnectTimeout() {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(Self.connectTimeout, as: .connectTimeout) } catch { return }
            if Task.isCancelled { return }
            self.feed(.timer(.connectTimedOut))
        }
    }

    private func armReconnect(_ attempt: Int) {
        reconnectTask?.cancel()
        let backoff = Self.reconnectBackoff[min(attempt - 1, Self.reconnectBackoff.count - 1)]
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(backoff, as: .reconnectBackoff) } catch { return }
            if Task.isCancelled { return }
            self.feed(.timer(.reconnectTick(attempt: attempt)))
        }
    }

    // MARK: Intents — connection

    /// Build the lazy central without scanning (primed relaunch; ConnectionSheet.onAppear).
    func ensureCentral() { transport.send(.ensureCentral) }

    func beginScan() {
        defaults.set(true, forKey: Keys.hasPrimed)
        state.discovered = []
        state.lastError = nil
        state.connection = .scanning
        transport.send(.startScan)
    }

    func stopScan() {
        transport.send(.stopScan)
        if case .scanning = state.connection { state.connection = .idle }
    }

    func connect(_ id: PeripheralID) {
        transport.send(.connect(id))
    }

    func reconnectLast() {
        guard let id = state.lastConnectedID else { return }
        transport.send(.reconnect(id))
    }

    func disconnect() {
        puttReachOwed = false
        state.connection = .idle           // set first so the inbound .disconnected is ignored (not a drop)
        state.discovered = []
        state.set = .initial               // deliberate leave: drop the set view (else setDisplay shows a
                                           // frozen "Reconnecting" while idle, and a stale set leaks into
                                           // a connect to a different trainer via forgetDevice()).
        joinDeadlineTask?.cancel(); joinDeadlineTask = nil        // no add/disband timer may outlive the link (HIGH 4)
        disbandTimeoutTask?.cancel(); disbandTimeoutTask = nil
        transport.send(.disconnect)
    }

    func forgetDevice() {
        if let id = state.lastConnectedID {          // drop this stick's cached orientation with it
            defaults.removeObject(forKey: Keys.flipPrefix + id.raw.uuidString)
        }
        state.flip = 0
        persistLast(nil)
        state.lastConnectedID = nil
        disconnect()
    }

    func clearError() { state.lastError = nil }

    func clearSetNotice() { state.setNotice = nil }

    // MARK: Intents — sync (multi-stick)

    /// Open the add-a-stick scan. Runs while still connected to the leader; candidates land in
    /// `state.set.candidateScan` (the leader itself is filtered out by the reducer).
    func beginAddScan() {
        guard isDeviceConnected else { return }
        state.set.phase = .scanForAdd
        state.set.candidateScan = []
        transport.send(.startScan)
    }

    /// Abandon the add flow. Reverts leader A if it was already promoted, so no zombie leader is
    /// left with its radio up (UX §5.2 / plan §5.3-5).
    func cancelAddScan() {
        transport.send(.stopScan)
        transport.send(.cancelCandidate)                   // abort any in-flight candidate link (Fix C/D)
        joinDeadlineTask?.cancel(); joinDeadlineTask = nil
        // Adding to an ALREADY-LIVE set (F>0)? Cancelling must preserve it — just drop the candidate and
        // stay synced. Disbanding/clearing here would dissolve the whole set the user still has (BLOCKER 2).
        if state.set.followerCount > 0 {
            state.set.phase = .synced
            state.set.pendingKey = nil
            state.set.candidateScan = []
            return
        }
        // First-follower add: A was told becomeLeader → tear it back down and drop the (empty) set view.
        switch state.set.phase {
        case .forming, .failed: transport.send(.disband)
        default: break
        }
        state.set = .initial
    }

    /// Add the chosen candidate to a set. Order matters (plan §6): A leads FIRST, then the candidate
    /// joins an already-live session. Success is confirmed later by A's follower-count, not the drop.
    func addStick(_ candidate: PeripheralID) {
        guard isDeviceConnected else { return }
        let key = SessionKey(raw: UUID())
        state.set.formingBase = state.set.followerCount   // join = a RISE above this; also marks add-to-live-set
        state.set.phase = .forming(candidate: candidate)
        state.set.pendingKey = key
        transport.send(.stopScan)
        transport.send(.becomeLeader(key))            // A leads (WiFi up) before the candidate joins
        transport.send(.subscribeFollowerStatus)      // watch …0012 for the count rise (the real signal)
        transport.send(.connectCandidate(candidate))  // transient 2nd link → joinSession on candidateConnected
        armJoinDeadline(candidate)
    }

    /// Blink a stick's LEDs so the user can bind a roster row to a physical stick.
    func blink(_ id: PeripheralID) {
        guard isDeviceConnected else { return }
        transport.send(.identify(id))
    }

    /// Stop syncing — dissolve the set. Resolves on an observed F→0, never on send (UX §5.5).
    func stopSyncing() {
        guard case .synced = state.set.phase else { return }
        state.set.phase = .disbanding
        state.set.disbandRetried = false
        transport.send(.disband)
        armDisbandTimeout()
    }

    // MARK: Intents — settings

    /// Switch the stick to `mode`. The Wedge shot needs a stick with …001a: on one without it this
    /// changes nothing (its configurations say why).
    func setMode(_ mode: Mode) {
        guard !state.reachDragActive, mode != .wedge || state.wedgeAvailable else { return }
        // Clear per-mode pending synchronously so the read-back isn't dropped by the stale-read guard.
        // Also cancel any sub-33ms throttle so a stale per-mode value can't land on the new profile.
        for p in Param.perModeParams {
            writeScheduler.cancelPending(p)
            if let t = state.pending[p] { state.inFlightValue[t] = nil; state.pending[p] = nil }
        }
        state.settings.mode = mode
        writeMode(mode)
        if isDeviceConnected { transport.send(.readPerModeChars) }
        emitHaptic(.selection)
    }

    /// Transport: Stop / Set point / Run / Once. Choosing one while the stick is off turns it on in
    /// that state, since any control value other than off does. Off itself goes through `setPower`.
    func setControl(_ control: Control) {
        drillHooks?.interrupted(.userTransport)     // the golfer took the stick back from a drill
        if control == .off { setPower(false); return }
        state.control = control
        rawWrite(.control, Int(control.rawValue))
        emitHaptic(.selection)
    }

    // MARK: Intents — power and auto-off timer

    /// Turn the stick off (strip dark, still connected) or back on.
    ///
    /// Device-only, like `setFlip`: with no link, or on firmware without an off state, there is
    /// nothing to turn off, so this changes nothing rather than showing a state the stick is not in.
    func setPower(_ on: Bool) {
        guard state.canPower else { return }
        drillHooks?.interrupted(.userTransport)
        if on {
            guard state.control == .off else { return }
            let target = Control.afterPowerOn(from: state.controlBeforeOff)
            state.control = target
            rawWrite(.control, Int(target.rawValue))
        } else {
            guard state.control != .off else { return }
            // A reach drag holds the stick in preview; return to what the drag interrupted.
            state.controlBeforeOff = state.previewActive ? priorControl : state.control
            forceClearPreview()
            dropAutoOff()                       // turning off by hand ends the timer on the stick too
            state.control = .off
            rawWrite(.control, Int(Control.off.rawValue))
        }
        emitHaptic(.selection)
    }

    /// Set the stick's auto-off timer to `minutes` from now, or cancel it with 0.
    ///
    /// Its own intent rather than `commit(_:_:)` for the same reason as `setFlip`: the timer is
    /// runtime state on the stick, not part of a saved configuration. Unavailable while the stick
    /// is off, when there is nothing left to turn off.
    func setAutoOff(minutes: Int) {
        guard state.canPower, state.control != .off else { return }
        let v = minutes.clamped(to: Param.autoOff.clampRange)
        state.autoOffMinutes = v
        state.autoOffPick = v > 0 ? v : nil
        run(v > 0 ? .armAutoOff(minutes: v) : .cancelAutoOff)
        let token = mintAndTrack(.autoOff, v)
        writeScheduler.commit(.autoOff, v, token)
        emitHaptic(.selection)
    }

    /// A tap on a duration: start that timer, or cancel it if it is the one already running.
    func toggleAutoOff(minutes: Int) {
        setAutoOff(minutes: state.autoOffPick == minutes ? 0 : minutes)
    }

    /// Forget the timer locally, with no write: for when the stick clears it itself.
    private func dropAutoOff() {
        writeScheduler.cancelPending(.autoOff)
        if let t = state.pending[.autoOff] { state.inFlightValue[t] = nil; state.pending[.autoOff] = nil }
        state.autoOffMinutes = 0
        state.autoOffPick = nil
        run(.cancelAutoOff)
    }

    /// Commit a tunable on release (immediate, latest-wins). In the Wedge shot a hand-set swing length
    /// or release stops the Carry card following, and a downswing moves a followed swing with it.
    func commit(_ param: Param, _ value: Int) {
        carryHandEdit(param, value)
        commit(param, value, puttDownswing: coupledPuttDownswing(param, value))
        if param == .downswingMs, state.settings.mode == .wedge { followCarry() }
    }

    /// Commit a tunable. `puttDownswing` is what a putt backswing edit sets the downswing to: the
    /// ratio coupling for an ordinary edit, a pro's exact downswing for `applyProTempo`.
    private func commit(_ param: Param, _ value: Int, puttDownswing: Int?) {
        guard state.editable(param) else { return }     // the stick plays one swing length: keep the app's
        let v = param == .aim2Led ? snapAim2Led(value) : value.clamped(to: param.clampRange)
        state.settings.apply(v, for: param)
        if canWrite(param) {
            let token = mintAndTrack(param, v)
            writeScheduler.commit(param, v, token)
        }
        // Putt: a backswing time carries the downswing with it, and release stays 0 (uniform acceleration).
        if param == .backswingMs, state.settings.mode == .putt, let derived = puttDownswing {
            let followedSuggestion = isOnSuggestedPuttReach      // read BEFORE the downswing moves the suggestion
            if state.settings.active.downswingMs != derived { commit(.downswingMs, derived) }
            if state.settings.active.release != 0 { commit(.release, 0) }   // no late-hit shaping on the putt
            // A quicker stroke needs less backswing for the same putt, so a preset that was on its
            // suggested length follows the tempo. One the golfer saved for themselves is left alone.
            if followedSuggestion, let preset = activePuttPreset {
                let reach = puttReach(for: preset)
                if state.settings.active.reachLeds != reach { commit(.reachLeds, reach) }
            }
        }
        // The swing length moved the amber marker: re-snap the purple dot off it, as the stick does to
        // its own copy on this write, whether or not the dot is on, so the two stay the same.
        if param == .swingDeg, state.settings.mode.isSwing {
            let snapped = snapAim2Led(state.settings.active.aim2Led)
            if snapped != state.settings.active.aim2Led { commit(.aim2Led, snapped) }
        }
        touchActiveConfig()   // keep the active config in step with this edit
    }

    /// Live drag of a tunable (throttled trailing-edge).
    func drag(_ param: Param, _ value: Int) {
        guard state.editable(param) else { return }
        carryHandEdit(param, value)
        let derived = coupledPuttDownswing(param, value)        // from the values BEFORE this tick
        let v = param == .aim2Led ? snapAim2Led(value) : value.clamped(to: param.clampRange)
        state.settings.apply(v, for: param)
        if canWrite(param) {
            let token = mintAndTrack(param, v)
            writeScheduler.throttle(param, v, token)
        }
        if let derived { drag(.downswingMs, derived) }
        touchActiveConfig()
    }

    /// Whether a write for `param` can go to the connected stick. A stick whose firmware lacks an
    /// optional characteristic still takes every other write: loading a configuration or resetting
    /// to defaults must skip the one it does not have, not fail and raise a write error for it. And
    /// a value that moves nothing in the mode the stick is in is not sent (`Param.isWritten(in:)`):
    /// every write, single or bulk, comes through here, after the mode it is for is set.
    private func canWrite(_ param: Param) -> Bool {
        isDeviceConnected && !state.unsupportedParams.contains(param) && param.isWritten(in: state.settings.mode)
            && !(param.scope == .perMode && state.holdsPerModeEdits)
    }

    // MARK: Tempo (putt ratio coupling, pro presets)

    /// The downswing a putt backswing edit to `value` carries with it, or nil when `param` is not
    /// the putt backswing. The downswing keeps the ratio the stroke had BEFORE the edit, snapped to
    /// one decimal (`PuttTempo`), so the default 670 / 317 (2.1) → 900 gives 429 and Woods' 660 / 300
    /// (2.2) → 700 gives 318. The snap means a round trip need not return to the same pair: 670 / 317
    /// → 680 → 670 lands on 670 / 319.
    /// Editing the downswing alone changes only the downswing, and with it the ratio.
    private func coupledPuttDownswing(_ param: Param, _ value: Int) -> Int? {
        guard param == .backswingMs, state.settings.mode == .putt else { return nil }
        let p = state.settings.active
        let ratio: Double
        if let c = puttCoupling, c.backswingMs == p.backswingMs, c.downswingMs == p.downswingMs {
            ratio = c.ratio                                      // still on the pair the last tick wrote
        } else {
            ratio = PuttTempo.ratio(backswing: p.backswingMs, downswing: p.downswingMs)
        }
        let backswing = value.clamped(to: Param.backswingMs.clampRange)
        let downswing = PuttTempo.downswingMs(forBackswing: backswing, ratio: ratio)
        puttCoupling = (ratio, backswing, downswing)
        return downswing
    }

    /// Put a pro tempo for the current mode on the stick, exactly. An entry for the other mode is ignored.
    /// - Putt: the same commit as a backswing edit (writes, the saved configuration, release to 0, a
    ///   suggested putt length following the tempo), except the downswing is the pro's rather than coupled.
    /// - Full swing: backswing, downswing, top pause, swing length and release, the five values an entry
    ///   is matched on, as five ordinary commits, all written even when unchanged. The swing-length commit
    ///   may move the aiming dot off the new amber (its own write, between the swing length and the
    ///   release). Nothing else (reach, follow-through) moves.
    /// Either way it becomes the mode's last pick, so it shows as selected over an entry with the same numbers.
    func applyProTempo(_ tempo: ProTempo) {
        guard tempo.mode == state.settings.mode else { return }
        lastPickedProTempo[tempo.mode] = tempo
        emitHaptic(.selection)
        switch tempo.mode {
        case .putt:
            puttCoupling = nil
            commit(.backswingMs, tempo.backswingMs, puttDownswing: tempo.downswingMs)
        case .full, .wedge:                      // all five values an entry is matched on
            // A followed carry stops before the preset's downswing is committed, so nothing re-suggests
            // over the preset's swing and release.
            if tempo.mode == .wedge { wedgeCarry.stop() }
            commit(.backswingMs, tempo.backswingMs, puttDownswing: nil)
            commit(.downswingMs, tempo.downswingMs, puttDownswing: nil)
            commit(.topHoldMs, tempo.topHoldMs, puttDownswing: nil)
            commit(.swingDeg, tempo.swingDeg, puttDownswing: nil)
            commit(.release, tempo.release, puttDownswing: nil)
            // Then the card takes the preset's club: its loft, and its estimated carry on the stepper.
            if tempo.mode == .wedge, let loft = tempo.loftDeg,
               wedgeCarry.pickedPreset(loftDeg: loft, played: wedgeProfile) { storeCarry() }
        }
    }

    // MARK: Putt-length presets

    private var puttProfile: Profile { state.settings.profiles[Int(Mode.putt.rawValue)] }
    private var puttReachLeds: Int { puttProfile.reachLeds }

    var activePuttPreset: PuttPreset? { puttPresets.first { $0.id == activePuttPresetID } }

    /// The suggested backswing for a putt of `feet` with `tempo`'s downswing and release, on the
    /// current green. Every suggestion the app makes comes from here.
    private func suggestion(feet: Double, tempo: Profile) -> PuttDistance.Suggestion {
        PuttDistance.suggest(feet: feet, downswingMs: tempo.downswingMs, release: tempo.release, green: green)
    }

    private func suggestedReach(feet: Double, tempo: Profile) -> Int { suggestion(feet: feet, tempo: tempo).reach }

    /// The suggested backswing for a preset at the current putt tempo, with its strip and slope flags.
    func puttSuggestion(for preset: PuttPreset) -> PuttDistance.Suggestion { suggestion(feet: preset.feet, tempo: puttProfile) }

    /// The suggested backswing length for a preset at the current putt tempo.
    func suggestedPuttReach(for preset: PuttPreset) -> Int { puttSuggestion(for: preset).reach }

    /// The backswing length a preset stands for: the golfer's own if they saved one, else the suggestion.
    func puttReach(for preset: PuttPreset) -> Int { puttReach(for: preset, tempo: puttProfile) }

    /// The same, for a putt played with `tempo` (a default profile that is about to be written).
    private func puttReach(for preset: PuttPreset, tempo: Profile) -> Int {
        preset.savedReachLeds ?? suggestedReach(feet: preset.feet, tempo: tempo)
    }

    /// True when the stick's backswing length differs from what the active preset stands for,
    /// i.e. the golfer has adjusted it and not yet saved or discarded the change.
    var puttReachIsUnsaved: Bool {
        guard let preset = activePuttPreset else { return false }
        return puttReachLeds != puttReach(for: preset)
    }

    /// True when the active preset has no saved length and the stick is on its suggestion: the
    /// length follows the tempo and the green.
    var isOnSuggestedPuttReach: Bool {
        guard let preset = activePuttPreset, preset.savedReachLeds == nil else { return false }
        return puttReachLeds == suggestedPuttReach(for: preset)
    }

    /// Switch to a putt length: sets the backswing length on the stick straight away.
    func selectPuttPreset(_ id: UUID) {
        guard let preset = puttPresets.first(where: { $0.id == id }), state.settings.mode == .putt else { return }
        activePuttPresetID = id
        defaults.set(id.uuidString, forKey: Keys.activePuttPresetID)
        emitHaptic(.selection)
        commit(.reachLeds, puttReach(for: preset))
    }

    /// Add a putt length of the golfer's choosing (or select it if it already exists). It starts on
    /// its suggested backswing, so it works the moment it is added.
    @discardableResult
    func addPuttPreset(feet: Double) -> UUID {
        let f = (feet * 2).rounded() / 2                              // half-foot steps are plenty
        let clamped = min(max(f, PuttDistance.feetRange.lowerBound), PuttDistance.feetRange.upperBound)
        if let existing = puttPresets.first(where: { $0.feet == clamped }) {
            selectPuttPreset(existing.id); return existing.id
        }
        let preset = PuttPreset(feet: clamped)
        puttPresets.append(preset)
        puttPresets.sort { $0.feet < $1.feet }
        savePuttPresets()
        selectPuttPreset(preset.id)
        return preset.id
    }

    /// Remove a putt length. The last one cannot be removed; removing the active one moves to the nearest.
    func removePuttPreset(_ id: UUID) {
        guard puttPresets.count > 1, let index = puttPresets.firstIndex(where: { $0.id == id }) else { return }
        puttPresets.remove(at: index)
        savePuttPresets()
        if activePuttPresetID == id {
            selectPuttPreset(puttPresets[min(index, puttPresets.count - 1)].id)
        }
    }

    /// Keep the stick's current backswing length as the golfer's own for the active putt length.
    func savePuttReachToActivePreset() {
        guard let index = puttPresets.firstIndex(where: { $0.id == activePuttPresetID }) else { return }
        let reach = puttReachLeds
        // Saving the suggestion itself stores nothing, so it keeps following the tempo.
        puttPresets[index].savedReachLeds = reach == suggestedPuttReach(for: puttPresets[index]) ? nil : reach
        savePuttPresets()
        emitHaptic(.selection)
    }

    /// Discard the golfer's own length (and any unsaved adjustment) and go back to the suggestion.
    func resetActivePuttPresetToSuggested() {
        guard let index = puttPresets.firstIndex(where: { $0.id == activePuttPresetID }) else { return }
        puttPresets[index].savedReachLeds = nil
        savePuttPresets()
        emitHaptic(.selection)
        if state.settings.mode == .putt { commit(.reachLeds, suggestedPuttReach(for: puttPresets[index])) }
    }

    // MARK: The Carry card (Wedge)

    private var wedgeProfile: Profile { state.settings.profiles[Int(Mode.wedge.rawValue)] }

    /// The card's suggestion for the asked carry, at the Wedge downswing.
    var carrySuggestion: WedgeDistance.Suggestion { wedgeCarry.suggestion(downswingMs: wedgeProfile.downswingMs) }

    /// What the Wedge swing on show carries.
    var carryEstimate: WedgeDistance.Carry { wedgeCarry.estimate(wedgeProfile) }

    /// The most a full swing reaches at the Wedge downswing, for the out-of-reach line.
    var carryAboutYd: Int { wedgeCarry.aboutYd(downswingMs: wedgeProfile.downswingMs) }

    /// The last Wedge preset picked, while the Wedge profile still plays its numbers.
    var pickedWedgePreset: ProTempo? {
        guard let t = lastPickedProTempo[.wedge], t.matches(wedgeProfile) else { return nil }
        return t
    }

    /// Change the card's inputs: the loft, the trajectory, the calibration, or (`ask`) a carry, which
    /// follows again. A followed carry moves the Wedge swing with it. Only in the Wedge shot.
    func setCarry(_ next: WedgeCarry.Inputs, ask: Bool = false) {
        guard state.settings.mode == .wedge else { return }
        if wedgeCarry.change(to: next, ask: ask) { storeCarry() }
        followCarry()
    }

    /// The carry stepper, one yard.
    func stepCarry(up: Bool) {
        var next = wedgeCarry.inputs
        next.carryYd += up ? 1 : -1
        setCarry(next, ask: true)
    }

    /// The loft stepper, one degree.
    func stepLoft(up: Bool) {
        var next = wedgeCarry.inputs
        next.loftDeg += up ? 1 : -1
        setCarry(next)
    }

    func setTrajectory(_ trajectory: WedgeDistance.Trajectory) {
        var next = wedgeCarry.inputs
        next.trajectory = trajectory
        setCarry(next)
    }

    /// "Suggest again": follow the asked carry once more.
    func suggestCarryAgain() { setCarry(wedgeCarry.inputs, ask: true) }

    /// A typed carry, held to the stepper's range (the card says so). False, and nothing changes, for
    /// anything that is not a positive number of yards.
    @discardableResult
    func setCarryTyped(yards: Double) -> Bool {
        guard state.settings.mode == .wedge, let changed = wedgeCarry.askTyped(yards: yards) else { return false }
        if changed { storeCarry() }
        followCarry()
        return true
    }

    /// Whether Calibrate is unavailable: the card follows a carry out of reach, so no swing shows.
    var carryCalibrationBlocked: Bool { wedgeCarry.calibrationBlocked(downswingMs: wedgeProfile.downswingMs) }

    /// The calibration a carry of `carriedYd` (whole yards, 10...160) would give the swing on show, or
    /// nil for any other carry.
    func carryCalibration(carriedYd: Double) -> WedgeDistance.Calibration? {
        guard carriedYd.isFinite, !carryCalibrationBlocked else { return nil }
        let p = wedgeProfile, c = wedgeCarry.inputs
        return WedgeDistance.calibrate(swing: p.swingDeg, release: p.release, downswingMs: p.downswingMs,
                                       loftDeg: Double(c.loftDeg), trajectory: c.trajectory,
                                       carriedYd: carriedYd.jsRounded)
    }

    /// Apply that calibration: it replaces the old factor, and a followed carry moves with it.
    @discardableResult
    func applyCarryCalibration(carriedYd: Double) -> WedgeDistance.Calibration? {
        guard let result = carryCalibration(carriedYd: carriedYd) else { return nil }
        var next = wedgeCarry.inputs
        next.cal = result.cal
        setCarry(next)
        return result
    }

    func resetCarryCalibration() {
        var next = wedgeCarry.inputs
        next.cal = 1
        setCarry(next)
    }

    /// The golfer set the Wedge swing length or release by hand: following stops.
    private func carryHandEdit(_ param: Param, _ value: Int) {
        guard state.settings.mode == .wedge, param == .swingDeg || param == .release,
              value.clamped(to: param.clampRange) != state.settings.active.value(for: param) else { return }
        wedgeCarry.handEdit()
    }

    /// A followed carry's suggestion onto the Wedge profile, written as ordinary edits (a swing length
    /// that moves the amber re-snaps the aiming dot). Out of reach nothing changes and nothing is
    /// written; nor on a stick that cannot set the swing length, where a release alone would play
    /// another swing than the card says.
    private func followCarry() {
        guard wedgeCarry.source == .following, state.settings.mode == .wedge, state.swingSettable else { return }
        let s = carrySuggestion
        guard let swing = s.swing, let release = s.release else { return }
        if wedgeProfile.swingDeg != swing { commit(.swingDeg, swing, puttDownswing: nil) }
        if wedgeProfile.release != release { commit(.release, release, puttDownswing: nil) }
    }

    private func storeCarry() {
        if let data = wedgeCarry.encoded() { defaults.set(data, forKey: Keys.wedgeCarry) }
    }

    // MARK: The green and the personal calibration

    /// Change the green or the calibration (plan 3.5). One path for every change, so a following
    /// length moves the same way whatever changed:
    /// - every putt configuration following the old suggestion for the active length follows the new
    ///   one (`PuttReachRebase`), saved at once; a saved length on that preset blocks them all;
    /// - the stick's putt length, when it was following, moves with one commit, written only in putt
    ///   mode and only when the LED count changes; in full swing the putt settings move locally;
    /// - nothing happens while a drill run exists (the Green card is disabled then too).
    func setGreen(_ requested: GreenConditions) {
        let new = requested.clamped()
        guard !isDrillActive, new != green else { return }
        let wasFollowing = isOnSuggestedPuttReach          // judged on the OLD green
        let rebased = PuttReachRebase.rebase(configurations, preset: activePuttPreset, from: .v2(green), to: .v2(new))
        green = new
        Self.saveGreen(new, defaults)
        if rebased != configurations {
            configurations = rebased
            store.save(configurations)
        }
        emitHaptic(.selection)
        guard wasFollowing, !state.reachDragActive, let preset = activePuttPreset else { return }
        let reach = suggestedPuttReach(for: preset)
        guard reach != puttReachLeds else { return }
        if state.settings.mode == .putt {
            commit(.reachLeds, reach)
        } else {
            // A reach write now would land in the full-swing profile. The stick hears it with the
            // putt settings: a putt configuration load writes it, and the next switch to putt is owed it.
            state.settings.profiles[Int(Mode.putt.rawValue)].reachLeds = reach
            if isDeviceConnected { puttReachOwed = true }
        }
    }

    /// The putt settings have just been read back from the stick in putt mode. An owed length is
    /// written once, the active length's suggestion at the tempo the stick just reported (its downswing
    /// is read before its reach); otherwise the stick's length stands. Nothing is owed while a drill
    /// runs: it holds no followed length, and its end loads the golfer's own settings.
    private func settlePuttReadBack() {
        let owed = puttReachOwed
        puttReachOwed = false
        guard owed, !isDrillActive, let preset = activePuttPreset, preset.savedReachLeds == nil else { return }
        let reach = suggestedPuttReach(for: preset)
        guard reach != puttReachLeds else { return }            // the stick holds it already
        commit(.reachLeds, reach)
    }

    /// Why a calibration cannot be taken now, in the order the golfer would fix it.
    enum CalibrationBlock: Equatable, Sendable {
        case drillRunning, notSuggested, tooShort, notLevel
    }

    /// Nil when Calibrate is offered: the active length is at least `PuttDistance.calibrationMinFeet`,
    /// follows the suggestion (no saved length, no nudge), the slope is Level and no drill runs.
    var calibrationBlock: CalibrationBlock? {
        if isDrillActive { return .drillRunning }
        guard let preset = activePuttPreset, isOnSuggestedPuttReach else { return .notSuggested }
        if preset.feet < PuttDistance.calibrationMinFeet { return .tooShort }
        if green.slopePct != 0 { return .notLevel }
        return nil
    }

    /// What a ball that rolled `rollFt` on the active length would set the calibration to, or nil
    /// when calibration is blocked or the roll is not one (`PuttDistance.calibrate`).
    func calibration(rollFt: Double) -> PuttDistance.Calibration? {
        guard calibrationBlock == nil, let preset = activePuttPreset else { return nil }
        return PuttDistance.calibrate(feet: preset.feet, downswingMs: puttProfile.downswingMs,
                                      release: puttProfile.release, green: green, rollFt: rollFt)
    }

    /// Take the calibration for `rollFt` (the clamped value, when the range binds) through `setGreen`.
    /// Returns what was applied; nil, changing nothing, when blocked or the roll is not one.
    @discardableResult
    func applyCalibration(rollFt: Double) -> PuttDistance.Calibration? {
        guard let result = calibration(rollFt: rollFt) else { return nil }
        var g = green
        g.cal = result.cal
        setGreen(g)
        return result
    }

    /// Back to the model's own backswing (calibration 1.00), through `setGreen`.
    func resetCalibration() {
        var g = green
        g.cal = GreenConditions.default.cal
        setGreen(g)
    }

    private func savePuttPresets() { Self.savePuttPresets(puttPresets, defaults) }

    private static func savePuttPresets(_ presets: [PuttPreset], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: Keys.puttPresets) }
    }

    /// The stored presets, sorted by length; nil on first run, or when the stored list is unreadable
    /// or empty (`init` then stores the standard lengths in its place).
    private static func loadPuttPresets(_ defaults: UserDefaults) -> [PuttPreset]? {
        guard let data = defaults.data(forKey: Keys.puttPresets),
              let stored = try? JSONDecoder().decode([PuttPreset].self, from: data), !stored.isEmpty else { return nil }
        return stored.sorted { $0.feet < $1.feet }
    }

    // MARK: Training drills (driven by DrillRunner)

    /// Whether strokes are being played on a connected stick, so the stick reports their end.
    var isTrainerConnected: Bool { isDeviceConnected }

    /// The backswing length for a putt of `feet` played with a `downswingMs` downswing: the
    /// suggestion for that tempo (at the putt settings' release, which a drill leaves alone), exactly
    /// as the web page's drills use it. A length saved on a putt preset is not used, so a drill plays
    /// the same on the phone and in the browser.
    func drillReach(feet: Double, downswingMs: Int) -> Int { drillSuggestion(feet: feet, downswingMs: downswingMs).reach }

    /// The same suggestion with its flags, for the Training screen's backswing line.
    func drillSuggestion(feet: Double, downswingMs: Int) -> PuttDistance.Suggestion {
        var tempo = puttProfile
        tempo.downswingMs = downswingMs
        return suggestion(feet: feet, tempo: tempo)
    }

    /// The golfer's own putt tempo, a drill's "My tempo": the active configuration's if it is a putt
    /// one, else the putt settings the app holds for the stick.
    var ownPuttTempo: DrillStrokeTempo {
        let config = activeConfiguration
        let p = (config?.mode == .putt ? config?.profile : nil) ?? state.settings.profiles[Int(Mode.putt.rawValue)]
        return DrillStrokeTempo(backswingMs: p.backswingMs, downswingMs: p.downswingMs)
    }

    /// Take the stick for a drill: remember the putt settings it holds and its mode, for `endDrill()`
    /// to put back when no configuration will, and return the golfer's own tempo for "My tempo".
    func beginDrill() -> DrillStrokeTempo {
        drillBefore = (state.settings.profiles[Int(Mode.putt.rawValue)], state.settings.mode)
        isDrillActive = true
        return ownPuttTempo
    }

    /// Put a drill putt on the stick: putt mode, the putt's backswing and downswing exactly (no ratio
    /// coupling, release untouched), the backswing length for `feet` at that downswing, then `control`
    /// (Set point to show it, Once to play it). Unlike `commit`, this never touches the saved
    /// configuration: a drill borrows the stick, and `endDrill()` hands it back. No haptic: the phone
    /// is on the grass.
    func playDrillStep(feet: Double, tempo: DrillStrokeTempo, control: Control) {
        setPuttModeForDrill()
        drillWrite(.backswingMs, tempo.backswingMs)
        drillWrite(.downswingMs, tempo.downswingMs)
        drillWrite(.reachLeds, drillReach(feet: feet, downswingMs: tempo.downswingMs))
        if state.control != control {
            state.control = control
            rawWrite(.control, Int(control.rawValue))
        }
    }

    private func setPuttModeForDrill() {
        guard state.settings.mode != .putt else { return }
        state.settings.mode = .putt
        writeMode(.putt)
    }

    /// One per-mode value for a drill, written only when it changes and never into a configuration.
    private func drillWrite(_ param: Param, _ value: Int) {
        let v = value.clamped(to: param.clampRange)
        guard state.settings.active.value(for: param) != v else { return }
        state.settings.apply(v, for: param)
        if canWrite(param) { writeScheduler.commit(param, v, mintAndTrack(param, v)) }
    }

    /// Stop the stick between drill states (a pause, or the end), with no haptic.
    func idleForDrill() {
        guard state.control != .idle, state.control != .off else { return }
        state.control = .idle
        rawWrite(.control, Int(Control.idle.rawValue))
    }

    /// Hand the stick back after a drill: re-load the active configuration, which the drill's
    /// tempos and backswing lengths (and perhaps its switch to putt mode) left behind. A swing
    /// configuration, or none, would leave the drill's last putt in the putt settings, so those get
    /// the backswing, downswing and length they had at `beginDrill()` first; with none, the stick
    /// then goes back to the mode it was in then.
    func endDrill() {
        idleForDrill()
        isDrillActive = false
        let before = drillBefore
        drillBefore = nil
        // A Wedge configuration on a stick without …001a does not load (`activate` refuses it), so the
        // mode the drill found is put back as it is with no configuration.
        let config = activeConfiguration.flatMap { $0.mode != .wedge || state.wedgeAvailable ? $0 : nil }
        if config?.mode != .putt, let before {
            setPuttModeForDrill()               // per-mode writes land on the active mode's profile
            drillWrite(.backswingMs, before.putt.backswingMs)
            drillWrite(.downswingMs, before.putt.downswingMs)
            drillWrite(.reachLeds, before.putt.reachLeds)
            if config == nil, before.mode != .putt {
                state.settings.mode = before.mode
                writeMode(before.mode)
            }
        }
        if let config { activate(config.id, haptic: false) }
    }

    // MARK: Follow-through (on/off)

    /// Turn the follow-through on or off for the active mode. The firmware treats `followMs`
    /// (000d) as a switch only — 0 is off, anything else follows through at impact speed — so
    /// the number written for "on" does not shape the stroke. The mode's default is used rather
    /// than 1 so a stick on firmware that still reads it as a time gets a sensible one.
    func setFollowThrough(_ on: Bool) {
        emitHaptic(.selection)
        commit(.followMs, on ? Profile.default(for: state.settings.mode).followMs : 0)
    }

    /// Snap the purple aiming dot off any occupied LED (the ball, the amber, the strip ends),
    /// searching in the direction of travel first so a stepper hold skips cleanly.
    func snapAim2Led(_ requested: Int) -> Int {
        let range = Param.aim2Led.clampRange
        let v = requested.clamped(to: range)
        let occupied = VisualizerModel.occupiedLeds(state.playedSettings)    // the stick's own amber
        if !occupied.contains(v) { return v }
        let dir = requested >= state.settings.active.aim2Led ? 1 : -1
        let span = range.upperBound - range.lowerBound
        for step in 1...span {
            let ahead = v + dir * step
            if range.contains(ahead) && !occupied.contains(ahead) { return ahead }
            let behind = v - dir * step
            if range.contains(behind) && !occupied.contains(behind) { return behind }
        }
        return v
    }

    // MARK: Saved configurations (app-side library; the device holds only the loaded pair)

    private static let globalParams: [Param] = [.brightness, .getReadyMs, .holdMs, .restMs, .railsLit, .tail, .through, .rollingStart]

    /// First-run only (guarded by the caller, which waits for the stick's stroke model `stick`): seed
    /// Putt, Wedge and Full swing from the device's current state so the user never starts empty. The
    /// stick reports only the mode it is in, so the other two take the app's copy (its defaults until
    /// the golfer has used that mode). The `hasSeeded` flag means an
    /// intentionally-emptied library is NOT repopulated on the next reconnect.
    /// A stick that has not run the firmware's own settings migration for a stroke yet (its putt
    /// older than kinematics 2, its full swing older than 3) will run it at its next reflash, so the
    /// seeded configurations take the same rules now; otherwise activating them later would write the
    /// old defaults back onto the reflashed stick. A newer stick's values are already its own. When
    /// that changed the configuration made active, it is applied to the stick as an activation is, so
    /// the stick, the preview, the picker and the stored configuration agree from the start (a stick
    /// ahead of its reflash then plays the new values on its old model).
    private func seedConfigurations(stick: Int) {
        // A stick seen through the phone's old copy of its characteristic list may be in a shot the
        // list cannot name: a Wedge shot reads as the full swing, with the Wedge's values. Seed nothing
        // until a connect sees the whole list, and keep the app's own copy of the mode it read.
        if state.seesStaleCharacteristicList {
            let m = Int(state.settings.mode.rawValue)
            if let before = profilesBeforeSync { state.settings.profiles[m] = before[m] }
            return
        }
        var global = state.settings.global
        var puttProfile = state.settings.profiles[Int(Mode.putt.rawValue)]
        if stick < StrokeKinematics.puttKinematicsSince {
            puttProfile = PuttModelMigration.migratePutt(puttProfile)
            global = PuttModelMigration.migrate(global)
        }
        var fullProfile = state.settings.profiles[Int(Mode.full.rawValue)]
        if stick < StrokeKinematics.fullKinematicsSince {
            fullProfile = FullModelMigration.migrate(fullProfile)
        }
        let wedgeProfile = state.settings.profiles[Int(Mode.wedge.rawValue)]
        let putt = Configuration(name: "Putt", mode: .putt, profile: puttProfile, global: global, sortIndex: 0)
        let wedge = Configuration(name: "Wedge", mode: .wedge, profile: wedgeProfile, global: global, sortIndex: 1)
        let full = Configuration(name: "Full swing", mode: .full, profile: fullProfile, global: global, sortIndex: 2)
        configurations = [putt, wedge, full]
        defaults.set(true, forKey: Keys.hasSeeded)
        store.save(configurations)
        let active = [putt, wedge, full].first { $0.mode == state.settings.mode } ?? putt
        if active.profile != state.settings.active || active.global != state.settings.global {
            activate(active.id, haptic: false)
        } else {
            setActiveID(active.id)
        }
    }

    /// New config from firmware defaults for `mode`, activated, returning its id so the
    /// UI can open the editor to name and tune it. A Wedge shot on a stick without …001a is created
    /// and kept, but not activated: the stick cannot play it.
    @discardableResult
    func addConfiguration(mode: Mode) -> UUID {
        let base = VisualizerModel.modeName(mode)
        var config = Configuration.makeDefault(mode: mode, name: uniqueName(base), sortIndex: nextSortIndex())
        if mode == .putt, let preset = activePuttPreset {        // on the length in use, as the stick will be
            config.profile.reachLeds = puttReach(for: preset, tempo: config.profile)
        }
        configurations.append(config)
        store.save(configurations)
        if mode != .wedge || state.wedgeAvailable { activate(config.id) }
        return config.id
    }

    /// Load a configuration onto the device: mode first, then its per-mode params, then
    /// the globals. Reuses the raw-write path (device is authoritative on read-back).
    /// A Wedge configuration on a stick without …001a is refused and the stick left as it is
    /// (`AppState.wedgeReason` says why); the configuration stays active in the library, so its
    /// edits are still kept and it loads once the stick can play it.
    func activate(_ id: UUID, haptic: Bool = true) {
        guard let config = configurations.first(where: { $0.id == id }) else { return }
        guard config.mode != .wedge || state.wedgeAvailable else { return }
        drillHooks?.interrupted(.userTransport)     // loading another setup takes the stick from a drill
        for p in Param.perModeParams { writeScheduler.cancelPending(p) }
        state.pending = [:]; state.inFlightValue = [:]

        state.settings = config.applied(to: state.settings)
        if config.mode == .wedge { wedgeCarry.adopt(wedgeProfile) }   // follows on only on its suggestion

        writeMode(config.mode)
        for p in Param.perModeParams { rawWrite(p, config.profile.value(for: p) ?? 0) }
        for p in Self.globalParams { rawWrite(p, config.global.value(for: p) ?? 0) }

        setActiveID(id)
        state.lastConfirmed = [:]
        if isDeviceConnected { transport.send(.readActiveState) }
        if haptic { emitHaptic(.selection) }
    }

    func renameConfiguration(_ id: UUID, to name: String) {
        guard let i = configurations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        configurations[i].name = trimmed
        store.save(configurations)
    }

    @discardableResult
    func duplicateConfiguration(_ id: UUID) -> UUID? {
        guard let src = configurations.first(where: { $0.id == id }) else { return nil }
        var copy = src
        copy.id = UUID()
        copy.name = uniqueName(src.name)
        copy.sortIndex = nextSortIndex()
        configurations.append(copy)
        store.save(configurations)
        return copy.id
    }

    func deleteConfiguration(_ id: UUID) {
        let wasActive = activeConfigID == id
        configurations.removeAll { $0.id == id }
        reindex()
        store.save(configurations)
        // If we deleted the loaded config, load the first one the stick can play so the strip matches
        // the list; a library of only Wedge shots on a stick without …001a marks its first one without
        // loading it (or clears the active state when nothing is left).
        if wasActive {
            if let next = configurations.first(where: { $0.mode != .wedge || state.wedgeAvailable }) {
                activate(next.id)
            } else {
                setActiveID(configurations.first?.id)
            }
        }
    }

    /// SwiftUI `onMove`: reorder the list and renumber the sort indices. Implemented by
    /// hand so the controller stays Foundation-only (no SwiftUI import).
    func moveConfigurations(fromOffsets: IndexSet, toOffset: Int) {
        let moving = fromOffsets.sorted().map { configurations[$0] }
        for idx in fromOffsets.sorted(by: >) { configurations.remove(at: idx) }
        let insertAt = toOffset - fromOffsets.filter { $0 < toOffset }.count
        configurations.insert(contentsOf: moving, at: insertAt)
        reindex()
        store.save(configurations)
    }

    /// Keep the active config in step with live edits, debounce-saved.
    private func touchActiveConfig() {
        guard let id = activeConfigID, let i = configurations.firstIndex(where: { $0.id == id }),
              configurations[i].mode == state.settings.mode else { return }
        configurations[i].profile = state.settings.active
        configurations[i].global = state.settings.global
        scheduleConfigSave()
    }

    private func scheduleConfigSave() {
        configSaveTask?.cancel()
        configSaveTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.scheduler.sleep(1.0, as: .configSave) } catch { return }
            if Task.isCancelled { return }
            self.store.save(self.configurations)
        }
    }

    private func setActiveID(_ id: UUID?) {
        activeConfigID = id
        if let id { defaults.set(id.uuidString, forKey: Keys.activeConfigID) }
        else { defaults.removeObject(forKey: Keys.activeConfigID) }
    }

    private func nextSortIndex() -> Int { (configurations.map(\.sortIndex).max() ?? -1) + 1 }
    private func reindex() { for i in configurations.indices { configurations[i].sortIndex = i } }

    private func uniqueName(_ requested: String) -> String {
        // Peel any existing " N" counter off the request so duplicating "Putt 2" yields
        // "Putt 3", not "Putt 2 2".
        let (base, counter) = splitCounter(requested)
        let names = Set(configurations.map(\.name))
        if counter == nil, !names.contains(base) { return base }
        var n = max(counter ?? 2, 2)
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Split a trailing " N" counter from a name: "Putt 2" -> ("Putt", 2), "Putt" -> ("Putt", nil).
    private func splitCounter(_ name: String) -> (String, Int?) {
        guard let r = name.range(of: #" \d+$"#, options: .regularExpression),
              let n = Int(name[r].dropFirst()) else { return (name, nil) }
        return (String(name[..<r.lowerBound]), n)
    }

    /// Resets the four globals and the ACTIVE mode's profile to firmware defaults.
    ///
    /// We deliberately do NOT reset the inactive profile here: doing so would require
    /// rapid `mode` switches in one burst, and the transport's 1-deep per-char write
    /// slot coalesces same-characteristic writes — the intermediate `mode` value would
    /// be dropped and the other profile's defaults would land on the wrong mode. Each
    /// write below targets a distinct characteristic exactly once, so it's race-free.
    /// To reset the other profile, switch to it and reset again.
    func resetToDefaults() {
        for p in Param.perModeParams { writeScheduler.cancelPending(p) }
        state.pending = [:]; state.inFlightValue = [:]
        var activeDefault = Profile.default(for: state.settings.mode)
        if state.settings.mode == .putt, let preset = activePuttPreset {   // the length in use, at the default tempo
            activeDefault.reachLeds = puttReach(for: preset, tempo: activeDefault)
        }
        let globalsDefault = GlobalSettings.default

        for p in Self.globalParams {
            rawWrite(p, globalsDefault.value(for: p) ?? 0)
        }
        for p in Param.perModeParams {
            rawWrite(p, activeDefault.value(for: p) ?? 0)
        }

        state.settings.global = globalsDefault
        state.settings.active = activeDefault
        if state.settings.mode == .wedge { wedgeCarry.adopt(wedgeProfile) }
        state.lastConfirmed = [:]
        if isDeviceConnected { transport.send(.readActiveState) }
    }

    // MARK: Intents — the hero strip's handle (the putt's reach, a swing mode's swing length)

    /// The strip's drag begins: it sets what the handle sets in the mode shown
    /// (`StripGeometry.handleParam`), with the stick in preview so it shows the new amber. A swing
    /// past 270° does not drag (the slider sets it).
    func beginStripDrag() {
        let s = state.playedSettings
        guard StripGeometry.handleDraggable(s), state.editable(StripGeometry.handleParam(s)) else { return }
        dragAboveShaftParallel = StripGeometry.dragsAboveShaftParallel(swingDeg: s.active.swingDeg)
        beginReachPreview(for: StripGeometry.handleParam(s))
    }

    /// The strip's drag moved to `x`, a fraction of the strip's width as drawn (mirrored with the stick).
    func moveStripDrag(toXFrac x: Double) {
        let geometry = StripGeometry(flipped: state.flip != 0)
        updateReach(geometry.handleValue(fromX: x, width: 1, state.playedSettings, aboveShaftParallel: dragAboveShaftParallel))
    }

    /// VoiceOver's step on the strip (`StripGeometry.handleStep`), as one ordinary commit: no preview.
    func stepStripHandle(up: Bool) {
        let s = state.playedSettings
        commit(StripGeometry.handleParam(s), StripGeometry.handleStep(s, up: up))
    }

    // MARK: Intents — reach preview (hero strip drag)

    static func restoreTarget(_ prior: Control) -> Control {
        prior == .preview ? .preview : .loop   // never single / idle
    }

    /// Enter the strip drag's preview for `param`: the putt's reach (the default) or a swing mode's
    /// swing length. The drag's updates, its final commit and a cancel all apply to that param.
    func beginReachPreview(for param: Param = .reachLeds) {
        dragParam = param
        // Disconnected: drag the handle to edit reach locally (no device preview). We still
        // raise reachDragActive so mode/transport disable during the drag, mirroring the
        // connected feel; there's no control write and nothing to restore on end.
        // The same goes for a stick that is off: the preview write would turn it back on. The
        // new reach is still sent, and shows the next time the stick is turned on.
        guard isDeviceConnected, state.control != .off else {
            state.reachDragActive = true
            return
        }
        priorControl = state.control
        state.previewActive = true
        state.reachDragActive = true
        state.control = .preview
        rawWrite(.control, Int(Control.preview.rawValue))
    }

    /// The drag moved: the dragged param (`beginReachPreview(for:)`) takes `value`, clamped, at once
    /// on screen and throttled to the stick. Committed when the drag ends.
    func updateReach(_ value: Int) {
        guard state.reachDragActive, state.editable(dragParam) else { return }
        let p = dragParam
        carryHandEdit(p, value)
        let v = value.clamped(to: p.clampRange)
        lastReachDrag = v
        state.settings.active.setValue(v, for: p)
        if canWrite(p) {
            let token = mintAndTrack(p, v)
            writeScheduler.throttle(p, v, token)
        }
    }

    func endReachPreview() {
        guard state.reachDragActive else { return }
        let finalReach = lastReachDrag
        lastReachDrag = nil
        state.reachDragActive = false

        // No device preview to leave: disconnected, never entered because the stick was off, or
        // the stick turned itself off mid-drag. Restoring would wake it.
        guard isDeviceConnected, state.previewActive, state.control != .off else {
            state.previewActive = false
            if let v = finalReach { commit(dragParam, v) }    // local: aim2 re-snap + config save
            return
        }
        if let v = finalReach { commit(dragParam, v) }         // flush the final value, then restore
        state.previewActive = false
        let target = Self.restoreTarget(priorControl)
        state.control = target
        rawWrite(.control, Int(target.rawValue))
    }

    /// Gesture-cancel / scene-background / disconnect: drop preview without a restore write.
    func forceClearPreview() {
        guard state.previewActive || state.reachDragActive else { return }
        writeScheduler.cancelPending(dragParam)
        lastReachDrag = nil
        state.previewActive = false
        state.reachDragActive = false
    }

    // MARK: Helpers

    private func mint() -> WriteToken {
        tokenCounter += 1
        return WriteToken(raw: tokenCounter)
    }

    private func mintAndTrack(_ param: Param, _ value: Int) -> WriteToken {
        settleOwedPuttReach(by: param)
        let token = mint()
        if let old = state.pending[param] { state.inFlightValue[old] = nil }  // drop coalesced-away token
        state.pending[param] = token
        state.inFlightValue[token] = value
        return token
    }

    /// A write with no local reconciliation tracking (device is authoritative on read-back).
    /// No-op when disconnected — the local state has already been updated by the caller,
    /// and it is (re)applied to the device when the active config is next loaded.
    /// Select `mode` on the stick. A stick with …001a takes every shot there and never hears `000a`
    /// (whose 1 would mean the full swing, not the Wedge shot); one without it hears `000a`, and
    /// never for the Wedge shot, which it does not have. Every mode write goes through here.
    private func writeMode(_ mode: Mode) {
        if state.wedgeAvailable {
            rawWrite(.shot, Int(mode.rawValue))
        } else if mode != .wedge {
            rawWrite(.mode, Int(mode.legacyValue))
        }
    }

    /// An edit's write. In a swing mode the stick moves its aiming dot off the new amber on a swing
    /// length write, and off the markers on its own write, by its own rule and on every write a drag
    /// sends: read where it put it, as the web page does (the new-client contract, docs/swing-model.md
    /// section 10).
    private func sendEdit(_ param: Param, _ value: Int, _ token: WriteToken) {
        if param == .through, state.stickKin == nil { throughAwaitingStrokeModel = (value, token); return }
        transport.send(.write(param, value: sent(param, value), token: token))
        guard param == .swingDeg || param == .aim2Led, state.settings.mode.isSwing, canWrite(.aim2Led) else { return }
        state.aimReads.append(state.settings.mode)
        transport.send(.read(.aim2Led))
    }

    private func rawWrite(_ param: Param, _ value: Int) {
        guard canWrite(param) else { return }
        if param == .mode || param == .shot { state.modeWrittenOnLink = true }
        settleOwedPuttReach(by: param)
        if param == .through, state.stickKin == nil {
            // Tracked like an edit, so the read-back that follows cannot take the stick's old value
            // over it while it waits.
            throughAwaitingStrokeModel = (value, mintAndTrack(param, value))
            return
        }
        transport.send(.write(param, value: sent(param, value), token: mint()))
    }

    /// What this stick is sent for `value`: the through-swing as its firmware can play it.
    private func sent(_ param: Param, _ value: Int) -> Int {
        param == .through ? ThroughStyle.written(value, stickKin: state.stickKin) : value
    }

    /// A reach write in putt mode puts the stick on a length the app chose: nothing is owed after it.
    private func settleOwedPuttReach(by param: Param) {
        if param == .reachLeds, state.settings.mode == .putt { puttReachOwed = false }
    }

    /// Toggle the physical strip orientation on the connected stick.
    ///
    /// Its own intent rather than `commit(_:_:)` because orientation is device state, not part of a
    /// saved configuration: `commit` ends by re-stamping and disk-saving the active config, which
    /// for a value the library does not contain would be a write for nothing. Reconciliation is
    /// kept, though — a failed write reverts the toggle (AppReducer `.writeFailed`).
    func setFlip(_ on: Bool) {
        // Device-only intent, like every sibling: without a link this would cache a claim about
        // hardware that was never written, and the next cold launch would seed the strip from it.
        guard isDeviceConnected, !state.unsupportedParams.contains(.flip) else { return }
        let v = on ? 1 : 0
        // Make sure a revert has something to revert TO. `activate`/`resetToDefaults` clear
        // lastConfirmed wholesale, and without a value there the failure path silently leaves the
        // toggle showing a state the stick never reached.
        if state.lastConfirmed[.flip] == nil { state.lastConfirmed[.flip] = state.flip }
        state.flip = v
        cacheFlip(v)
        if isDeviceConnected {
            let token = mintAndTrack(.flip, v)
            writeScheduler.commit(.flip, v, token)
        }
        // Reverse direction applies to the whole set. Orientation is device-local and never rides
        // the beacon, and a follower has no Bluetooth link, so the leader relays the turn by radio
        // (…0013 opcode 5) and each follower turns itself round. Same as the web page.
        if case .synced = state.set.phase, state.set.followerCount > 0 { transport.send(.reverseFollowers) }
        emitHaptic(.selection)
    }

    /// Remember this stick's orientation locally (display continuity only — see `Keys.flipPrefix`).
    private func cacheFlip(_ v: Int) {
        guard let id = state.lastConnectedID else { return }
        defaults.set(v, forKey: Keys.flipPrefix + id.raw.uuidString)
    }

    private func persistLast(_ id: PeripheralID?) {
        if let id { defaults.set(id.raw.uuidString, forKey: Keys.lastPeripheralID) }
        else { defaults.removeObject(forKey: Keys.lastPeripheralID) }
    }

    private func emitHaptic(_ kind: HapticKind) {
        #if canImport(UIKit)
        switch kind {
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .success:   UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:   UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        #endif
    }
}
