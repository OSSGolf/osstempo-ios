#!/bin/sh
# check_shared_vectors.sh — are the app's copies of the files shared with the osstempo repo current?
# =============================================================================
# The unit tests check the app against reference files the firmware and the web page produce
# (osstempo repo). The test target carries copies, each pinned by its SHA-256 in the test that
# reads it, so a run never depends on a second checkout. This script is the other half: it
# compares every copy with its source in an osstempo checkout, and prints each file's SHA-256 so
# a deliberate update can repin the test.
#
# Usage:
#   OSSTEMPO_REPO=../osstempo Tools/check_shared_vectors.sh
#   OSSTEMPO_REPO=../osstempo Tools/check_shared_vectors.sh 'OSSTempoTests/x.json=web/x.json' ...
#                                   # check only the pairs given, as app-path=repo-path
# Without OSSTEMPO_REPO it says so and exits 0: there is nothing to compare against.
# Exit status: 0 all identical, 1 a copy differs or a file is missing.
set -eu

# app path (relative to this repo) = path in the osstempo repo. One pair per line.
SHARED='
OSSTempoTests/putt_kinematics_golden.csv=firmware_tests/putt_kinematics_golden.csv
OSSTempoTests/putt_distance_vectors.json=web/putt_distance_vectors.json
OSSTempoTests/wedge_distance_vectors.json=web/wedge_distance_vectors.json
OSSTempoTests/full_kinematics_golden.csv=firmware_tests/full_kinematics_golden.csv
OSSTempoTests/full_vectors.json=firmware_tests/full_vectors.json
'

here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

if [ -z "${OSSTEMPO_REPO:-}" ]; then
  echo "OSSTEMPO_REPO is not set: nothing to compare against (set it to an osstempo checkout)."
  exit 0
fi
[ -d "$OSSTEMPO_REPO" ] || { echo "OSSTEMPO_REPO=$OSSTEMPO_REPO is not a directory" >&2; exit 1; }

if [ "$#" -gt 0 ]; then
  SHARED=$(printf '%s\n' "$@")
fi

status=0
checked=0
IFS='
'                                   # one pair per line, so a path may hold spaces
for pair in $SHARED; do
  case $pair in
    *=*) ;;
    *) echo "not an app-path=repo-path pair: $pair" >&2; status=1; continue ;;
  esac
  app="$here/${pair%%=*}"
  src="$OSSTEMPO_REPO/${pair#*=}"
  checked=$((checked + 1))
  if [ ! -f "$app" ]; then echo "MISSING  ${pair%%=*} (the app's copy)"; status=1; continue; fi
  if [ ! -f "$src" ]; then echo "MISSING  ${pair#*=} (in $OSSTEMPO_REPO)"; status=1; continue; fi
  sha=$(shasum -a 256 "$app" | cut -d' ' -f1)
  if cmp -s "$app" "$src"; then
    echo "same     ${pair%%=*}  sha256 $sha"
  else
    echo "DIFFERS  ${pair%%=*}  vs  ${pair#*=}"
    echo "         copy:   sha256 $sha"
    echo "         source: sha256 $(shasum -a 256 "$src" | cut -d' ' -f1)"
    status=1
  fi
done

[ "$checked" -gt 0 ] || { echo "no files to check" >&2; exit 1; }
exit "$status"
