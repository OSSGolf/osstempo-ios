# OSSTempo — iOS App Low-Level Design (v3)

**Status:** Implementation-ready LLD. Every decision below is made; nothing is left to interpretation.
**Author role:** Senior (L9) iOS engineer.
**Target device:** ESP32 `PuttTempo` BLE peripheral (firmware in `osstempo/tempo_trainer`).
**App purpose:** A foreground BLE *remote / tuning instrument* for the tempo trainer — connect, pick a shot, trigger strokes, and tune the stroke parameters with live on-strip preview. Dev-only (no App Store).

> **v4 changelog (de-gating — the app is no longer blocked on Bluetooth):** the saved-configuration library (already a local `ConfigurationStore`) is now the always-visible home. `RootView` shows `ConfigurationsView` unconditionally — there is no connect/priming wall. Connection is a **visible, non-blocking affordance**: a tappable `ConnectionChip` in the nav bar (pulsing dot on transient states) opens `ConnectionSheet`, which houses the whole lifecycle (first-run explainer, scan/connect/reconnect, BT-unavailable guidance, connected panel with disconnect/forget) and auto-dismisses on the transition into `.connected`. The retired `PrimingView`/`ConnectView` are folded into it. **Editing while disconnected is purely local:** every intent still mutates `AppState`/the config library, but sends nothing over BLE (gated on `isDeviceConnected`) — so no write-reconciliation bookkeeping is stranded when no device can ack, the on-screen visualizer still animates as a hardware-free preview, and edits made offline are applied to the device the next time the active config is loaded (`onConnected` re-apply). Deferred BLE permission is preserved (the system prompt still fires only on the first scan). §8.1/§8.3/§7.1 below describe the pre-de-gating gated IA and are superseded by this note.
>
> **v3 changelog (review round 2 → 3, the converging fixes):** unified `AppEvent = ble | timer` so the pure reducer is the sole FSM authority (connect-timeout/backoff reducible & testable); **write-failure branch fixed** — `.writeFailed`/watchdog release the in-flight gate and clear `pending[param]`, `WriteToken` minted on MainActor at intent time and its value carried so `.writeAck` updates `lastConfirmed`; reducer **phase-guard** drops orphaned progress events after a timeout/disconnect; initial-sync reads **`mode` first / buffers per-mode values** so a device booted in customized `full` syncs correctly; **`.syncComplete` uses a per-characteristic pending set** (not a counter) + re-read of an undecodable initial read; **warm reconnect** via a retained `lastKnown` peripheral; `processNextEvent` is the **sole** test-mode pump (no `eventTask`); **`CBCentralManager` construction deferred** to first scan and `needsPriming` derived from a persisted flag (priming actually works); visualizer **rebuilds params live but resets phase only on run-state change**; hero-strip **grab radius + drag-not-tap + gesture-cancel safety net**; **adopted the web's exact hexes** + `Stop · Set point · Run · Once` labels; `UserFacingError` enumerated; phases re-split to true ≤5 with a correct build chain; tests added for reset-to-defaults, persistence, the watchdog/sync gate, and the extracted pure visualizer/restore helpers.

---

## 0. Scope & non-goals

**In scope**
- Discover and connect to the `PuttTempo` device by service UUID.
- Read back the device's current settings on connect (device is source of truth).
- Edit all 23 GATT tunables (§3) with correct ranges, encoding, and persistence semantics, in each of the three shots (putt, Wedge, full swing).
- Live preview for the critical **reach** (backswing point) of a putt, and the **swing length** of a Wedge shot or a full swing — by dragging the dot on the on-screen strip.
- Transport control (idle / loop / single / preview, and off) with NOTIFY-driven state sync.
- An on-screen **stroke visualizer** mirroring firmware kinematics *and* the device's run-state, doubling as the reach control.
- Robust connection lifecycle: BT-off / unauthorized / connect-timeout / disconnect / cold + warm reconnect.

**Non-goals (explicitly deferred, non-blocking)**
- No background BLE / `CBCentralManager` state restoration (foreground tuning tool only).
- No App Store packaging, no multi-device management (one device at a time).
- No cloud, no accounts, no analytics, no third-party dependencies.
- No firmware changes — the GATT contract is frozen and authoritative.
- No hard phase-lock of the on-screen visualizer to the device clock (it is an *illustration*, §8.4).

---

## 1. High-level architecture

Four layers, strict one-way dependency. The BLE seam is defined in **Sendable domain values** (`BLEEvent` / `BLECommand`), never CoreBluetooth types. The **App layer is a pure reducer + a thin `@MainActor` shell**: both BLE events and timer ticks enter one `reduce`, so all connection/state logic is tested synchronously with no tasks, clocks, or sleeps.

```
┌──────────────────────────────────────────────────────────────┐
│ UI  (SwiftUI views, @Observable bindings, A11yID identifiers)  │
│   PrimingView · ConnectView · ControlView · StripView · …      │
└───────────────▲───────────────────────────────┬───────────────┘
                │ reads state.* / sends intents   │
┌───────────────┴───────────────────────────────▼───────────────┐
│ App                                                            │
│  TempoController (@MainActor @Observable, thin shell):         │
│    pump AppEvent → AppReducer.reduce(state,event)→(state,[Effect])
│    apply state · run effects (transport / WriteScheduler / timers)
│  AppReducer (pure) · AppState · AppEvent(ble|timer) · Effect   │
│  WriteScheduler (@MainActor, clock-injected) · Scheduler proto │
└───────────────▲───────────────────────────────┬───────────────┘
        BLEEvent │ (AsyncStream, Sendable, FIFO)  │ BLECommand (Sendable, FIFO)
┌───────────────┴───────────────────────────────▼───────────────┐
│ BLE  TempoTransport (protocol)                                 │
│   ├─ CoreBluetoothTransport (@unchecked Sendable; CB confined  │
│   │     to bleQueue; central built lazily; Scheduler-injected) │
│   └─ FakeTransport (tests + UI-test arg; scriptable)           │
└────────────────────────────────────────────────────────────────┘
                │ shared, pure
┌───────────────▼────────────────────────────────────────────────┐
│ Domain  Mode · Control · Param · Profile · GlobalSettings ·     │
│   TempoSettings · Configuration · GATTCodec · StrokeKinematics · │
│   StripGeometry · VisualizerModel · WedgeDistance · WedgeCarry   │
└─────────────────────────────────────────────────────────────────┘
```

**Dependency rule:** Domain → nothing. BLE → Domain. App → BLE (via protocol) + Domain. UI → App + Domain.

**The seam:** `protocol TempoTransport` exposes `nonisolated var events: AsyncStream<BLEEvent>` and `nonisolated func send(_ command: BLECommand)` (**synchronous, FIFO**). CB objects are confined inside `CoreBluetoothTransport`. Tests inject `FakeTransport`.

---

## 2. Platform, tooling & language decisions

| Decision | Choice | Rationale |
|---|---|---|
| Min deployment target | **iOS 18.0** | `@Observable`, Swift Testing, modern SwiftUI. Dev-only; raise to 26 freely later. |
| Language mode | **Swift 6, strict concurrency = complete** | Forces the Sendable boundary. |
| UI | **SwiftUI**, `NavigationStack` | Single-screen instrument. |
| State | **Observation (`@Observable`)**, MV pattern (no ObservableObject/Combine/ViewModel) | One controller shell over a pure reducer. |
| Persistence (app) | Device NVS is source of truth. `UserDefaults` caches `lastPeripheralID` + `hasPrimed`. | Avoids drift. |
| Dependencies | **Zero third-party.** CoreBluetooth + SwiftUI + Swift Testing. | No supply-chain; fully testable via the seam. |
| Testing | **Swift Testing** (unit) + **XCUITest** (flows) | Xcode 26 default. |
| Info.plist | **Checked-in `OSSTempo/Info.plist`** (BT key, `CFBundleDisplayName`, `UIAppFonts`) | Explicit/reviewable. |

The default **SwiftData** template (`Item.swift`, sample `ContentView`) is **deleted**.

---

## 3. The BLE contract (authoritative — mirrored from firmware; 23 tunables in `Param`)

- **Service:** `6e400001-b5a3-f393-e0a9-e50e24dcca9e`
- **Characteristic UUID template:** `6e40<tail>-b5a3-f393-e0a9-e50e24dcca9e` (service `…0001`; tunables `…0002`–`…0011` and `…0014`–`…001a`; `…0012` and `…0013` are the multi-stick status and command channels, not tunables). Verified against the firmware `CH_*` defines.
- **Device name:** `PuttTempo` (in the **scan response** → **scan by service UUID**, never by name).
- **Control (`…0006`) is the only NOTIFY** char (`BLE2902` CCCD). All multi-byte values are **little-endian**.

| Tail | Param key | Type | Firmware clamp | Scope | Default putt / full / wedge |
|---|---|---|---|---|---|
| 0002 | `backswingMs` | uint16 LE | 100–5000 | per-mode | 670 / 842 / 630 |
| 0003 | `downswingMs` (top→impact) | uint16 LE | 100–5000 | per-mode | 317 / 253 / 270 |
| 0004 | `reachLeds` (amber, putt only) | uint8 | 1–71 | per-mode | 23 / 60 / 60 (a swing mode ignores it) |
| 0005 | `brightness` | uint8 | 0–255 (u8, no clamp) | global | 40 |
| 0006 | `control` | uint8 | 0–4 (4 = off, §14.2) | runtime | (boots to 1) |
| 0007 | `getReadyMs` | uint16 LE | 0–10000 | global | 1000 |
| 0008 | `holdMs` (finish hold) | uint16 LE | 0–10000 | global | 600 |
| 0009 | `restMs` | uint16 LE | 0–20000 | global | 3000 |
| 000a | `mode` (the legacy view of `001a`: Wedge reads 1) | uint8 | 0–1 | global | 0 |
| 000b | `topHoldMs` | uint16 LE | 0–2000 | per-mode | 0 / 0 / 0 |
| 000c | `release` | uint8 | 0–100 | per-mode | 0 / 100 / 0 |
| 000d | `followMs` (on/off only, §14.2) | uint16 LE | 0–10000 | per-mode | 350 / 300 / 300 |
| 000e | `railsLit` | uint8 | 0–1 | global | 1 |
| 000f | `aim2Enabled` (purple weight-shift dot) | uint8 | 0–1 | per-mode | 0 |
| 0010 | `aim2Led` (absolute LED) | uint8 | 1–142 | per-mode | 70 |
| 0011 | `aim2When` (0 address / 1 top / 2 downswing / 3 impact) | uint8 | 0–3 | per-mode | 1 |
| 0014 | `flip` (**optional**) | uint8 | 0–1 | global, device-local | 0 |
| 0015 | `tail` (**optional**) | uint8 | 0–20 | global | 0 |
| 0016 | `through` (**optional**) | uint8 | 0–2 | global | 2 |
| 0017 | `autoOff` minutes (**optional**) | uint16 LE | 0–600 | runtime | — |
| 0018 | `rollingStart` (**optional**) | uint8 | 0–1 | global | 0 |
| 0019 | `swingDeg` swing length (**optional**) | uint16 LE | 1–300 | per-mode | 268 / 268 / 156 (the putt stores and ignores it) |
| 001a | `shot` (**optional**) | uint8 | 0–2 | global | 0 |

`Param.optionalParams` is the seven marked **optional** (§14.2 says what the app does without each);
a stick missing any other tunable is "not a compatible device".

**Semantics the app must honor**
- **Per-mode chars apply to the active mode.** Writing the shot (`001a`, or `000a` on a stick without it) synchronously `refreshModeChars()` (firmware `setValue`s — does **not** notify — the per-mode chars to the new profile). App must **re-read** every `Param.perModeParams` char (the ten per-mode tunables: `0002/0003/0004/000b/000c/000d/0019/000f/0010/0011`) after a mode write — correct **only because the mode write is `writeWithResponse`** and the reads are enqueued after its completion.
- `reachLeds` max `HALF = (144-1)/2 = 71`.
- **Persistence:** `control` and the auto-off timer (`0017`) are the **only** runtime (non-persisted) values; `control` always boots to `1 loop`. The shot, the three profiles, and all the "global" timings/brightness **are** persisted. So `Param.Scope` denotes *ownership*, not persistence; only `.runtime` is non-persisted.
- Device debounces writes ~1.5 s before flash save → app **throttles** live drags.
- `restMs` applies only in `loop`. The firmware re-checks `if (control == 2)` before auto-resetting a single stroke to idle — so writing a new `control` *during* a single stroke may suppress the idle NOTIFY. The app must not assume an idle notify always follows `Once`.
- **Get-ready is a countdown** of `round(getReadyMs / 1000)` impact pulses (§14.2). The visualizer models `1 × getReadyMs`; display only.
- **Live preview recipe (reach or swing length):** `control=3` → repeated `reachLeds` (putt) or `swingDeg` (a swing mode) while dragging → restore `control` (§7.4 rule). Device auto-saves ~1.5 s later.
- **The shots and the swing length have a client contract** of their own (what is written in which mode, in which order, and what is read back): §14.2, "The shots on the wire".

---

## 4. Module / file manifest

```
OSSTempo/
  OSSTempoApp.swift                 // @main
  AppEnvironment.swift              // builds real|fake transport + Scheduler from launch args (-uitestMockBLE, -uitestScenario)
  Info.plist                        // NSBluetoothAlwaysUsageDescription, CFBundleDisplayName, UIAppFonts
  Diagnostics/Log.swift             // os.Logger subsystems per layer (ble/app/ui)

  Domain/                           // pure, Foundation only
    Mode.swift · Control.swift      // Mode: putt / full / wedge (the 001a byte; legacyValue for 000a)
    Param.swift                     // GATT registry (23 tunables): tail→uuid, width, scope, clampRange, notifies; optionalParams; perModeParams; isWritten(in:)
    Profile.swift                   // per-mode (10 fields, swingDeg among them) + the three defaults + clamped()
    GlobalSettings.swift            // brightness, getReady, hold, rest, rails, tail, through, start + defaults + clamped()
    TempoSettings.swift             // mode + GlobalSettings + [Profile] (putt, full, wedge); tempoRatio, strokeMs
    Configuration.swift             // a saved setup: mode (legacy value + shot) + Profile + GlobalSettings
    GATTCodec.swift                 // LE u8/u16; Param-aware; firmware short-buffer parity
    StrokeKinematics.swift          // the putt (kinematics 2) and the swing modes (kinematics 3): float32 durations, positions, direction, level
    StripGeometry.swift             // LED index ↔ strip position, the flip, the comet's dots, the swing modes' swept span, the amber drag
    VisualizerModel.swift           // pure: VisualizerMode(control,reduceMotion) + reference-dot layout + a11y summary
    ProTempo.swift                  // the pro tempos of the three shots + PuttTempo (the putt's ratio coupling)
    PuttPreset.swift                // PuttPreset, GreenConditions, PuttDistance (the putt distance chain)
    WedgeDistance.swift             // the Wedge carry chain (web page port, model version 1)
    WedgeCarry.swift                // the Carry card's state, transitions and storage
    PuttModelMigration.swift · FullModelMigration.swift   // the one-time moves of stored configurations
    ThroughStyle.swift              // the through-swing's styles, what each shot offers and what a stick is sent
    Drill.swift · AutoOff.swift · JSRounding.swift

  BLE/
    TempoTransport.swift            // protocol + BLEEvent + BLECommand + DiscoveredDevice + PeripheralID + BTState + WriteToken
    CoreBluetoothTransport.swift    // real; @unchecked Sendable; central built lazily on first scan; Scheduler-injected watchdog
    FakeTransport.swift             // in-memory PuttTempo; scriptable scenarios (older firmware, stale GATT cache, Wedge boot); Scheduler-driven; completeStroke()

  App/
    Scheduler.swift                 // protocol Scheduler { sleep/now } + ContinuousScheduler + ManualScheduler
    AppState.swift                  // AppState + ConnectionState + StickKinematics (§7.1/§7.2, §14.2)
    AppEvent.swift · Effect.swift · UserFacingError.swift
    AppReducer.swift                // pure: reduce(_ state, _ event: AppEvent) -> (AppState, [Effect])
    SetState.swift                  // the multi-stick sync axis
    WriteScheduler.swift            // @MainActor per-Param trailing-edge throttle (clock-injected)
    ConfigurationStore.swift · FakeConfigurationStore.swift   // the library's persistence seam
    DrillLibrary.swift · DrillRunner.swift                    // training drills (putt only)
    TempoController.swift           // @MainActor @Observable shell; intents; effect runner; timers; the Carry card's intents

  UI/
    Theme.swift · Fonts.swift · A11yID.swift
    RootView.swift                  // Practice / Training tabs; the scene-phase safety net
    ConfigurationsView.swift · ConfigurationPresentation.swift   // the library, its add menu, a Wedge shot a stick cannot play
    ConnectionSheet.swift · DiagnosticsView.swift · CalibrationSheet.swift · TrainingView.swift
    ControlView.swift               // the editor: strip, transport, power, the shot's card (putt length + Green, or Carry), tempo, shape, weight-shift dot, timing, look
    StripView.swift                 // hero strip: visualizer + draggable handle + legend; reduce-motion; gesture-cancel safety net
    ParamPresentation.swift
    Components/                     // SectionCard, TransportBar, StatusPill, ConnectionChip, ParamRow, StripGlyph, CardControls, PowerCard,
                                    // TempoCard, PuttLengthCard, GreenCard, WedgeCarryCard, FullSwingIntroCard

  Resources/Fonts/                  // OFL fonts + their OFL licence texts (§8.2)
  Assets.xcassets/                  // AppIcon.appiconset (Any(dark) + Dark + Tinted, §10), AccentColor

Tools/
  test.sh                           // the only way to run the suite (TESTING.md)
  check_shared_vectors.sh           // compares the five shared reference files with an osstempo checkout
  reclaim-sim-disk.sh · generate_icon.swift

OSSTempoTests/                      // Swift Testing, one suite per behaviour (TESTING.md); includes the five shared reference files
OSSTempoUITests/
  JourneyUITests                    // three journeys: practice, sync, training
```

---

## 5. Domain layer (pure, Foundation only)

### 5.1 `Mode`, `Control`
```swift
enum Mode: UInt8, CaseIterable, Sendable { case putt = 0, full = 1, wedge = 2 }   // the byte of 001a; isSwing; legacyValue (wedge → 1) is the byte of 000a
enum Control: UInt8, Sendable { case idle = 0, loop = 1, single = 2, preview = 3, off = 4 }   // off: §14.2
```
`Mode(rawValue:)`/`Control(rawValue:)` are the only byte-validation path; out-of-range → `nil`, **dropped** (never force-unwrapped) — tested.

### 5.2 `Param` registry
```swift
enum Param: CaseIterable, Sendable {        // 23 cases, the §3 table
  case backswingMs, downswingMs, reachLeds, brightness, control,
       getReadyMs, holdMs, restMs, mode, topHoldMs, release, followMs, railsLit,
       aim2Enabled, aim2Led, aim2When, flip, tail, through, autoOff, rollingStart, swingDeg, shot
  enum Width: Sendable { case u8, u16 }
  enum Scope: Sendable { case perMode, global, runtime }   // .runtime (control, autoOff) = the only non-persisted
  var tail: String; var width: Width; var scope: Scope
  var clampRange: ClosedRange<Int>; var notifies: Bool      // notifies == true only for .control
  static let optionalParams: Set<Param>                     // flip, tail, through, autoOff, rollingStart, swingDeg, shot
  static let perModeParams: [Param]                         // backswing, downswing, reach, topHold, release, follow, swingDeg, aim2 ×3
  func isWritten(in mode: Mode) -> Bool                     // swingDeg only in a swing mode, reachLeds only in a putt
}
```

### 5.3 `Profile` / `GlobalSettings` / `TempoSettings`
```swift
struct Profile: Equatable, Sendable, Codable {
  var backswingMs, downswingMs, reachLeds, topHoldMs, release, followMs: Int
  var aim2Enabled, aim2Led, aim2When: Int        // the purple weight-shift dot (swing modes)
  var swingDeg: Int                              // 1...300, default 268; a configuration saved before it existed decodes to 268
  static let puttDefault  = Profile(670, 317, 23, 0, 0, 350, 0, 70, 1)          // tour average, a 5 ft putt
  static let fullDefault  = Profile(842, 253, 60, 0, 100, 300, 0, 70, 1, 268)   // Elite · driver
  static let wedgeDefault = Profile(630, 270, 60, 0, 0, 300, 0, 70, 1, 156)     // Pitch · 51 yd
  static func `default`(for m: Mode) -> Profile
  func clamped() -> Profile
}
struct GlobalSettings: Equatable, Sendable, Codable {
  var brightness = 40, getReadyMs = 1000, holdMs = 600, restMs = 3000, railsLit = 1,
      tailLen = 0, throughMode = 2, startMode = 0; func clamped() -> GlobalSettings
}
struct TempoSettings: Equatable, Sendable {
  var mode: Mode; var global: GlobalSettings; var profiles: [Profile]   // [putt, full, wedge]
  var active: Profile { profiles[Int(mode.rawValue)] }
  var tempoRatio: Double { Double(active.backswingMs)/Double(max(active.downswingMs,1)) }
  var strokeMs: Int { active.backswingMs + active.downswingMs }
}
```
**Inactive-mode seeding:** on connect only the *active* shot's per-mode chars are readable; the two inactive `Profile`s seed to their firmware defaults and are reconciled via `readPerModeChars` on the first switch. Only the active shot is ever shown.

### 5.4 `GATTCodec`
```swift
enum GATTCodec {
  static func encodeU8(_:Int)->Data; static func encodeU16LE(_:Int)->Data            // [lo,hi]
  static func decodeU8(_:Data)->Int?                                                  // []→nil
  static func decodeU16LE(_:Data)->Int?  // []→nil ; [b]→b (firmware parity) ; [a,b,…]→a|b<<8
  static func encode(_ p:Param,_ v:Int)->Data    // clamps to p.clampRange, dispatches on width
  static func decode(_ p:Param,_ d:Data)->Int?   // nil on empty; short-buffer per firmware u16()
}
```
A `nil` decode is **dropped** by the transport (no `.value` emitted). Most heavily tested (§9.1).

### 5.5 `StrokeKinematics`
```swift
enum StrokeKinematics {
  static let kinematicsVersion = 3                         // the firmware's KINEMATICS_VERSION; puttKinematicsSince 2, fullKinematicsSince 3, wedgeKinematicsSince 3
  static func position(at t:TimeInterval,_ s:TempoSettings)->Double      // normalized [-1,1]; the putt's offset or the swing's LED, by s.mode
  static func strokeDir(at:_:) -> Int; static func cometLevel(at:_:dim:) -> Int; static func cometBounds(at:_:)
  static func followDurationMs(_ s:TempoSettings)->Int     // the derived follow-through, float32 in the firmware's order, both models
  static func leadInMs(_ s:TempoSettings)->Int             // the rolling start's approach (…0018)
  static func cycleMs(_ s:TempoSettings)->Int              // get-ready + stroke + finish hold, whole ms (the rest gap is the loop's)
  static func cycleDuration(_ s:TempoSettings)->TimeInterval   // cycleMs + rest, in seconds
  static func fullPhase(atMs:_:_:followMs:) -> SwingPhase  // the swing's one segment walk (ready, leadIn, backswing, top, downswing, follow, hold)
  static func amberLed(_ p:Profile, mode:Mode)->Int        // where the top of the backswing is drawn
}
```
**The putt** is kinematics 2 and **the Full swing and the Wedge shot** kinematics 3; §14.2 ("Putt kinematics 2", "The swing model") describes each. Durations are float32 reference arithmetic in both, positions Double; the checks are the firmware's own golden files and exhaustive checksums.

### 5.6 `VisualizerModel` (pure, extracted for testability)
```swift
struct RefDot: Equatable, Sendable { enum Role: Sendable { case impact, top, extentNear, extentFar }
  var role: Role; var ledFromCenter: Int }                    // ledFromCenter: + = right of center
struct DiagramLayout: Equatable, Sendable { var dots: [RefDot]; var ratioText: String; var reachLeds: Int }
enum VisualizerMode: Equatable, Sendable {
  case staticBall                       // idle
  case staticDotMap(reachLeds: Int)     // preview / Set point (and live during a reach drag)
  case staticDiagram(DiagramLayout)     // loop|single while Reduce Motion is on
  case animate                          // loop|single, motion allowed
}
enum VisualizerModel {
  static func mode(control: Control, reduceMotion: Bool, _ s: TempoSettings) -> VisualizerMode
  // idle→staticBall ; preview→staticDotMap ; loop|single → reduceMotion ? staticDiagram(reduceMotionDiagram(s)) : animate ; off→dark
  static func referenceDots(_ s: TempoSettings) -> [RefDot]   // putt = impact+top ; swing modes = impact+extentNear+extentFar+top (+ aim2 when enabled); top = amberLed(s)
  static func accessibilitySummary(_ s: TempoSettings, _ c: Control) -> String
  static func reduceMotionDiagram(_ s: TempoSettings) -> DiagramLayout
}
```
This isolates all branching/layout math from the `Canvas` so it is unit-testable (§9.1); `StripView` is a thin renderer over it.

---

## 6. BLE layer

### 6.1 Sendable seam (synchronous, FIFO)
```swift
struct PeripheralID: Hashable, Sendable { let raw: UUID }
enum BTState: Sendable { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
struct DiscoveredDevice: Sendable, Identifiable { let id: PeripheralID; let name: String?; let rssi: Int }
struct WriteToken: Hashable, Sendable { let raw: UInt64 }     // minted on MainActor at intent time

enum BLECommand: Sendable {
  case ensureCentral                                           // build the lazy CBCentralManager if absent (no scan)
  case startScan, stopScan
  case connect(PeripheralID), reconnect(PeripheralID), disconnect
  case write(Param, value: Int, token: WriteToken)
  case readActiveState                                         // globals + control + mode + ACTIVE per-mode
  case readPerModeChars
  case subscribeControl
}
enum BLEEvent: Sendable {
  case central(BTState)
  case discovered(DiscoveredDevice)
  case connecting(PeripheralID), connectFailed(PeripheralID)
  case servicesReady, servicesUnsupported, syncComplete
  case value(Param, Int)
  case writeAck(WriteToken), writeFailed(Param, token: WriteToken)
  case disconnected(reason: String?)
}
protocol TempoTransport: Sendable {
  nonisolated var events: AsyncStream<BLEEvent> { get }        // single-consumer, unbounded, FIFO, created once
  nonisolated func send(_ command: BLECommand)                // SYNCHRONOUS; bleQueue.async (FIFO)
}
```
**Synchronous `send`** preserves the ordering the documented sequences depend on (`setMode`: write→read; reach: `control=3`→reach…→restore). `bleQueue.async` is FIFO; no Task-wrapping at call sites. The transport owns all `GATTCodec` work; the controller deals only in `Param`/`Int`/`WriteToken`.

**Event stream:** one `nonisolated let events` from `AsyncStream.makeStream(of:)`, `.unbounded`, **single consumer**, created at transport init.

### 6.2 `CoreBluetoothTransport` — `final class … @unchecked Sendable`
**Concurrency invariant (documented, the standard pattern):** every CB object, `registry`, `lastKnown`, and the in-flight/pending write state is touched **only on `bleQueue`**; only Sendable `BLEEvent`s cross the seam. (Queue-confinement is a runtime invariant the compiler can't verify → `@unchecked Sendable` is correct here.)

- **Lazy central (priming-safe):** the `events` continuation is created at init, but `CBCentralManager(delegate:queue: bleQueue)` is **not constructed until the first central-requiring command** — the trigger set is **`{startScan, connect, reconnect, ensureCentral}`** (any of which builds it if absent). So on *first* run the prompt fires only when the user taps "Find my trainer" (which sends `startScan`); on a *primed relaunch* the controller emits `ensureCentral` on `ConnectView.onAppear` (state `bluetoothUnavailable(.unknown)`) so the central is built, `.central(BTState)` resolves, and the Reconnect/Scan affordances become reachable — and a `reconnectLast()` (which sends `reconnect`, "no scan") also builds the central rather than dereferencing nil. The first `centralManagerDidUpdateState` is captured into the already-live continuation.
- **Scan:** `scanForPeripherals(withServices:[svc], options:[allowDuplicates:false])`. Cache discovered peripherals by `PeripheralID` (so a `connect(id)` retry resolves a `CBPeripheral` after `stopScan`).
- **Connect/reconnect:** `stopScan()` immediately on `connect`/`reconnect`. Retain `lastKnown: CBPeripheral?` (set on connect, **not** nil'd on disconnect; replaced on the next connect). `reconnect(id)`: if `lastKnown?.identifier == id` → `central.connect(lastKnown)` (**warm**, the genuinely reliable auto-reconnect); else `retrievePeripherals(withIdentifiers:[id])` (**cold**); else fall back to a scan. The connecting/connected peripheral is strongly retained for the connection's lifetime.
- **Discover:** services → characteristics → build `[Param:CBCharacteristic]`. **Validate every required characteristic resolved** (`Param.requiredParams`); any missing → `.servicesUnsupported` (not `.servicesReady`). The optional ones (`Param.optionalParams`) that did not resolve are reported in `.paramsUnsupported` before `.servicesReady`.
- **Initial sync (`readActiveState`):** **re-initialize** the per-characteristic pending set at entry (so an aborted prior sync leaves no residue). Read `mode` (`000a`) then `shot` (`001a`) **first**, then globals + `control` + the auto-off minutes + the active shot's per-mode chars. The set is keyed by characteristic (not a counter, so a duplicate/notify can't prematurely complete it). On each `didUpdateValueFor` (which fires even on error / nil decode, so the gate can't hang): if the value decoded, remove the char; if it did **not** decode and the char hasn't yet been re-read, **issue one re-read and keep it in the set** (only removing it when the re-read's callback returns, decoded or not, after which the seeded default stands). Emit a single `.syncComplete` when the set empties. `control`'s initial value comes from this read (CCCD subscription doesn't push one).
- **Writes:** **`writeWithResponse` forced** (firmware has no Write-Without-Response property; `.withoutResponse` would be dropped). MTU is a non-issue (1–2 B). Per characteristic: **one in-flight write gated by `didWriteValueFor`** + a **1-deep latest-pending slot** (newest replaces pending; pending sent on the ack). On success → `.writeAck(token)`. On `didWriteValueFor` **error** → `.writeFailed(param, token)` **and** release the in-flight gate + promote the pending slot (so the path never deadlocks). A **`Scheduler`-driven per-write watchdog** (on bleQueue) covers a *lost* `didWriteValueFor`: on expiry it releases the gate, advances the pending slot, and emits `.writeFailed`; it is idempotent against a late real callback (resolved-token set). On `didDisconnect`/`didFailToConnect`: clear all in-flight flags + pending slots, emit `.disconnected`/`.connectFailed`.
- **NOTIFY:** `setNotifyValue(true,…)` on control; surface `didUpdateNotificationStateFor` errors; `didUpdateValueFor(control)` → `.value(.control,…)`.
- **State/auth:** `centralManagerDidUpdateState` → `.central(BTState)` (`CBManager.authorization`/`state`).
- **Scope-out:** `didModifyServices` unhandled (static GATT); if it ever fires, invalidate `registry`.

**Info.plist:** `NSBluetoothAlwaysUsageDescription = "OSSTempo connects to your tempo trainer over Bluetooth to control and tune it."` No background modes, no restoration identifier.

### 6.3 `FakeTransport`
In-memory `PuttTempo`: holds `TempoSettings`, emits `.discovered`, honors all commands, replicates **mode read-back**, **control NOTIFY auto-reset** (via the explicit `completeStroke()` hook — no wall-clock), the **`.syncComplete` gate**, and the per-characteristic read-count. Driven by an injected `Scheduler`. **Scriptable** via launch args for UI tests (§9.2): `-uitestScenario <FakeTransport.Scenario>` (`writeFail`, `dropConnect`, `btOff`, `missingChar`, `bootFull`, and the firmware-age ones). The `bootFull` and `bootWedge` scenarios exercise the boot ordering of a stick left in a swing mode (the legacy `000a` then the exact `001a`), `missingChar` the `.servicesUnsupported` path, and `missingFlip`, `missingTail`, `missingAutoOff`, `missingRollingStart`, `kin2NoSwing` and `staleGattCache` the older-stick and stale-list rows of §14.2's table.

---

## 7. Application layer

### 7.1 `ConnectionState`
```swift
enum ConnectionState: Equatable {
  case bluetoothUnavailable(BTState)
  case needsPriming                   // first run, before any scan (derived from persisted hasPrimed flag)
  case idle, scanning
  case connecting(PeripheralID), syncing, connected
  case reconnecting(attempt: Int)     // 1...3
}
```
`needsPriming` is the **initial** state when `UserDefaults["hasPrimed"]` is false — derived from the flag, **not** from a `.central` event (the central isn't built yet, §6.2). Once primed, initial state is `bluetoothUnavailable(.unknown)`; `ConnectView.onAppear` emits `ensureCentral` to build the central so the first `.central` event resolves `.unknown` into a real `BTState` (this is what makes `.unknown` a transient bootstrap state, not a dead-end). `ConnectView` renders `.unknown` as a brief "Starting Bluetooth…" placeholder.

### 7.2 `AppState`, `AppEvent`, `AppReducer` (pure), `Effect`
All transitions — including timer-driven ones — flow through one pure reducer.
```swift
enum TimerEvent: Equatable { case connectTimedOut, reconnectTick(attempt: Int) }
enum AppEvent { case ble(BLEEvent), timer(TimerEvent) }

struct AppState: Equatable {
  var connection: ConnectionState
  var settings: TempoSettings
  var control: Control
  var discovered: [DiscoveredDevice]
  var previewActive: Bool, reachDragActive: Bool
  var lastError: UserFacingError?
  // reconciliation bookkeeping:
  var pending: [Param: WriteToken]        // params with an unacked local write (newest)
  var inFlightValue: [WriteToken: Int]    // value carried per token (so writeAck updates lastConfirmed)
  var lastConfirmed: [Param: Int]
  var syncBuffer: [Param: Int]            // per-mode values received before `mode` lands during sync
}
enum HapticKind: Equatable { case selection, success, warning }
enum Effect: Equatable {
  case send(BLECommand)
  case armConnectTimeout, cancelConnectTimeout
  case armReconnect(attempt: Int), cancelReconnect
  case ensureCentral                      // builds the lazy CBCentralManager (primed-relaunch path, §6.2)
  case setLastPeripheral(PeripheralID?)   // UserDefaults write/clear
  case haptic(HapticKind)
}
enum AppReducer { static func reduce(_ s: AppState, _ e: AppEvent) -> (AppState, [Effect]) }
```
**Timer effect idempotency:** the controller's effect runner stores one `Task` per timer kind; an `armConnectTimeout`/`armReconnect` **cancels and replaces** any existing Task of that kind before scheduling (no double-arm), and `.disconnected` is ignored by the reducer while already in `reconnecting` (phase-guard, so a burst of disconnects can't stack reconnect ladders).

**Phase-guard (drops orphaned events):** progress events (`.servicesReady/.syncComplete/.value/.writeAck/.writeFailed`) are applied **only** when `connection ∈ {connecting, syncing, connected}`; otherwise ignored. This makes a late success that races a fired connect-timeout harmless: the timeout transitions to `idle` (and emits `send(.disconnect)`), and any buffered progress events are dropped because the state is no longer a connection phase.

**Initial-sync ordering:** during `syncing`, a per-mode `.value` is applied to `profiles[mode]` only once **this sync's `mode` value has landed**; per-mode values that arrive before it are held in `syncBuffer` and flushed when `.value(.mode)` applies. (Belt-and-suspenders with the transport reading `mode` first — handles any reorder so a device booted in customized `full` syncs correctly.)

**Write reconciliation (race-free):**
- A `commit`/drag mints a `WriteToken` on MainActor, sets `pending[param]=token`, `inFlightValue[token]=value`, and updates `settings` optimistically. **If `pending[param]` was already set** (a superseding update mid-drag), the **old token's `inFlightValue` entry is dropped first** — coalesced-away writes (the WriteScheduler's cancelled flush, §7.3, or the transport's replaced 1-deep slot, §6.2) never emit an ack/fail, so this overwrite path is the one that bounds `inFlightValue` to the live in-flight set; otherwise a 30 Hz drag would orphan one entry per tick.
- `.value(param,v)` is **ignored while `pending[param]` is set** (a stale read can't clobber a fresh edit); otherwise applied and `lastConfirmed[param]=v`.
- `.writeAck(token)`: if it matches `pending[param]`, set `lastConfirmed[param]=inFlightValue[token]`, clear `pending[param]`; **always** clear `inFlightValue[token]`.
- `.writeFailed(param,token)` (real **or** watchdog): if it matches `pending[param]`, **revert `settings.param`→`lastConfirmed[param]`**, clear `pending[param]`, set `lastError`; **always** clear `inFlightValue[token]` (so the token-keyed map can never grow unbounded — every fail/watchdog path drops its entry, not just acks).
- `.disconnected`/`.connectFailed`: clear **all** `pending` + `inFlightValue` entries (the transport already cleared its in-flight/pending slots, §6.2) so no token leaks across a connection.
- **Mode-switch reconciliation (no stale-guard race):** `pending` for the per-mode params is **not** cleared by a read-back event (there is no `readPerModeChars`-complete event); instead the `setMode` *intent* clears `pending[perModeParams]` + their `inFlightValue` **synchronously before** issuing `readPerModeChars` (§7.4.4), so the incoming read-back values are not dropped by the stale-read guard and the new profile lands. `resetToDefaults`' final `readActiveState` likewise clears `pending` via its `syncComplete`.

### 7.3 `WriteScheduler` (`@MainActor`, clock-injected)
Per-`Param` trailing-edge latest-wins throttle (33 ms ≈ 30 Hz), `@MainActor`-isolated (mutated only from MainActor intents and its own MainActor flush). The `WriteToken` is **minted by the intent on MainActor and carried through unchanged** (so the token that set `pending[param]` is exactly the one eventually sent and acked). Rules: each new value cancels+reschedules the pending flush for that `Param`; a committed (non-drag) write flushes immediately and cancels any pending throttle for that `Param`; the **trailing edge is always delivered exactly once**. The transport's 1-deep slot (§6.2) is the **single owner of BLE in-flight gating** — the scheduler bounds UI rate, the transport bounds wire rate, both latest-wins.

### 7.4 `TempoController` (`@MainActor @Observable` thin shell)
Holds `private(set) var state: AppState`. 
1. **Event pump.** Production: `eventTask = Task { [weak self] in for await e in transport.events { guard let self else { break }; await self.handle(.ble(e)) } }`, stored, cancelled in `stop()`/`deinit`. **Test mode** (`AppEnvironment` flag): `eventTask` is **not** started; the test drives `await controller.processNextEvent()` as the **sole** consumer (no second iterator on the single-consumer stream). `handle(_:)` is `@MainActor`: `reduce` → apply `state` → run `[Effect]`. Effects arm/cancel the **connect-timeout** and **reconnect** timers — `Task`s stored with `[weak self]`, cancelled on the matching cancel effect and in `stop()`/`deinit`. Each timer, on fire, feeds an `AppEvent.timer(...)` back into `handle` (so the FSM stays in the reducer). Plain `Task {}` (inherits `@MainActor`) — never detached; all `@Observable` mutation is on MainActor.
2. **Intents** (`@MainActor`): `ensureCentral()` (sends `.ensureCentral`; wired to `ConnectView.onAppear` on a primed relaunch so the lazy central is built without scanning), `startPriming()/beginScan()/stopScan()`, `connect(_:)`, `reconnectLast()`, `disconnect()`, `forgetDevice()`, `setMode(_:)`, `setControl(_:)`, `commit(_ param:_ value:)`, `resetToDefaults()`, reach trio `beginReachPreview()/updateReach(_:)/endReachPreview()`. The optimistic-mutation logic (commit, mode flip, preview/drag flags) lives here; the connection FSM lives in `reduce`.
3. **`beginScan`** sets `UserDefaults["hasPrimed"]=true` and sends `startScan` (this is the first command that lazily builds the central → the system prompt).
4. **`setMode`** (disabled while `reachDragActive`): clears `pending[perModeParams]` + their `inFlightValue` **synchronously first** (so the read-back isn't dropped by the stale-read guard, §7.2), then `write(mode)` → `readPerModeChars`; flips `settings.mode` optimistically; the read-back reconciles the 6 fields.
5. **Reach preview (one restore rule):** `beginReachPreview()` records `priorControl`, writes `control=3`, sets `previewActive`/`reachDragActive`. `updateReach(v)` → throttled `reachLeds`. `endReachPreview()` flushes the final reach then restores via the single rule `target = (priorControl == .preview) ? .preview : .loop` — **never `single`/`idle`** (pure helper `restoreTarget(_:)`, tested). Guarded on `connection == .connected`. **Safety net:** a `scenePhase` change to background, a BLE `.disconnected`, or a gesture cancellation **force-clears** `previewActive`/`reachDragActive` and skips the restore write — so an interrupted drag can never strand transport/mode disabled.
6. **Connect timeout:** armed (10 s via `Scheduler`) on **both** `.connecting` and each reconnect attempt; cancelled on `.connected`/`.connectFailed`. The reducer branches `timer(.connectTimedOut)` **on connection phase**: in `connecting` → `idle` + `send(.disconnect)` + retry affordance; in `reconnecting(attempt:)` → treat as that attempt's failure (`send(.disconnect)`, then advance the ladder via the next backoff tick, or → `idle` after attempt 3). The disconnect it issues is absorbed by the `reconnecting` phase-guard, so the ladder never double-stacks.
7. **Reconnect policy:** on unexpected `.disconnected` while `connected` → **up to 3** silent reconnects, backoff **1/2/4 s** (`reconnectTick` timer → `send(.reconnect(cachedID))`), banner shown; after the 3rd failure → `idle`. **Each reconnect attempt also arms the 10 s connect-timeout** (§7.4.6), so a hung warm-connect on one attempt is actively cancelled (→ `.connectFailed`/`disconnect`) rather than left pending until the next tick. (Matches §11.)
8. **Echo guard:** device-origin `control` (NOTIFY) flows through `reduce` and sets `state.control` with **no** write effect. `Once` shows a transient running state then settles (§8.6).
9. **Persistence:** `.connected` → `setLastPeripheral(id)` (`UserDefaults["lastPeripheralID"]`). `forgetDevice()` → `setLastPeripheral(nil)` + `disconnect`.
10. **`resetToDefaults()`** (confirm dialog): an explicit ordered burst that **bypasses the throttle** and **suppresses `setMode`'s read-back reconciliation** for the intermediate switches (only the final `readActiveState` reconciles; `pending` is cleared by that `syncComplete`): write 4 globals → `mode=putt` + its 6 defaults → `mode=full` + its 6 defaults → restore original mode → `readActiveState`. Asserted against `FakeTransport`'s emitted command sequence (§9.2).

### 7.5 `UserFacingError`
```swift
enum UserFacingError: Equatable {
  case bluetoothOff          // "Bluetooth is off. Turn it on in Settings to connect your trainer."
  case bluetoothUnauthorized // "OSSTempo needs Bluetooth access. Enable it in Settings › OSSTempo."
  case bluetoothUnsupported  // "This device doesn't support Bluetooth LE."
  case deviceNotFound        // "Couldn't find your trainer. Make sure it's powered on and nearby."
  case connectTimedOut       // "Connection timed out. Tap to try again."
  case connectFailed         // "Couldn't connect. Tap to try again."
  case incompatibleDevice    // "That device isn't a compatible tempo trainer."
  case connectionLost        // "Lost connection. Reconnecting…"  (banner during reconnecting)
  case writeFailed(Param)    // "Couldn't update <param>. Reverted."
}
```
Each maps from a `BLEEvent`/state in `reduce`; presentation (banner vs toast vs full-screen guidance) is decided by `RootView`/`ControlView` per case.

---

## 8. UX design

### 8.1 IA & navigation
**(v4 — de-gated.)** `RootView` shows `ConfigurationsView` unconditionally — the app is never blocked on a connection. Connection is surfaced by a tappable `ConnectionChip` in the nav bar that opens `ConnectionSheet` (scan/connect/reconnect/BT-guidance/connected-panel; auto-dismisses on connect). The per-config editor (`ControlView`) opens as a sheet from the library. *(The original gated switch — `needsPriming`→`PrimingView`; not-connected→`ConnectView`; `syncing`/`connected`→`ControlView` — is retired.)*

`ControlView` — single vertical scroll, the strip's handle is the hero. It edits the active configuration, whose shot (putt, Wedge or full swing) decides what shows; there is no mode picker (§14.2, "The shots on the wire"):
1. **Status header** — device name + `StatusPill`; overflow menu (Disconnect, Forget device, Reset to defaults, **Diagnostics**).
2. **"How a swing is drawn"** (swing modes only) — an inline card above the strip, shown the first time a swing mode shows (UserDefaults `fullSwingIntroShown`, set by "Got it") and again from its link in Shape.
3. **Hero strip — `StripView`** — the signature element **and** the handle control (drag the dot you watch: the reach in a putt, the swing length in a swing mode); shows run-state (§8.4), legend, readout (a putt's LEDs + ≈cm, a swing's degrees and where the top lands).
4. **Transport** — `TransportBar`: **Stop · Set point · Run · Once**; *disabled during a handle drag*. Then the **Power** card (off / auto-off timer).
5. **The shot's card** — putt: **Putt length** + **Green**; Wedge: **Carry** (§14.2); Full swing: none.
6. **Tempo** — pro tempo picker, backswing & downswing + derived **ratio** (`2.0 : 1`) and **absolute beat** (`≈1.05 s`), the through-swing picker, the follow-through switch.
7. **Shape** (swing modes) — `swingDeg` (swing length), `release`, `topHoldMs`.
8. **Weight-shift dot** (swing modes) — `aim2Enabled`, `aim2Led`, `aim2When`.
9. **Timing** (inline) — `getReadyMs`, rolling start, `holdMs`, `restMs`.
10. **Look** (inline) — `brightness`, `railsLit`, `tail`.

### 8.2 Visual system — brand-matched to the web client
Uses the **web page's actual hex values** so the two clients read as one product.
- **Base** `#0a0d0b`, faint gradient + subtle grain; cards `.ultraThinMaterial` + hairline strokes.
- **Two-color language (do not flatten):** **green `#45dd8b` = primary / active / connected / impact** (connect button, **active Run/Stop segment**, ball/impact dot). **amber `#ffb24d` = aim only** — the reach handle, the backswing dot, the reach readout, and the **selected "Set point" segment**. **red `#ff5d4a` = full-mode extent**. `comet #ffffff`. `AccentColor` = green.
- **Typography (bundled, SIL OFL 1.1, ship `Resources/Fonts/OFL.txt`):** readouts **DM Mono** (`DMMono-Regular.ttf`, `DMMono-Medium.ttf`); labels/body **Hanken Grotesk** (`HankenGrotesk-Regular/-Medium/-SemiBold.ttf`); title **Instrument Serif** (`InstrumentSerif-Regular.ttf`). Register via the literal `UIAppFonts` array in `Info.plist`. Access only through `Fonts.swift` helpers passing `relativeTo:` (e.g. `Font.custom("DMMono-Medium", size:17, relativeTo:.body)`) so Dynamic Type scales them.
- **Spacing:** 8-pt grid; cards 16-pt padding, 12-pt inter-card.
- **Motion:** one staggered entrance on connect; micro-interactions on transport/mode; the strip is the continuous piece. Respect Reduce Motion (§8.4/§8.7).
- **Custom controls (not stock):** `ParamRow` (a numeric readout flanked by steppers) and `TransportBar` custom sliding glider — never bare `Slider`/`Picker(.segmented)`.

### 8.3 Screens
**PrimingView (first run):** what the trainer is, why Bluetooth, a single **"Find my trainer"** button. The system BT prompt fires **only** on that tap (the first command builds the central, §6.2). Shown once (`hasPrimed`).

**ConnectView:** `idle`/`scanning`/`connecting`/`reconnecting` and `bluetoothUnavailable(off|unauthorized|unsupported)`.
- Powered-on: a **Reconnect to last device** affordance if `lastPeripheralID` exists (`reconnect` → warm/cold, no scan); else **Scan** + live `DiscoveredDevice` rows (name `PuttTempo`, **RSSI bars here only**, tap → connect → `stopScan`).
- `poweredOff`/`unauthorized`: copy + Settings deep-link (`UIApplication.openSettingsURLString`). `unsupported`: terminal message.
- RSSI is scan-list only; the connected `StatusPill` shows state + name (no post-connect RSSI polling).

**ControlView:** every numeric control = label + monospaced value + unit; **commit on release**; drags update the visualizer live and throttle writes. Disabled while `syncing`. `topHoldMs` hidden in Putt.
- **`ParamSlider` UX ranges ≠ clamp ranges** (clamp is the backstop), mirroring the web envelopes: backswing 100–2000, downswing 100–1500, follow 0–3000, getReady 0–4000, hold 0–3000, rest 0–8000, **topHold 0–2000** (matches web + clamp), release 0–100, **brightness 2–255** (floored — never a dark/"broken" strip).

### 8.4 Hero strip & visualizer (`StripView`, over `VisualizerModel`)
`Canvas` strip of 144 faint dots + reference dots + a white comet with a **direction-aware fading tail**. **Driven by `state.control`** via `VisualizerModel.mode`:
- `idle` → static dim ball. `preview`/`Set point` → static dot map with amber at the current reach (also shown live while dragging reach). `single`/`Run`(loop) → animate via `TimelineView(.animation)` sampling `StrokeKinematics.position(at:)`, cycling **get-ready countdown → stroke → hold → rest**; off → dark.
- **Per-mode dots:** putt = ball + amber (**no red**); a swing mode = ball + amber + red×2 (the strip ends, where the shaft is parallel) + the purple weight-shift dot when enabled. A **textual legend** below (`StripFrame.legend`), red entry visible **only in a swing mode**, also feeding the strip's a11y summary. In a swing mode the amber is where the swing length's top lands (`StrokeKinematics.amberLed`), and a line under the strip says how big the drawing is.
- **The swing modes' comet is the stick's frame** (`StripGeometry.sweptSpan`, the firmware's `drawSweep`): each displayed instant is drawn at the start of its **8 ms grid slot** (the countdown, the rolling approach and the purple dot read that grid time too), the head with the span it swept since the last frame (cut at 34 ms), dimmed to level 96 of 255 above shaft parallel (`StripGeometry.cometDim`). The putt's comet is drawn at the clock itself.
- **Live tuning, no strobe:** while animating, editing a stroke-affecting slider **rebuilds the timeline parameters in place WITHOUT resetting the cycle phase** (mirrors the web's `rebuild()`); the cycle clock resets **only on a run-state/transport change** (Stop/Set point/Run/Once), mirroring `setRun()`. So tuning tempo while Running stays smooth and in-phase.
- **Reach control (hit-testing pinned):** a **visible amber handle ring** is drawn on the strip at the reach LED in every run-state, so it's discoverable even mid-animation. In `idle`/Stop (where `staticBall` shows no amber dot) the ring is rendered **dimmed with a faint amber reach dot beneath it** so it never reads as an orphaned/floating affordance. Only a touch **within the handle's grab radius (±10 pt)** starts a reach drag; taps elsewhere on the strip are ignored (no snap-to-tap, unlike the web — prevents accidental silent reach changes). Preview is entered on the **first drag movement**, not on touch-down. `onDragBegin→beginReachPreview()`, `onDragChange→updateReach(led)` (throttled; amber moves live on the real strip; haptic per integer LED), `onDragEnd→endReachPreview()`. **Gesture-cancel/scene-background/disconnect** all hit the §7.4 safety net. In a swing mode the handle sits on the amber and its drag sets the swing length: the strip position is mapped back through the swing's projection to the angle whose top lands there (`StripGeometry.swingDeg(topLed:aboveShaftParallel:)`), on the branch fixed when the drag starts (the amber's LED is one-to-one with the swing length on 1...90 and on 90...270, so a swing of at least 90° drags on the upper branch); it does not drag past 270° (the slider sets those) or on a stick without `0019`, and the stick is held in Set point while it does, as for the reach. VoiceOver steps it by 5°.
- **VoiceOver:** the strip exposes an **adjustable** action (the reach ±1 LED, the swing length ±5°) that enters preview on first adjustment and ends on focus-loss/short debounce (also covered by the safety net), `accessibilityValue` = "reach N LEDs, M cm" or "swing N degrees, top of backswing …" (`VisualizerModel.accessibilitySummary`).
- **Illustration, not a mirror:** not phase-locked; carries a subtle "preview"/"aiming" treatment so the static or out-of-phase states read as intentional.
- **Reduce Motion:** `VisualizerModel.reduceMotionDiagram` static annotated diagram (reach, ratio, reference dots) — its layout + summary are unit-tested.

### 8.5 Reach interaction summary
The hero strip is the reach control; the begin/update/end orchestration, the single restore rule, mode/transport disabling, the grab radius, and the gesture-cancel safety net are in §7.4/§8.4. Readout: LEDs and ≈cm (`reach × StrokeKinematics.cmPerLed`, 100 / 144).

### 8.6 Transport (`TransportBar`)
Four segments → `control`: **Stop** (idle 0), **Set point** (preview 3 — static dot map for aiming; the same device state the reach drag uses, so the vocabulary is consistent), **Run** (loop 1), **Once** (single 2). Selected segment binds `state.control`. A **NOTIFY-driven** change updates selection with **no** write (echo guard). **Once** shows a transient running/pulse for the rep before settling to **Stop** (auto-reset reads as "completed"). Selected **Set point** renders amber; Run/Stop render green.

### 8.7 Accessibility
- Full **Dynamic Type**: custom fonts via `relativeTo:`; label/value rows in `ViewThatFits` (horizontal→vertical at large sizes); the ratio scales with a min-scale factor.
- **VoiceOver:** controls labeled name+value+unit; sliders + reach strip `.accessibilityAdjustable`; visualizer text summary; segments labeled.
- **Stable `accessibilityIdentifier`s** via `A11yID` (separate from VO labels) on transport/mode segments, each `ParamSlider` readout, the reach handle, device rows, and a **preview-state indicator** — the UI-test selectors.
- No color-only state. Contrast AA on the web-matched palette. Haptics additive only.

---

## 9. Testing strategy

Protocol seam + pure reducer + extracted `VisualizerModel`/`restoreTarget` → ~everything except CoreBluetooth is tested in-process, deterministically.

### 9.1 Unit (Swift Testing, pure/synchronous)
- **`GATTCodecTests`** — round-trip every `Param`; LE (`700→[0xBC,0x02]`, `5000→[0x88,0x13]`, `100→[0x64,0x00]`); short-buffer (`[]→nil`, `[b]→b`, `[a,b,c]→a|b<<8`); clamp-on-encode; **boundaries** (reach 71/72→71/1/0→1, brightness 255/256→255, release 100/101→100, u16 5000/100); **`Mode(rawValue: 3)` and `Control(rawValue: 5)` → nil**; the swing length (uint16, 1–300) and the shot (uint8, a 3...255 clamps to 2, as the stick reads it).
- **`ProfileTests`/`TempoSettingsTests`** — field clamping; `tempoRatio`; `strokeMs`; defaults == firmware (the three profiles); inactive-mode seeding.
- **The stroke against the stick** — the firmware's own output, copied into the test target and pinned by SHA-256 (§14.2, "Shared reference files"): `PuttKinematicsParityTests` (`putt_kinematics_golden.csv`, durations exact, positions to 1e-3 LED, two exhaustive checksums), `StrokeKinematicsParityTests` (`full_kinematics_golden.csv`: both swing modes sample for sample, then the shape of `position(at:)`: segment boundaries, zero velocity at turnarounds, the through-swing styles), `FullSwingKinematicsTests` (the swing checksums, presets, continuity; its two cross sweeps are `FullSwingCrossSweepTests`). The putt and swing distance chains: `PuttDistanceVectorTests`, `WedgeDistanceVectorTests`.
- **`VisualizerModelTests`** — `mode(control:reduceMotion:)` branch table; per-mode `referenceDots` (no red in putt; both extents and the amber's order in a swing mode); `reduceMotionDiagram` positions; `accessibilitySummary` string.
- **The shots, the swing length and the stick's version** — `WedgeShotTests` (how `000a` and `001a` are read, Wedge configurations' coding, presets and copy, the controller on a stick with `001a`, without it and through a stale list), `SwingSupportTests` (a stick without `0019`: what it plays, what the app says, which values go in which mode), `StickKinematicsTests` (the `kin<N>` word and the state per mode), `AimDotReadBackTests` (the `0010` read after a swing-length or dot write), `WedgeCarryTests` (the card's state, words, storage and the controller following), `FullModelMigrationTests` (the rules, and the launch gate), `FullSwingIntroTests` (when the first-use card shows).
- **`WriteSchedulerTests`** (`ManualScheduler`) — latest-wins; **trailing edge flushed exactly once** (drag ends mid-window); immediate `commit` during an in-flight throttle wins and isn't reordered; pending flush cancelled on commit; **token carried unchanged** through coalescing.
- **`AppReducerTests`** (pure, no tasks/clocks) — the `ConnectionState` transition table as `@Test(arguments:)` over **`AppEvent`** (incl. `timer(.connectTimedOut)`, `timer(.reconnectTick)`): `poweredOff/unauthorized/unsupported`, powered-off-while-connected, `servicesUnsupported`, `syncComplete` gate, `connectFailed` vs `disconnected`, **`timer(.connectTimedOut)` branches on phase** (`connecting`→idle; `reconnecting`→advance ladder / idle after attempt 3), **phase-guard drops orphaned progress events**, **full-mode boot ordering** (per-mode `.value` before `.value(.mode)` buffered then flushed), **read-back guard** (pending set → stale `.value` ignored), **writeAck → lastConfirmed update + pending cleared**, **writeFailed → revert + pending cleared + lastError**, **echo guard** (`.value(.control,idle)` emits no write effect), reconnect cap (3 → idle). Intent-only edges (`idle→scanning`, priming) are covered by controller/UI tests, not the reducer — stated.

### 9.2 Integration & UI
- **`TempoControllerTests`** (`FakeTransport` + `ManualScheduler`, test-mode `processNextEvent` pump) — connect→syncing→connected via `syncComplete`; `setMode` read-back reconciles; **reach-preview emits `3 → throttled reach → restore`** with a final flushed value, both entry contexts (`restoreTarget`); the **VoiceOver adjust path reliably ends preview** on focus-loss/debounce (no lingering `control=3`); `completeStroke()` drives `single→idle`; **connect-timeout** (advance manual scheduler) → idle+retry; **3-attempt reconnect** backoff then manual; **`resetToDefaults` exact command sequence**; **`lastPeripheralID` persisted on connect / cleared by `forgetDevice`**; **disconnect-mid-drag safety net** clears `reachDragActive`/`previewActive`; **token-through-throttle** (multi-update drag → single ack clears `pending[reach]`); **`bootFull`/`missingChar`** scenarios (full-mode sync correctness, `.servicesUnsupported`).
- **`JourneyUITests`** (XCUITest, `-uitestMockBLE 1`, `-uitestScenario`) — three journeys, practice, sync and training: only wiring a unit test cannot reach. Selectors are `A11yID`, never localized labels. TESTING.md is the rules (what belongs in which layer, no real time, no retries) and how to run them.

### 9.3 Coverage & CI
- ≥ 85% on Domain + App. Reachable because: the pure reducer + injected `Scheduler` make timeout/reconnect testable; `resetToDefaults`, persistence, and the safety net all have controller tests (above); the watchdog + `.syncComplete` counting live in `CoreBluetoothTransport` (BLE layer, **outside** the 85% target) but are exercised via the `FakeTransport` model + `bootFull`/`missingChar` scenarios so the behavior is still covered.
- Tests run through `Tools/test.sh` only (TESTING.md), on the iPhone 17 simulator; there is no test plan (§14.1).

---

## 10. App icon spec (`OSSTempo`)

Distilled instrument; **no text** (wordmark lives on the title screen). Uses the web-matched palette.
- **Canvas** 1024×1024, full-bleed. **Background** vertical graphite gradient `#0a0d0b → #15191F` + ~3% grain.
- **Motif:** a horizontal centerline of dim dots; **green `#45dd8b`** at center, **amber `#ffb24d`** right-of-center (the reach), a dim **red `#ff5d4a`** at the right end; a **white comet** with a short rightward fading tail between center and amber; a thin low-opacity pendulum arc above.
- **Appearances (iOS 18 single-size set):** **Any** (dark) + **Dark** + **Tinted** = a **grayscale/luminance** source (iOS applies the system tint — never bake color). `Contents.json` → one 1024 per appearance.
- **Generation:** `Tools/generate_icon.swift` renders headlessly with **Core Graphics (`CGBitmapContext`) + ImageIO (`CGImageDestinationCreateWithURL`)** into `Assets.xcassets/AppIcon.appiconset/`.
- **Display name:** `OSSTempo` (`CFBundleDisplayName`).

---

## 11. Error handling & edge-case catalog

| Condition | Behavior |
|---|---|
| BT off / unauthorized / unsupported | `ConnectView` guidance + Settings deep-link; no scan. |
| First run | `PrimingView`; central built (and system prompt) only on "Find my trainer". |
| No device found | Keep scanning with a "make sure the trainer is powered" hint; manual stop. |
| Connect timeout (10 s) | `timer(.connectTimedOut)` → `idle` + `disconnect` + retry. |
| `didFailToConnect` | `.connectFailed` → retry (cached discovered peripheral or rescan). |
| Required char missing | `.servicesUnsupported` → "not a compatible device". |
| Unexpected disconnect while connected | Up to **3** reconnects (1/2/4 s), warm (`connect(lastKnown)`) else cold (`retrievePeripherals`) else scan; banner; then manual. |
| Cold reconnect after relaunch | `reconnect(cachedID)`. |
| Write error / lost ack | `.writeFailed` (real or watchdog) → release gate + promote pending + revert `Param`→`lastConfirmed` + toast; queue never stranded. |
| Stale read during edit | Ignored while `pending[param]` set; reconciled on `writeAck`/sync. |
| Device booted in customized `full` | `mode` read first / per-mode buffered until `mode` lands → correct profile. |
| Mode switch | Optimistic flip; `readPerModeChars` reconciles + clears its `pending`; disabled during a reach drag. |
| Reach drag interrupted (cancel/background/disconnect) | Safety net force-clears `previewActive`/`reachDragActive`, skips restore write — transport/mode never stranded. |
| `Once` completes | NOTIFY → `control→idle`; transient "running" then Stop; no echo. May not arrive if `control` written mid-stroke — not assumed. |
| Reach preview end | Restore `preview` if it was preview, else `loop`; never single/idle. |
| Out-of-range value | Clamped client-side (`Param.clampRange`); firmware clamp is backstop. |
| App backgrounded | Link may drop; on foreground, reconnect to cached device. |
| Orphaned post-timeout/disconnect events | Dropped by the reducer phase-guard. |

---

## 12. Implementation sequence (phased, **true ≤5 source files/phase**, approval gate between phases)

Each phase ends green on `xcodebuild test`; **stop for approval before the next**. Phases 0–3 keep the target buildable with a **placeholder `RootView`**; `OSSTempoApp.swift` exists from Phase 0.

1. **Phase 0 — purge & shell.** Delete `Item.swift` + sample `ContentView`; keep/trim `@main OSSTempoApp` → placeholder `RootView`; checked-in `Info.plist`; folder groups; `Log.swift`. *(4)*
2. **Phase 1a — Domain core.** `Mode`, `Control`, `Param`, `Profile`, `GlobalSettings` + tests. *(5)*
3. **Phase 1b — Domain math.** `TempoSettings`, `GATTCodec`, `StrokeKinematics`, `VisualizerModel` + tests (the golden files now come from the firmware repo, §14.2). *(4)*
4. **Phase 2 — BLE seam.** `Scheduler`, `TempoTransport` (+ seam types incl. `WriteToken`), `FakeTransport`, `CoreBluetoothTransport`. *(4)*
5. **Phase 3 — App core.** `AppState.swift` (AppState + ConnectionState), `AppEvent`, `Effect` (+ `HapticKind`), `UserFacingError`, `AppReducer` + `AppReducerTests`. *(5 — self-contained: the reducer's `lastError`/`haptic` deps are in-phase)*
6. **Phase 3b — Controller.** `WriteScheduler`, `TempoController`, `AppEnvironment` (+ wire `OSSTempoApp` to inject the controller) + `TempoControllerTests`/`WriteSchedulerTests`. *(3 new + 1 edit)*
7. **Phase 4a — Theme.** `Theme`, `Fonts` (+ bundled fonts/OFL), `A11yID`. *(3)*
8. **Phase 4b — Connect UI.** real `RootView`, `PrimingView`, `ConnectView`, `StatusPill`. *(4)*
9. **Phase 5a — Control shell.** `ControlView`, `ModePicker`, `TransportBar`, `SectionCard`. *(4)*
10. **Phase 5b — Params.** `ParamSlider`, `TempoCard`. *(2)*
11. **Phase 6 — Hero strip.** `StripView` (renderer over `VisualizerModel`; draggable reach + grab radius + legend + reduce-motion + safety net). *(1)*
12. **Phase 7 — Icon, diagnostics, UI tests, polish.** `generate_icon.swift` → assets; `DiagnosticsView`; `OSSTempo.xctestplan`; `Connect/ControlFlowUITests`; entrance animation, haptics, a11y audit, coverage gate. *(split as needed, ≤5 each)*

---

## 13. Resolved decisions (no open blockers)

- Unified `AppEvent`(ble|timer) → pure reducer is the sole FSM authority; connect-timeout/backoff reducible & testable. ✔
- Write loop is deadlock-free: `.writeFailed`/watchdog release the gate + promote pending; `pending`/`lastConfirmed`/`inFlightValue` keyed by a MainActor-minted `WriteToken`. ✔
- Reducer phase-guard + sync ordering (`mode` first / `syncBuffer`) → correct sync incl. customized `full` boot; no orphaned-event flap. ✔
- `processNextEvent` is the sole test-mode pump (no dual consumer); production uses `eventTask`. ✔
- Priming actually works: central built lazily on first scan; `needsPriming` from `hasPrimed`. ✔
- Reach = hero strip with visible handle + grab radius + drag-not-tap + gesture-cancel safety net; one restore rule; visualizer resets phase only on run-state change. ✔
- Brand-matched to the web client's exact hexes + `Stop · Set point · Run · Once`; green=primary, amber=aim (incl. selected Set point). ✔
- `UserFacingError`, fonts, diagnostics, reset-to-defaults sequence, reconnect policy, coverage gate, icon appearances, phase plan — all fully specified, ≤5 files/phase, buildable chain. ✔
- Only hardware-dependent item: final on-strip feel of the live-preview; everything else is covered by `FakeTransport` + the pure reducer + golden-sample parity.
```

---

## 14. Post-implementation addendum (as-built)

The app is **implemented, tested, and hardware-verified**. This section records where the
build diverged from or extended the LLD above; the sections above remain the architectural
intent.

### 14.1 Deviations from the LLD
- **Deployment target is iOS 26.5** (the Xcode-26 project default), not 18. Dev-only on a current
  iPhone, so no compatibility concern. Swift 6 with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`;
  Domain/BLE types are marked `nonisolated` (incl. `nonisolated extension` for the CB delegate
  conformances).
- **Project uses Xcode-26 synchronized file groups** (`PBXFileSystemSynchronizedRootGroup`): files
  created on disk are auto-added to the target — no per-file pbxproj edits. `Tools/` lives at repo
  root (outside the synced group); `Info.plist` is excluded via a membership exception.
- **Body/label text uses the system font** (San Francisco), not Hanken Grotesk (variable-only on
  Google Fonts). Readouts use DM Mono, the title Instrument Serif (both bundled, OFL).
- **`resetToDefaults()` resets globals + the active profile only** (one write per characteristic).
  It deliberately does not reset the inactive profile: rapid `mode` switches in one burst would be
  coalesced by the transport's 1-deep per-char write slot, corrupting the other profile.
- **`OSSTempo.xctestplan` was not wired**; tests run through `Tools/test.sh` (TESTING.md) on the **iPhone 17**
  simulator with `-parallel-testing-enabled NO` (parallel clones hit launch races on this machine).

### 14.2 Features added after first ship (review-converged)
- **The swing model, kinematics 3** (the Full swing and the Wedge shot; `StrokeKinematics`, the
  firmware's `stroke_kinematics.h`). One model on the club's on-plane angle β, which the strip shows
  projected along the target line, with a per-mode swing length S (`Profile.swingDeg`, `0019`). The
  reference is `docs/swing-model.md` in the [osstempo repo](https://github.com/OSSGolf/osstempo)
  (sections 1 and 3 the model, 7 the Wedge shot, 9 the arithmetic and versions); this is what the
  port holds, not a second derivation. The swing modes have no easing functions of their own beyond
  the swing model's (the backswing is the putt's `puttBackEase`; the downswing's is `swingDownEase`).
  - **Geometry.** β is 0 at address and impact, 90 with the shaft parallel to the ground, 180 pointing
    up; the top of the backswing is the swing length S (`Profile.swingDeg`, `clampSwing` 1...300). A lever
    projects as `W sin β`, `W = swingW = 71.5` LEDs from `center`, so the widest backward excursion is
    LED 143 and the target end LED 0 whatever the club. The backswing and the top are drawn at
    `center + W p(β)` with `p = sin β` to 90 and `A sin β + (1 − A)` past it (`swingA = 0.68`), so a full
    swing's top sits past the ball (LED 46 at 268°).
  - **Backswing.** `β = S E(s)`, E the putt's matched-deceleration ease (`puttBackEase`) with the top
    deceleration `d = swingBackD(S)`: 6 below 133°, rising to 9.40 at 247° and at most 12.
  - **Downswing.** `β = S (1 − H(s, r))`, `H = swingDownEase` (uniform acceleration at release 0, the fit
    to elite full swings at 100; the impact rate over the average is `swingSigma = 2 + 0.25 r`). Above
    shaft parallel it is drawn with `p`; at and below it with `q(β) = (1 − c) sin β + c sin⁵ β`
    (`swingProjectDown`), because at impact the club turns faster than the arms. `c = swingC(S, mode)`:
    0 up to 181°, 0.030 at 247°, then in a full swing 0.087 at 257° and 0.192 (`swingCMax`) from 268°; the
    Wedge shot holds 0.030, and holds the head's speed retention `ρ = swingRho` at 0.85 where a full swing
    falls to 0.68 by 268°.
  - **Follow-through.** The shaft turns `B = min(90, S)` degrees past the ball and holds there, drawn at
    `center − W sin β` (LED 0 for a swing that reached shaft parallel). Through-swing 0 and 2 are the
    measured finish (the head leaves at ρ times its arrival speed and slows, `swingFollowEase`, slope
    `swingFollowKK`), 1 keeps the arrival speed. `followDurationMs` is the time that takes; the tour
    finish is the putt's alone.
  - **Rolling start.** The backswing becomes `S rollEase(s)` and the approach comes from LED 0 for
    `swingRollLegMs` (the backswing time × 57.29578 / S, at least 1 ms).
  - **Arithmetic.** The durations (follow-through, rolling leg, hence the cycle) are the stick's to the
    millisecond: `Float` operands in the firmware's operation order, each operation rounded on its own (no
    `addingProduct`, no `Double` intermediate), truncated with `Int(_:)`, as in the putt. Positions are
    `Double` with Foundation's `sin` and `π / 180`, `sin⁵` as `((((x·x)·x)·x)·x)` from one `sin`, and
    agree with the firmware's golden output to 1e-3 LED. A swing frame is a function of the 8 ms grid time
    (§8.4).
  - **Pinned by** `FullSwingKinematicsTests` (five of the seven exhaustive duration checksums: the
    follow-through, release, constant-speed, rolling-approach and Wedge sweeps; plus the presets'
    durations and amber LEDs, continuity at every join and the speed shapes), `FullSwingCrossSweepTests`
    (the other two, 148.5 M durations each, gated on `OSSTEMPO_FULL_SWEEPS`, which `Tools/test.sh all`
    sets) and `StrokeKinematicsParityTests` (`full_kinematics_golden.csv`: durations, lead-in, cycle and
    amber exactly, position to `positionTol` 1e-3 LED, direction and level exactly). They read the
    firmware's `full_vectors.json` and golden CSV (copies, pinned by SHA-256).
- **The Wedge shot and the Carry card.** Wedge is the third `Mode` (`001a` = 2; `Mode.isSwing` is true
  for it and the full swing). It plays the swing model with a wedge's constants (§ swing model above)
  and has its own profile, `Profile.wedgeDefault` (630 / 270 ms, 156°, release 0: Pitch · 51 yd), its own
  `ProTempo` list (`Section.wedgeByCarry`: Chip 1, 2, 4 and 9 yd, Pitch 30, 51 and 72 yd, Sand wedge
  100 yd (extrapolated), Elite · pitching wedge, ordered by carry; each entry writes backswing,
  downswing, top pause, swing length and release, and carries a `loftDeg` for the card, 56° or the
  pitching wedge's 46°) and its own configurations ("New wedge shot", a purple badge). The **Carry
  card** (`WedgeCarryCard`, shown by `ControlView` in the Wedge shot where the putt has the Green card)
  asks a carry in yards, a loft and a trajectory and shows the swing length and release that play it.
  - **The chain** is `Domain/WedgeDistance.swift`, the web page's, `modelVersion` 1 (the reference is
    `docs/swing-model.md` section 8): `suggest` (carry → swing length and release at the golfer's own
    downswing; the tempo is never changed; `outOfReach` above a full swing, `nearFull` above 95% of its
    speed), `carryFor` (the estimate of the swing on show), `aboutYd` (the out-of-reach line's "about N
    yd", rounded down), `calibrate` (a carried distance, 10...160 yd, → a factor clamped to 0.75...1.35
    that replaces the old one). Every expression is the page's in IEEE doubles with its operation
    order and its `Math.round` (`JSRounding`), so `WedgeDistanceVectorTests` holds it to
    `wedge_distance_vectors.json`: vNeed, S*, carry and cal to 1e-9 relative, swing, release and flags
    exactly. Yards enter the SI chain at one place.
  - **State** is `WedgeCarry` (inputs: carry 1...140 yd, loft 46...60°, trajectory, `cal`; `source`:
    `.following`, `.byHand`, `.set`; a notice when a typed carry was held to the range), owned by
    `TempoController.wedgeCarry`; the intents are `setCarry`, `stepCarry`, `stepLoft`, `setTrajectory`,
    `suggestCarryAgain`, `setCarryTyped`, `applyCarryCalibration`, `resetCarryCalibration`.
  - **Following.** While `source == .following` the suggestion is written as two ordinary commits
    (`swingDeg`, then `release`, each only if it changed, so the aim dot re-snaps and the configuration
    is touched as for any edit) when the carry, loft, trajectory, calibration or the Wedge downswing
    changes. Asking for a carry (stepper, a typed carry, "Suggest again") follows again; a hand-set
    swing length or release (slider, strip drag) and a preset pick stop it. Out of reach nothing
    changes and nothing is written; nor on a stick that cannot set the swing length, where a release
    alone would play another swing than the card says. `WedgeCarry.adopt` runs when the Wedge values
    were read from the stick or loaded from a configuration: it can stop following, when they are not
    the suggestion, and never starts it. The card follows at launch (`source`
    starts `.following`) but nothing is written for a stored carry until the golfer acts, and the app
    does not move the Wedge profile to the stored carry's suggestion at launch.
  - **Storage.** The inputs are app settings, never the stick's: UserDefaults `wedgeCarry.v1`, JSON
    `{ carryYd, loftDeg, trajectory, cal, model }` (the web page's `osstempo.wedge` shape), decoded
    field by field with the web page's `cleanCarry` rules (a bad field takes the default or its nearest
    limit), a `cal` from another `modelVersion` dropped. The first-launch card is 51 yd, 56°, Standard,
    cal 1, whose suggestion at 270 ms is the Wedge default's own swing. A preset pick sets the loft to the
    preset's at the standard trajectory and the carry stepper to the preset's estimated carry.
  - **Availability.** A Wedge configuration needs `001a` (`AppState.wedgeAvailable`): on a stick
    without it activating one is refused (the list says "needs newer firmware" and `wedgeReason` why),
    it is still created, edited and saved, and the stick is left as it is.

- **The shots on the wire (the client contract).** `Param.shot` (`001a`) is the exact mode, `Param.mode`
  (`000a`) its legacy view (`Mode.legacyValue`); `Param.swingDeg` (`0019`) the swing length. Both new
  characteristics are optional (`Param.optionalParams`), so the registry and the transport report them in
  `unsupportedParams` rather than rejecting the stick. The rules, in `TempoController` and the reducer
  (the firmware's side is `docs/swing-model.md` section 10):
  1. **One mode path.** `writeMode`: a stick with `001a` is written `001a` and never `000a` (a `000a` of
     1 would mean Full swing, not Wedge); a stick without it is written `000a` (the legacy value) and
     never the Wedge shot. Every activation and `setMode` goes through it, first (an activation then
     writes the per-mode values, then the globals). `setMode` and `activate` drop the per-mode writes still queued
     (`WriteScheduler.cancelPending`, `pending`), so a value is never sent to the wrong shot.
  2. **Reading it.** The initial sync reads `000a`, `001a`, the globals, then `Param.perModeParams`;
     per-mode values wait in `syncBuffer` until the mode lands. `.value(.mode)` sets the mode only when
     the stick has no `001a` or the value disagrees with the legacy view of the mode already held
     (a late `000a` = 1 never turns a Wedge shot into a full swing); `.value(.shot)` settles it.
  3. **What is sent in which mode** (`Param.isWritten(in:)`, applied by `canWrite` to every write, single
     or bulk): `0019` only in a swing mode, `0004` only in the putt.
  4. **The aim dot is read back.** In a swing mode the stick moves the purple dot off the new amber on a
     swing-length write and off the markers on its own write, by its own rule; after each `0019` or
     `0010` write (every drag tick too) the controller sends `read(.aim2Led)`. `AppState.aimReads`
     records the mode each read was sent in, so an answer that lands after a shot change is dropped.
     The app also re-snaps the dot itself on a swing-length edit (`snapAim2Led`) so both agree.
  5. **A stick seen through an old copy of its list** (`staleGattCache`): the GATT table the phone cached
     lacks `0019` and `001a` on a stick that has them, and the stick may serve the Wedge profile as the
     full swing. Per-mode values are neither edited nor sent until the app writes the mode on this link
     (`holdsPerModeEdits`, `modeWrittenOnLink`), and a first-run library is not seeded from it.
  6. **A client that predates the Wedge shot** (the web page before kinematics 3, the released app) writes
     `000a` back at connect: that moves a stick out of Wedge into Full swing. Accepted by the firmware's
     design; this app never does it.

  **The stick's stroke model, per mode.** `StickKinematics(stick:mode:)` judges the `kin<N>` word
  against the app's `kinematicsVersion` (3) and the first version that played the mode's current stroke
  (`puttKinematicsSince` 2, `fullKinematicsSince` 3, `wedgeKinematicsSince` 3): older below
  `min(since, app)`, newer above the app. `AppState.kinematics(in:)`, `notice(in:)` and
  `followTimeKnown(in:)` read it for the mode a screen shows (the through-swing picker is judged by the
  putt, since the setting is shared). `AppState.stickKin` is nil until the Firmware Revision, or its
  absence, is known, and nothing decides from nil. What the app shows and writes:

  | The stick | Putt | Full swing | Wedge | Writes |
  |---|---|---|---|---|
  | Model not known yet (`stickKin` nil) | no notice | no notice | no notice | per the capabilities below; a through-swing write waits for the model, then the latest is sent once (dropped with the link) |
  | kin 1 (no `kin` word, or no Firmware Revision; no `0019`, no `001a`) | "older putt stroke"; no follow-through time; a tour finish is sent as the pendulum | "older full swing"; swing length held at 268 | unavailable: "predates the Wedge shot" | `000a`; no `0019`; reach in the putt only |
  | kin 2 (no `0019`, no `001a`) | no notice, follow-through time shown | "older full swing"; swing length held with "predates the swing-length setting"; plays 268 whatever the configuration holds; no follow-through time | unavailable: "predates the Wedge shot" | `000a`; no `0019` |
  | kin 3 or later, with `0019` and `001a` | no notice | no notice | no notice | `001a`, `0019` in a swing mode, reach in the putt |
  | kin 3 or later, but the phone's list lacks `0019` (the stale cache lacks `001a` too) | "This phone has an old copy of the stick's settings list…" in every mode | same; swing length held with that reason | same; with no `001a`, Wedge is refused with it | as kin 3, minus `0019` (and `001a` if lacking: `000a`, never Wedge); per-mode values held until the mode is written on the link |
  | kin 3 or later, list lacks `001a` only | no notice | no notice | Wedge refused with the "old copy" reason | `000a` (never Wedge) |
  | newer than the app (kin above 3) | "Update the app to match this stick."; no follow-through time | same | same | as its capabilities |

  A kinematics 1 or 2 stick has neither `0019` nor `001a`, so the "Writes" column is the capabilities
  below it. Without `0019` (`swingSettable` false) the swing length is held, not edited and not sent,
  everywhere it could be set (the slider, the strip's drag, a preset, the Carry card); each
  configuration keeps its own swing length, so a reflashed stick plays them, and the preview, the
  strips, the follow-through time and the aim dot's free LEDs read `AppState.playedSettings`, which plays
  the full-swing default, 268°, in both swing modes. Presets and the picker then match without the
  swing length (`ProTempo.matches(withSwing: false)`), and "Custom" omits it.
  Deliberate differences from the web page: on a stick without `0019` the page overwrites its Full swing
  profile's swing length with the default at connect, where the app keeps each configuration's own and
  only plays 268; and at launch the page moves its boot Wedge profile to the stored carry's suggestion,
  where the app leaves the profile alone and writes nothing for a stored carry. (Both clients agree
  that a read can stop a followed carry and never start one.)

- **Saved data and the migrations.** `Configuration` stores `mode` as the legacy value and the exact mode
  in a `shot` key written only for a Wedge shot, so an older build, which ignores the unknown key, loads
  the library and shows a Wedge configuration as a full swing (a stored `mode` of 2 would fail its
  decoder and lose the library). `Profile` decodes a missing `swingDeg` as 268. `FullModelMigration`
  (UserDefaults `fullModelVersion`, absent = 2, now 4) runs once in `TempoController.init`, after the putt
  model's, saves only a change, and records the version once its rules have run: below 3,
  `migrate(_ profile:)` moves a Full swing at exactly 800 / 267 ms with no pause to 842 / 253 and release
  55 to 100 (the firmware's version 3 rules, each on its own; nothing else moves, the swing length
  included); below 4, a library that has configurations and no Wedge shot gets "Wedge" appended at its
  end with the first configuration's globals, so an existing order never changes, and an empty library
  gets none. A fresh install is seeded when a stick first connects (`seedConfigurations`: Putt, Wedge,
  Full swing, from the stick's mode and the app's copy of the other two), once the stick's stroke model is
  known (`seedAwaitsStrokeModel`): a stick below kinematics 2 (putt) or 3 (full) has not run the
  firmware's own migration, so the seeds take the same rules now, and activating them cannot write old
  defaults back after its reflash. Nothing is seeded from a stick seen through a stale list. A
  configuration added while the seed waited counts as the golfer's, and `hasSeededConfigs` stops an
  emptied library being seeded again. `wedgeCarry.v1` is the Carry card's (above).

- **Shared reference files.** Five files are copied from the osstempo repo into `OSSTempoTests/`, each
  pinned by its SHA-256 in the test that reads it: `putt_kinematics_golden.csv`,
  `full_kinematics_golden.csv`, `full_vectors.json` (written by the firmware's
  `golden_kinematics.cpp --csv`), `putt_distance_vectors.json` and `wedge_distance_vectors.json` (the web
  page's, shared with this app). `Tools/check_shared_vectors.sh` compares all five with a checkout
  (`OSSTEMPO_REPO`) and prints the hashes for a deliberate repin. Each test's expectations come from
  these files, not from constants copied into Swift.
  Tests make a throwaway `UserDefaults` through the `.throwawayDefaults` suite trait
  (`ThrowawayDefaults`), which removes the suite's domain from disk when the test ends (TESTING.md).

- **Reported pro tempos** (2026-12-10, shared spec with the web page). Both pickers gain a "Reported
  (sources not verified)" section of user-supplied range midpoints (putt's existing five become "Measured";
  a player with two data points is numbered, "Tiger Woods 1" / "2"), Tour Tempo gains 18/6 (DeChambeau),
  every section after Measured runs fastest to slowest, and full entries carry their own `topHoldMs`
  (some reported ones are non-zero), which `applyProTempo` writes and full matching compares. Every player
  has their own entry even when numbers coincide (Spieth / Scheffler long putts, the 21/7 group / Tiger
  Woods 2), so the derived selection breaks ties with the entry last picked in that mode
  (`TempoController.lastPickedProTempo`, in memory, observed), else the first match; it never overrides a non-match.
- **Pro tempos for every shot** (shared spec with the web page and firmware). `ProTempo` holds the
  entries of all three shots: each has a `mode`, a `section`, `topHoldMs`, `swingDeg` and `release`.
  Full swing has three `Menu` sections: "Elite full swings (times measured, swing lengths modelled)"
  (Elite · pitching wedge 777/266, Elite · 5-iron 802/256, Elite · driver 842/253, tour average driver
  847/265, elite women driver 890/280, Corey Conners 937/262), "Tour Tempo (coaching frame counts)"
  (18/6 600/200, 21/7 700/233, Tiger Woods 2 700/233, 24/8 800/267, 27/9 900/300) and "Reported (sources
  not verified)". Wedge has one, by carry (the Wedge entry above). The putt keeps "Measured" and
  "Reported". The Tempo card shows the current shot's list only, with that shot's source caption; the label
  wraps to two lines so the long Tour Tempo names never hide their numbers. Matching is per mode via
  `matches(_ profile:withSwing:)`: in a swing mode it also requires the top pause, the release and (on a
  stick that can set it) the swing length, and Custom reads "Custom · b / d ms · N ms pause · S° swing ·
  release R", the pause only when there is one, the swing length unless the stick cannot set it, the
  release only when it is not 100; the putt ignores all three. `applyProTempo` ignores an entry for another
  shot; in a swing mode it is five ordinary commits (backswing, downswing, top pause, swing length,
  release), all written even when unchanged, with the selection haptic, so the stick, staging and the
  active configuration follow; reach and follow-through are untouched. A swing mode's backswing and
  downswing stay independent (`coupledPuttDownswing` is putt-only). The ratio readout under the downswing
  shows in every shot (`A11yID.ratioReadout(mode)`), and the top-hold caption calls it a practice aid.
  `Profile.fullDefault` is Elite · driver (842 / 253 ms, 268°, release 100), `wedgeDefault` Pitch · 51 yd.
- **Pro tempo presets and a ratio-coupled putt downswing** (2026-12-10, shared spec with the web
  page). `Domain/ProTempo.swift`: five measured pro putting tempos (tour average 670/317, Woods
  660/300, Roberts 977/444, Norman short 620/300 and long 630/290 ms), label text shared with the web
  page, and `matching(backswing:downswing:)`. The Tempo card shows a "Pro tempo" `Menu` at the top
  (in putt mode at first; every shot has one now, above), with the source caption. Its selection is derived from the putt profile, never stored:
  an exact match shows that pro, else "Custom · b / d ms". `TempoController.applyProTempo` applies the
  pair exactly (off the 10 ms step) through the same private `commit` as a backswing edit, so writes,
  the saved configuration, release 0 and a suggested putt length following the tempo all behave the same;
  only the downswing is the pro's instead of the coupled one. The fixed 2:1 is gone: the putt downswing
  is an editable row again, and a backswing edit (drag or commit) carries it at
  `r = round10(back/down)` from the values before the edit (`PuttTempo`, floored at 0.1), clamped to
  100–5000. Editing the downswing changes only the downswing. The controller keeps the ratio and the
  pair it last wrote (`puttCoupling`) and reuses that ratio while the profile still holds that pair, so a
  stepper hold that runs into the 100 ms downswing floor comes back to the same ratio. This goes beyond
  the shared spec, which recomputes r on every tick. A small "r : 1" readout sits under the downswing.
  This supersedes the "computed downswing" part of the `0016 through` entry below.
- **Long finish, `0016 through` = 2** (2026-12-10, tracking a firmware change). The through-swing is a
  3-way segmented choice: Pendulum (0) / Long 1.5× (2) / Constant speed (1); `Param.through.clampRange`
  is 0...2. In putt mode the long finish is the pendulum through-swing stretched by
  `k = min(1.5, CENTER / reach)` in time and length (`StrokeKinematics.throughStretch`, in Float as
  the firmware computes it): `followDur = ⌊D·k⌋`, finish and hold at `−k·reach`, so it still leaves
  impact at arrival speed. `cometBounds` widens the through-stroke envelope to `−k·reach`. In a full
  swing k = 1, so 2 plays exactly as the pendulum. Older firmware clamps a written 2 to 1 and reads
  back constant speed.
- **Putt kinematics 2** (2026-12-13, tracking a firmware change; supersedes the Grober putt and the
  long finish above). Downswing `D(s) = s² + (s⁴ − s²)·release` (uniform acceleration at release 0,
  impact speed `sigma = 2 + 2·release` times the average); backswing `E(s)` with top deceleration
  `d = clamp(2(1 − release)R², 6, 10)` (`puttTopDecel`); `0016` = 2 is the tour finish (`tourEase`):
  a coast at impact speed, then the downswing mirrored, ending `tourFinishLeds` = min(1.78·reach,
  CENTER) past the ball after `⌊(down × 1.59) × tourScale⌋` ms. Length (`puttFinishLeds`, used by
  `puttOffset` and `cometBounds`) and time (`tourScale`) are separate. The putt's durations use
  float32 in the firmware's operation order; `PuttKinematicsParityTests` checks every case of the
  firmware's `putt_kinematics_golden.csv` (durations exact, positions to 1e-3 LED, SHA-256 pinned)
  and the two exhaustive duration checksums. `Tools/check_shared_vectors.sh` compares the copy with
  an osstempo checkout. `cmPerLed` is 100 / 144, as on the web page.
- **Putt defaults, distance model 2 and the migration** (2026-12-14). Defaults: putt 670 / 317,
  reach 23, through 2 (`Profile.puttDefault`, `GlobalSettings`); a stored configuration with no
  `throughMode` still decodes as 1. `PuttDistance.suggest(feet:downswingMs:release:green:)` is the
  plan's 3.1 chain and the only suggestion the app makes; the controller calls it through one
  private `suggestion(feet:tempo:)` with its `green`
  and the putt profile's release. Reset and a new putt configuration take `puttReach(for:)` at the
  default tempo. `PuttModelMigration.migrate` runs once in `TempoController.init`, gated by
  UserDefaults `puttModelVersion` (absent = 1), and saves only a change: (1) putt 650 / 325 release 0
  → 670 / 317; (2) every `throughMode` 0 → 2; (3) the putt configurations that followed the model 1
  suggestion for the active length at their own tempo, marked before (1), take the model 2
  suggestion at their new tempo. `PuttReachRebase` (followers / refollow / rebase over a
  `PuttSuggestionModel`) is the helper `setGreen` and the launch reuse. `legacySuggestedReachLeds` keeps
  model 1, with its own 0.6944 cm per LED, for the migration alone. `StoredLibrary.currentVersion` is
  2 for the record; `load()` ignores it. The putt presets are stored the first time the standard
  lengths stand in for a missing list (before that, model 1 rebuilt them with new ids at every
  launch), and the active id whenever it resolves to something else. A stored active id that matches
  no preset is inferred before the migration (`PuttReachRebase.inferredPreset`): the active putt
  configuration, else the first one, and the first preset whose length under the model it was made on
  (model 1 before the migration, model 2 on the stored green after it) is its backswing at its tempo;
  5 ft when none is.
- **The green and the personal calibration** (2026-12-14, plan 3.2, 3.3, 3.5; same card as the web
  page). `GreenConditions` (Domain) is stored as JSON under UserDefaults `greenConditions.v1`, decoded
  field by field (a bad field takes the default, like the web's `cleanGreen`) and `clamped()`.
  Launch: the stored green, slope included, is loaded; `PuttReachRebase.rebase` moves what followed
  it onto the same green on the level, saves, and stores slope 0. The putt profile opens on the
  active preset's length on that green until a stick reports. `TempoController.setGreen` is the only
  path that changes it: refused while `isDrillActive` (set by `beginDrill`, cleared by `endDrill`,
  so from Start to Close); `wasFollowing = isOnSuggestedPuttReach` on the OLD green; rebase over all
  configurations and save at once; then, when it was following and no reach drag is active, one
  `commit(.reachLeds)` in putt mode if the LED count changed, or a local putt-profile update in full
  swing (no write: it would land in the full-swing profile). On a connected stick that full-swing
  update marks the putt reach owed (the web page's `puttReachOwed`): at the next putt-mode read-back of
  the reach, the active length's suggestion at the downswing just read is written once instead of
  taking the stick's, unless a drill runs or the length has a saved one. The mark is cleared at every
  putt-mode read-back, by any putt-mode reach write, and on connect and disconnect, and never set while
  disconnected or connecting, so the stick wins at connect (its length then reads "Not the suggested
  length", with "Use suggested" offered). `calibrationBlock` (drill, not following, under 8 ft, not level, in that order)
  gates `calibration(rollFt:)` / `applyCalibration` (pure `PuttDistance.calibrate`, nil for a roll
  outside 1-150 ft); Apply and `resetCalibration` go through `setGreen`. UI: `GreenCard` (own
  segmented buttons so an off-name speed selects none; each control one adjustable VoiceOver
  element; steep note in the slope's value), `CalibrationSheet` (locale-aware decimal field,
  preview, clamp note), and the copy in pure `GreenCopy` / `PuttLengthCopy` / `CalibrationEntry`.
  `DrillRunner.backswingLine` is the Training "Backswing: 3 ft 13 cm · …" line.
  `PuttDistanceVectorTests` checks every vector and calibration row of the web page's file.
- **Through-swing picker for kinematics 2** (2026-12-14, shared spec with the web page). `ThroughStyle`
  (`Domain/ThroughStyle.swift`, pure: the choices each shot offers, the style shown for a stored value
  and what a stick is sent; what a pick writes and the words are in `TempoCard.swift`) offers Tour finish, Pendulum, Constant speed for a putt and, for a swing
  mode, its measured finish (titled "Measured finish" in the Full swing, "Wedge finish" in Wedge, still
  value 0) and Constant speed; a swing mode shows the measured finish for 0 or 2 and writes 2 for it, so
  the shared setting keeps the putt's tour finish. Captions are the web page's, plus "At this backswing the
  finish is shortened to stay on the strip." while `tourScale < 1`. `StripGlyph.finishFrac` draws the
  finish at the kinematics' own position (`puttFinishLeds` for a putt; `swingW·sin B` past the ball for a swing mode, B = min(90, S); the ball
  for the finish hold with no follow-through) instead of mirroring amber. Every preview (both strips,
  the Tempo card, the glyphs) reads `AppState.playedSettings`, which plays a stick without `0016` as
  constant speed, as that firmware does (and one without `0019` at 268°); edits still go through `settings`.
- **The stick's stroke model and the older-stick notice** (2026-12-14, shared spec with the web page).
  `AppState.stickKin` is set by the reducer from the first whole word `kin<N>` in `.firmware(version:)`
  (the web page's `(?:^|\s)kin(\d+)(?=\s|$)`; no word = 1) and from `.firmwareUnreported` (no Device
  Information Service, no `0x2A26`, or a failed or empty read of it; also 1); nil is "not resolved yet".
  `AppState.kinematics(in:)` (`StickKinematics`: unknown / older / current / newer) compares it with
  `StrokeKinematics.kinematicsVersion` for one mode (the per-mode judging and its table are in "The shots
  on the wire", above). A model-only event leaves it alone; disconnect clears it. `KinematicsNotice`
  shows older / newer inline under the through-swing picker (follow-through on or off) and on the Training
  setup card (judged as the putt), and the follow-through time is hidden then. On an older stick a
  swing mode's measured-finish pick writes 0, not 2,
  since firmware that predates value 2 clamps it to constant speed. `FakeTransport` reports a current
  `kin` word (the firmware repo's `kin<N>`); `.missingFlip` and `.missingTail` emit `.firmwareUnreported`,
  and `.missingAutoOff`, `.missingRollingStart` and `.kin2NoSwing` report kinematics 2, so they run as
  older sticks.
  The "gates nothing" in the 2026-11-16 firmware-version entry below no longer holds.
- **`0018` rolling start** (2026-11-18, tracking a firmware change). u8, global, optional,
  persisted on the stick, default 0, wired exactly like `0016 through`: `Param.rollingStart`,
  `GlobalSettings.startMode` (so a `Configuration` saves it and one written before it existed
  decodes as 0), the controller's `globalParams`, and a toggle under Get-ready in Timing. With 1,
  the last `leadInMs = min(leg, getReady)` of the countdown shows the comet approaching
  from the target side, where `leg` is the putt backswing or, in a swing mode, `swingRollLegMs` (the
  backswing time times 57.29578 over the swing length; whole ms, as the firmware's `rollLegMs`) and
  `D` is the distance that leg covers (the putt's reach; 71.5 LEDs, centre to LED 0, in a swing mode).
  In that window
  `position(u) = CENTER − D·((getReady − u)/leg)`: a steady approach from `D` away that lasts a
  full backswing leg. The backswing's first leg then uses `rollEase(ph) = ph + ph² − ph³` instead
  of its usual ease (`puttBackEase`; in a swing mode the club angle is `S·rollEase(ph)`, S the
  swing length), so it leaves the ball at that same speed, `D/leg`, slows to rest at the end of the leg, and the
  comet rolls through the green dot with no pause. (The first version mirrored the backswing
  through the ball, which decelerated to rest on the dot and read as a pause; the second, until
  2026-11-19, used a quarter sine, `sin(ph·π/2)`, with a faster `D·π/(2·leg)` approach lasting
  `leg·2/π`.) Everything after that leg and the cycle length are unchanged. `cometBounds` is
  the whole strip during the approach, and `StripGeometry.cometDots` takes the travel direction
  from `StrokeKinematics.isLeadIn` there rather than from a finite difference, which points the
  wrong way on the approach's first frame. `StripView` draws the ball last and solid during the
  approach, as the firmware repaints the ball LED over the comet. The approach and the leg itself
  use the same whole-ms leg, so their speeds are the same. Whether a cycle
  time is in the approach is decided in whole ms as the firmware's `inLeadIn` does
  (`u < getReadyMs && getReadyMs − u <= leadInMs`), with the time taken to the nanosecond, so the
  comet appears on the stick's millisecond.
- **Off / on and the `0017` auto-off timer** (2026-11-18, tracking a firmware change). `Control`
  gained `off = 4`: strip dark, CPU clocked down, BLE still up; any other control value turns the
  stick back on, and it is runtime-only. `0017` (u16 LE minutes, 0–600, runtime, optional) arms a
  countdown on the stick that ends in `control = 4` plus a NOTIFY; 0 cancels; a read gives whole
  minutes left, rounded up. `Param.autoOff` is `.runtime` scope beside `control`, so the earlier
  statement that `control` is the only runtime value is superseded.

  Decisions worth keeping: (a) the state lives on **`AppState`** (`controlBeforeOff`,
  `autoOffMinutes`, `autoOffPick`), never in `TempoSettings`, so a `Configuration` cannot carry it;
  the intents are `setPower` / `setAutoOff` / `toggleAutoOff`, not `commit`. (b) **The app never
  wakes an off stick by itself.** The reducer's `applyControl` only reflects what the stick reports
  (connect read-back or NOTIFY) and emits no write; `beginReachPreview` / `endReachPreview` skip
  their `control` writes while off, including when the stick turns itself off mid-drag. An explicit
  transport choice (Stop / Set point / Run / Once, or the now-practicing play button) does turn it
  on, in that state. (c) Turning on returns to `Control.afterPowerOn(from: controlBeforeOff)`:
  the prior state, `loop` when unknown (the stick was already off at connect), `idle` after a
  `single`. (d) The countdown is a **mirror**: `Effect.armAutoOff` (a duration just written) and
  `.syncAutoOff` (minutes the stick reported) drive `TempoController.autoOffDeadline` plus one
  `Scheduler` sleep that feeds `TimerEvent.autoOffExpired`, which shows off without waiting for the
  NOTIFY. A reported figure only restarts the mirror when it disagrees with it, because the stick's
  whole-minute read is coarser than a running countdown. (e) A failed `0017` write does not revert
  to `lastConfirmed` (minutes left go stale); it clears the display and issues `BLECommand.read
  (.autoOff)`. (f) On link loss neither off nor the timer is held on screen; the next connect reads
  both. (g) `0017` doubles as the capability marker for the off state: firmware without it reads
  4 as preview, so `AppState.canPower` gates the power button as well as the timer.
- **Follow-through became an on/off; `0015 tail`; firmware version** (2026-11-16, tracking a
  firmware change). The comet now holds its impact speed through the follow-through, so its
  duration is derived from the downswing (`StrokeKinematics.followDurationMs`, ported with the
  firmware's integer truncation) and `000d followMs` is only the switch (0 = off). The Tempo card's
  follow-through slider and its "linked to downswing" chain were removed for a toggle that shows
  the derived time; `ParamRow.Link` went with them. `0015 tail` (u8, global, 0–20 LEDs, default 0,
  saved in a `Configuration`) is the comet's trail length and is **optional** like `0014`; the
  controller's `canWrite` skips any unsupported characteristic so a reset or config load on older
  firmware does not raise a write error. The strip preview takes `tailLeds` explicitly because a
  stick without the setting draws its fixed 6-LED legacy tail whatever the app's value says.
  Firmware identity is read from the Device Information Service (`0x180A`) into
  `AppState.firmwareVersion` / `firmwareModel`, shown in Diagnostics, cleared on disconnect, and
  gates nothing. Earlier sections of this document describing `followMs` as a duration are
  superseded by this entry. Holding impact speed all the way is now only the constant through-swing
  style; see the `0016 through` entry below for the pendulum default.
- **Grober putt, `0016 through`, computed downswing** (2026-11-16). The putt up to impact is
  Grober's resonant pendulum, X(θ) = sin θ − sin 2θ / 2 with the top at 2π/3 (arXiv:0903.1762):
  takeaway from rest, zero acceleration at impact, impact speed 1.61× the downswing average. It
  replaced the old quarter-sine backswing, which left the ball at full speed. `0016 through` (u8,
  global, optional) selects the through-swing: 0 pendulum or 1 constant speed (holds impact speed,
  `downLeg / slope`, so it finishes sooner); both are identical up to impact and leave it at
  arrival speed. Since 2026-11-19 (tracking a firmware change) the pendulum is the default and is
  the downswing's last leg mirrored through the ball: it lasts exactly that leg (the putt
  downswing; the full swing's far-end-to-ball leg) with progress `1 − downEase(1 − ph)`, and comes
  to rest at the finish. Before that it was a quarter sine π/2 times as long as the constant
  style, and the default was 1. `GlobalSettings()` now starts at 0; a saved configuration keeps
  the value it was saved with, and one saved before the field existed still decodes as 1. In putt mode the user sets only reach and backswing time: the
  controller writes `downswingMs = backswingMs / 2` and zeroes `release`, and the Tempo card shows
  the downswing read-only. The full swing is unchanged apart from the through-swing style. (Superseded: putt kinematics 2 and the swing model, above.)
- **Putt-length presets** (2026-11-16). `PuttPreset { feet, savedReachLeds? }` and the pure
  `PuttDistance.suggestedReachLeds(feet:downswingMs:)` live in Domain; the controller owns the list
  (`puttPresets`, `activePuttPresetID`, persisted as JSON in UserDefaults) and the intents: select
  (writes reach), add (clamped 1–60 ft, half-foot steps, selected at once on its suggestion), remove
  (never the last), save the current reach as the golfer's own, reset to suggested. A preset with no
  saved length FOLLOWS the tempo: changing the backswing time re-derives its reach, because the
  same putt needs less backswing at a quicker stroke; a saved length is never touched. The default
  putt profile (650 / 325 ms, reach 23) is the 5 ft suggestion, in the firmware too, so a fresh stick
  and a fresh app agree with nothing unsaved. (Superseded: distance model 2 and the green, above.)
- **`0014 flip`** (u8, global, persisted on the device, default 0) — runs the stroke the other way
  down the stick, for left-handers or a stick lying the other way round. The firmware mirrors the
  finished LED frame end-for-end at its single output choke point, so every element flips together
  and no stroke math changes.

  Three decisions worth keeping: (a) orientation lives on **`AppState`**, beside `control`, *not* in
  `GlobalSettings` — `Configuration.applied(to:)` assigns `s.global` wholesale, so a config-borne
  flip would rotate a physical stick every time a saved setup was loaded. Keeping it out of the type
  makes that invariant structural rather than a comment. (b) It is **device-local**: it is not
  carried in the sync beacon, so a beacon never rotates a follower's strip. Reversing a synced set
  is an explicit act instead: `setFlip` writes the leader's `0014`, then sends `0013` opcode 5
  (`BLECommand.reverseFollowers`) and the leader relays the turn by radio, since a follower is
  BLE-quiet. A stick that joins later keeps its own orientation. (c) It is the only **optional**
  `Param`, so older firmware still connects (§ README BLE contract).

  On screen, `StripGeometry` (Domain) owns the index↔position mapping and the comet trail, in LED
  space, so the mirror is a pure, testable transform: mapping and inverse stay exact inverses (or a
  mirrored reach drag collapses to minimum reach), and the tail still trails the head inside an
  ordered clip (or the comet vanishes). `StripView` is a renderer over it.
- **`000e railsLit`** (u8, global, persisted, default 1) (u8, global, persisted, default 1):
  keep the green impact + amber backswing (and red extents, full) dots lit as the comet's bounding
  "walls". Exposed as a toggle in the Look section.
- **Comet bounding** — the on-strip comet and the on-screen visualizer are clipped per-segment to
  the meaningful markers (backswing `[impact, amber]`; the downswing/follow flow *through* impact;
  full bounded by red extents + amber). `StrokeKinematics.cometBounds(at:_:)` is the testable mirror.
- **Get-ready is now a countdown** — `getReadyMs` = `round(ms/1000)` smooth green impact pulses
  (1 s each), replacing the old 2-stage hold. `StrokeKinematics` get-ready window changed `2×→1×`.
- **Precise tuning UI** — each slider gained an editable numeric field + −/+ steppers; time params
  step in 10 ms, get-ready in whole seconds (shown via `displayDivisor`), counts/levels by 1.

- **Training tab** (mirrors the web page's Training tab) — `RootView` is a `TabView`: Practice (the
  configuration library) and Training. A drill (`Domain/Drill.swift`) is distances × putts in order,
  repeated for N rounds, optionally shuffled per round, with extra time at a new distance; two built-ins
  (Ladder 3/5/10/15 ft ×10; Lag and tap-in 15 then 3 ft ×5, 3 rounds) plus named saves in
  `DrillLibrary` (UserDefaults `drillLibrary`). Each distance (`DrillSet`) also carries a tempo
  (`DrillTempo`, stored as an id string): Auto (Scheffler short putts 475 / 300 ms at 5 ft and under,
  long putts 640 / 320 ms beyond; the built-ins use it on every row), My tempo (the active putt
  configuration's back / down, else the app's putt settings, snapshotted at Start by `beginDrill()`),
  or any putt `ProTempo`. A missing, unknown or full-swing id decodes as Auto, and drill equality
  includes every row's tempo, so a changed tempo reads as "edited". The editor has a tempo menu per
  row plus "Set every distance to…"; the run card names the putt's tempo under the distance.
  `DrillRunner` (App, `@Observable`) never waits for a tap: each putt writes its tempo's backswing
  and downswing exactly (no ratio coupling, release untouched, no `touchActiveConfig`), then reach
  from the distance at THAT downswing (`PuttDistance.suggestedReachLeds`, the same as the web page;
  saved preset lengths are not used), shows the set point (control 3) through the gap, then plays one
  stroke (control 2); the stick's `0006` NOTIFY back to 0 moves it on. With no stick it times the
  stroke itself at the putt's tempo, and the setup card's estimate times each putt at its own tempo.
  Any transport tap, the stick going off, or a dropped link pauses it (`DrillHooks`
  from `TempoController`); ending re-activates the active configuration, and under a full-swing
  configuration (or none) first writes back the putt back / down / reach found at Start. Call-outs use
  `AVSpeechSynthesizer`, and the screen stays awake while a drill runs.

### 14.3 Firmware-side gotchas surfaced during bring-up
- ESP32 `createService()` defaults to **15 GATT handles**, silently truncating the table after ~7
  characteristics — must pass an explicit count (`createService(BLEUUID(SVC_UUID), 40)`).
- iOS caches a peripheral's GATT table; toggle the iPhone's Bluetooth after re-flashing a changed
  characteristic set.
- The firmware now floors persisted `brightness` on load (a persisted 0 had made the strip appear
  permanently dead across reboots).
