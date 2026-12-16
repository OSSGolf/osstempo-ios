#!/bin/sh
# test.sh — run the OSSTempo suite without leaking disk.
# =============================================================================
# A plain `xcodebuild test` grows disk on every run, and none of it is the test
# target's doing. Measured over two consecutive full runs on this machine:
#
#     simulator device data   +54 MB, then +18 MB   (decelerating, never zero)
#     DerivedData             +2 MB,  then +1 MB
#
# The simulator is the real cost. Booting iOS wakes Biome, Spotlight indexing,
# the icon and mapped-image caches and MobileAsset, all of which write into the
# device's data directory and are never reclaimed. A device that has never been
# booted is ~17 MB; the one used for these tests reached 2.5 GB in about a dozen
# runs.
#
# So this wrapper:
#   * writes the result bundle to a scratch path and removes it, instead of
#     leaving it in DerivedData;
#   * shuts the simulator down afterwards, so nothing keeps writing once the run
#     is over;
#   * erases the device once it passes a size cap, which is the only thing that
#     actually reclaims the accumulated churn.
#
# Erasing is gated on a cap rather than done every run on purpose, and the cap has
# to sit well ABOVE the first-boot cost or it defeats itself. Measured here: an
# erased device is 17 MB, and its next full test run takes it to ~1970 MB, because
# first boot is what populates the bulk of that data. Growth after that is the slow
# 20-50 MB per run above. So a cap anywhere under ~2.5 GB fires on literally every
# run, and each firing rewrites ~2 GB — strictly worse than the leak it is meant to
# fix. The default leaves headroom for dozens of runs above the first-boot floor.
#
# Usage (see TESTING.md for which to run when):
#   Tools/test.sh                      # unit: OSSTempoTests only (the inner loop, ~20 s)
#   Tools/test.sh ui                   # the three UI journeys
#   Tools/test.sh all                  # both, one build and one boot (before a commit or upload),
#                                      # with the full swing's two cross sweeps (about 36 s more)
#   Tools/test.sh -only-testing:OSSTempoTests/DrillRunnerTests   # any -only-testing: as given
#   REPEAT=50 Tools/test.sh -only-testing:OSSTempoTests/DrillRunnerTests
#                                      # flake check: run it 50 times, stop at the first failure
#   CAP_MB=6000 Tools/test.sh          # erase later (do not set below ~2500)
#   NO_ERASE=1 Tools/test.sh           # never erase (just report)
set -eu

mode=unit
case "${1:-}" in
  unit|ui|all) mode=$1; shift ;;
esac
case " $* " in
  *" -only-testing:"*) filter="" ;;                    # the caller chose the tests
  *) case $mode in
       unit) filter="-only-testing:OSSTempoTests" ;;
       ui)   filter="-only-testing:OSSTempoUITests" ;;
       all)  filter="" ;;
     esac ;;
esac
# `all` turns on FullSwingCrossSweepTests, which reads OSSTEMPO_FULL_SWEEPS in the test process.
# xcodebuild passes a TEST_RUNNER_-prefixed variable of its own environment on to the tests with the
# prefix removed. The test count is the same either way (Swift Testing counts a skipped test), so to
# confirm it took effect look at the log: measuredFinishOverEverySwingReleaseAndDownswing and
# constantSpeedOverEverySwingReleaseAndDownswing are "passed after" about 18 s each, not skipped.
if [ "$mode" = all ]; then
  export TEST_RUNNER_OSSTEMPO_FULL_SWEEPS=1
fi
repeat_args=""
if [ -n "${REPEAT:-}" ]; then
  repeat_args="-test-iterations ${REPEAT} -run-tests-until-failure"
fi

DEVICE=${DEVICE:-iPhone 17}
CAP_MB=${CAP_MB:-4096}      # must exceed the ~2 GB first-boot floor; see above
SCHEME=${SCHEME:-OSSTempo}
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

udid=$(xcrun simctl list devices available -j \
  | python3 -c "import json,sys;d=json.load(sys.stdin)['devices'];print(next((x['udid'] for v in d.values() for x in v if x['name']=='${DEVICE}'), ''))")
[ -n "$udid" ] || { echo "no available simulator named '${DEVICE}'" >&2; exit 1; }

dev_kb() { du -sk "$HOME/Library/Developer/CoreSimulator/Devices/$udid" 2>/dev/null | cut -f1; }
before=$(dev_kb)

bundle=$(mktemp -d)/result.xcresult
# The bundle is what makes DerivedData grow per run. Xcode keeps only the last
# couple in Logs/Test, so it is bounded rather than unbounded — but there is no
# reason to keep any of them once the run has reported.
trap 'rm -rf "$(dirname "$bundle")"' EXIT INT TERM

set +e
xcodebuild test \
  -project "$here/OSSTempo.xcodeproj" \
  -scheme "$SCHEME" \
  -destination "platform=iOS Simulator,name=${DEVICE}" \
  -resultBundlePath "$bundle" \
  -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
  COMPILER_INDEX_STORE_ENABLE=NO \
  $filter $repeat_args \
  "$@"
status=$?
set -e

# Stop the device writing the moment the run is over. `xcodebuild` leaves it
# booted when it was booted beforehand.
xcrun simctl shutdown "$udid" 2>/dev/null || true

after=$(dev_kb)
printf '\nsimulator %s (%s)\n' "$DEVICE" "$udid"
printf '  data: %s MB -> %s MB (this run +%s MB)\n' \
  "$((before / 1024))" "$((after / 1024))" "$(((after - before) / 1024))"

if [ "${NO_ERASE:-0}" = "1" ]; then
  [ "$((after / 1024))" -gt "$CAP_MB" ] && \
    printf '  over the %s MB cap; erase with: xcrun simctl erase %s\n' "$CAP_MB" "$udid"
elif [ "$((after / 1024))" -gt "$CAP_MB" ]; then
  printf '  over the %s MB cap — erasing to reclaim it\n' "$CAP_MB"
  xcrun simctl erase "$udid"
  printf '  data now: %s MB\n' "$(($(dev_kb) / 1024))"
fi

exit "$status"
