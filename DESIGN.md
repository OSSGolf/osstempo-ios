# OSSTempo — iOS App Low-Level Design (v3)

**Status:** Implementation-ready LLD. Every decision below is made; nothing is left to interpretation.
**Author role:** Senior (L9) iOS engineer.
**Target device:** ESP32 `PuttTempo` BLE peripheral (firmware in `osstempo/tempo_trainer`).
**App purpose:** A foreground BLE *remote / tuning instrument* for the tempo trainer — connect, pick mode, trigger strokes, and tune the stroke parameters with live on-strip preview. Dev-only (no App Store).

> **v4 changelog (de-gating — the app is no longer blocked on Bluetooth):** the saved-configuration library (already a local `ConfigurationStore`) is now the always-visible home. `RootView` shows `ConfigurationsView` unconditionally — there is no connect/priming wall. Connection is a **visible, non-blocking affordance**: a tappable `ConnectionChip` in the nav bar (pulsing dot on transient states) opens `ConnectionSheet`, which houses the whole lifecycle (first-run explainer, scan/connect/reconnect, BT-unavailable guidance, connected panel with disconnect/forget) and auto-dismisses on the transition into `.connected`. The retired `PrimingView`/`ConnectView` are folded into it. **Editing while disconnected is purely local:** every intent still mutates `AppState`/the config library, but sends nothing over BLE (gated on `isDeviceConnected`) — so no write-reconciliation bookkeeping is stranded when no device can ack, the on-screen visualizer still animates as a hardware-free preview, and edits made offline are applied to the device the next time the active config is loaded (`onConnected` re-apply). Deferred BLE permission is preserved (the system prompt still fires only on the first scan). §8.1/§8.3/§7.1 below describe the pre-de-gating gated IA and are superseded by this note.
>
> **v3 changelog (review round 2 → 3, the converging fixes):** unified `AppEvent = ble | timer` so the pure reducer is the sole FSM authority (connect-timeout/backoff reducible & testable); **write-failure branch fixed** — `.writeFailed`/watchdog release the in-flight gate and clear `pending[param]`, `WriteToken` minted on MainActor at intent time and its value carried so `.writeAck` updates `lastConfirmed`; reducer **phase-guard** drops orphaned progress events after a timeout/disconnect; initial-sync reads **`mode` first / buffers per-mode values** so a device booted in customized `full` syncs correctly; **`.syncComplete` uses a per-characteristic pending set** (not a counter) + re-read of an undecodable initial read; **warm reconnect** via a retained `lastKnown` peripheral; `processNextEvent` is the **sole** test-mode pump (no `eventTask`); **`CBCentralManager` construction deferred** to first scan and `needsPriming` derived from a persisted flag (priming actually works); visualizer **rebuilds params live but resets phase only on run-state change**; hero-strip **grab radius + drag-not-tap + gesture-cancel safety net**; **adopted the web's exact hexes** + `Stop · Set point · Run · Once` labels; `UserFacingError` enumerated; phases re-split to true ≤5 with a correct build chain; tests added for reset-to-defaults, persistence, the watchdog/sync gate, and the extracted pure visualizer/restore helpers.

---

## 0. Scope & non-goals

**In scope**
- Discover and connect to the `PuttTempo` device by service UUID.
- Read back the device's current settings on connect (device is source of truth).
- Edit all 12 GATT parameters with correct ranges, encoding, and persistence semantics.
- Live preview for the critical **reach** (backswing point) parameter — by dragging the dot on the on-screen strip.
- Transport control (idle / loop / single / preview) with NOTIFY-driven state sync.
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
│   TempoSettings · GATTCodec · StrokeKinematics · VisualizerModel │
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

## 3. The BLE contract (authoritative — mirrored from firmware, verified 12/12)

- **Service:** `6e400001-b5a3-f393-e0a9-e50e24dcca9e`
- **Characteristic UUID template:** `6e40000X-b5a3-f393-e0a9-e50e24dcca9e`, `X` = tail digit (service `…0001`; chars `…0002`–`…000d`). Verified against the firmware `CH_*` defines.
- **Device name:** `PuttTempo` (in the **scan response** → **scan by service UUID**, never by name).
- **Control (`…0006`) is the only NOTIFY** char (`BLE2902` CCCD). All multi-byte values are **little-endian**.

| Tail | Param key | Type | Firmware clamp | Scope | Default putt / full |
|---|---|---|---|---|---|
| 0002 | `backswingMs` | uint16 LE | 100–5000 | per-mode | 700 / 800 |
| 0003 | `downswingMs` (top→impact) | uint16 LE | 100–5000 | per-mode | 350 / 267 |
| 0004 | `reachLeds` (amber) | uint8 | 1–71 | per-mode | 58 / 60 |
| 0005 | `brightness` | uint8 | 0–255 (u8, no clamp) | global | 40 |
| 0006 | `control` | uint8 | 0–4 (4 = off, §14.2) | runtime | (boots to 1) |
| 0007 | `getReadyMs` | uint16 LE | 0–10000 | global | 1000 |
| 0008 | `holdMs` (finish hold) | uint16 LE | 0–10000 | global | 600 |
| 0009 | `restMs` | uint16 LE | 0–20000 | global | 3000 |
| 000a | `mode` | uint8 | 0–1 | persisted | 0 |
| 000b | `topHoldMs` | uint16 LE | 0–2000 | per-mode | 0 / 0 |
| 000c | `release` | uint8 | 0–100 | per-mode | 0 / 55 |
| 000d | `followMs` (impact→finish) | uint16 LE | 0–10000 | per-mode | 350 / 300 |

**Semantics the app must honor**
- **Per-mode chars apply to the active mode.** Writing `mode` synchronously `refreshModeChars()` (firmware `setValue`s — does **not** notify — the 6 per-mode chars to the new profile). App must **re-read** `0002/0003/0004/000b/000c/000d` after a mode write — correct **only because the mode write is `writeWithResponse`** and the reads are enqueued after its completion.
- `reachLeds` max `HALF = (144-1)/2 = 71`.
- **Persistence:** `control` is the **only** runtime (non-persisted) value; it always boots to `1 loop`. `mode`, both profiles, and all four "global" timings/brightness **are** persisted. So `Param.Scope` denotes *ownership*, not persistence; only `.runtime` is non-persisted.
- Device debounces writes ~1.5 s before flash save → app **throttles** live drags.
- `restMs` applies only in `loop`. The firmware re-checks `if (control == 2)` before auto-resetting a single stroke to idle — so writing a new `control` *during* a single stroke may suppress the idle NOTIFY. The app must not assume an idle notify always follows `Once`.
- **Get-ready = two sub-stages**, each held `getReadyMs`: (1) ball alone, then (2) ball + reference map. Visualizer models `2 × getReadyMs` (§8.4); display only.
- **Live preview recipe (reach):** `mode` → `control=3` → repeated `reachLeds` while dragging → restore `control` (§7.4 rule). Device auto-saves ~1.5 s later.

---

## 4. Module / file manifest

```
OSSTempo/
  OSSTempoApp.swift                 // @main (exists from Phase 0 as placeholder; wired to controller in 3b)
  AppEnvironment.swift              // builds real|fake transport + Scheduler from launch args
  Info.plist                        // NSBluetoothAlwaysUsageDescription, CFBundleDisplayName, UIAppFonts
  Diagnostics/Log.swift             // os.Logger subsystems per layer (ble/app/ui)

  Domain/
    Mode.swift · Control.swift
    Param.swift                     // GATT registry: tail→uuid, width, scope, clampRange, notifies; perModeParams
    Profile.swift                   // per-mode (6 fields) + defaults + clamped()
    GlobalSettings.swift            // brightness, getReady, hold, rest + defaults + clamped()
    TempoSettings.swift             // mode + GlobalSettings + [Profile]; tempoRatio, strokeMs
    GATTCodec.swift                 // LE u8/u16; Param-aware; firmware short-buffer parity
    StrokeKinematics.swift          // pure easing + position(at:) + cycleDuration() (2× getReady)
    VisualizerModel.swift           // pure: VisualizerMode(control,reduceMotion) + reference-dot layout + a11y summary

  BLE/
    TempoTransport.swift            // protocol + BLEEvent + BLECommand + DiscoveredDevice + PeripheralID + BTState + WriteToken
    CoreBluetoothTransport.swift    // real; @unchecked Sendable; central built lazily on first scan; Scheduler-injected watchdog
    FakeTransport.swift             // in-memory PuttTempo; scriptable scenarios; Scheduler-driven; completeStroke()

  App/
    Scheduler.swift                 // protocol Scheduler { sleep/now } + ContinuousScheduler + ManualScheduler
    AppState.swift                  // AppState + ConnectionState (§7.1/§7.2) — colocated (one enum + one struct)
    AppEvent.swift                  // enum AppEvent { ble(BLEEvent), timer(TimerEvent) } + TimerEvent
    Effect.swift                    // enum Effect + HapticKind (§7.2)
    UserFacingError.swift           // enum + copy (§7.5)
    AppReducer.swift                // pure: reduce(_ state, _ event: AppEvent) -> (AppState, [Effect])
    WriteScheduler.swift            // @MainActor per-Param trailing-edge throttle (clock-injected)
    TempoController.swift           // @MainActor @Observable shell; intents; effect runner; timers

  UI/
    Theme.swift                     // web-matched hexes (§8.2): green=primary, amber=aim, red=extent
    Fonts.swift                     // Font.custom helpers w/ relativeTo: (Dynamic Type)
    A11yID.swift                    // stable accessibilityIdentifier namespace
    RootView.swift                  // Priming / Connect / Control switch (placeholder in Phase 0)
    PrimingView.swift               // pre-permission explainer ("Find my trainer")
    ConnectView.swift               // scan list, BT-unavailable states, reconnect affordance
    ControlView.swift               // main screen; Shape/Timing/Look = inline SectionCard+ParamSlider
    StripView.swift                 // hero strip: visualizer + draggable reach + legend; reduce-motion; gesture-cancel safety net
    DiagnosticsView.swift           // overflow-menu sheet: per-Param raw bytes + decoded + conn log
    Components/
      ModePicker.swift              // custom glider w/ ratio sublabels
      TransportBar.swift            // Stop · Set point · Run · Once (custom segmented)
      ParamSlider.swift             // custom thin-track amber/white-thumb slider; UX range ≠ clamp range
      TempoCard.swift               // backswing/downswing + ratio + absolute beat
      StatusPill.swift              // connection state + device name (no live RSSI)
      SectionCard.swift             // grouped translucent container

  Resources/Fonts/                  // OFL fonts + OFL.txt (§8.2)
  Assets.xcassets/
    AppIcon.appiconset/             // Any(dark) + Dark + Tinted(grayscale) (§10)
    AccentColor.colorset · Palette/...

Tools/
  generate_icon.swift               // Core Graphics + ImageIO (CGImageDestination), headless
  dump_kinematics.c                 // one-shot: golden CSV from firmware easing (parity source)

OSSTempoTests/
  GATTCodecTests · ProfileClampTests · TempoSettingsTests
  StrokeKinematicsParityTests · VisualizerModelTests
  WriteSchedulerTests · AppReducerTests · TempoControllerTests
OSSTempoUITests/
  ConnectFlowUITests · ControlFlowUITests · OSSTempoUITestsLaunchTests
OSSTempo.xctestplan                 // splits unit vs UI; centralizes -uitestMockBLE / scenario args
```

---

## 5. Domain layer (pure, Foundation only)

### 5.1 `Mode`, `Control`
```swift
enum Mode: UInt8, CaseIterable, Sendable { case putt = 0, full = 1 }
enum Control: UInt8, Sendable { case idle = 0, loop = 1, single = 2, preview = 3, off = 4 }   // off: §14.2
```
`Mode(rawValue:)`/`Control(rawValue:)` are the only byte-validation path; out-of-range → `nil`, **dropped** (never force-unwrapped) — tested.

### 5.2 `Param` registry
```swift
enum Param: CaseIterable, Sendable {
  case backswingMs, downswingMs, reachLeds, brightness, control,
       getReadyMs, holdMs, restMs, mode, topHoldMs, release, followMs
  enum Width: Sendable { case u8, u16 }
  enum Scope: Sendable { case perMode, global, runtime }   // .runtime (control) = only non-persisted
  var tail: String; var width: Width; var scope: Scope
  var clampRange: ClosedRange<Int>; var notifies: Bool      // notifies == true only for .control
  static let perModeParams: [Param] = [.backswingMs,.downswingMs,.reachLeds,.topHoldMs,.release,.followMs]
}
```

### 5.3 `Profile` / `GlobalSettings` / `TempoSettings`
```swift
struct Profile: Equatable, Sendable {
  var backswingMs, downswingMs, reachLeds, topHoldMs, release, followMs: Int
  static let puttDefault = Profile(700,350,58,0,0,350)
  static let fullDefault = Profile(800,267,60,0,55,300)   // Tour Tempo 24/8, no top pause (was 900/300/150)
  static func `default`(for m: Mode) -> Profile { m == .putt ? .puttDefault : .fullDefault }
  func clamped() -> Profile
}
struct GlobalSettings: Equatable, Sendable {
  var brightness = 40, getReadyMs = 1000, holdMs = 600, restMs = 3000; func clamped() -> GlobalSettings
}
struct TempoSettings: Equatable, Sendable {
  var mode: Mode; var global: GlobalSettings; var profiles: [Profile]
  var active: Profile { profiles[Int(mode.rawValue)] }
  var tempoRatio: Double { Double(active.backswingMs)/Double(max(active.downswingMs,1)) }
  var strokeMs: Int { active.backswingMs + active.downswingMs }
}
```
**Inactive-mode seeding:** on connect only the *active* mode's per-mode chars are readable; the inactive `Profile` seeds to its firmware default and is reconciled via `readPerModeChars` on the first switch. Only the active mode is ever shown.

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
  static func easeInOut(_ p:Double)->Double      // 0.5 - 0.5*cos(p*π)
  static func dropEase(_ p:Double, release01:Double)->Double  // pend=1-cos(p*π/2); pend+(p⁴-pend)*rel
  static func position(at t:TimeInterval,_ s:TempoSettings)->Double  // normalized [-1,1]
  static func cycleDuration(_ s:TempoSettings)->TimeInterval         // 2*getReady + stroke + hold + rest
}
```
Ports firmware easing exactly (verified). Two-stage get-ready baked in. Parity property `position(topOfBackswing) == reachLeds/71` is asserted (§9.1) against golden samples from `dump_kinematics.c`.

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
  // idle→staticBall ; preview→staticDotMap ; loop|single → reduceMotion ? staticDiagram(reduceMotionDiagram(s)) : animate
  static func referenceDots(_ s: TempoSettings) -> [RefDot]   // putt = impact+top ; full = impact+top+extentNear+extentFar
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
- **Discover:** services → characteristics → build `[Param:CBCharacteristic]`. **Validate all 12 resolved**; any missing → `.servicesUnsupported` (not `.servicesReady`).
- **Initial sync (`readActiveState`):** **re-initialize** the per-characteristic pending set at entry (so an aborted prior sync leaves no residue). Read `mode` **first**, then globals + `control` + active per-mode chars. The set is keyed by characteristic (not a counter, so a duplicate/notify can't prematurely complete it). On each `didUpdateValueFor` (which fires even on error / nil decode, so the gate can't hang): if the value decoded, remove the char; if it did **not** decode and the char hasn't yet been re-read, **issue one re-read and keep it in the set** (only removing it when the re-read's callback returns, decoded or not, after which the seeded default stands). Emit a single `.syncComplete` when the set empties. `control`'s initial value comes from this read (CCCD subscription doesn't push one).
- **Writes:** **`writeWithResponse` forced** (firmware has no Write-Without-Response property; `.withoutResponse` would be dropped). MTU is a non-issue (1–2 B). Per characteristic: **one in-flight write gated by `didWriteValueFor`** + a **1-deep latest-pending slot** (newest replaces pending; pending sent on the ack). On success → `.writeAck(token)`. On `didWriteValueFor` **error** → `.writeFailed(param, token)` **and** release the in-flight gate + promote the pending slot (so the path never deadlocks). A **`Scheduler`-driven per-write watchdog** (on bleQueue) covers a *lost* `didWriteValueFor`: on expiry it releases the gate, advances the pending slot, and emits `.writeFailed`; it is idempotent against a late real callback (resolved-token set). On `didDisconnect`/`didFailToConnect`: clear all in-flight flags + pending slots, emit `.disconnected`/`.connectFailed`.
- **NOTIFY:** `setNotifyValue(true,…)` on control; surface `didUpdateNotificationStateFor` errors; `didUpdateValueFor(control)` → `.value(.control,…)`.
- **State/auth:** `centralManagerDidUpdateState` → `.central(BTState)` (`CBManager.authorization`/`state`).
- **Scope-out:** `didModifyServices` unhandled (static GATT); if it ever fires, invalidate `registry`.

**Info.plist:** `NSBluetoothAlwaysUsageDescription = "OSSTempo connects to your tempo trainer over Bluetooth to control and tune it."` No background modes, no restoration identifier.

### 6.3 `FakeTransport`
In-memory `PuttTempo`: holds `TempoSettings`, emits `.discovered`, honors all commands, replicates **mode read-back**, **control NOTIFY auto-reset** (via the explicit `completeStroke()` hook — no wall-clock), the **`.syncComplete` gate**, and the per-characteristic read-count. Driven by an injected `Scheduler`. **Scriptable** via launch args for UI tests (§9.2): `-uitestScenario writeFail|dropConnect|btOff|missingChar|bootFull`, `-uitestStrokeMs <n>`. The `bootFull`/`missingChar` scenarios exercise the full-mode boot ordering and `.servicesUnsupported` paths.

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

`ControlView` — single vertical scroll, reach is the hero:
1. **Status header** — device name + `StatusPill`; overflow menu (Disconnect, Forget device, Reset to defaults, **Diagnostics**).
2. **Mode** — `ModePicker` (Putt 2:1 / Full · arc), haptic on change; *disabled during a reach drag*.
3. **Hero strip — `StripView`** — the signature element **and** the reach control (drag the dot you watch); shows run-state (§8.4), legend, reach readout (LEDs + ≈cm).
4. **Transport** — `TransportBar`: **Stop · Set point · Run · Once**; *disabled during a reach drag*.
5. **Tempo** — backswing & downswing + derived **ratio** (`2.0 : 1`) and **absolute beat** (`≈1.05 s`).
6. **Shape** (inline) — `release` (Pendular ⟷ Lag), `topHoldMs` (**full only**), `followMs`.
7. **Timing** (inline) — `getReadyMs`, `holdMs`, `restMs`.
8. **Look** (inline) — `brightness`.

### 8.2 Visual system — brand-matched to the web client
Uses the **web page's actual hex values** so the two clients read as one product.
- **Base** `#0a0d0b`, faint gradient + subtle grain; cards `.ultraThinMaterial` + hairline strokes.
- **Two-color language (do not flatten):** **green `#45dd8b` = primary / active / connected / impact** (connect button, **active Run/Stop segment**, ball/impact dot). **amber `#ffb24d` = aim only** — the reach handle, the backswing dot, the reach readout, and the **selected "Set point" segment**. **red `#ff5d4a` = full-mode extent**. `comet #ffffff`. `AccentColor` = green.
- **Typography (bundled, SIL OFL 1.1, ship `Resources/Fonts/OFL.txt`):** readouts **DM Mono** (`DMMono-Regular.ttf`, `DMMono-Medium.ttf`); labels/body **Hanken Grotesk** (`HankenGrotesk-Regular/-Medium/-SemiBold.ttf`); title **Instrument Serif** (`InstrumentSerif-Regular.ttf`). Register via the literal `UIAppFonts` array in `Info.plist`. Access only through `Fonts.swift` helpers passing `relativeTo:` (e.g. `Font.custom("DMMono-Medium", size:17, relativeTo:.body)`) so Dynamic Type scales them.
- **Spacing:** 8-pt grid; cards 16-pt padding, 12-pt inter-card.
- **Motion:** one staggered entrance on connect; micro-interactions on transport/mode; the strip is the continuous piece. Respect Reduce Motion (§8.4/§8.7).
- **Custom controls (not stock):** `ParamSlider` thin track + amber/white thumb; `ModePicker`/`TransportBar` custom sliding glider — never bare `Slider`/`Picker(.segmented)`.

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
- `idle` → static dim ball. `preview`/`Set point` → static dot map with amber at the current reach (also shown live while dragging reach). `single`/`Run`(loop) → animate via `TimelineView(.animation)` sampling `StrokeKinematics.position(at:)`, cycling **2×get-ready → stroke → hold → rest**.
- **Per-mode dots:** putt = ball + amber (**no red**); full = ball + amber + red×2. A **textual legend** below (impact / top of backswing / full extent), red entry visible **only in full**, also feeding the strip's a11y summary.
- **Live tuning, no strobe:** while animating, editing a stroke-affecting slider **rebuilds the timeline parameters in place WITHOUT resetting the cycle phase** (mirrors the web's `rebuild()`); the cycle clock resets **only on a run-state/transport change** (Stop/Set point/Run/Once), mirroring `setRun()`. So tuning tempo while Running stays smooth and in-phase.
- **Reach control (hit-testing pinned):** a **visible amber handle ring** is drawn on the strip at the reach LED in every run-state, so it's discoverable even mid-animation. In `idle`/Stop (where `staticBall` shows no amber dot) the ring is rendered **dimmed with a faint amber reach dot beneath it** so it never reads as an orphaned/floating affordance. Only a touch **within the handle's grab radius (±10 pt)** starts a reach drag; taps elsewhere on the strip are ignored (no snap-to-tap, unlike the web — prevents accidental silent reach changes). Preview is entered on the **first drag movement**, not on touch-down. `onDragBegin→beginReachPreview()`, `onDragChange→updateReach(led)` (throttled; amber moves live on the real strip; haptic per integer LED), `onDragEnd→endReachPreview()`. **Gesture-cancel/scene-background/disconnect** all hit the §7.4 safety net.
- **VoiceOver:** the strip exposes an **adjustable** action (±1 LED) that enters preview on first adjustment and ends on focus-loss/short debounce (also covered by the safety net), `accessibilityValue` = "reach N LEDs, M cm".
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
- **`GATTCodecTests`** — round-trip every `Param`; LE (`700→[0xBC,0x02]`, `5000→[0x88,0x13]`, `100→[0x64,0x00]`); short-buffer (`[]→nil`, `[b]→b`, `[a,b,c]→a|b<<8`); clamp-on-encode; **boundaries** (reach 71/72→71/1/0→1, brightness 255/256→255, release 100/101→100, u16 5000/100); **invalid `mode`(2)/`control`(>3)→nil**.
- **`ProfileClampTests`/`TempoSettingsTests`** — field clamping; `tempoRatio`; `strokeMs`; defaults == firmware; inactive-mode seeding.
- **`StrokeKinematicsParityTests`** — golden CSV from `dump_kinematics.c` (C-derived): ~11 samples/segment per easing fn and `position(at:)` with tolerance; **reach-scaling `position(top)==reach/71`**; segment boundaries (both timelines); zero-velocity at turnarounds (finite diff, stated epsilon); 2-stage get-ready duration.
- **`VisualizerModelTests`** — `mode(control:reduceMotion:)` branch table; per-mode `referenceDots` (no red in putt); `reduceMotionDiagram` positions; `accessibilitySummary` string.
- **`WriteSchedulerTests`** (`ManualScheduler`) — latest-wins; **trailing edge flushed exactly once** (drag ends mid-window); immediate `commit` during an in-flight throttle wins and isn't reordered; pending flush cancelled on commit; **token carried unchanged** through coalescing.
- **`AppReducerTests`** (pure, no tasks/clocks) — the `ConnectionState` transition table as `@Test(arguments:)` over **`AppEvent`** (incl. `timer(.connectTimedOut)`, `timer(.reconnectTick)`): `poweredOff/unauthorized/unsupported`, powered-off-while-connected, `servicesUnsupported`, `syncComplete` gate, `connectFailed` vs `disconnected`, **`timer(.connectTimedOut)` branches on phase** (`connecting`→idle; `reconnecting`→advance ladder / idle after attempt 3), **phase-guard drops orphaned progress events**, **full-mode boot ordering** (per-mode `.value` before `.value(.mode)` buffered then flushed), **read-back guard** (pending set → stale `.value` ignored), **writeAck → lastConfirmed update + pending cleared**, **writeFailed → revert + pending cleared + lastError**, **echo guard** (`.value(.control,idle)` emits no write effect), reconnect cap (3 → idle). Intent-only edges (`idle→scanning`, priming) are covered by controller/UI tests, not the reducer — stated.

### 9.2 Integration & UI
- **`TempoControllerTests`** (`FakeTransport` + `ManualScheduler`, test-mode `processNextEvent` pump) — connect→syncing→connected via `syncComplete`; `setMode` read-back reconciles; **reach-preview emits `3 → throttled reach → restore`** with a final flushed value, both entry contexts (`restoreTarget`); the **VoiceOver adjust path reliably ends preview** on focus-loss/debounce (no lingering `control=3`); `completeStroke()` drives `single→idle`; **connect-timeout** (advance manual scheduler) → idle+retry; **3-attempt reconnect** backoff then manual; **`resetToDefaults` exact command sequence**; **`lastPeripheralID` persisted on connect / cleared by `forgetDevice`**; **disconnect-mid-drag safety net** clears `reachDragActive`/`previewActive`; **token-through-throttle** (multi-update drag → single ack clears `pending[reach]`); **`bootFull`/`missingChar`** scenarios (full-mode sync correctness, `.servicesUnsupported`).
- **`Connect/ControlFlowUITests`** (XCUITest, `-uitestMockBLE 1`, scenarios `writeFail|dropConnect|btOff|missingChar|bootFull`, `-uitestStrokeMs`) — priming → scan → connect → ControlView; BT-off guidance; mode switch updates values; slider drag updates the (identified) readout; transport selection; reach drag enters/exits preview (preview-state `A11yID`); write-failure revert toast; disconnect→reconnect banner. Selectors are `A11yID`, never localized labels.
- **`LaunchTests`** — non-gating launch screenshot.

### 9.3 Coverage & CI
- ≥ 85% on Domain + App. Reachable because: the pure reducer + injected `Scheduler` make timeout/reconnect testable; `resetToDefaults`, persistence, and the safety net all have controller tests (above); the watchdog + `.syncComplete` counting live in `CoreBluetoothTransport` (BLE layer, **outside** the 85% target) but are exercised via the `FakeTransport` model + `bootFull`/`missingChar` scenarios so the behavior is still covered.
- One gated command via the test plan:
  `xcodebuild test -scheme OSSTempo -testPlan OSSTempo -destination 'platform=iOS Simulator,name=iPhone 16,OS=latest' -enableCodeCoverage YES -resultBundlePath build/Result.xcresult`, then `xcrun xccov view --report --json build/Result.xcresult` + a small threshold script (fails under 85% on Domain+App). `OSSTempo.xctestplan` splits unit vs UI and centralizes the mock launch args.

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
3. **Phase 1b — Domain math.** `TempoSettings`, `GATTCodec`, `StrokeKinematics`, `VisualizerModel`, `dump_kinematics.c` + tests. *(5)*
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
- **`OSSTempo.xctestplan` was not wired**; tests run via `-only-testing` on the **iPhone 17** simulator
  with `-parallel-testing-enabled NO` (parallel clones hit launch races on this machine).

### 14.2 Features added after first ship (review-converged)
- **Reported pro tempos** (2026-12-10, shared spec with the web page). Both pickers gain a "Reported
  (sources not verified)" section of user-supplied range midpoints (putt's existing five become "Measured";
  a player with two data points is numbered, "Tiger Woods 1" / "2"), Tour Tempo gains 18/6 (DeChambeau),
  every section after Measured runs fastest to slowest, and full entries carry their own `topHoldMs`
  (some reported ones are non-zero), which `applyProTempo` writes and full matching compares. Every player
  has their own entry even when numbers coincide (Spieth / Scheffler long putts, the 21/7 group / Tiger
  Woods 2), so the derived selection breaks ties with the entry last picked in that mode
  (`TempoController.lastPickedProTempo`, in memory, observed), else the first match; it never overrides a non-match.
- **Full-swing pro tempos and a new full default** (2026-12-10, shared spec with the web page and
  firmware). `ProTempo` now holds both modes' entries: each has a `mode`, a `section` and `topHoldMs`
  (always 0). Full swing gets nine, in two `Menu` sections: "Measured" (tour average driver 847/265,
  elite driver 769/253, 5-iron 741/256, wedge 724/266 (also the chip/pitch option), elite women driver
  890/280, Corey Conners 937/262) and "Tour Tempo (coaching frame counts)" (21/7 700/233, 24/8 800/267,
  27/9 900/300). The putt list stays one untitled section, so the putt menu is unchanged. The Tempo card
  shows the current mode's list only, with that mode's source caption; the label wraps to two lines so the
  long Tour Tempo names never hide their numbers. Matching is per mode via `matches(_ profile:)`: in
  full swing it also requires `topHoldMs == 0`, and Custom reads "Custom · b / d ms · N ms pause" when
  there is a pause (putt ignores the top pause, which it never plays). `applyProTempo` ignores an entry
  for the other mode; in full swing it is three ordinary commits (backswing, downswing, top pause 0),
  all written even when unchanged, with the selection haptic, so the stick, staging and the active
  configuration follow; release, reach and follow-through are untouched. Full-swing backswing and
  downswing stay independent (`coupledPuttDownswing` is putt-only). The ratio readout under the downswing
  now shows in both modes (`A11yID.ratioReadout(mode)`: `putt-ratio-readout` / `full-ratio-readout`), and
  the top-hold caption calls it a practice aid. `Profile.fullDefault` is now 800 / 267 ms with no top
  pause (was 900 / 300 / 150), matching the firmware table; it reads as Tour Tempo 24/8 in the picker.
- **Pro tempo presets and a ratio-coupled putt downswing** (2026-12-10, shared spec with the web
  page). `Domain/ProTempo.swift`: five measured pro putting tempos (tour average 670/317, Woods
  660/300, Roberts 977/444, Norman short 620/300 and long 630/290 ms), label text shared with the web
  page, and `matching(backswing:downswing:)`. The Tempo card shows a "Pro tempo" `Menu` at the top in
  putt mode only, with the source caption. Its selection is derived from the putt profile, never stored:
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
- **Full-swing legs in float32** (2026-12-14, the firmware's arithmetic). `StrokeKinematics.fullLegs`
  splits the backswing and the downswing by LED distance exactly as `positionAt`, `followDurFor` and
  `rollLegMs` do in `stroke_kinematics.h`: `dOut = 71.5`, `dIn = 143 − (71.5 + reach)`, their sum,
  each quotient and product rounded to Float on its own, the first leg of each swing truncated
  (`bOut`, `dBack`) and the other the rest. `followDurationMs` (the last leg, and the constant-speed
  divide by `π/2 + (4 − π/2)·release` in Float), `rollLegMs` (so the lead-in), `fullOffset` (every
  boundary on a whole ms) and `cometBounds` all use it. `FullSwingKinematicsTests` pins three
  exhaustive checksums (pendulum follow-through `0xa725e34e`, constant `0x32643fa9`, first leg
  `0xbdcfd9d8`) and continuity at every boundary.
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
  (in `TempoCard.swift`, pure) offers Tour finish, Pendulum, Constant speed for a putt and Pendulum,
  Constant speed for a full swing; the full swing shows Pendulum for 0 or 2 and writes 2 for it, so the
  shared setting keeps the putt's tour finish. Captions are the web page's, plus "At this backswing the
  finish is shortened to stay on the strip." while `tourScale < 1`. `StripGlyph.finishFrac` draws the
  finish at the kinematics' own position (`puttFinishLeds`; the strip end for a full swing; the ball
  for the finish hold with no follow-through) instead of mirroring amber. Every preview (both strips,
  the Tempo card, the glyphs) reads `AppState.playedSettings`, which plays a stick without `0016` as
  constant speed, as that firmware does; edits still go through `settings`.
- **The stick's stroke model and the older-stick notice** (2026-12-14, shared spec with the web page).
  `AppState.kinematics` (`StickKinematics`: unknown / older / current / newer) is set by the reducer from
  the first whole word `kin<N>` in `.firmware(version:)` (the web page's `(?:^|\s)kin(\d+)(?=\s|$)`;
  no word = 1) and from the new `.firmwareUnreported` (no Device Information Service, no `0x2A26`, or
  a failed or empty read of it; also 1), compared with `StrokeKinematics.kinematicsVersion`. A model-only
  event leaves it alone; disconnect clears it to unknown. `KinematicsNotice` shows older / newer inline
  under the through-swing picker (both modes, follow-through on or off) and on the Training setup card,
  and the follow-through time is hidden then. On an older stick a full-swing Pendulum writes 0, not 2,
  since firmware that predates value 2 clamps it to constant speed. `FakeTransport` reports a current
  `kin` word; `.missingFlip` and `.missingTail` emit `.firmwareUnreported`, so they run as older sticks.
  The "gates nothing" in the 2026-11-16 firmware-version entry below no longer holds.
- **`0018` rolling start** (2026-11-18, tracking a firmware change). u8, global, optional,
  persisted on the stick, default 0, wired exactly like `0016 through`: `Param.rollingStart`,
  `GlobalSettings.startMode` (so a `Configuration` saves it and one written before it existed
  decodes as 0), the controller's `globalParams`, and a toggle under Get-ready in Timing. With 1,
  the last `leadInMs = min(leg, getReady)` of the countdown shows the comet approaching
  from the target side, where `leg` is the putt backswing or the full swing's centre-to-red-end
  time (truncated to whole ms, as the firmware's `rollLegMs`) and `D` is the distance that leg
  covers (putt reach; 71.5 LEDs for the full swing). In that window
  `position(u) = CENTER − D·((getReady − u)/leg)`: a steady approach from `D` away that lasts a
  full backswing leg. The backswing's first leg then uses `rollEase(ph) = ph + ph² − ph³` instead
  of its usual ease (`puttBackEase`; `easeInOut` on the full swing's centre-to-red leg),
  so it leaves the ball at that same speed, `D/leg`, slows to rest at the end of the leg, and the
  comet rolls through the green dot with no pause. (The first version mirrored the backswing
  through the ball, which decelerated to rest on the dot and read as a pause; the second, until
  2026-11-19, used a quarter sine, `sin(ph·π/2)`, with a faster `D·π/(2·leg)` approach lasting
  `leg·2/π`.) Everything after that leg and the cycle length are unchanged. `cometBounds` is
  the whole strip during the approach, and `StripGeometry.cometDots` takes the travel direction
  from `StrokeKinematics.isLeadIn` there rather than from a finite difference, which points the
  wrong way on the approach's first frame. `StripView` draws the ball last and solid during the
  approach, as the firmware repaints the ball LED over the comet. The approach and the leg itself
  use the firmware's truncated leg (`fullLegs`, below), so their speeds are the same. Whether a cycle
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
  the downswing read-only. The full swing is unchanged apart from the through-swing style.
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
