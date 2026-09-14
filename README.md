# OSSTempo (iOS)

A native SwiftUI + CoreBluetooth controller for the **OSSTempo / PuttTempo** ESP32 LED
tempo trainer (firmware + hardware spec live in the separate `osstempo` repo). Connect over
Bluetooth, pick a mode, trigger strokes, and tune the swing with a live on-strip reach preview.
Dev-only — no App Store.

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
your Team under Signing & Capabilities (bundle id `com.ossgolf.OSSTempo`), then build & run.

```sh
# Build
xcodebuild build -scheme OSSTempo -destination 'platform=iOS Simulator,name=iPhone 17'

# Test — prefer the wrapper, which keeps the run from leaking disk (see below)
Tools/test.sh
Tools/test.sh -only-testing:OSSTempoTests

# The raw command it wraps (iPhone 17 — iPhone 16 isn't installed for iOS 26.5;
# parallel off avoids clone races)
xcodebuild test -scheme OSSTempo -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO

# Regenerate the app icon (headless Core Graphics)
swift Tools/generate_icon.swift
```

UI tests run against an in-memory mock via the `-uitestMockBLE` launch argument (scenarios:
`writeFail | dropConnect | btOff | missingChar | missingFlip | bootFull`).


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

17 tunable characteristics — tails `0002`–`0011` plus `0014` — on service
`6e400001-b5a3-f393-e0a9-e50e24dcca9e`, all little-endian. (`0012`/`0013` are the multi-stick
follower-status and session-command channels; they are not tunables and are optional.) The registry
is mirrored in `OSSTempo/Domain/Param.swift` and verified against the firmware. See the GATT table
in the `osstempo` repo's `README.md`.

**Compatibility.** Every tunable except `0014 flip` is required: a device missing one is rejected as
incompatible. `flip` post-dates the rest of the table and is listed in `Param.optionalParams`, so a
stick flashed with older firmware still connects and works — the reverse-direction toggle is simply
disabled with an explanation. After reflashing a stick with a changed characteristic set, toggle the
iPhone's Bluetooth (or forget the device) to drop the cached GATT table.
