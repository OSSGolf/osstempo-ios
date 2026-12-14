# OSSTempo Smart Alignment Stick (iOS)

A native SwiftUI + CoreBluetooth controller for the **OSSTempo Smart Alignment Stick**, an ESP32
LED tempo trainer that advertises as `PuttTempo` (firmware + hardware spec live in the separate
[`osstempo`](https://github.com/OSSGolf/osstempo) repo). Connect over
Bluetooth, pick a mode, trigger strokes, and tune the swing with a live on-strip reach preview.
The Training tab runs putting drills (a distance ladder, lag-and-tap-in, or your own) that play each
distance at its own tempo (Auto: Scheffler's short-putt tempo to 5 ft, his long-putt tempo beyond; your
own; or any putt pro tempo), set the backswing for that distance at that tempo, and move on by themselves. Distributed through TestFlight, not the App Store.

Part of [OSSGolf](https://ossgolf.com), open source golf projects.

## Architecture

Four layers, one-way dependencies, Swift 6 strict concurrency:

```
UI (SwiftUI, @Observable bindings)
  → App  (pure AppReducer FSM + thin @MainActor TempoController shell)
    → BLE (TempoTransport seam in Sendable domain values; CoreBluetoothTransport / FakeTransport)
      → Domain (Param registry, GATTCodec, StrokeKinematics, VisualizerModel — pure, Foundation-only)
```

The connection FSM and write reconciliation live in a **pure reducer** (`reduce(state, event) →
(state, [effect])`), so almost everything is tested in-process via `FakeTransport` + an injected
`Scheduler`, with no clocks or sleeps. See **`DESIGN.md`** for the full low-level design.

## Build, run, test

Open `OSSTempo.xcodeproj` in Xcode 26. To run on a real iPhone: select it as the destination, set
your Team under Signing & Capabilities (bundle id `com.ossgolf.osstempo`, the App Store Connect app), then build & run.

```sh
# Build
xcodebuild build -scheme OSSTempo -destination 'platform=iOS Simulator,name=iPhone 17'

# Test — always through the wrapper (see TESTING.md for the strategy and flaky-test policy)
Tools/test.sh            # unit tests, the inner loop (~20 s)
Tools/test.sh ui         # the three UI journeys
Tools/test.sh all        # both; run before every commit and TestFlight upload
REPEAT=50 Tools/test.sh -only-testing:OSSTempoTests/DrillRunnerTests   # flake check

# Regenerate the app icon (headless Core Graphics)
swift Tools/generate_icon.swift
```

UI tests run against an in-memory mock via the `-uitestMockBLE` launch argument, with animation off
(scenarios:
`writeFail | dropConnect | btOff | missingChar | missingFlip | missingAutoOff | missingRollingStart | bootFull`).


### Test runs and disk

`xcodebuild test` grows disk on every run, and none of it is the test target's
doing. Measured over two consecutive full runs:

| | run N | run N+1 |
|---|---|---|
| simulator device data | +54 MB | +18 MB |
| DerivedData | +2 MB | +1 MB |

Booting iOS wakes Biome, Spotlight indexing, the icon and mapped-image caches and
MobileAsset, all of which write into the simulator's data directory and are never
reclaimed. A device that has never been booted is ~17 MB; the one used for these
tests reached 2.5 GB in about a dozen runs.

`Tools/test.sh` writes the result bundle to a scratch path and removes it, shuts
the simulator down when the run ends, and erases the device once it passes a size
cap (`CAP_MB`, default 4096).

The cap has to sit well above the first-boot cost or it defeats itself. An erased
device is 17 MB and its next full run takes it to ~1970 MB, because first boot is
what writes the bulk of that. So a cap under ~2.5 GB fires on every single run and
rewrites ~2 GB each time — strictly worse than the leak. Above the floor, growth is
the slow 20-50 MB per run in the table, so the default lasts dozens of runs. Pass
`NO_ERASE=1` to report without erasing.

Separately, `~/Library/Logs/CoreSimulator/<UDID>/` keeps one directory per
simulator that has ever existed, and deleting a device does not delete its logs.
`Tools/reclaim-sim-disk.sh` reports those and the over-cap devices; it is a dry
run unless you pass `--apply` (and `--erase-devices` to wipe devices too).

## Hardware test

1. Connect → **Find my trainer** → grant Bluetooth → it scans by service UUID for `PuttTempo`.
2. If you just re-flashed the firmware with a changed characteristic set, **toggle the iPhone's
   Bluetooth off/on** first — iOS caches the GATT table and will otherwise serve a stale one.
3. The **Diagnostics** sheet (overflow menu) shows every characteristic's decoded value + raw LE
   bytes — the fastest way to spot a contract mismatch on real hardware.

## BLE contract

21 characteristics — tails `0002`–`0011` plus `0014`–`0018` — on service
`6e400001-b5a3-f393-e0a9-e50e24dcca9e`, all little-endian. (`0012`/`0013` are the multi-stick
follower-status and session-command channels; they are not tunables and are optional.) The registry
is mirrored in `OSSTempo/Domain/Param.swift` and verified against the firmware. See the GATT table
in the `osstempo` repo's `README.md`.

**Compatibility.** Every characteristic except `0014 flip`, `0015 tail`, `0016 through`,
`0017 auto-off` and `0018 rolling start` is required: a device missing one is rejected as
incompatible. Those five post-date the rest of the table and are listed in `Param.optionalParams`,
so a stick flashed with older firmware still connects and works — the reverse-direction toggle, the
comet-tail row, the Power card or the rolling-start toggle is simply disabled with an explanation,
and bulk writes (reset, loading a configuration) skip
the missing characteristic.

**Off, on, and the auto-off timer.** `0006 control` takes 0 idle / 1 loop / 2 single / 3 preview /
4 off. Off is a dark strip with Bluetooth still up; writing any other value turns the stick back
on, and a power cycle boots running. The Power card's button writes 4, and on the way back writes
whatever the stick was doing before (`Control.afterPowerOn`: running if that is unknown, Stop after
a single stroke). The app never writes `control` on its own while the stick is off: connecting to
an off stick shows it as off, and dragging reach skips its usual nudge into Set point.
`0017` is the timer: uint16 LE minutes, 0-600, runtime only. Writing N starts a countdown on the
stick, writing 0 cancels, and reading gives whole minutes left, rounded up. When it runs out the
stick sets `control` to 4 and notifies. The card offers 5 / 10 / 15 / 25 / 30 minutes or a custom
time, and shows "Off in 12:34" from the minutes it wrote, re-aligned with the stick's figure on
connect. Neither value is part of a saved configuration. Firmware without `0017` has no off state
either (it reads 4 as preview), so on such a stick the whole card is disabled.

**Follow-through is an on/off.** The comet leaves the ball at the speed it had at impact, so the
follow-through time follows from the downswing (`StrokeKinematics.followDurationMs`, a port of the
firmware's `followDurMs`): the same time as the downswing leg for the pendulum style, 1.59x the
downswing for the putt's tour finish (less when a long backswing shortens it), less for constant speed. `000d followMs` is only the switch: 0 = off. The Tempo card shows a toggle with
the derived time beside it.

**Putt tempo.** The putt follows measured tour strokes (kinematics 2, the firmware's
`stroke_kinematics.h`; the full reference for the stroke, the distance chain and the calibration is
`docs/putt-model.md` in the [osstempo repo](https://github.com/OSSGolf/osstempo)): the downswing accelerates uniformly, so impact speed is twice its average,
and the backswing decelerates into the top at the downswing's starting acceleration
(`StrokeKinematics.puttBackEase` / `puttDownEase`). `PuttKinematicsParityTests` holds the preview to
the firmware's own golden output, durations to the millisecond; the full swing's legs are the
firmware's float32 split too (`fullLegs`, `FullSwingKinematicsTests`). The release row is hidden in putt mode. The downswing is editable. Changing the backswing carries the downswing with
it at the stroke's current ratio, rounded to one decimal (`PuttTempo`; the default 670 / 317 couples
at 2.1). The putt default is the tour average, 670 / 317 ms. A **Pro tempo** picker at the top of the Tempo card applies a measured pro
putting tempo exactly: tour average 670 / 317, Tiger Woods 660 / 300, Loren Roberts 977 / 444, Greg
Norman 620 / 300 (short putts) and 630 / 290 (long putts) ms (`ProTempo`). It shows the pro whose
numbers the putt holds, or "Custom" with the live values. In full swing the same picker lists that
mode's tempos in sections, Measured (tour average driver 847 / 265, elite driver 769 / 253, 5-iron
741 / 256, wedge 724 / 266, elite women driver 890 / 280, Corey Conners 937 / 262) and Tour Tempo
coaching frame counts (600 / 200, 700 / 233, 800 / 267, 900 / 300); each also sets the top pause to 0,
and the backswing and downswing stay independent. Both lists end with a "Reported (sources not
verified)" section of unpublished figures (range midpoints), whose full-swing entries set their own
top pause. The full-swing default is 800 / 267 ms with no top pause (Tour Tempo 24/8). `0016 through` picks what happens after the
ball: 0 = pendulum (the downswing's last leg mirrored through the ball, so it takes
the same time and comes to rest at the finish), 2 = tour finish, the default (the putt coasts through the ball, then
slows to rest 1.78x the backswing past it over 1.59x the downswing, both shortened together past a
40 LED backswing so the finish stays on the strip; a full swing plays it as pendulum), or 1 = constant speed (holds impact speed, so it finishes sooner). The picker offers Tour finish,
Pendulum and Constant speed for a putt, and Pendulum and Constant speed for a full swing, where
Pendulum shows for 0 or 2 and writes 2 so the putt keeps its tour finish (`ThroughStyle`). A stick
without `0016` always holds impact speed, so it is previewed as constant speed
(`AppState.playedSettings`). Full swing keeps its
own downswing, release and top-hold controls.

**Putt-length presets.** In putt mode the Putt length card offers 5 / 10 / 15 / 20 / 30 ft, plus
any length the golfer adds. Choosing one sets the backswing length on the stick. Each starts on a
suggested length from distance model 2, the same chain as the web page (`PuttDistance.suggest`):
the green's deceleration from its Stimp reading and slope, the launch speed that rolls the ball to
the hole and the chosen distance past, a skidding ball leaving 1.20x its rolling speed and 1.67x the head speed, and a
backswing of the downswing's average speed (half the impact speed) times its time, scaled by the
golfer's calibration (see "The green" below). The chain is a starting point, so the golfer can drag
the amber dot, save the result as their own for that length, or go back to the suggestion. The
card's status line says which: "Suggested for 10 ft · Stimp 12, downhill 2%" (the conditions off the
default green), "Your length for 10 ft. It does not change with the green. Suggested here: 20 cm.",
or "Not the suggested length"; a putt the strip cannot hold says how long it needs. Presets
live in UserDefaults from the first launch on, app-side only; the stick just holds a backswing
length. The default putt
(670 / 317 ms, 23 LEDs) is the 5 ft suggestion. Stored configurations made on putt model 1 are
moved once at launch (`PuttModelMigration`): the old 650 / 325 default becomes 670 / 317, the
pendulum through-swing becomes the tour finish, and a length that was following the old suggestion
follows the new one.

**The green.** The Green card, under the Putt length card in putt mode and on the Training setup
screen, sets what every suggested length (putt lengths and drills) is for: green speed (Slow /
Medium / Fast = Stimp 8 / 10 / 12, or a stepper in half steps 6-14), the slope along the line
(-4 to +4 %, "Level" / "Uphill 2%" / "Downhill 1%", with an inline note when it is steep for that
green) and the roll past the hole (at the hole, 6, 12 or 18 in). With "Your stroke" it holds one
personal calibration, 0.75-1.35: on a followed length of 8 ft or more, on the level, the golfer
putts it a few times matching the light and enters how far the ball rolled; the factor becomes
`cal · (reach / ideal) · √(target / roll)`, previewed before Apply (`PuttDistance.calibrate`, the web
page's `calibrate`). These are app settings, not stick settings: `GreenConditions`, stored as JSON
`{ stimp, slopePct, pastIn, cal }` under UserDefaults `greenConditions.v1`, clamped on load. The
slope is back to Level at every launch, so last week's slope cannot shorten every putt. Every
change goes through `TempoController.setGreen`: each putt configuration whose length follows the
suggestion for the active length moves to the new one (a saved length, or an unsaved nudge, stays),
and the stick's length moves with one write, in putt mode only and only when the LED count changes.
With a full-swing configuration on the stick, the putt length moves in the app and is written at the
next switch to putt (the web page does the same).
The card is locked while a drill runs, so a drill ends on the green it began on.
`PuttDistanceVectorTests` holds `suggest` and `calibrate` to the web page's
`putt_distance_vectors.json`, bit for bit (SHA-256 pinned; `Tools/check_shared_vectors.sh` compares the copy).

**Rolling start.** `0018` (uint8, global, persisted on the stick, default 0, saved in a
configuration like `0016`) picks how the comet arrives at the end of the countdown: 0 = it appears
on the green dot as the backswing begins, 1 = it first rolls in from the target side and straight
through the dot without stopping. With 1 the backswing's first leg (the whole putt backswing; the
full swing's run out to the red end) is `D·rollEase(t/leg)`, `rollEase(s) = s + s² − s³`, rather
than its usual ease, so it leaves the dot already moving at `D/leg`, and the approach holds exactly
that speed from `D` away on the target side, which takes a full backswing leg. It overlays the last
`min(leg, getReady)` of the get-ready time and never lengthens the cycle; the top of the backswing and everything after it are unchanged.
`StrokeKinematics.leadInMs` / `rollEase` / `position(at:)` port the firmware's `leadInMs` /
`rollEase` / `positionAt`,
and the strip preview draws the approach with the green dot on top. The toggle is in Timing, under
Get-ready.

**Firmware version.** The app reads the standard Device Information Service (`0x180A`: Firmware
Revision `0x2A26`, Model Number `0x2A24`) and shows it under Diagnostics while connected. A stick
that does not report one predates the service. The revision's word `kin<N>` names the stroke
model the stick plays (no word, or no revision, is 1); against the app's own
(`StrokeKinematics.kinematicsVersion`) an older stick shows "This stick plays the older putt stroke.
Reflash it to match the preview." under the through-swing picker and on the Training setup card, a
newer one "Update the app to match this stick.", and either shows no follow-through time. After reflashing a stick with a changed characteristic set, toggle the
iPhone's Bluetooth (or forget the device) to drop the cached GATT table.
