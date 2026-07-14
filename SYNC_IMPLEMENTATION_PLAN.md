# iOS Multi-Stick Sync — Implementation Plan

Implements `TEMPO_SYNC_UX.md` (v2.2, in the firmware repo) on this app. The UX doc is the source of
truth for behavior/copy; this plan is the code-level how, grounded in the current architecture
(pure `AppReducer.reduce(state,event)->(AppState,[Effect])`, single-peripheral `TempoTransport`,
`TempoController` shell, `FakeTransport` mock). Validated **entirely over the mock transport** — no
hardware. Build/verify every phase:

```
xcodebuild test -scheme OSSTempo -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO
```

## The load-bearing scoping insight: the second connection is *transient*

The protocol (plan §6/§12) forms a set by: app is connected to stick **A** (the clock) → app connects
to candidate **B** over BLE → sends `becomeLeader` to A and `joinSession` to B → **B drops BLE by
design** → success is confirmed by **A's follower-count (`…0012`) incrementing**. So steady-state the
app holds **one** BLE connection (to A); the second connection to B exists only for the ~1 s add
handshake. **We therefore do NOT need a full `[PeripheralID: PeripheralState]` reducer refactor.** We
need: the existing single-stick FSM for the leader (unchanged) + a small **transient add-session
sub-flow** for B + a **parallel `SetState` axis** fed by A's `…0012` status. This is the minimal,
honest model and it keeps the one-stick app pixel-identical.

## Model — a parallel `SetState` axis (not new `ConnectionState` cases)

New file `App/SetState.swift`:
```swift
nonisolated enum MemberHealth: Sendable, Equatable { case synced, reLinking }   // reLinking = leader-reported stale age

nonisolated struct SetMember: Sendable, Equatable, Identifiable {
    let id: PeripheralID          // follower handle as surfaced by …0012
    var health: MemberHealth
    var settled: Bool             // §13-ask-5 clock-settled flag (relayed by the leader)
}

nonisolated enum SetPhase: Sendable, Equatable {
    case solo                     // default — no set (one-stick app sees nothing new)
    case scanForAdd               // add flow: scanning for a candidate
    case forming(candidate: PeripheralID, deadline: Int)   // joinSession sent; awaiting F increment (T_JOIN+margin)
    case synced                   // F >= 1
    case failed                   // deadline elapsed with no F increment
    case disbanding               // disband sent; awaiting F -> 0
}

nonisolated struct SetState: Sendable, Equatable {
    var phase: SetPhase = .solo
    var followerCount: Int = 0            // F — the authoritative wire value from …0012
    var members: [SetMember] = []         // per-follower detail (ask-1); empty => binary/fallback mode
    var candidateScan: [DiscoveredDevice] = []
    static let initial = SetState()
}
```
`SetState` is added as one field on `AppState`. **`N` (displayed set size) = `followerCount + 1`.**
`controlsReconnecting` is *derived*, not a `SetPhase`: it is `ConnectionState.reconnecting` **while**
`SetState` had a set — the app is blind, so the UI shows only the phone-link truth (§8).

## Transport extension (new `BLECommand`/`BLEEvent` cases — `Param` stays the tuning registry)

`…0012`/`…0013` are session/status, not tunables, so they are dedicated cases (not `Param`s):
```swift
// BLECommand additions:
case becomeLeader(session: SessionKey)                 // write …0013 to the connected leader
case connectCandidate(PeripheralID)                    // TRANSIENT second connection for the add flow
case joinSession(PeripheralID, session: SessionKey)    // write …0013 to the candidate, then it drops BLE
case disband                                           // write …0013 disband to the leader
case identify(PeripheralID)                            // Blink — direct to leader; relayed for followers (ask-2)
case readFollowerStatus                                // read …0012 on the leader
case subscribeFollowerStatus                           // NOTIFY …0012

// BLEEvent additions:
case followerStatus(count: Int, members: [FollowerReport])   // …0012 value/notify (count + per-follower age/settled)
case candidateConnected(PeripheralID), candidateFailed(PeripheralID)
case sessionAck(SessionOp), sessionFailed(SessionOp)
```
`SessionKey`/`FollowerReport`/`SessionOp` are small Sendable domain values (new file
`Domain/SyncSession.swift`). The candidate connection is a **second, short-lived** `CoreBluetooth`
peripheral owned by the transport only during the add flow (Phase C-real); the mock simulates it
directly.

## The honesty invariants — encoded in the reducer, asserted in tests

These are the whole point (UX §7). Each is a reducer guarantee + a unit test:
1. **No false green:** chip shows `N synced` **only** while `connection == .connected` *and*
   `followerCount == expected`. Never computed while `.reconnecting`/blind.
2. **No claim while blind:** entering `.reconnecting` with a prior set ⇒ `controlsReconnecting`;
   reducer emits **no** set-health assertion; on `syncComplete` it re-reads `…0012` and reconciles
   `F>=1 → synced` / `F==0 → ended`.
3. **Join by count, not BLE drop:** `forming → synced` only on a `followerStatus` count increment;
   `candidateFailed`/candidate disconnect never completes the join. Deadline (`T_JOIN`+margin) →
   `failed`.
4. **Disband on observed F→0:** `disbanding → solo` only when `followerStatus.count == 0`; a timeout
   re-sends `disband` and, on write failure, reports **still synced** — never a false "ended", never a
   hang (UX §5.5).
5. **`reLinking` only from reported age:** `member.health = .reLinking` set solely from a
   `followerStatus` member whose leader-reported age is stale — never a client timer.
6. **`N=2` stays chip-green during a re-link** (roster carries the amber); chip goes `k of N` only for
   `N>=3` (UX §7).

## Phasing (each ≤5 files, verify, pause for approval — CLAUDE.md + goal binding)

- **Phase A — domain + reducer axis + unit tests (mock-only, no UI, no CoreBluetooth).**
  `Domain/SyncSession.swift`, `App/SetState.swift`, `AppState`+`AppReducer` sync-axis handling,
  `AppReducerTests` honesty-invariant cases. Gate: all six invariants green; existing suite still green.
- **Phase B — transport + mock multi-stick.** `TempoTransport`/`BLECommand`/`BLEEvent` additions,
  `FakeTransport` multi-stick simulation + new scenarios (`addOK`, `addFail`, `reLink`,
  `leaderReboot`, `disbandWriteLost`), `TempoController` intents (`addStick`/`blink`/`stopSyncing`)
  + `…0012` plumbing. Gate: controller-level flow tests green.
- **Phase C — UI.** `SetState`-driven `ConnectionChip` states + slashed-antenna blind glyph, the
  roster in `ConnectionSheet`, the add/identify/stop flows, `⚭` badge on the now-practicing bar, the
  `ControlView` set note, `A11yID` additions. Gate: builds; manual smoke; one-stick app unchanged.
- **Phase D — UI tests + accessibility.** UI-test flows over the mock (add/add-fail/re-link/
  disband-write-lost/reconnect-reconcile/zombie-cleanup), VoiceOver labels/actions, Dynamic Type AX5,
  no color-only. Gate: full suite green on iPhone 17, `-parallel-testing-enabled NO`.
- **Phase C-real (CoreBluetooth second peripheral)** — the transient candidate connection in
  `CoreBluetoothTransport` (a second `CBPeripheral`, torn down after `joinSession`). Isolated last
  because it's the only genuinely hardware-touching piece and the mock fully covers behavior until then.

## Status (2026-07-14)

**Phases A–D COMPLETE and green** — 144 tests (130 unit + 14 UI) pass on iPhone 17,
`-parallel-testing-enabled NO`, zero regressions; the one-stick app is unchanged. **Phase C-real is
implemented and compiles clean**, but is **runtime-verified only on hardware** (two real sticks whose
firmware exposes …0012/…0013 — that firmware is Phase 5, bench-gated). The mock (`FakeTransport`)
covers all app behavior, so every automated test is green without it.

### …0012 / …0013 wire contract (defined app-side in `CoreBluetoothTransport`; firmware Phase 5 must match)

This is the concrete byte layout the app now encodes/decodes — recorded here so the firmware
implements to it rather than the two diverging. It refines (does not contradict) `TEMPO_SYNC_PLAN.md`
§6/§12, which left the byte layout to the bench.

- **…0013 session-command (write, opcode-tagged):**
  `1 becomeLeader` → `[1][key:16][CH_OP:1]`; `2 joinSession` → `[2][key:16][CH_OP:1]`;
  `3 disband` → `[3]`; `4 identify` → `[4]` (empty = the connected clock stick) or `[4][handle:16]`
  (a follower, by its …0012 handle). `key` = the app-minted `SessionKey` UUID bytes.
- **…0012 follower-status (read + NOTIFY):** `[count:1]` then `count ×` `[mac:6][flags:1]`, where
  `flags` bit0 = re-linking (stale last-heard-age, §13-ask-1), bit1 = settled (clock locked,
  §13-ask-5). The follower handle is its 6-byte ESP-NOW MAC (the firmware's native identity); the app
  pads it into a stable `PeripheralID`. **Both sides now implement this** (firmware
  `sync_firmware.ino::syncFollowerStatus`, app `CoreBluetoothTransport::parseFollowerStatus`).
- **Beacon `authTag`:** the firmware computes a keyed MAC (lightweight keyed FNV-1a over the beacon,
  to be upgraded to mbedtls HMAC on hardware) and rejects mismatches + stale `seq` (replay). The app
  never sees the beacon (device-to-device), so no app-side change.
- **Follower-addressed identify (§13-ask-2) now implemented:** `…0013` op 4 with an empty target
  blinks the clock stick; with a 6-byte MAC (the follower handle's first 6 bytes) the leader
  broadcasts an addressed `ID` packet and only the matching follower blinks.

## One-stick invariant (regression guard)

`SetState.phase == .solo` (default) ⇒ the app renders **exactly** as today: chip `Connect/Connecting/
Connected`, connected panel = PuttTempo·Disconnect·Forget + the single new "Add a stick" row.
Existing `ConnectFlowUITests`/`ControlFlowUITests` must stay green unmodified through Phases A–B, and
the "Add a stick" row is the only visible change until a set exists.
