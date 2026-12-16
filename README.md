# OSSTempo Smart Alignment Stick (iOS)

A native SwiftUI + CoreBluetooth controller for the **OSSTempo Smart Alignment Stick**, an ESP32
LED tempo trainer that advertises as `PuttTempo` (firmware + hardware spec live in the separate
[`osstempo`](https://github.com/OSSGolf/osstempo) repo). Connect over
Bluetooth, pick a shot (putt, Wedge or full swing), trigger strokes, and tune it with a live on-strip
preview: the reach of a putt, the swing length of a Wedge shot or a full swing. The Wedge shot's Carry
card turns a carry in yards, a club loft and a trajectory into a suggested swing length and release.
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
Tools/test.sh all        # both, plus the full swing's two cross sweeps; run before every commit and TestFlight upload
REPEAT=50 Tools/test.sh -only-testing:OSSTempoTests/DrillRunnerTests   # flake check

# Regenerate the app icon (headless Core Graphics)
swift Tools/generate_icon.swift
```

UI tests run against an in-memory mock via the `-uitestMockBLE` launch argument, with animation off
(scenarios:
`writeFail | dropConnect | btOff | missingChar | missingFlip | missingAutoOff | missingRollingStart | bootFull | bootWedge | kin2NoSwing | staleGattCache`;
`FakeTransport.Scenario` lists the rest).

Five reference files are copied from the osstempo repo into `OSSTempoTests/`, each pinned by its
SHA-256 in the test that reads it, so a run never needs a second checkout: `putt_kinematics_golden.csv`,
`full_kinematics_golden.csv`, `full_vectors.json` (the firmware's golden output, the swing modes' exhaustive
checksums, the presets' durations and amber LEDs) and `putt_distance_vectors.json`,
`wedge_distance_vectors.json` (the web page's, shared with this app). After a deliberate change
upstream, copy the new files over, repin the hashes and compare all five with
`OSSTEMPO_REPO=../osstempo Tools/check_shared_vectors.sh`.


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

23 characteristics — tails `0002`–`0011` plus `0014`–`001a` — on service
`6e400001-b5a3-f393-e0a9-e50e24dcca9e`, all little-endian. (`0012`/`0013` are the multi-stick
follower-status and session-command channels; they are not tunables and are optional.) The registry
is mirrored in `OSSTempo/Domain/Param.swift` and verified against the firmware. See the GATT table
in the `osstempo` repo's `README.md`.

**Compatibility.** Every characteristic except `0014 flip`, `0015 tail`, `0016 through`,
`0017 auto-off`, `0018 rolling start`, `0019 swing length` and `001a shot` is required: a device
missing one is rejected as incompatible. Those seven post-date the rest of the table and are listed
in `Param.optionalParams`, so a stick flashed with older firmware still connects and works — the
reverse-direction toggle, the comet-tail row, the through-swing picker, the Power card, the
rolling-start toggle, the swing length or the Wedge shot is simply disabled with an explanation, and
bulk writes (reset, loading a configuration) skip the missing characteristic. The stick's stroke
model (`kin<N>`, "Firmware version" below) is judged per mode, and what the app shows and writes on
a stick of each kind, with and without `0019` and `001a`, is the table in `DESIGN.md` §14.2.

**Three shots.** `001a shot` (uint8, persisted) is the exact mode: 0 putt, 1 full swing, 2 Wedge
(`Mode`). `000a mode` is its legacy view, which reads 1 for a stick in Wedge (`Mode.legacyValue`),
so an older client that writes it back moves the stick out of Wedge into Full swing; accepted by the
firmware's design. On a stick that has `001a` the app selects every shot through `001a` and never
writes `000a`; on one without it the app writes `000a`, and never selects Wedge. `0019 swing length`
(uint16, per mode, 1-300 degrees) is the top of the backswing in the swing modes (Wedge and Full swing)
and moves nothing in a putt, whose `0004` reach moves nothing in a swing mode: the app sends each
only in the mode it means something in (`Param.isWritten(in:)`). Every mode change writes the shot
first, then the per-mode values, and at connect the app reads `000a`, then `001a`, before any per-mode
value. After a swing-length or aim-dot write in a swing mode it reads `0010` back, because the stick
moves the purple aiming dot off the new amber by its own rule. A shot change drops the per-mode writes
still queued, so none reaches the wrong shot. The firmware repo's `docs/swing-model.md` (section 10)
is the contract.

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
downswing for the putt's tour finish (less when a long backswing shortens it), less for constant speed.
In the swing modes it is the shaft's turn past the ball (to shaft parallel, or as far as the backswing
went when that is shorter) at the speed the head leaves impact with, which follows from the swing
length, the release and the downswing. `000d followMs` is only the switch: 0 = off. The Tempo card shows a toggle with
the derived time beside it.

**Putt tempo.** The putt follows measured tour strokes (kinematics 2, the firmware's
`stroke_kinematics.h`; the full reference for the stroke, the distance chain and the calibration is
`docs/putt-model.md` in the [osstempo repo](https://github.com/OSSGolf/osstempo)): the downswing accelerates uniformly, so impact speed is twice its average,
and the backswing decelerates into the top at the downswing's starting acceleration
(`StrokeKinematics.puttBackEase` / `puttDownEase`). `PuttKinematicsParityTests` holds the preview to
the firmware's own golden output, durations to the millisecond. The release row is hidden in putt mode. The downswing is editable. Changing the backswing carries the downswing with
it at the stroke's current ratio, rounded to one decimal (`PuttTempo`; the default 670 / 317 couples
at 2.1). The putt default is the tour average, 670 / 317 ms.

**Swing tempo and the swing model.** The Full swing and the Wedge shot play one model (kinematics 3,
`Domain/StrokeKinematics.swift`; the reference is `docs/swing-model.md` in the
[osstempo repo](https://github.com/OSSGolf/osstempo), and `DESIGN.md` §14.2 summarises it): the club's
on-plane angle, turned back to the swing length and projected onto the strip, so the comet runs out
to the red end (LED 143) and back over the ball to an amber top that sits past the ball for a
full swing. The swing length (`Profile.swingDeg`, `0019`, 1-300°, default 268; per mode and saved in
each configuration) sets how far the backswing goes, and with the release how the club turns over
at impact. The backswing and the downswing are independent, and a swing mode keeps its own
release, top-hold and weight-shift dot controls. The strip draws the swing as the stick composes
it: a head on the stick's 8 ms frame grid with the span it swept behind it, dimmed above shaft
parallel (a card above the strip, "How a swing is drawn", explains the four passes the first time a
swing mode shows), and the amber handle drags the swing length. `PuttKinematicsParityTests` and
`StrokeKinematicsParityTests` hold the preview to the firmware's golden files, `FullSwingKinematicsTests` to its
exhaustive duration checksums (the two cross sweeps run in `Tools/test.sh all`, see TESTING.md).
Defaults: Full swing 842 / 253 ms, 268°, release 100 (Elite · driver); Wedge 630 / 270 ms, 156°,
release 0 (Pitch · 51 yd).

**Pro tempos.** A **Pro tempo** picker at the top of the Tempo card applies a measured tempo exactly,
in the current shot's own list (`ProTempo`). Putt: tour average 670 / 317, Tiger Woods 660 / 300,
Loren Roberts 977 / 444, Greg Norman 620 / 300 (short putts) and 630 / 290 (long putts) ms. Full swing:
Elite full swings (Elite pitching wedge 777 / 266, Elite 5-iron 802 / 256, Elite driver 842 / 253, tour average
driver 847 / 265, elite women driver 890 / 280, Corey Conners 937 / 262) and Tour Tempo coaching frame
counts (600 / 200, 700 / 233, 800 / 267, 900 / 300, and Tiger Woods 2 at 700 / 233); each also sets the
top pause to 0, the swing length (247° the pitching wedge, 257° the 5-iron, 268° the rest) and
release 100. Wedge, by carry: Chip 1, 2, 4 and 9 yd, Pitch 30, 51 and 72 yd, Sand wedge 100 yd
(extrapolated) and Elite pitching wedge, each with its own swing length and release (0 for the chips
and pitches, 62 for the sand wedge, 100 for the pitching wedge) and the loft it gives the Carry card
(56°, the pitching wedge 46°). Putt and Full swing end with a "Reported (sources not verified)"
section of unpublished figures (range midpoints), whose full-swing entries set their own top pause.
The picker shows the entry whose numbers the profile holds, or "Custom" with the live values (a swing
mode adds its swing length, and its release when that is not 100). The backswing and downswing of
a swing mode stay independent.

`0016 through` picks what happens after the ball: 0 = pendulum (in a putt the downswing's last leg
mirrored through the ball, so it takes the same time and comes to rest at the finish; in a swing
mode the measured finish: the head leaves impact at 0.68 to 0.85 of its arrival speed and slows to
rest at shaft parallel, or as far as the backswing went when that is shorter, and holds), 2 = tour
finish, the default (the putt coasts through the ball, then slows to rest 1.78x the backswing past it
over 1.59x the downswing, both shortened together past a 40 LED backswing so the finish stays on the
strip; a swing mode plays it as 0), or 1 = constant speed (holds impact speed, so it finishes sooner).
The picker offers Tour finish, Pendulum and Constant speed for a putt, and Measured finish (Full swing)
or Wedge finish and Constant speed for a swing mode, where the first shows for 0 or 2 and writes 2 so
the putt keeps its tour finish (`ThroughStyle`; a stick before kinematics 2 is sent 0 for a 2, and the
configuration keeps the 2). A stick
without `0016` always holds impact speed, so it is previewed as constant speed
(`AppState.playedSettings`).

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
With a swing-mode configuration (Wedge or Full swing) on the stick, the putt length moves in the app and is written at the
next switch to putt (the web page does the same).
The card is locked while a drill runs, so a drill ends on the green it began on.
`PuttDistanceVectorTests` holds `suggest` and `calibrate` to the web page's
`putt_distance_vectors.json`, bit for bit (SHA-256 pinned; `Tools/check_shared_vectors.sh` compares the copy).

**The Wedge shot and the Carry card.** The Wedge shot (`001a` = 2) is a chip or a pitch: one lever
and a club known to be a wedge, so its release and head-speed constants differ from a full swing's
above 247° (`docs/swing-model.md` section 7). Where the Green card sits in a putt, the Wedge shot has
the **Carry card** (`WedgeCarryCard`; the chain is `Domain/WedgeDistance.swift`, a port of the web page's
with `modelVersion` 1; the card's state is `Domain/WedgeCarry.swift`). It takes a carry in yards
(1-140, by stepper or typed; a typed carry outside that is held to the range and the card says so),
the club's loft (46-60°) and a trajectory (Low, Standard, High), and suggests the swing length and
release whose comet plays the head speed that carry needs at the golfer's own downswing. It never
changes the tempo, and shot distances are yards throughout. The card **follows** its suggestion: while
it does, the Wedge profile's swing length and release are written as ordinary edits whenever the asked
carry, the loft, the trajectory, the calibration or the downswing changes. Following stops when the
golfer sets the swing length or release by hand (the slider or the strip's drag; the card then says
"Swing set by hand") or picks a preset, and starts again only when the golfer asks for a carry
("Suggest again", the stepper or a typed carry). Loading a configuration or reading the stick's values
stops it when they hold a swing the card would not suggest and never starts it. Nothing is written at
launch for a stored carry. A carry out of reach (more than a full swing at this tempo) writes
nothing and says how far a full swing gets; on a stick that cannot set the swing length nothing is
written either. The card shows the carry the swing on show estimates ("Estimated carry 51 yd", or
"more than 160 yd"). **Calibration:** the golfer plays the swing on show a few times and enters what
it carried (whole yards, 10-160); the factor, 0.75-1.35, replaces the old one, and a followed carry
moves with it; it is unavailable while the card follows a carry out of reach. The inputs and the
factor are app settings, not stick settings, stored as JSON under UserDefaults `wedgeCarry.v1`
(`{ carryYd, loftDeg, trajectory, cal, model }`, the web page's own, read field by field so one bad
value costs only itself, and a factor made by another model version dropped). The first-launch card
is the Wedge default's own: 51 yd, 56°, Standard, not calibrated. `WedgeDistanceVectorTests` holds the
chain to the web page's `wedge_distance_vectors.json` (the vNeed, the swing length and the carry to
1e-9 relative, swing, release and flags exactly).

**Saved configurations.** The library (`ConfigurationStore`, JSON) stores each configuration's mode,
its `Profile` (the ten per-mode values, `swingDeg` among them) and the globals. `mode` is stored as
the legacy value (a Wedge configuration as 1) with the exact mode in a separate `shot` key written only
for a Wedge shot: an older build ignores the unknown key and loads the whole library, showing the
Wedge configuration as a full swing with its numbers, where a `mode` of 2 would make its decoder fail
and lose the library. A configuration saved before the swing length existed loads at 268°. Stored
configurations are moved once per install at launch, each step gated by a UserDefaults version
(`TempoController.migratedToCurrentModels`): `puttModelVersion` (`PuttModelMigration`, above) and
`fullModelVersion` (`FullModelMigration`, now 4; absent is 2). Below 3, a Full swing configuration at
exactly 800 / 267 ms with no top pause takes 842 / 253 ms, and release 55 takes 100, as the firmware
moves its own saved profile on its first boot after a reflash (a deliberate 800 / 267 cannot be told
from the old default, so it moves too, once); nothing else moves. Below 4, a library that has
configurations and no Wedge shot gets a "Wedge" configuration appended at the end (the first
configuration's globals, the Wedge default's stroke); an empty library gets none. A fresh install
seeds Putt, Wedge and Full swing from the stick the first time one connects, once the stick has said
which stroke model it runs (a stick that has not yet had the firmware's own migration seeds the same
rules, so activating the seed cannot write old defaults back after the reflash), and seeds nothing from a stick seen through a stale
characteristic list, whose Wedge shot may read as a full swing. A library the golfer emptied is not
seeded again.

**Rolling start.** `0018` (uint8, global, persisted on the stick, default 0, saved in a
configuration like `0016`) picks how the comet arrives at the end of the countdown: 0 = it appears
on the green dot as the backswing begins, 1 = it first rolls in from the target side and straight
through the dot without stopping. With 1 the backswing's first leg (the whole backswing in every
shot) is `D·rollEase(t/leg)` in a putt and `S·rollEase(t/leg)` degrees in a swing mode,
`rollEase(s) = s + s² − s³`, rather than its usual ease, so it leaves the dot already moving at
`D/leg`, and the approach holds exactly that speed from `D` away on the target side, which takes a
full backswing leg (a putt's `D` is its reach; a swing mode's approach starts at LED 0 and takes
`swingRollLegMs`, the backswing time times 57.29578 over the swing length). It overlays the last
`min(leg, getReady)` of the get-ready time and never lengthens the cycle; the top of the backswing and everything after it are unchanged.
`StrokeKinematics.leadInMs` / `rollEase` / `position(at:)` port the firmware's `leadInMs` /
`rollEase` / `positionAt`,
and the strip preview draws the approach with the green dot on top. The toggle is in Timing, under
Get-ready.

**Firmware version.** The app reads the standard Device Information Service (`0x180A`: Firmware
Revision `0x2A26`, Model Number `0x2A24`) and shows it under Diagnostics while connected. A stick
that does not report one predates the service. The revision's word `kin<N>` names the stroke
model the stick plays (no word, or no revision, is 1). It is judged against the app's own
(`StrokeKinematics.kinematicsVersion`, 3) for the mode each screen shows: a stick is older in the
putt below kinematics 2, and in Full swing and Wedge below 3. An older stick shows "This stick plays
the older putt stroke. Reflash it to match the preview." (or "…the older full swing…") under the
through-swing picker of the shot shown and, for the putt, on the Training setup card; a Wedge
configuration on a stick before kinematics 3 says "This stick's firmware predates the Wedge shot.
Reflash it to use it." A newer stick shows "Update the app to match this stick." In both the app
shows no follow-through time. A stick on kinematics 3 or later that the phone sees without `0019` or
`001a` is seen through the phone's old copy of its characteristic list; every mode then says "This
phone has an old copy of the stick's settings list. Turn Bluetooth off and on, then reconnect." After
reflashing a stick with a changed characteristic set, toggle the iPhone's Bluetooth (or forget the
device) to drop the cached GATT table.
