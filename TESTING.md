# Testing

The suite is built to be **fast, deterministic and definite**: every test passes or fails for a
reason in the code, never because of the machine, the clock or the order it ran in.

## What to run, when

| Command | Runs | Wall time | When |
|---|---|---|---|
| `Tools/test.sh` | unit tests (`OSSTempoTests`, Swift Testing) | ~20 s of testing (the tests themselves ~6 s), plus the build | the inner loop, after every change |
| `Tools/test.sh ui` | the three UI journeys (`OSSTempoUITests`) | ~75 s | after a change to a screen's wiring |
| `Tools/test.sh all` | both, one build and one simulator boot, plus the full swing's two cross sweeps (`OSSTEMPO_FULL_SWEEPS`) | ~130 s of testing (unit ~39 s with the sweeps' ~34 s, UI ~75 s), plus the build | before every commit and every TestFlight upload |
| `REPEAT=50 Tools/test.sh -only-testing:OSSTempoTests/<Suite>` | one suite 50 times, stops at the first failure | seconds | before committing a new or changed async test |

Almost all of the wall time is the build and the simulator boot, not the tests. Always go through
`Tools/test.sh`, never a bare `xcodebuild test`: the wrapper keeps the simulator from leaking disk,
turns off parallel clones (which raced), fails any XCTest that runs past 60 s instead of hanging,
and skips the index store to build faster.

### Installing an older build

Going back to a build from before the swing length (kinematics 3) keeps the library but not every
field of it: the older build reads the saved configurations, ignores each one's swing length, and
its next save, which is any edit, writes them back without it. Back on a current build, every Full
swing configuration then reads the default 268 degrees (a pitching wedge saved at 247 comes back at
268). Tempo, release and everything else survive. Accepted for a dev-only app: after a round trip
through an older build, check the swing length of each Full configuration.

The released build has no Wedge shot either. It reads a Wedge configuration as a Full swing with the
Wedge's numbers, and its next save drops the shot, so back on a current build that configuration is
a Full swing for good, at 268 degrees; the Wedge configuration a current build adds to an older
library is added only once. After such a round trip, add the Wedge configurations again.

## Two layers, and what belongs in each

**Unit tests: every behaviour.** In-process, against the real `TempoController`, `AppReducer`,
`DrillRunner` and domain types, with every outside dependency replaced by a fake the test owns:

| Dependency | In tests |
|---|---|
| Bluetooth | `FakeTransport` (scenarios mirror the UI-test ones) |
| Time | `ManualScheduler`: virtual time that moves only when the test moves it; every timer is named (`TimerID`) |
| Wall-clock dates | `ManualScheduler.date`, injected as the runner's `now` |
| Randomness | a seeded generator passed to `Drill.queue(using:)` |
| Storage | a `ThrowawayDefaults` (a fresh suite; the suite's `.throwawayDefaults` trait removes it from disk when the test ends) and a `FakeConfigurationStore` per test |

Values a preset writes, sync formation and failure, firmware fallbacks, drill sequencing and timing,
encoding: all of it is asserted here, where a test takes milliseconds.

**UI tests: wiring only.** `JourneyUITests` holds three journeys (practice, sync, training), one app
launch each. They prove that taps reach the controller and its state comes back as the right text,
which no in-process test can see. A UI test costs 20 to 25 s, so:

- Add one only for wiring a unit test cannot reach. If the question is "does it compute the right
  thing", it is a unit test.
- Extend an existing journey before adding a launch. Keep the suite at five journeys or fewer.
- Select by accessibility identifier (`A11yID`), never by localized text you do not own.

## Determinism rules

1. **No real time in a test.** No `Task.sleep`, `Thread.sleep`, `Date()` or `ContinuousClock` in a
   test or in code that a test drives. Code under test sleeps through the injected `Scheduler` and
   reads dates through an injected `now`; the test moves time with `ManualScheduler`.
2. **No synchronising by counting.** Never "yield N times and hope the task got there". Wait for the
   condition itself:
   - `await TestSync.fire(scheduler, .reconnectBackoff)` fires a timer BY NAME: it waits until that
     timer is armed, then moves virtual time exactly to its deadline. It can neither land before the
     sleep registers nor fire some other timer that happens to be due in the same window. Every
     production `scheduler.sleep` names its timer; add a `TimerID` case for a new one;
   - `await TestRig.drain(controller) { condition }`, which processes events until the condition
     holds and **records a failure** if it never does, instead of falling through to a confusing
     later assertion;
   - `TestSync.until("what") { condition }` for anything else, and `TestSync.quiesce()` only to
     assert that something does NOT happen (it can only ever cause a false pass, never a flake).
3. **Every test builds its own world.** A fresh rig, `ThrowawayDefaults` and store per test; no
   statics, no shared singletons, no reliance on test order.
4. **Hangs fail, they do not stall.** Async suites carry `.timeLimit(.minutes(1))`; XCTest runs with
   a 60 s execution allowance. A hang shows up as a named failure.
5. **UI waits are conditions with one ceiling.** `waitForExistence` or a predicate expectation,
   with the single `wait` constant (10 s). Waits return as soon as the condition holds, so the
   ceiling costs nothing on a pass. UI-test launches turn off animation (`AppEnvironment.isUITest`)
   and start from a clean, volatile defaults suite and library.

## Flaky tests: the policy

A flaky test is a bug, in the test or in the app. It is never "infrastructure".

- **No automatic retries.** Never pass `-retry-tests-on-failure` or wrap a test in a retry loop. A
  retry turns a real race into a green build.
- **Never fix a flake with time.** Raising a timeout, adding a sleep or yielding a few more times
  hides the race. Find the missing condition and wait on it.
- **Reproduce first.** `REPEAT=200 Tools/test.sh -only-testing:<the test>` runs it until it fails.
  Unit tests take milliseconds, so hundreds of runs take seconds.
- **Fix it the same day, or quarantine it visibly.** If a fix is not immediate, disable just that
  test with its reason and the date (Swift Testing: `.disabled("flaky since 2026-12-10: <cause>")`;
  XCTest: `throw XCTSkip("flaky since …")`) and fix it before the next release. A quarantined test
  is never deleted to make it go away, and never left disabled across a release.
- **Prove the fix.** The fixed test passes `REPEAT=50` before it is committed, and so does every new
  async test.
